# `Packages/TalkFlowCore` — règles de zone

Package Swift 6 partagé iOS 17+ / macOS 14+. **Toute logique métier partagée entre iOS, clavier et Mac vit ici, accompagnée d’un test Swift Testing dans `Tests/TalkFlowCoreTests/`.**

## Invariants métier
- **Pipeline dictée** : WAV 16 kHz mono (`WAVEncoder`) → garde silence/RMS (`SpeechActivityMonitor`) → `TranscriptionClient` → Gemini `generateContent` en JSON structuré (`TranscriptionClient.thinkingConfig(for:)` : `thinkingLevel: "minimal"` pour les `gemini-3*-flash-lite` / `gemini-3-flash-preview`, sinon `thinkingBudget: 0` ; `includeThoughts: false` ; retry unique sans `thinkingConfig` sur HTTP 400), OpenRouter ou serveur `TalkFlowServerClient`. Au-dessus de 10 Mo : Gemini Files API ; plafond 50 Mo.
- **Nettoyage déterministe** : zéro tiret cadratin (`—`) et zéro double espace. Les 4 styles (`Naturel`, `Message`, `Pro`, `Brut`) et prompts restent couverts par `TranscriptionClientTests`.
- **Mode local direct préservé** : garder Google AI Studio et OpenRouter fonctionnels à côté de `.talkflowServer`.
- **Réunions (`MeetingModels`, `MeetingTranscriptionService`, `MeetingRecordStore`)** :
  - Troncature client : `previousContext <= 3 800` caractères (fin conservée), `meetingContext <= 2 000`.
  - Retry backoff exponentiel (429/5xx/réseau) + checkpoint disque par segment + recoupement global des intervenants avec dégradation gracieuse.
  - Synchro cloud : respecter `deleted_ids` / `pendingDeletedIDs` (tombstones) et `revision` (`409` / `410`) pour ne jamais ressusciter une réunion supprimée.
- **Correcteur bilingue (`BilingualCorrectionEngine`, `CompactFrequencyDictionary`)** :
  - Les dictionnaires mmappés `Resources/Dictionaries/fr.tfd` et `en.tfd` doivent rester `< 8 Mo` de mémoire physique/sale (testé dans `BilingualCorrectionTests`).
  - Ne pas éditer `GeneratedFastCorrections.swift` à la main sans passer par `scripts/build-dictionaries.py` (sauf règle contextuelle dans `BilingualCorrectionEngine.swift`).
- **Pont app ↔ clavier (`SharedTranscriptionBridge`, `FlowSessionServer`)** :
  - Ne jamais réintroduire de jeton loopback déterministe dérivé du bundle ID : utiliser le secret App Group chiffré ou l’appairage aléatoire 256 bits (`TFPAIR:<64hex>`).
  - `FlowSessionServer` : `127.0.0.1` uniquement, rejet systématique du header `Origin`, remise à `nil` de `listener`/`boundPort` sur `.failed`/`.cancelled`.
  - `readPendingPayload` ne retourne que `sourceWasKeyboard == true`.

## Vérification
```bash
mkdir -p logs && swift test --package-path Packages/TalkFlowCore 2>&1 | tee logs/core-tests.log
```
