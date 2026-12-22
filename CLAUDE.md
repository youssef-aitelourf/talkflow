@AGENTS.md

## Claude Code

- **Implémenteur : Claude Sonnet 5.5** (`claude-sonnet-5-5`). L'orchestrateur lui délègue le code applicatif et les tests, puis relit le diff et relance lui-même les vérifications.
- Lancement avec le modèle exact : `claude -p --model claude-sonnet-5-5 --permission-mode acceptEdits` avec un brief précis (l'alias `sonnet` peut désigner une autre version).
