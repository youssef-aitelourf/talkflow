# Skill : Mettre à jour `project.yml` et régénérer `TalkFlow.xcodeproj`

À exécuter après chaque ajout/suppression de fichier dans `TalkFlowApp/`, `TalkFlowKeyboard/` ou `TalkFlowUITests/`, ou après modification des `Info.plist`, `CFBundleDocumentTypes`, `ALTAppGroups` ou réglages dans `project.yml`.

## Étapes

1. **Modifier `project.yml`** (jamais éditer `TalkFlow.xcodeproj/project.pbxproj` à la main : il est dans `.gitignore` et régénéré en CI par XcodeGen).
   - Vérifier que `TalkFlowKeyboard` conserve `NSAppTransportSecurity: { NSAllowsLocalNetworking: true }` et `RequestsOpenAccess: true`.
   - Vérifier que `TalkFlow` conserve `CFBundleURLSchemes: [talkflow]` et `CFBundleDocumentTypes` audio (`LSSupportsOpeningDocumentsInPlace: true`).

2. **Régénérer le projet Xcode**
   ```bash
   xcodegen generate --spec project.yml
   ```
   Vérifier les diffs produits sur `TalkFlowApp/Resources/Info.plist` et `TalkFlowKeyboard/Resources/Info.plist`.

3. **Vérifier la compilation iOS sans lancer le simulateur**
   ```bash
   set -o pipefail && mkdir -p logs
   xcodebuild -project TalkFlow.xcodeproj -scheme TalkFlow -configuration Debug \
     -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
     CODE_SIGN_IDENTITY="" build 2>&1 | tee logs/ios-build.log
   echo "Log: $(pwd)/logs/ios-build.log"
   ```
