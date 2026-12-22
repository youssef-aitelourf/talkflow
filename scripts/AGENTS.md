# `scripts/` — règles de zone

Scripts de build, packaging et génération de dictionnaires du dépôt.

| Script | Rôle | Usage |
| :--- | :--- | :--- |
| `build-mac-app.sh` | Compile `TalkFlowMac` en release, assemble `build/macos/TalkFlow.app`, signe avec `Apple Development` (sinon `TalkFlow Local Dev`), installe dans `/Applications/TalkFlow.app` (`--install`) | `./scripts/build-mac-app.sh --install` ; en CI, `TALKFLOW_KEYCHAIN` choisit le trousseau et `TALKFLOW_REQUIRE_SIGNING=1` interdit la signature ad hoc |
| `build-ipa.sh` | Archive et empaquette `build/TalkFlow.ipa` non signé (utilisé par `.github/workflows/build-ipa.yml`) | `APP_VERSION=0.3.X BUILD_NUMBER=X ./scripts/build-ipa.sh` |
| `generate-source.py` | Génère `build/source.json` au format SideStore à partir de l’IPA et des métadonnées release | Appelé par la CI après `build-ipa.sh` |
| `build-dictionaries.py` | Génère `fr.tfd`, `en.tfd` (format binaire `TFD1`) et `GeneratedFastCorrections.swift` via `wordfreq` | `uv run --python 3.12 --with wordfreq python3 scripts/build-dictionaries.py` |

## Règles
- `build-mac-app.sh` lit la version depuis `project.yml`, utilise `xcode-select -p` (pas de chemin Xcode codé en dur) et attend la fin de `pkill` avant de remplacer `/Applications/TalkFlow.app`.
- Ne pas modifier `.github/workflows/build-ipa.yml` pour changer le cycle de dev PR → CI → `main` → SideStore sans demande explicite.
- Exécuter les scripts longs en journalisant via `tee` dans `logs/<name>.log`.
