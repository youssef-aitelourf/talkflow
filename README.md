# TalkFlow (iOS + macOS)

Application personnelle de dictée vocale intelligente inspirée de **Wispr Flow**, disponible sur **iPhone** (app + clavier personnalisé via SideStore) et sur **macOS** (app barre des menus + pilule flottante + raccourcis `Fn` / `Fn + Espace`).

Conçue pour dicter naturellement en **français**, **anglais** ou **franglais** : suppression des hésitations, auto-corrections rétroactives, zéro tiret cadratin (`—`), et nettoyage fluide en une passe via **Google AI Studio** (API native Gemini `generateContent`) ou **OpenRouter**.

---

## Architecture actuelle (100 % local / on-premise)

- **`Packages/TalkFlowCore`** : Swift Package partagé (iOS 17+ / macOS 14+, 36 tests unitaires) :
  - `TranscriptionClient` : API native Google AI Studio (`gemini-3.8-flash`, `thinkingBudget: 0`, `includeThoughts: false`) et OpenRouter, nettoyage déterministe (zéro em-dash, zéro double espace).
  - `DictationStyle` : profils *Naturel*, *Message*, *Pro*, *Brut* + dictionnaire personnel + snippets vocaux.
  - `SpeechActivityMonitor` : arrêt auto après 5 s de silence + garde-fou anti-hallucination avant appel API.
  - `PendingAudioStore` : sauvegarde locale des `.wav` en cas d'échec réseau/API pour réessayer plus tard.
  - `TranscriptionHistoryStore` & `TranscriptionHistoryExporter` : historique local (500 entrées) + export JSON ISO-8601.
  - `HotkeyStateMachine`, `KeyboardLayoutEngine`, `KeyboardVocabularyStore`, `WAVEncoder`, `KeychainSecretStore`.
- **`TalkFlowApp` & `TalkFlowKeyboard` (iOS)** :
  - Clavier AZERTY/QWERTY 100 % UIKit pur (zéro SwiftUI dans l'extension) : routage tactile Voronoi sans zone morte, bulle d'aperçu Apple, trackpad barre d'espace, correcteur bilingue FR/EN (`UITextChecker` + `UILexicon` + apprentissage quotidien).
  - Dictée vocale directe dans le clavier sans changer d'app (`WebAudioCapture`), waveform animée temps réel et menu de ton intégré.
  - Mises à jour auto SideStore via `source.json` généré par [`.github/workflows/build-ipa.yml`](.github/workflows/build-ipa.yml).
- **`TalkFlowMac` (macOS)** :
  - App barre des menus + pilule flottante non-activante (`FloatingHUDController`).
  - Raccourcis Wispr Flow : maintenir `Fn` (Push-to-Talk), `Fn + Espace` (Mains libres), `Échap` (Annuler), fallback `Ctrl + Option`.
  - Injection directe (`kAXSelectedTextAttribute` sur apps natives + `⌘V` auto avec restauration du presse-papiers).

---

## Commandes locales utiles

### Tests unitaires (`TalkFlowCore`)
```bash
swift test --package-path Packages/TalkFlowCore
```

### Compiler & installer l'app macOS (`/Applications/TalkFlow.app`)
```bash
./scripts/build-mac-app.sh --install
```
*(Signe automatiquement avec le certificat Trousseau `TalkFlow Local Dev` s'il existe afin de conserver Accessibilité et Micro entre les rebuilds.)*

### Générer le projet Xcode iOS
```bash
xcodegen generate --spec project.yml
```

---

## Roadmap & Architecture Future

Voir [**`docs/ROADMAP.md`**](docs/ROADMAP.md) pour la vision à venir :
- Migration vers une **API hébergée** (traitement, parsing, prompts et synchro côté serveur).
- Comparaison STT (**Gemini multimodal** vs **OpenAI Whisper Cloud** vs **Apple Speech on-device**) et compatibilité multi-OS éventuelle.
- **Profil de ton auto-évolutif** (via export JSON de l'historique), **Darija marocaine native**, et **contexte Mac par app**.
