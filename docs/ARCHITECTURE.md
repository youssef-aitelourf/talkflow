# Architecture Complète — TalkFlow v2

Vue d'ensemble technique de l'écosystème **TalkFlow** : découpage en 2 dépôts GitHub, chaîne de compilation, répartition des responsabilités (iPhone, Mac, VPS Contabo) et checklist de préparation pour l'audit de sécurité.

---

## 1. Schéma d'Architecture Globale

```mermaid
flowchart TB
    subgraph Build["Chaine de Build & Deploiement"]
        GHA["GitHub Actions (macOS ARM64)\nRepo public: youssef-aitelourf/talkflow"]
        SS["SideStore source.json\nRelease latest (TalkFlow.ipa)"]
        MacBuild["Build local Mac (SwiftPM)\nSigne: TalkFlow Local Dev"]
        Deploy["scripts/deploy.sh (rsync + SSH)\nRepo prive: youssef-aitelourf/talkflow-api"]
        GHA -->|"IPA non signe + source.json"| SS
    end

    subgraph iPhone["iPhone (Client leger)"]
        iOSApp["TalkFlowApp (SwiftUI)\nComptes, Reglages, Historique"]
        iOSKB["TalkFlowKeyboard (100% pure UIKit)\nFrappe 120Hz, Accents flottants, Micro WebAudio"]
        iOSKey["Keychain iOS + App Group\nSession Bearer + Cache local"]
        iOSApp <--> iOSKey
        iOSKB <--> iOSKey
    end

    subgraph Mac["macOS (Client leger)"]
        MacApp["TalkFlow.app (/Applications)\nFn / Fn+Space, HUD, AX / Cmd+V"]
        MacKey["Keychain macOS\nSession Bearer uniquement"]
        MacApp <--> MacKey
    end

    subgraph VPS["VPS Contabo (77.216.218.88 - Ubuntu 24.04)"]
        UFW["UFW Pare-feu\nPorts 22, 80, 443 uniquement"]
        Caddy["Caddy 2 (Docker)\nHTTPS auto Let's Encrypt\ntalk.contabo.youssef-aitelourf.com"]
        API["FastAPI + Uvicorn (Docker non-root)\nAuth PBKDF2, Sessions 180j, Prompts, Sanitizer"]
        DB[("SQLite WAL\n/opt/talkflow/data/talkflow.db")]
        Cron["Cron 04:00\nBackups 14 jours"]
        EnvFile["/opt/talkflow/.env (chmod 600)\nINVITE_CODE + Cles Google/OpenRouter"]
        UFW --> Caddy -->|"Reseau Docker interne :8000"| API
        API <--> DB
        API -.->|"Lecture secrets"| EnvFile
        Cron -.->|"sqlite3 .backup"| DB
    end

    subgraph AI["Fournisseurs IA (Cloud)"]
        Gemini["Google AI Studio (Principal)\ngenerateContent + responseSchema JSON\n+ Files API auto si > 10 Mo"]
        OR["OpenRouter (Fallback)\nSecours auto sur 429/5xx"]
    end

    SS -->|"MAJ OTA"| iOSApp
    MacBuild --> MacApp
    Deploy -->|"docker compose up -d --build"| API

    iOSApp -->|"HTTPS multipart WAV + Bearer"| UFW
    iOSKB -->|"HTTPS multipart WAV + Bearer"| UFW
    MacApp -->|"HTTPS multipart WAV + Bearer"| UFW

    API -->|"x-goog-api-key"| Gemini
    API -.->|"Fallback 429/5xx"| OR
```

---

## 2. Flux d'une Dictée & Synchro Cloud

```mermaid
sequenceDiagram
    actor User as Utilisateur (Mac ou iPhone)
    participant Client as Client Apple (App / Clavier)
    participant Caddy as Caddy HTTPS (Contabo)
    participant API as FastAPI (talkflow-api)
    participant DB as SQLite (Contabo)
    participant Gemini as Google AI Studio

    User->>Client: Maintient Fn (Mac) ou appuie Micro (iPhone)
    Client->>Client: Enregistre PCM 16 kHz + garde silence 5 s
    User->>Client: Relache / Stop
    Client->>Client: Verifie presence voix (RMS) + encode WAV
    Client->>Caddy: POST /v1/transcribe (HTTPS multipart WAV + Bearer)
    Caddy->>API: Reverse proxy interne (:8000)
    API->>DB: Verifie session SHA-256 + charge profil utilisateur
    API->>API: Construit prompt (style + dictionnaire + snippets)
    alt Audio <= 10 Mo
        API->>Gemini: generateContent (inlineData + responseSchema JSON)
    else Audio > 10 Mo (jusqu'a 50 Mo)
        API->>Gemini: Upload Files API -> generateContent (fileData) -> Delete
    end
    Gemini-->>API: {"transcript": "Texte propre"}
    API->>API: Sanitizer (0 tiret cadratin, espaces propres)
    API->>DB: Sauvegarde transcription (user_id, device, metadata)
    API-->>Client: 200 OK (JSON)
    Client->>User: Injecte texte (AX / Cmd+V / insertText)
    Note over Client,DB: L'autre appareil recupere la dictee via GET /v1/history
```

---

## 3. Qu'est-ce qui compile où ?

| Composant | Dépôt GitHub | Où il compile | Déploiement / Distribution |
| :--- | :--- | :--- | :--- |
| **App iOS + Clavier iOS** (`TalkFlow.ipa`) | `youssef-aitelourf/talkflow` *(public)* | **GitHub Actions** (runner macOS ARM64, Xcode + XcodeGen) | Publié en ~2 min sur la release `latest` + `source.json` pour **SideStore** |
| **App macOS** (`TalkFlow.app`) | `youssef-aitelourf/talkflow` *(public)* | **Ton Mac en local** (`./scripts/build-mac-app.sh --install`) | Installé dans `/Applications/TalkFlow.app`, signé avec `TalkFlow Local Dev` (persiste Accessibilité & Micro) |
| **Core partagé** (`TalkFlowCore`) | `youssef-aitelourf/talkflow` *(public)* | Compilé en tant que Swift Package dans iOS, Clavier, Mac et CI (`38` tests unitaires) | Embarqué directement dans chaque binaire Apple |
| **Backend API** (`talkflow-api`) | `youssef-aitelourf/talkflow-api` *(privé)* | **VPS Contabo** (`Dockerfile` Python 3.12-slim) via `./scripts/deploy.sh` | Redémarrage Docker Compose (`api` + `caddy`) en ~13 s |

---

## 4. Répartition des Tâches par Environnement

### A. Sur ton iPhone (`TalkFlowApp` + `TalkFlowKeyboard`)
- **Clavier 100 % pure UIKit** (`0` import SwiftUI) : frappe 120 Hz, routage multi-touch Voronoï sans zones mortes, bulle d'accents/symboles flottante au-dessus de la touche maintenue, trackpad curseur sur barre espace.
- **Autocorrection locale FR/EN** : `UITextChecker` + `UILexicon` (remplacements de texte iOS) + `KeyboardVocabularyStore` (apprentissage des mots saisis au quotidien).
- **Capture audio & garde-fous** : enregistrement PCM 16 kHz mono (`WKWebView getUserMedia` dans le clavier / `AVAudioEngine` dans l'app), waveform 9 barres, arrêt auto après 5 s de silence, rejet du silence pur avant envoi réseau.
- **Résilience hors-ligne** : si le réseau coupe, le WAV est sauvegardé dans `PendingAudioStore` pour réessai en 1 clic dans *Historique*.
- **Secrets locaux** : uniquement le token de session Bearer dans le **Keychain iOS** (partagé au clavier via App Group / cache Keychain). Aucune clé Google ni OpenRouter sur le téléphone.

### B. Sur ton Mac (`TalkFlowMac` → `/Applications/TalkFlow.app`)
- **Raccourcis globaux Wispr Flow** : `CGEventTap` sur `Fn` (Push-to-Talk), `Fn + Espace` (Mains libres avec auto-stop silence 5 s), `Échap` (annulation).
- **HUD flottant** : panneau non-activant centré en bas de l'écran avec waveform temps réel (ne vole jamais le focus de l'app active).
- **Injection de texte** : écriture directe Accessibilité (`kAXSelectedTextAttribute`) sur les champs natifs, avec fallback automatique `⌘V` + restauration du presse-papiers.
- **Dictionnaire macOS** : import en 1 clic de `~/Library/Spelling/LocalDictionary`, automatiquement synchronisé vers ton compte cloud (et donc vers ton iPhone).
- **Secrets locaux** : uniquement le token de session Bearer dans le **Keychain macOS** (ACL attachée à `TalkFlow Local Dev`, zéro popup mot de passe).

### C. Sur ton VPS Contabo (`77.216.218.88`)
- **Exposition sécurisée** : pare-feu **UFW** (`22/tcp`, `80/tcp`, `443/tcp`), **Caddy 2** termine le TLS (certificat Let's Encrypt auto sur `talk.contabo.youssef-aitelourf.com`, limite corps HTTP 55 Mo). FastAPI (`:8000`) n'est pas exposé publiquement.
- **Authentification & Comptes** : inscription protégée par `INVITE_CODE`, mots de passe **PBKDF2-HMAC-SHA256** (600 000 itérations), sessions opaques 180 jours stockées en **SHA-256** (révocables immédiatement à la déconnexion), rate-limiting sur login/register.
- **Synchro Cloud & Base de données** : **SQLite WAL** (`/opt/talkflow/data/talkflow.db`) stockant profils (style, modèle, dictionnaire, snippets, instructions) et historique cloisonné par `user_id` + backup cron chaque nuit à `04:00` (14 jours de rétention).
- **Pipeline IA** : assemblage des prompts côté serveur, appel **Google AI Studio natif** en **Structured JSON Output** (`responseSchema`) contre les fuites de raisonnement, bascule auto sur **Gemini Files API** (> 10 Mo, jusqu'à 50 Mo) avec suppression immédiate côté Google, fallback **OpenRouter** sur 429/5xx, et nettoyage déterministe (`sanitizer.py`).
- **Empreinte mesurée** : ~127 MiB RAM au total (`talkflow-api` 114 MiB + `talkflow-caddy` 13 MiB) sur 11,7 GiB disponibles.

---

## 5. Pistes pour le Futur Audit de Sécurité

Checklist prête à dérouler le jour où tu lanceras l'audit :

- **Durcissement SSH & OS (Contabo)**
  - [ ] Désactiver `PasswordAuthentication` et `PermitRootLogin` par mot de passe dans `/etc/ssh/sshd_config` (clé SSH uniquement) + vérifier `fail2ban` et `unattended-upgrades`.
  - [ ] Créer un utilisateur système dédié (non-root) pour les déploiements `rsync` / Docker si souhaité.
- **Réseau, Caddy & Docker**
  - [ ] Ajouter les headers de sécurité HTTP dans `Caddyfile` (`Strict-Transport-Security`, `X-Content-Type-Options: nosniff`, `Referrer-Policy: no-referrer`).
  - [ ] Durcir le conteneur `api` dans `docker-compose.yml` (`read_only: true`, `cap_drop: [ALL]`, `no-new-privileges: true`, limites `mem_limit` / `pids_limit`).
- **API FastAPI (`talkflow-api`)**
  - [ ] Ajouter un rate-limiting sur `/v1/transcribe` (ex. quota par utilisateur/minute) et un endpoint `POST /v1/auth/logout-all` + `POST /v1/auth/change-password`.
  - [ ] Vérifier le nettoyage des logs (aucun audio, mot de passe ou token dans les logs Uvicorn/Caddy) et la purge périodique des sessions expirées.
  - [ ] Vérifier les sauvegardes SQLite (`/opt/talkflow/backups/` en `chmod 600`) et tester une restauration.
- **Clients Apple (`whispr-flow`)**
  - [ ] Auditer le partage App Group (`SharedTranscriptionBridge`) : migrer le token clavier vers un **Keychain Access Group** partagé (si provisioning Apple payant) ou chiffrer le payload bridge au repos.
  - [ ] Vérifier que les fichiers WAV temporaires (`PendingAudioStore`, cache enregistrement) sont bien supprimés et protégés (`NSFileProtectionCompleteUntilFirstUserAuthentication`).
  - [ ] Rotation complète de `INVITE_CODE`, `GOOGLE_AI_STUDIO_API_KEY` et `OPENROUTER_API_KEY` après audit + nettoyage de `pwd_contabo` du `.env` local.
