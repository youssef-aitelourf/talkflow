# Skill : Compiler, installer et relancer `TalkFlow.app` (macOS)

Procédure de mise à jour locale de l’application macOS (non gérée par la CI iOS).

## Étapes

1. **S’assurer d’être sur `main` à jour (ou sur la branche de test voulue)**
   ```bash
   git status --short
   ```

2. **Compiler en release, signer (`TalkFlow Local Dev`) et installer dans `/Applications/TalkFlow.app`**
   ```bash
   set -o pipefail && mkdir -p logs
   ./scripts/build-mac-app.sh --install 2>&1 | tee logs/build-mac-app.log
   echo "Log: $(pwd)/logs/build-mac-app.log"
   ```
   Notes :
   - Le script lit la version dans `project.yml`, détecte Xcode via `xcode-select -p` et attend la fin de `pkill` avant d’écraser `/Applications/TalkFlow.app`.
   - La signature `TalkFlow Local Dev` préserve les permissions **Accessibilité** et **Microphone** entre les rebuilds.

3. **Relancer l’app et vérifier le processus**
   ```bash
   sleep 1 && open /Applications/TalkFlow.app && sleep 2 && pgrep -fl TalkFlow | head -3
   ```
   *(Le court `sleep 1` évite l’erreur LaunchServices `-600` juste après le remplacement du bundle.)*
