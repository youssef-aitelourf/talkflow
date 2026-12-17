# `TalkFlowApp` — règles de zone (iOS)

App iPhone SwiftUI (iOS 17+), distribuée sans compte Apple payant via SideStore (donc **l’App Group peut être `Indisponible` en production**).

## Règles spécifiques
- **Authentification iOS** : compte TalkFlow via `talkflow-api` (`ServerSettingsViews.swift`, `DictationViewModel.swift`). À la déconnexion (`clearServerSession()`), purger historique, stats, dernier audio **et** `MeetingRecordStore` (`clearForLogout()`), et couper `FlowSessionServer`.
- **Pont clavier sans App Group (SideStore)** :
  - Le cycle de vie de `FlowSessionServer` est séparé du moteur audio (`stopBackgroundAudioEngine()` ne coupe PAS `flowServer` ; redémarrage auto au retour `.active` et à l’ouverture de `SettingsView`).
  - L’appairage 1-tap `TFPAIR:<64hex>` dans `SettingsView.swift` sauvegarde le secret aléatoire 256 bits dans le Keychain et redémarre `FlowSessionServer`.
- **Réunions & import Dictaphone (`MeetingsView`, `IOSMeetingViewModel`, `IOSMeetingAudioPreparer`, `IOSMeetingExporter`)** :
  - `project.yml` déclare `CFBundleDocumentTypes` audio + `LSSupportsOpeningDocumentsInPlace: true` ; `.onOpenURL` route `url.isFileURL` vers `MeetingsView` et `talkflow://` vers `DictationViewModel`.
  - Copie `NSFileCoordinator` et rendu PDF (`UIGraphicsPDFRenderer`) exécutés hors `@MainActor` (`Task.detached`).
  - Pendant `startTranscription()` : activer `UIApplication.shared.isIdleTimerDisabled = true` (remis à `false` en `defer`) et `beginBackgroundTask`.
  - Transcodage `IOSMeetingAudioPreparer` : AAC mono 16 kHz / 32 kbps par tranches de 15 min, annulation via `withTaskCancellationHandler` + flag atomique.
- **Tests UI (`TalkFlowUITests`)** : préserver les `accessibilityIdentifier` existants dans `DictationView.swift` (`meetingsButton`, réglages, historique, etc.).
- **Ajout/suppression de fichiers** : toujours régénérer `TalkFlow.xcodeproj` avec `xcodegen generate --spec project.yml`.

## Vérification locale (sans simulateur iOS)
```bash
xcodegen generate --spec project.yml
mkdir -p logs && xcodebuild -project TalkFlow.xcodeproj -scheme TalkFlow -configuration Debug \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" build 2>&1 | tee logs/ios-build.log
```
Ne pas lancer le simulateur iOS sur le Mac : la CI GitHub exécute `TalkFlowUITests` sur chaque PR.
