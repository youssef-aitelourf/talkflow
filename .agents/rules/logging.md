# Journalisation des commandes longues (`logs/*.log`)

Toute commande longue ou produisant une sortie volumineuse doit écrire dans `logs/<name>.log` via `tee` et afficher le chemin du fichier de log à la fin.

## Commandes concernées dans ce dépôt
- `swift test --package-path Packages/TalkFlowCore` → `logs/core-tests.log`
- `swift build --package-path TalkFlowMac` → `logs/mac-build.log`
- `./scripts/build-mac-app.sh --install` → `logs/build-mac-app.log`
- `xcodebuild ... -destination 'generic/platform=iOS' ... build` → `logs/ios-build.log`
- `scripts/build-dictionaries.py` → `logs/build-dictionaries.log`
- `./scripts/build-ipa.sh` → `logs/build-ipa.log`

## Modèle exact (zsh / bash, avec `pipefail`)
```bash
set -o pipefail
mkdir -p logs
<commande> 2>&1 | tee logs/<name>.log
echo "Log: $(pwd)/logs/<name>.log"
```

- `logs/` est ignoré dans `.gitignore` : ne jamais committer de fichiers de log.
- Préserver le code de sortie réel de la commande avec `set -o pipefail` avant `| tee`.
