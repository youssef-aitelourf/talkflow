# `TalkFlowApp` — règles de zone (iOS)

App iPhone SwiftUI (iOS 17+), distribuée sans compte Apple payant via SideStore (donc **l’App Group peut être `Indisponible` en production**).

## Règles spécifiques
- **Navigation** : `RootTabView` (dans `DictationView.swift`) = `TabView` à 4 onglets (Dicter, Historique, Réunions, Réglages) pilotée par `DictationViewModel.selectedTab`. Pas de `.sheet` ni de `asyncAfter` pour changer d'écran ; l'onboarding est un `.fullScreenCover`.
- **Audio dictée** : `AudioRecorderService.stopRecording` renvoie du PCM brut (`CapturedAudio`) ; `DictationAudioEncoder` (hors `@MainActor`) produit M4A AAC 32 kbps dès 2 s, WAV sinon, et `audioFormat` est transmis à `transcribeDetailed`. Les accès `PendingAudioStore` passent par l'acteur `PendingAudioPersistence`.
- **Réseau** : `refreshServerHistory`, `fetchServerModelCatalog`, `IOSMeetingViewModel.syncWithServer` sont dédupliqués en vol + TTL 45 s (`force: true` pour pull-to-refresh / action manuelle).
- **Authentification iOS** : compte TalkFlow via `talkflow-api` (`ServerSettingsViews.swift`, `DictationViewModel.swift`). À la déconnexion (`clearServerSession()`), purger historique, stats, dernier audio **et** `MeetingRecordStore` (`clearForLogout()`), et couper `FlowSessionServer`.
- **Pont clavier sans App Group (SideStore)** :
  - Le cycle de vie de `FlowSessionServer` est séparé du moteur audio (`stopBackgroundAudioEngine()` ne coupe PAS `flowServer` ; redémarrage seulement s’il ne tourne plus (`isRunning`) au retour `.active` et à l’ouverture de `SettingsView`).
  - L’appairage 1-tap `TFPAIR:<64hex>` dans `SettingsView.swift` sauvegarde le secret aléatoire 256 bits dans le Keychain et redémarre `FlowSessionServer`.
- **Réunions & import Dictaphone (`MeetingsView`, `IOSMeetingViewModel`, `IOSMeetingAudioPreparer`, `IOSMeetingExporter`)** :
  - `project.yml` déclare `CFBundleDocumentTypes` audio + `LSSupportsOpeningDocumentsInPlace: true` ; `.onOpenURL` route `url.isFileURL` vers `MeetingsView` et `talkflow://` vers `DictationViewModel`.
  - Copie `NSFileCoordinator` et rendu PDF (`UIGraphicsPDFRenderer`) exécutés hors `@MainActor` (`Task.detached`).
  - Pendant `startTranscription()` : activer `UIApplication.shared.isIdleTimerDisabled = true` (remis à `false` en `defer`) et `beginBackgroundTask`.
  - Transcodage `IOSMeetingAudioPreparer` : AAC mono 16 kHz / 32 kbps par tranches de 15 min sur une `DispatchQueue` dédiée, chunks `.m4a` gardés sur disque (`PreparedMeetingAudio`, lus/mappés à l’envoi puis `cleanup()`), annulation via `withTaskCancellationHandler` + flag atomique.
- **Tests UI (`TalkFlowUITests`)** : préserver les `accessibilityIdentifier` existants (`meetingsButton` est sur l’onglet Réunions). `testOnboardingSkipStyleSwitchDictionaryAndSnippets` navigue via `app.tabBars.buttons[...]` (Historique, Réglages, Dicter).
- **Ajout/suppression de fichiers** : toujours régénérer `TalkFlow.xcodeproj` avec `xcodegen generate --spec project.yml`.

## Vérification locale (sans simulateur iOS)
```bash
xcodegen generate --spec project.yml
mkdir -p logs && xcodebuild -project TalkFlow.xcodeproj -scheme TalkFlow -configuration Debug \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" build 2>&1 | tee logs/ios-build.log
```
Ne pas lancer le simulateur iOS sur le Mac : la CI GitHub exécute `TalkFlowUITests` sur chaque PR.
