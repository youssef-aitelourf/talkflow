# WhisprFlow (iOS + SideStore + Google AI Studio / OpenRouter)

Application iOS personnelle de dictée intelligente inspirée de Wispr Flow, installée via **SideStore** (compte Apple gratuit, sans App Store).

Conçue pour dicter naturellement en **français**, en **anglais** ou en **franglais (code-switching)** : la transcription supprime les hésitations (*« euh »*, *« um »*, *« like »*, répétitions) et ajoute la ponctuation sans jamais traduire.

---

## Architecture (Phase 1)

- **1 seul App ID** consommé dans SideStore en Phase 1 (sur la limite de 10 App IDs / 7 jours d'un compte Apple gratuit).
- **`Packages/WhisprCore`** : Swift Package partagé (iOS 17+ / macOS 14+) contenant :
  - `TranscriptionProvider` : support natif de **Google AI Studio** (`gemini-3.5-flash`, `gemini-3.5-flash-lite`, `gemini-3.8-flash`) et **OpenRouter** (`google/gemini-3.5-flash`).
  - `TranscriptionClient` : envoi de l'audio WAV 16 kHz mono 16-bit (~32 Ko/s) en base64 via `/chat/completions` (`input_audio`), gestion complète des erreurs (hors-ligne, timeout, 401/403, 402/429, audio > 10 Mo).
  - `KeychainSecretStore` : stockage chiffré des clés API dans le Keychain iOS (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) — aucune clé dans le code ni dans `UserDefaults`.
  - `TranscriptionHistoryStore` & `TranscriptionSettingsStore`.
- **`WhisprFlowApp`** : app SwiftUI (iOS 17+) avec enregistrement `AVAudioRecorder` + metering temps réel, conservation temporaire du dernier audio en RAM pour réessayer en cas d'erreur réseau, copie automatique dans le presse-papier, historique (50 entrées), et deep link `whisprflow://dictate` déjà prêt pour la Phase 2.

---

## Étape 1 — Installer SideStore & déployer l'IPA

### 1. Installer SideStore sur l'iPhone
Suis la documentation officielle de [SideStore](https://docs.sidestore.io/) :
1. Installer SideStore via AltServer / `iloader` avec ton compte Apple gratuit.
2. Générer et importer le **pairing file** de ton iPhone.
3. Installer et activer le **VPN local** requis par SideStore (ex. StosVPN / WireGuard selon ta version de SideStore).
4. Dans SideStore → Réglages, activer le **rafraîchissement en arrière-plan**.

### 2. Générer `WhisprFlow.ipa`

#### Option A — Via GitHub Actions (sans installer Xcode sur ton Mac)
1. Pousse ce dépôt sur GitHub (dépôt privé recommandé).
2. Le workflow [`.github/workflows/build-ipa.yml`](.github/workflows/build-ipa.yml) se déclenche automatiquement sur `main` (ou manuellement via **Actions → Build SideStore IPA → Run workflow**).
3. Télécharge l'artifact **`WhisprFlow-IPA`** directement depuis Safari sur ton iPhone (ou crée un tag `v0.1.0` pour obtenir un lien direct dans **Releases**).
4. Ouvre `WhisprFlow.ipa` dans **SideStore** : SideStore réécrit le bundle ID avec ton Team ID gratuit et signe l'app pour 7 jours.

#### Option B — En local (si Xcode.app est installé)
```bash
chmod +x scripts/build-ipa.sh
./scripts/build-ipa.sh
```
L'IPA non signé est généré dans `build/WhisprFlow.ipa`. Transfère-le sur ton iPhone (AirDrop / Fichiers) puis importe-le dans SideStore.

### 3. Vérification SideStore
- [ ] L'app **WhisprFlow** apparaît dans SideStore avec une expiration à **7 jours**.
- [ ] Un **refresh manuel** dans SideStore réussit (VPN local actif).
- [ ] L'app s'ouvre normalement sur l'iPhone.

---

## Étape 2 — Configurer la clé API

### Option A — Google AI Studio (recommandé si tu as Google AI Pro)
Ton abonnement **Google AI Pro** inclut **10 $/mois de crédits API Gemini** (en plus du tier gratuit d'AI Studio) :
1. Ouvre [Google AI Studio](https://aistudio.google.com/) avec ton compte Google AI Pro.
2. Réclame/lie tes crédits Google Developer Program dans AI Studio si ce n'est pas déjà fait.
3. Crée une clé API (**Get API key → Create API key**).
4. Dans WhisprFlow → **Réglages**, choisis **Google AI Studio**, colle la clé (`AIza...`), appuie sur **Enregistrer dans le Keychain**, puis **Tester la connexion**.

### Option B — OpenRouter
1. Crée une clé sur [OpenRouter](https://openrouter.ai/keys).
2. Dans WhisprFlow → **Réglages**, choisis **OpenRouter** (modèle par défaut `google/gemini-3.5-flash`), colle la clé (`sk-or-v1-...`), enregistre-la dans le Keychain, puis clique sur **Tester la connexion**.

---

## Développement & Tests locaux

Même sans Xcode.app installé, les tests unitaires de `WhisprCore` s'exécutent directement via Swift Testing :

```bash
swift test --package-path Packages/WhisprCore
```

Pour générer le projet Xcode localement avec XcodeGen :

```bash
xcodegen generate --spec project.yml
```

---

## Étape 3 — Test de durée (7 jours)

1. Laisse l'iPhone vivre normalement pendant **7 jours** sans lancer de refresh manuel.
2. Au jour 8, vérifie que **WhisprFlow** s'ouvre toujours et que la date d'expiration dans SideStore a bien été renouvelée.
3. Si l'app ne s'ouvre plus : vérifie que le VPN local SideStore, l'actualisation en arrière-plan iOS et la tâche de refresh automatique de SideStore sont bien actifs.

---

## Phase 2 (prochaine itération, après validation SideStore + qualité API)

- Ajout de la cible **Custom Keyboard Extension** (2e App ID).
- Bouton **Dicter** sur le clavier ouvrant `whisprflow://dictate` via la responder chain compatible iOS 18+ (`UIApplication.open(_:options:completionHandler:)`).
- Partage de la transcription entre l'app et le clavier via **App Group dynamique** (`ALTAppGroups` après réécriture SideStore) avec **fallback automatique presse-papier** (`UIPasteboard`) si le compte gratuit bloque l'entitlement App Group.
