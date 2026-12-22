# Skill : Compiler, installer et relancer `TalkFlow.app` (macOS)

Procédure de mise à jour locale de l’application macOS, pour tester une branche. Les versions de `main` sont compilées et signées par la CI (job `build-mac`), puis proposées dans l’app (« Mettre à jour vers X.Y.Z… »).

La CI signe avec les secrets GitHub `MAC_CERT_P12_BASE64` et `MAC_CERT_PASSWORD` (export `.p12` de `TalkFlow Local Dev`). Sans eux, elle compile l’app sans la publier. Une version locale (`0.2.0`) se voit toujours proposer la dernière version publiée. Une app installée avec le certificat Apple refuse une mise à jour signée `TalkFlow Local Dev` : garder les secrets vides tant que la signature de publication n’est pas décidée.

## Étapes

1. **S’assurer d’être sur `main` à jour (ou sur la branche de test voulue)**
   ```bash
   git status --short
   ```

2. **Compiler en release, signer (`Apple Development`, sinon `TalkFlow Local Dev`) et installer dans `/Applications/TalkFlow.app`**
   ```bash
   set -o pipefail && mkdir -p logs
   ./scripts/build-mac-app.sh --install 2>&1 | tee logs/build-mac-app.log
   echo "Log: $(pwd)/logs/build-mac-app.log"
   ```
   Notes :
   - Le script lit la version dans `project.yml`, détecte Xcode via `xcode-select -p` et attend la fin de `pkill` avant d’écraser `/Applications/TalkFlow.app`.
   - La signature `Apple Development` préserve **Accessibilité**, **Microphone** et l’accès au **Trousseau** entre les rebuilds (`TalkFlow Local Dev` ne préserve pas le Trousseau).

3. **Relancer l’app et vérifier le processus**
   ```bash
   sleep 1 && open /Applications/TalkFlow.app && sleep 2 && pgrep -fl TalkFlow | head -3
   ```
   *(Le court `sleep 1` évite l’erreur LaunchServices `-600` juste après le remplacement du bundle.)*
