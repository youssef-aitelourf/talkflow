# TalkFlow (`whispr-flow`)

Application personnelle de dictée vocale (FR/EN/franglais) et de transcription/résumé de réunions pour iPhone (app + clavier personnalisé distribués via SideStore) et macOS (barre des menus, pilule flottante, fenêtre Hub). Dépôt local `whispr-flow`, remote [`youssef-aitelourf/talkflow`](https://github.com/youssef-aitelourf/talkflow) ; backend privé voisin `../talkflow-api` déployé en Docker sur VPS Contabo (`https://talk.contabo.youssef-aitelourf.com`). Mode serveur par compte actif + mode local direct (Google AI Studio / OpenRouter, clés dans le Keychain). L’utilisateur parle français : répondre en français, garder les identifiants de code en anglais.

## Stack

- **Cœur partagé** : Swift 6 / SwiftPM (`Packages/TalkFlowCore`, iOS 17+ & macOS 14+, Swift Testing — 150 tests).
- **iPhone** : `TalkFlowApp` (SwiftUI) + `TalkFlowKeyboard` (**UIKit pur, zéro SwiftUI**), projet généré par XcodeGen (`project.yml`).
- **macOS** : `TalkFlowMac` (SwiftUI + AppKit `NSPanel`, SwiftPM, build local).
- **Backend voisin** : `../talkflow-api` (FastAPI + SQLite + Docker derrière Caddy sur Contabo).
- **CI / distribution iOS** : `.github/workflows/build-ipa.yml` → tests Core + UI simulateur (PR) → IPA + `source.json` SideStore (`main`).

## Commandes exactes

```bash
# Tests unitaires du cœur partagé (rapide)
mkdir -p logs && swift test --package-path Packages/TalkFlowCore 2>&1 | tee logs/core-tests.log

# Build debug de l'app Mac
mkdir -p logs && swift build --package-path TalkFlowMac 2>&1 | tee logs/mac-build.log

# Compiler, signer ("TalkFlow Local Dev") et installer /Applications/TalkFlow.app
mkdir -p logs && ./scripts/build-mac-app.sh --install 2>&1 | tee logs/build-mac-app.log

# Régénérer TalkFlow.xcodeproj après ajout/suppression de fichiers iOS ou modif project.yml
xcodegen generate --spec project.yml

# Vérifier la compilation iOS sans lancer le simulateur (ne PAS lancer le simulateur en local)
mkdir -p logs && xcodebuild -project TalkFlow.xcodeproj -scheme TalkFlow -configuration Debug \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" build 2>&1 | tee logs/ios-build.log

# Régénérer les dictionnaires binaires fr.tfd / en.tfd + GeneratedFastCorrections.swift
mkdir -p logs && uv run --python 3.12 --with wordfreq python3 scripts/build-dictionaries.py \
  2>&1 | tee logs/build-dictionaries.log
```

## Avant de travailler (routing)

Lire **uniquement** les fichiers concernés par ta tâche avant de modifier quoi que ce soit :

- Touche à `Packages/TalkFlowCore/` → lire [`Packages/TalkFlowCore/AGENTS.md`](Packages/TalkFlowCore/AGENTS.md)
- Touche à `TalkFlowApp/` ou `project.yml` → lire [`TalkFlowApp/AGENTS.md`](TalkFlowApp/AGENTS.md)
- Touche à `TalkFlowKeyboard/` → lire [`TalkFlowKeyboard/AGENTS.md`](TalkFlowKeyboard/AGENTS.md)
- Touche à `TalkFlowMac/` → lire [`TalkFlowMac/AGENTS.md`](TalkFlowMac/AGENTS.md)
- Touche à `scripts/` ou aux dictionnaires → lire [`scripts/AGENTS.md`](scripts/AGENTS.md)

### Règles transverses (`.agents/rules/`)
- Rôles Orchestrateur / Implémenteur : [`.agents/rules/agents-roles.md`](.agents/rules/agents-roles.md) (orchestrateur : Claude Opus ou Gemini 4 Neon, au choix de l’utilisateur ; implémenteur : Claude Sonnet 5.5, `claude-sonnet-5-5`)
- Cycle Git, PR, CI et SideStore : [`.agents/rules/git-ci-sidestore.md`](.agents/rules/git-ci-sidestore.md)
- Sécurité, secrets, pont SideStore & vie privée : [`.agents/rules/security-privacy.md`](.agents/rules/security-privacy.md)
- Logs obligatoires pour commandes longues (`tee`) : [`.agents/rules/logging.md`](.agents/rules/logging.md)

### Procédures multi-étapes (`.agents/skills/`)
- Livrer une PR et publier SideStore : [`.agents/skills/ship-pr-and-sidestore.md`](.agents/skills/ship-pr-and-sidestore.md)
- Compiler, installer et relancer l’app Mac : [`.agents/skills/build-install-mac.md`](.agents/skills/build-install-mac.md)
- Régénérer les dictionnaires clavier : [`.agents/skills/rebuild-dictionaries.md`](.agents/skills/rebuild-dictionaries.md)
- Mettre à jour `project.yml` / XcodeGen : [`.agents/skills/update-xcodegen-project.md`](.agents/skills/update-xcodegen-project.md)
