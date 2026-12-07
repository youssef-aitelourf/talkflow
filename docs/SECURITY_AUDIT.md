# Audit de Sécurité Complet — TalkFlow v2 (Apps Apple + API + VPS Contabo)

- **Date** : 7 décembre 2026
- **Périmètre analysé** :
  - **VPS Contabo** (`77.216.218.88`, Ubuntu 24.04.5 LTS, SSH, UFW, Docker, Caddy, SQLite, cron)
  - **Backend privé** (`youssef-aitelourf/talkflow-api`, FastAPI v2.0.0)
  - **Clients Apple & CI** (`youssef-aitelourf/talkflow` : `TalkFlowCore`, `TalkFlowApp`, `TalkFlowKeyboard`, `TalkFlowMac`, GitHub Actions)
- **Statut** : **14/14 findings remédiés et vérifiés en live** (VPS + Docker + Caddy + API v2.1.0 + Clients Apple + CI GitHub Actions). *(Action manuelle restante côté utilisateur : sauvegarder `TALKFLOW_ACCOUNT_PASSWORD` et `TALKFLOW_INVITE_CODE` dans Apple Mots de passe puis supprimer les clés obsolètes du `.env` local, et activer une alerte budget dans Google AI Studio.)*

---

## 1. Tableau Récapitulatif des Vulnérabilités & Faiblesses (14 findings)

| Severity | Location (file:line) | Finding |
| :--- | :--- | :--- |
| **HIGH** | `contabo:/etc/ssh/sshd_config` | SSH expose `PasswordAuthentication yes`, `PermitRootLogin yes`, `X11Forwarding yes`, `AllowTcpForwarding yes` sur `0.0.0.0:22` sans `fail2ban` actif. |
| **HIGH** | `Packages/TalkFlowCore/Sources/TalkFlowCore/Services/FlowSessionServer.swift:154-160` | Le serveur loopback `127.0.0.1:48921` n'a aucune authentification : `GET /config` expose le token de session Bearer 180 j et `POST /start` déclenche le micro sans contrôle d'origine (`Origin`). |
| **HIGH** | `Packages/TalkFlowCore/Sources/TalkFlowCore/Services/SharedTranscriptionBridge.swift:191-196` | `SharedKeyboardTranscriptionConfig` (contenant le token Bearer 180 j) est stocké en JSON en clair dans `UserDefaults` App Group (inclus dans les sauvegardes locales, hors Keychain). |
| **HIGH** | `talkflow-api/app/main.py:73-77` | `client_ip()` fait confiance au premier IP de `X-Forwarded-For` (contournement trivial du rate-limit login/register par spoofing d'en-tête), et `AuthRateLimiter` est en mémoire par worker (`--workers 2`). |
| **MEDIUM** | `talkflow-api/app/main.py:55` | Swagger `/docs`, `/openapi.json` et `/redoc` répondent `200 OK` publiquement sur Internet ; Caddy n'envoie pas HSTS / `X-Content-Type-Options` / `Referrer-Policy` et expose `server: uvicorn`. |
| **MEDIUM** | `talkflow-api/docker-compose.yml:1-40` | Conteneurs sans durcissement (`CapDrop=[]`, `ReadOnly=false`, `SecurityOpt=[]`, `Memory=0`, `PidsLimit=nil`) ; `/opt/talkflow/data/talkflow.db` est lisible par tous (`-rw-r--r--`, UID 1000 partagé avec l'utilisateur shell `ubuntu`). |
| **MEDIUM** | `talkflow-api/app/main.py:290-303` | `await audio.read()` charge tout le corps en RAM avant de vérifier `max_audio_bytes`, et `/v1/transcribe` n'a aucun rate-limit par utilisateur (risque DoS mémoire / explosion facture Gemini si session volée). |
| **MEDIUM** | `talkflow-api/app/storage.py:181-234` | Sessions longues (180 j) sans endpoints `logout-all`, liste des appareils actifs, `change-password` ni purge périodique des sessions expirées. |
| **MEDIUM** | `Packages/TalkFlowCore/Sources/TalkFlowCore/Services/PendingAudioStore.swift:97-101` | Les enregistrements vocaux `.wav` en attente sont écrits sur disque sans classe `NSFileProtectionCompleteUntilFirstUserAuthentication` et sans `isExcludedFromBackup = true`. |
| **MEDIUM** | `TalkFlowKeyboard/WebAudioCapture.swift:280-289` | Le délégué `requestMediaCapturePermission` accorde le micro sans vérifier `origin.host == "talkflow-dictation.invalid"`, sans bloquer la navigation externe ni CSP sur `captureHTML`. |
| **MEDIUM** | `whispr-flow/.env:1-9` | Le `.env` local sur ton Mac conserve en clair `pwd_contabo`, les clés IA Google/OpenRouter et `TALKFLOW_ACCOUNT_PASSWORD` alors que le Mac n'a plus besoin d'aucune de ces clés. |
| **LOW** | `TalkFlowMac/Sources/TalkFlowMac/Services/TextInjector.swift:49-51` | Le fallback `⌘V` ne pose pas `org.nspasteboard.TransientType` : les gestionnaires de presse-papiers (Raycast, Paste, Maccy) archivent les dictées sensibles. |
| **LOW** | `.github/workflows/build-ipa.yml:21-121` | Actions tierces épinglées sur tags mutables (`@v4`, `@v2`) au lieu de SHA complets, et `permissions: contents: write` accordé à tout le job (tests inclus). |
| **LOW** | `Packages/TalkFlowCore/Sources/TalkFlowCore/Services/TranscriptionClient.swift:318` | `hostedEndpointURL` accepte `http://` en production, risquant d'envoyer token Bearer et audio en clair sur le réseau si l'URL est mal saisie. |

---

## 2. Ce qui est DÉJÀ bien sécurisé (Points forts validés)

- **Pare-feu UFW actif** : politique par défaut `deny incoming`, seuls `22/tcp`, `80/tcp`, `443/tcp` ouverts ; FastAPI (`:8000`) isolé sur le réseau Docker interne.
- **TLS 1.3 / HTTPS automatique** via Caddy 2 + Let's Encrypt sur `talk.contabo.youssef-aitelourf.com`.
- **Aucune clé IA sur tes appareils** : `GOOGLE_AI_STUDIO_API_KEY` et `OPENROUTER_API_KEY` résident uniquement dans `/opt/talkflow/.env` (`chmod 600`) sur Contabo.
- **Authentification propre** : mots de passe hachés en **PBKDF2-HMAC-SHA256 (600 000 itérations)** avec sel aléatoire, sessions stockées en **SHA-256**, comparaisons en temps constant (`hmac.compare_digest`), requêtes SQL 100 % paramétrées, isolation stricte par `user_id`.
- **Mises à jour de sécurité Ubuntu** : `unattended-upgrades` est actif (`0` mise à jour sécurité en attente lors de l'audit).
- **Keychain Apple** : stockage avec `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` (non exportable vers un autre appareil).

---

## 3. Plan d'Action Recommandé (par priorité)

### Vague 1 — Priorité Immédiate (VPS Contabo & Secrets locaux, ~10 min)
1. **Durcir SSH sur Contabo** (`/etc/ssh/sshd_config.d/99-hardening.conf`) :
   - `PasswordAuthentication no`
   - `PermitRootLogin prohibit-password` *(ou utilisateur dédié non-root + `PermitRootLogin no`)*
   - `X11Forwarding no`, `AllowTcpForwarding no`, `MaxAuthTries 3`, `LoginGraceTime 30`
   - Installer et activer **`fail2ban`** (jail `sshd`, ban 1 h après 5 échecs).
2. **Verrouiller permissions & utilisateur dédié VPS** :
   - Ne pas partager l'UID `1000` (`ubuntu`) avec le conteneur `appuser` (passer le conteneur en UID `10001:10001` dédié sans login shell).
   - `chmod 700 /opt/talkflow/data /opt/talkflow/backups`, `chmod 600 /opt/talkflow/data/talkflow.db*`, `umask 077` dans `/etc/cron.d/talkflow-backup`.
   - Fixer `chown -R root:root /opt/talkflow/app` (`rsync --no-o --no-g`).
3. **Nettoyer le `.env` local sur ton Mac** :
   - Sauvegarder ton mot de passe TalkFlow et `INVITE_CODE` dans **Apple Mots de passe / 1Password**.
   - Supprimer `pwd_contabo`, `GOOGLE_AI_STUDIO_API_KEY`, `OPENROUTER_API_KEY`, `TALKFLOW_API_TOKEN`, `TALKFLOW_ACCOUNT_PASSWORD` de `whispr-flow/.env` (`chmod 600`).
   - Poser un **plafond mensuel / alerte budget** sur Google AI Studio et OpenRouter.

### Vague 2 — Durcissement API & Docker (`talkflow-api`, ~20 min)
1. **Corriger le rate-limiting** :
   - Dans `Caddyfile` : forcer `header_up X-Real-IP {remote_host}` (écrase tout spoofing client).
   - Stocker les compteurs de rate-limit dans **SQLite** (partagé entre les 2 workers Uvicorn) pour `/v1/auth/login`, `/v1/auth/register` ET `/v1/transcribe` (ex. 20 req/min, 250 req/jour par compte).
2. **Couper la surface publique & durcir Caddy** :
   - Désactiver `/docs`, `/redoc`, `/openapi.json` en production (`ENABLE_DOCS=false` par défaut).
   - Ajouter dans `Caddyfile` : `Strict-Transport-Security "max-age=31536000; includeSubDomains"`, `X-Content-Type-Options "nosniff"`, `X-Frame-Options "DENY"`, `Referrer-Policy "no-referrer"`, `-Server`, `-Via`.
3. **Durcir `docker-compose.yml`** :
   - Sur `api` : `read_only: true`, `tmpfs: [/tmp:noexec,nosuid,size=64m]`, `cap_drop: [ALL]`, `security_opt: [no-new-privileges:true]`, `mem_limit: 512m`, `pids_limit: 100`.
   - Sur `caddy` : `cap_drop: [ALL]`, `cap_add: [NET_BIND_SERVICE]`, `security_opt: [no-new-privileges:true]`, `mem_limit: 256m`.
4. **Streaming & gestion de sessions** :
   - Lire `UploadFile` par morceaux de 64 Ko avec coupure immédiate à `max_audio_bytes` (`413`).
   - Ajouter `POST /v1/auth/change-password`, `POST /v1/auth/logout-all`, `GET /v1/auth/sessions` et purge auto des sessions expirées.

### Vague 3 — Durcissement Clients Apple & CI (`whispr-flow`, ~25 min)
1. **Sécuriser `FlowSessionServer`** :
   - Exiger un secret aléatoire `X-TalkFlow-Bridge-Token` partagé via App Group et rejeter toute requête contenant un header `Origin` (anti-CSRF navigateur).
2. **Protéger le token clavier & les audios temporaires** :
   - Chiffrer (AES-GCM CryptoKit) le payload `SharedKeyboardTranscriptionConfig` dans l'App Group ou utiliser un Keychain Access Group partagé ; marquer `PendingAudio` avec `.completeFileProtectionUntilFirstUserAuthentication` et `isExcludedFromBackup = true`.
3. **Verrouiller `WebAudioCapture`, `TranscriptionClient` & `TextInjector`** :
   - Vérifier `origin.host == "talkflow-dictation.invalid"` + CSP stricte + blocage navigation externe dans `WebAudioCapture`.
   - Imposer `https://` strict dans `TranscriptionClient.hostedEndpointURL` (hors `localhost` en test).
   - Ajouter `org.nspasteboard.TransientType` dans `TextInjector` (Mac).
4. **Durcir la CI GitHub Actions** :
   - Épingler les actions sur leurs SHA complets et séparer le job `build/test` (`contents: read`) du job `publish` (`contents: write`).
