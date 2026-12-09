# TalkFlow — guide agent

Dépôt local `whispr-flow`, remote GitHub [`youssef-aitelourf/talkflow`](https://github.com/youssef-aitelourf/talkflow). App personnelle de dictée iPhone + Mac (français, anglais, franglais). L’utilisateur parle français : répondre en français, garder les identifiants de code en anglais.

## Source de vérité

`main` est en **mode local direct** : les clients Apple appellent Google AI Studio ou OpenRouter eux-mêmes. Les clés API vivent dans le Keychain, jamais dans le dépôt.

L’ancienne API Contabo reste uniquement sur la branche `archive/vps-api-v2`. Ne pas la réactiver sans demande explicite.

Le comportement courant est dans le code et dans [`README.md`](README.md).

## Carte du dépôt

| Cible | Rôle | Contrainte |
| :--- | :--- | :--- |
| `Packages/TalkFlowCore` | Package partagé iOS 17+ / macOS 14+ : transcription, styles, historique, audio, hotkeys, clavier | Toute logique métier partagée va ici, avec un test |
| `TalkFlowApp` | App iOS SwiftUI (réglages, onboarding, historique) | — |
| `TalkFlowKeyboard` | Extension clavier | **UIKit uniquement.** Zéro `import SwiftUI` |
| `TalkFlowMac` | App barre des menus + pilule flottante | Build local, pas la CI iOS |
| `scripts/` | `build-mac-app.sh`, `build-ipa.sh`, `generate-source.py` | — |
| `.github/workflows/build-ipa.yml` | Tests core + tests UI simulateur iOS (sur PR) + IPA SideStore sur `main` et tags `v*` | — |

Pipeline audio actuel : WAV 16 kHz mono → garde silence / RMS → `TranscriptionClient` → Gemini `generateContent` en JSON structuré (`thinkingBudget: 0`, `includeThoughts: false`). Au-dessus de 10 Mo, Files API ; plafond 50 Mo. Le fournisseur (Google AI Studio ou OpenRouter) se choisit dans les réglages. Le nettoyage déterministe interdit le tiret cadratin et les doubles espaces. Styles : Naturel, Message, Pro, Brut.

## Commandes

```bash
swift test --package-path Packages/TalkFlowCore
./scripts/build-mac-app.sh --install
xcodegen generate --spec project.yml
```

Après un changement dans `TalkFlowCore`, lancer les tests du package.

## Workflow feature, CI cloud et merge

- Pour chaque nouvelle feature, créer une branche dédiée (ex. `feat/<nom>`).
- En local : lancer uniquement les vérifications légères (`swift test --package-path Packages/TalkFlowCore` et `swift build --package-path TalkFlowMac` — **ne pas lancer le simulateur iOS en local** pour épargner le Mac).
- Pousser la branche, ouvrir une PR vers `main` et laisser la **CI GitHub Actions en cloud** exécuter les tests complets (tests core + tests UI simulateur iOS + build IPA SideStore).
- Une fois la CI GitHub au vert et en l’absence de conflit, merger directement la branche dans `main` (le merge sur `main` déclenche automatiquement la publication de la release `latest` pour SideStore).

## Règles de modification

- Préserver le mode local direct, les accents flottants du clavier, et le durcissement déjà en place (serveur de session authentifié, config App Group chiffrée, protection des fichiers, presse-papiers Mac transitoire).
- Ne pas committer `.env`, clés API, mots de passe, tokens ou captures audio.
- Le clavier reste hors SwiftUI. Les prompts de style et le nettoyage de texte restent couverts par les tests de `TranscriptionClient`.
- Ne pas élargir le diff au-delà de la demande. Ne jamais merger dans `main` sans CI GitHub verte et absence de conflit.
