# Sécurité, secrets et vie privée

- **Zéro secret dans le dépôt** : ne jamais committer `.env`, `.env.*`, clés API Google AI Studio / OpenRouter, mots de passe, jetons bearer, certificats `.p12`, `.mobileprovision` ni captures audio (`.m4a`, `.wav`).
- **Stockage des credentials** : les clés API (mode local direct) et les jetons de session TalkFlow vivent dans le Keychain (`KeychainSecretStore`) et dans le conteneur App Group chiffré lorsqu’il est disponible.
- **Pont loopback `127.0.0.1:48921` (`FlowSessionServer`)** :
  - Toujours exiger `X-TalkFlow-Bridge-Token` (comparaison en temps constant) et rejeter tout appel contenant un header `Origin` (anti-CSRF).
  - Sans App Group (SideStore gratuit), utiliser uniquement l’appairage aléatoire 256 bits (`TFPAIR:<64hex>`) stocké dans le Keychain — jamais de secret dérivé du bundle ID.
- **Isolation des comptes à la déconnexion** : `clearServerSession()` sur iOS et Mac doit purger l’historique, les stats, le dernier audio **et** `meetings.json` (`MeetingRecordStore.clearAll()`), afin qu’aucune donnée d’un compte ne fuite vers un autre compte.
- **Presse-papiers Mac transitoire** : `TextInjector` restaure systématiquement le presse-papiers après 600 ms (`clearContents()` s’il était vide avant la dictée).
- **Protection des fichiers** : exclure les caches/secrets/réunions locaux des sauvegardes (`isExcludedFromBackup`) et écrire atomiquement.
