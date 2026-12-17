# Cycle Git, PR, CI et publication SideStore

Ne pas modifier `.github/workflows/build-ipa.yml` pour contourner ce flux.

1. **Branche dédiée** : développer sur `feat/<nom>` ou `fix/<nom>` à partir de `main`. Ne pas élargir le diff hors périmètre.
2. **Petits checks en local uniquement** :
   - `swift test --package-path Packages/TalkFlowCore` pour le cœur partagé,
   - `swift build --package-path TalkFlowMac` pour l’app Mac,
   - `xcodebuild ... -destination 'generic/platform=iOS' ... build` (sans simulateur) si `TalkFlowApp`/`TalkFlowKeyboard` sont touchés.
   - **Ne jamais lancer le simulateur iOS en local sur le Mac.**
3. **Tests complets sur la CI** : pousser la branche et ouvrir une PR. GitHub Actions exécute les tests Core, les tests UI simulateur (`TalkFlowUITests`) et le build de l’IPA.
4. **Merge dans `main` = publication SideStore** :
   - Si la CI de la PR est verte et sans conflit, on peut merger directement dans `main`.
   - Le push sur `main` déclenche le même workflow pour publier la release `latest` (`v0.3.<run_number>`) et le `source.json` que SideStore récupère sur l’iPhone. Une PR seule ne met pas l’iPhone à jour.
5. **App Mac** : après merge dans `main`, resynchroniser `main` en local et exécuter `./scripts/build-mac-app.sh --install` puis relancer `/Applications/TalkFlow.app` si `TalkFlowCore` ou `TalkFlowMac` ont changé.
