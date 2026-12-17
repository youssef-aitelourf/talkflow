# Skill : Régénérer les dictionnaires clavier (`fr.tfd`, `en.tfd`)

Procédure pour reconstruire les dictionnaires binaires mmappés du correcteur bilingue FR/EN et la table `GeneratedFastCorrections.swift`.

## Prérequis
- `uv` installé en local (Python 3.12 + package `wordfreq` téléchargés à la volée par `uv run`).

## Étapes

1. **Lancer le générateur avec journalisation**
   ```bash
   set -o pipefail && mkdir -p logs
   uv run --python 3.12 --with wordfreq python3 scripts/build-dictionaries.py \
     2>&1 | tee logs/build-dictionaries.log
   echo "Log: $(pwd)/logs/build-dictionaries.log"
   ```
   Fichiers générés :
   - `Packages/TalkFlowCore/Sources/TalkFlowCore/Resources/Dictionaries/fr.tfd`
   - `Packages/TalkFlowCore/Sources/TalkFlowCore/Resources/Dictionaries/en.tfd`
   - `Packages/TalkFlowCore/Sources/TalkFlowCore/Models/GeneratedFastCorrections.swift`

2. **Valider les régressions du correcteur et le budget mémoire (< 8 Mo)**
   ```bash
   set -o pipefail && mkdir -p logs
   swift test --package-path Packages/TalkFlowCore 2>&1 | tee logs/core-tests.log
   echo "Log: $(pwd)/logs/core-tests.log"
   ```
   Vérifier en particulier les suites :
   - `Bilingual FR/EN Correction Engine (P1–P7)` (dont le test mémoire `< 8 MB` et les tests `#6/#7/#8`),
   - `French accent restoration`,
   - `Auto-correction in chat fields`.

3. **Vérifier le diff et livrer via `.agents/skills/ship-pr-and-sidestore.md`**.
