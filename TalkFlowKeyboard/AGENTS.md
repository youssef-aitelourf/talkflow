# `TalkFlowKeyboard` — règles de zone (extension clavier iOS)

Extension clavier système iOS. Contraintes matérielles strictes : **UIKit pur** et **budget mémoire Jetsam ~30–48 Mo**.

## Contraintes non négociables
- **Zéro `import SwiftUI`** dans tout `TalkFlowKeyboard/`. Vérifier avec `grep -rn "import SwiftUI" TalkFlowKeyboard/`.
- **Rien de bloquant dans le chemin de frappe** (pas d’I/O disque synchrone, pas de réseau synchrone sur le main thread).
- **Mémoire Jetsam** : libérer `textCheckerBacking` et le cache `correctionEngine` avant d’ouvrir `WebAudioCapture`, et détruire `WKWebView` immédiatement sur Stop (`tearDownWebAudioCapture()`).
- **Préserver l’existant** : accents flottants (`AccentCalloutPopupView`), routage Voronoi (`NativeKeyboardGridView`), pavé numérique (`NativeNumberPadView`), trackpad barre d’espace, mode une main, et appels à `recordExpectedLocalEdit` avant tout remplacement (`lexiconReplacements`, suggestions, auto-correction).
- **Session & pont SideStore sans App Group** :
  - Appairage 1-tap `TFPAIR:` : si `documentContextBeforeInput` se termine par `"TFPAIR:"`, générer un jeton 256 bits (`SharedTranscriptionBridge.generateRandomBridgeToken()`), le stocker dans le Keychain clavier, l’insérer via `textDocumentProxy.insertText`, puis sonder `/config`.
  - Dans `probeHostConfigAndSession()`, ne purger le cache Keychain **que** sur `.noSession` (HTTP 404 explicite), jamais sur `.unreachable` (timeout) ni `.unauthorized`.
  - Sans App Group, sauvegarder chaque dictée dans le `PendingAudioStore` local du clavier (conservation 7 j, sans suppression automatique sur HTTP 200), pousser les audios vers `FlowSessionServer` (`POST /audio-backup`) dès que l’app est joignable, et exposer le bouton UIKit « Réessayer la dictée » pour les échecs `.pending`.
  - Sur le chemin distant, poller `/health` pendant l’enregistrement et appeler `bridge.markInserted(id:)` avec `payloadID`.
- **Partage de source** : `NativeKeyboardGridView.swift` est compilé dans `TalkFlow` ET `TalkFlowKeyboard` (voir `project.yml`) ; éviter toute API spécifique à l’extension seule dedans.

## Vérification
```bash
! grep -rn "import SwiftUI" TalkFlowKeyboard/
mkdir -p logs && xcodebuild -project TalkFlow.xcodeproj -scheme TalkFlow -configuration Debug \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" build 2>&1 | tee logs/ios-build.log
```
