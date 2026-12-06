# TalkFlow — Roadmap & Architecture Future

Document de référence pour les prochaines évolutions majeures de **TalkFlow** (iOS + macOS).

---

## 1. Passage sur une API hébergée (Backend centralisé)

**Objectif :** déplacer toute la logique métier (traitement audio, parsing, prompts, nettoyage, historique, synchro) vers une API dédiée hébergée.

- **Clients légers (iOS, macOS, futurs clients)** : capturent l'audio, vérifient la présence de voix en local, envoient l'audio + métadonnées minimales (`style`, app active, langue) et **ne reçoivent que le texte propre final**.
- **Avantages** :
  - Mise à jour instantanée des prompts, règles de nettoyage et modèles IA sans recompiler ni redéployer SideStore / macOS.
  - Aucune clé fournisseur IA stockée sur les appareils (juste un token personnel vers l'API TalkFlow).
  - Historique unifié, dictionnaire personnel et snippets synchronisés entre iPhone et Mac (tout en gardant la file locale de rattrapage offline `PendingAudioStore`).

---

## 2. Stratégie de reconnaissance vocale (STT) & portabilité

> **Note sur l'état actuel :** aujourd'hui, TalkFlow (Mac et iPhone) n'utilise pas la reconnaissance vocale Apple (`SFSpeechRecognizer`) mais envoie directement l'audio brut (WAV 16 kHz mono) à **Gemini 3.8 Flash** (API native `generateContent`), qui assure transcription + nettoyage en une seule passe.

Options à évaluer lors du passage côté API :

| Option | Forces | Limites |
| :--- | :--- | :--- |
| **Gemini multimodal (1 passe — actuel)** | Rapide, comprend FR / EN / Franglais / Darija + ton + auto-corrections dans l'audio brut. | Dépend d'un seul modèle multimodal. |
| **OpenAI Whisper Cloud (+ LLM nettoyage)** | Très haute précision brute, écosystème mature, 100 % indépendant de l'OS (Android / Windows). | 2 étapes (latence légèrement supérieure + coût STT + LLM). |
| **Apple Speech on-device (`SFSpeechRecognizer`)** | Gratuit, zéro upload audio brut, très rapide sur Apple Silicon. | Limité à macOS / iOS (incompatible si portage Android / Windows un jour), moins bon en Franglais / Darija. |

*Si un portage Android ou Windows (même peu probable) reste envisagé, centraliser le STT côté API (Gemini multimodal ou Whisper Cloud) permet de garder des clients simples et multi-OS.*

---

## 3. Idées de fonctionnalités futures

- **Profil de ton auto-évolutif** : exploiter l'export JSON de l'historique local (une fois suffisamment rempli) pour analyser automatiquement le style d'écriture, le vocabulaire et les tournures préférées, et affiner le prompt système.
- **Support natif Darija marocaine (الدارجة)** : transcription fidèle FR/EN/Darija (latin ou arabe) et mode **Note-Taking Darija** (parler naturellement en Darija + français → notes structurées en FR/EN ou Darija).
- **Contexte Mac intelligent** : sélection automatique du style selon l'app active (Slack/Messages → *Message*, Mail/Notion → *Pro*, Cursor/Terminal → *Dev*) + **Mode Commande** sur texte sélectionné via Accessibilité.
