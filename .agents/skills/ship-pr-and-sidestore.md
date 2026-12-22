# Skill : Livrer une PR, valider la CI et publier SideStore

Procédure pour livrer un changement de `feat/<nom>` (ou `fix/<nom>`) jusqu’à la mise à jour iPhone SideStore et Mac.

## Étapes

1. **Vérifier le périmètre et l’absence de SwiftUI dans le clavier**
   ```bash
   git status --short
   ! grep -rn "import SwiftUI" TalkFlowKeyboard/
   ```
   Vérifier qu’aucun fichier dans `.github/workflows/`, aucun `.env`, secret ou audio n’est stagé.

2. **Exécuter les checks locaux rapides (avec logs `tee`, sans simulateur iOS)**
   ```bash
   set -o pipefail && mkdir -p logs
   swift test --package-path Packages/TalkFlowCore 2>&1 | tee logs/core-tests.log
   echo "Log: $(pwd)/logs/core-tests.log"

   swift build --package-path TalkFlowMac 2>&1 | tee logs/mac-build.log
   echo "Log: $(pwd)/logs/mac-build.log"
   ```
   Si `TalkFlowApp/`, `TalkFlowKeyboard/` ou `project.yml` ont été modifiés :
   ```bash
   set -o pipefail && mkdir -p logs
   xcodegen generate --spec project.yml
   xcodebuild -project TalkFlow.xcodeproj -scheme TalkFlow -configuration Debug \
     -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
     CODE_SIGN_IDENTITY="" build 2>&1 | tee logs/ios-build.log
   echo "Log: $(pwd)/logs/ios-build.log"
   ```

3. **Committer, pousser et ouvrir la PR**
   - Pousser sur `origin <branche>`.
   - Ouvrir la PR vers `main` avec un résumé des changements et résultats locaux.
   - Attendre que les 4 checks GitHub Actions parallèles (`core-tests`, `ui-tests` : `TalkFlowUITests` simulateur, `build-ipa`, `build-mac`) soient verts et sans conflit.

4. **Merger dans `main` (déclenche SideStore)**
   - Une fois la CI verte et `mergeability == mergeable`, merger la PR dans `main`.
   - Le push sur `main` relance `.github/workflows/build-ipa.yml` (~4–5 min) et publie la release `latest` (`TalkFlow v0.3.<run_number>`) + `source.json` pour SideStore.

5. **Resynchroniser en local (et réinstaller Mac si concerné)**
   ```bash
   git checkout main && git pull --ff-only origin main && git branch -d <branche>
   ```
   Si `TalkFlowCore` ou `TalkFlowMac` a changé, la CI publie la nouvelle version Mac, à installer depuis le menu de TalkFlow ; en local, suivre `.agents/skills/build-install-mac.md`.
