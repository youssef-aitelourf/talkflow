# TalkFlow — guide agent

Dépôt local `whispr-flow`, remote GitHub [`youssef-aitelourf/talkflow`](https://github.com/youssef-aitelourf/talkflow). App personnelle de dictée iPhone + Mac (français, anglais, franglais). L’utilisateur parle français : répondre en français, garder les identifiants de code en anglais.

## Source de vérité

`main` est en **mode local direct** : les clients Apple appellent Google AI Studio ou OpenRouter eux-mêmes. Les clés API vivent dans le Keychain, jamais dans le dépôt.

Un mode serveur est en cours (demandé le 2026-12-16) : backend `talkflow-api` (dépôt privé voisin, Docker) sur le VPS Contabo, derrière le Caddy de Pepsi. Conception : [`docs/superpowers/specs/2026-12-16-vps-backend-design.md`](docs/superpowers/specs/2026-12-16-vps-backend-design.md). Le mode local direct reste disponible. La branche `archive/vps-api-v2` sert seulement de référence.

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

## Agents

| Rôle | Modèles autorisés |
| :--- | :--- |
| Orchestrateur (planifie, relit, déploie, merge) | Claude Opus, Grok 4.7, Gemini 4 Neon (Antigravity) |
| Implémenteur (écrit le code) | Claude Sonnet, Gemini 4 Hydrogen, Composer 2.5 |

L’orchestrateur délègue l’implémentation à ces implémenteurs et ne change pas cette répartition sans demande.

## Cycle de développement

On ne modifie pas le workflow GitHub pour changer cette habitude. L’ordre est celui-ci :

1. **Développer** sur une branche `feat/<nom>`.
2. **Petits tests en local, seulement s’ils sont utiles.** `swift test --package-path Packages/TalkFlowCore` pour le cœur partagé, `swift build --package-path TalkFlowMac` pour l’app Mac. Ne pas lancer le simulateur iOS sur le Mac.
3. **Gros tests sur la CI.** Pousser la branche et ouvrir la PR. GitHub Actions exécute les tests complets (cœur, tests UI simulateur, build de l’IPA).
4. **Mise à jour SideStore.** Quand cette CI est verte et sans conflit, merger dans `main`. Le même pipeline, lancé par le push sur `main`, publie la release `latest` et le `source.json` que SideStore récupère. Une PR seule ne met pas le téléphone à jour.

```bash
swift test --package-path Packages/TalkFlowCore
swift build --package-path TalkFlowMac
./scripts/build-mac-app.sh --install
xcodegen generate --spec project.yml
```

## Règles de modification

- Préserver le mode local direct, les accents flottants du clavier, et le durcissement déjà en place (serveur de session authentifié, config App Group chiffrée, protection des fichiers, presse-papiers Mac transitoire).
- Ne pas committer `.env`, clés API, mots de passe, tokens ou captures audio.
- Le clavier reste hors SwiftUI. Les prompts de style et le nettoyage de texte restent couverts par les tests de `TranscriptionClient`.
- Ne pas élargir le diff au-delà de la demande. Merger dans `main` seulement après une CI verte et sans conflit : c’est ce merge qui publie SideStore.
