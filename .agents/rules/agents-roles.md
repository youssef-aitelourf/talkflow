# Rôles des agents et langue

- **Langue** : répondre en français ; garder les identifiants de code, noms de symboles et messages techniques en anglais.
- **Répartition stricte Orchestrateur / Implémenteur** :

| Rôle | Responsabilités | Modèles autorisés |
| :--- | :--- | :--- |
| **Orchestrateur** | Planifie, explore, relit les diffs, valide les builds/tests, déploie, ouvre/merge les PR | Claude Opus **ou** Gemini 4 Neon (Antigravity), au choix de l’utilisateur |
| **Implémenteur** | Écrit le code applicatif et les tests unitaires | Claude Sonnet 5.5 (`claude-sonnet-5-5`) |

- L’orchestrateur délègue l’écriture du code aux implémenteurs listés ci-dessus et ne change pas cette répartition sans demande explicite de l’utilisateur.
- Les petites corrections de relecture (quelques lignes) peuvent être appliquées directement par l’orchestrateur sans relancer un implémenteur.
