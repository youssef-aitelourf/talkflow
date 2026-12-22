# `TalkFlowMac` — règles de zone (macOS)

App macOS 14+ (barre des menus, pilule flottante, fenêtre Hub) construite en **SwiftPM**, en local ou par le job `build-mac` de `.github/workflows/build-ipa.yml`.

## Règles spécifiques
- **Pilule flottante (`FloatingHUDController.swift`)** :
  - Un `NonActivatingHUDPanel` synchronisé par écran dans `NSScreen.screens` (`level = .statusBar`, réabonné à `didChangeScreenParametersNotification`, compteur `visibilityGeneration`).
  - `panel.hasShadow = false`, `isOpaque = false`, `backgroundColor = .clear`, layer `NSHostingView` transparent et marges d’ombre dans `FloatingHUDView` pour éviter tout cadre rectangulaire autour des coins arrondis.
- **Injection de texte & presse-papiers (`TextInjector.swift`)** :
  - Injection directe Accessibilité (`kAXSelectedTextAttribute`) puis fallback `⌘V` transitoire.
  - Toujours programmer la restauration du presse-papiers après 600 ms (appeler `pasteboard.clearContents()` si le snapshot initial était vide et que `changeCount` n’a pas bougé).
- **Raccourcis globaux (`GlobalHotkeyMonitor.swift`)** : `Fn` (Push-to-Talk), `Fn + Espace` (Mains libres), `Échap` (Annuler), fallback `Ctrl + Option`, pilotés par `HotkeyStateMachine` de `TalkFlowCore`.
- **Fenêtre Hub & Réunions (`TalkFlowMacApp.swift`, `MainWindowView.swift`, `MacMeetingsTabView.swift`)** :
  - Fenêtre `1200 × 800` par défaut, redimensionnable (`.contentMinSize`, min `920 × 620`), compatible plein écran (`.fullScreenPrimary`).
  - `MacMeetingViewModel` est détenu par `TalkFlowMacAppDelegate` pour ne pas interrompre une transcription si la fenêtre se ferme.
  - `MacMeetingAudioPreparer` : transcodage AAC mono 16 kHz / 32 kbps par tranches de 15 min avec annulation via `withTaskCancellationHandler` + flag atomique.
  - `MacMeetingExporter` : exports natifs Word (`.docx` via `NSAttributedString.DocumentType.officeOpenXML`), PDF A4 (CoreText), Markdown (`.md`) et Texte brut sans marqueurs (`.txt`), tous pilotés par `includeTableOfContents`.
  - À la déconnexion (`clearServerSession()`), purger `MeetingRecordStore` (`clearForLogout()`).
- **Mises à jour (`MacUpdater.swift`, `MacUpdatePolicy` dans le Core)** :
  - Lit `mac.json` puis `TalkFlow-mac.zip` sur la release `latest` ; URL codées en dur, installation uniquement sur clic, refusée pendant une dictée ou une réunion.
  - Ne jamais affaiblir ni contourner les contrôles : taille + SHA-256, signature conforme à l’exigence de l’app en cours, bundle ID, version strictement supérieure.
- **Signature locale** : `./scripts/build-mac-app.sh --install` signe avec le certificat `Apple Development` (sinon `TalkFlow Local Dev`) afin de conserver Micro et Accessibilité entre les rebuilds. Seul le certificat Apple évite aussi l’invite du Trousseau à chaque build. Ne jamais afficher le nom du certificat : il contient l’e-mail du compte Apple.

## Vérification & installation
```bash
mkdir -p logs && swift build --package-path TalkFlowMac 2>&1 | tee logs/mac-build.log
mkdir -p logs && ./scripts/build-mac-app.sh --install 2>&1 | tee logs/build-mac-app.log
```
