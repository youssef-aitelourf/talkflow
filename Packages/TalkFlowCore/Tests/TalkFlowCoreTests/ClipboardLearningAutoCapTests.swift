import Foundation
import Testing
@testable import TalkFlowCore

@Suite("Learning Filter, Corrector Reset, Atomic History Bridge & Apple Auto-Cap")
struct ClipboardLearningAutoCapTests {
    // MARK: - Atomic Shared History Queue & Write-Ahead Audio Persistence

    @Test("SharedTranscriptionBridge persists keyboard history & payloads atomically on disk and deduplicates")
    func atomicBridgeHistoryQueueAndPayload() throws {
        let suite = "talkflow.test.atomicbridge.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("talkflow-bridge-test-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let writerBridge = SharedTranscriptionBridge(defaults: defaults, appGroupID: "group.test", containerDir: tempDir)
        let readerBridge = SharedTranscriptionBridge(defaults: defaults, appGroupID: "group.test", containerDir: tempDir)

        let r1 = TranscriptionRecord(
            text: "Premier enregistrement clavier",
            durationSeconds: 12,
            provider: .googleAIStudio,
            model: "gemini-3.1-flash-lite-preview",
            style: .message
        )
        let r2 = TranscriptionRecord(
            text: "Long audio de deux minutes cinquante",
            durationSeconds: 170,
            provider: .googleAIStudio,
            model: "gemini-3.1-flash-lite-preview",
            style: .natural
        )

        writerBridge.appendKeyboardHistoryRecord(r1)
        writerBridge.appendKeyboardHistoryRecord(r1) // duplicate ID must be ignored
        writerBridge.appendKeyboardHistoryRecord(r2)

        let drained = readerBridge.drainKeyboardHistoryRecords()
        #expect(drained.count == 2)
        #expect(drained.map(\.id) == [r1.id, r2.id])
        #expect(readerBridge.drainKeyboardHistoryRecords().isEmpty)

        // Atomic payload survives cross-instance reads cleanly
        let payload = SharedDictationPayload(text: r2.text, style: .natural, sourceWasKeyboard: true)
        writerBridge.publish(payload)
        let readBack = readerBridge.readLatestPayload()
        #expect(readBack?.id == payload.id)
        #expect(readBack?.text == r2.text)

        // Write-ahead PendingAudioStore recovery lifecycle
        let pendingStore = PendingAudioStore(directoryURL: tempDir.appendingPathComponent("Pending"))
        let wav = WAVEncoder.encodePCM16Mono(pcmData: Data(repeating: 0x10, count: 6400), sampleRate: 16_000)
        let saved = pendingStore.save(
            audioData: wav,
            durationSeconds: 170,
            style: .natural,
            lastError: "Transcription interrompue — appuie sur Réessayer",
            sourceWasKeyboard: true
        )
        #expect(saved != nil)
        #expect(pendingStore.load().count == 1)
        if let id = saved?.id {
            let updated = pendingStore.updateError(id: id, message: "Timeout réseau")
            #expect(updated.first?.lastError == "Timeout réseau")
            #expect(pendingStore.readAudioData(for: id) == wav)
            let afterDelete = pendingStore.delete(id: id)
            #expect(afterDelete.isEmpty)
        }
    }

    // MARK: - Volet 2: Learning Filter, Field Suppression & Corrector Reset

    @Test("VocabularyLearningFilter allows normal words & everyday swear words, blocks explicit terms & weird non-words")
    func learningFilterRules() {
        // Normal words, proper nouns, tech terms & everyday conversational swear words are allowed
        #expect(VocabularyLearningFilter.isEligibleForLearning("Youssef", explicit: false) == true)
        #expect(VocabularyLearningFilter.isEligibleForLearning("SideStore", explicit: false) == true)
        #expect(VocabularyLearningFilter.isEligibleForLearning("OpenRouter", explicit: true) == true)
        #expect(VocabularyLearningFilter.isEligibleForLearning("putain", explicit: false) == true)
        #expect(VocabularyLearningFilter.isEligibleForLearning("merde", explicit: false) == true)
        #expect(VocabularyLearningFilter.isEligibleForLearning("fuck", explicit: false) == true)
        #expect(VocabularyLearningFilter.isEligibleForLearning("shit", explicit: false) == true)

        // Explicit adult/NSFW terms & domains are blocked both passively and explicitly
        #expect(VocabularyLearningFilter.isEligibleForLearning("pornhub", explicit: false) == false)
        #expect(VocabularyLearningFilter.isEligibleForLearning("pornhub", explicit: true) == false)
        #expect(VocabularyLearningFilter.isEligibleForLearning("xvideos", explicit: true) == false)
        #expect(VocabularyLearningFilter.isEligibleForLearning("onlyfans", explicit: false) == false)
        #expect(VocabularyLearningFilter.isEligibleForLearning("masturbation", explicit: true) == false)
        #expect(VocabularyLearningFilter.isEligibleForLearning("xxx", explicit: true) == false)

        // Weird non-words: URLs, digits, handles, excessive repetitions, chaotic case, consonant gibberish
        #expect(VocabularyLearningFilter.isEligibleForLearning("site.com", explicit: true) == false)
        #expect(VocabularyLearningFilter.isEligibleForLearning("user_123", explicit: true) == false)
        #expect(VocabularyLearningFilter.isEligibleForLearning("@handle", explicit: true) == false)
        #expect(VocabularyLearningFilter.isEligibleForLearning("aaaaah", explicit: false) == false)
        #expect(VocabularyLearningFilter.isEligibleForLearning("mdrrrr", explicit: false) == false)
        #expect(VocabularyLearningFilter.isEligibleForLearning("aBcDeF", explicit: false) == false)
        #expect(VocabularyLearningFilter.isEligibleForLearning("sdfghjk", explicit: false) == false)
    }

    @Test("KeyboardFieldTraits suppresses learning in webSearch, no-autocorrect, and sensitive fields")
    func fieldTraitsSuppressLearning() {
        #expect(KeyboardFieldTraits.standard.shouldSuppressLearning == false)
        #expect(KeyboardFieldTraits(inputProfile: .webSearch).shouldSuppressLearning == true)
        #expect(KeyboardFieldTraits(inputProfile: .url).shouldSuppressLearning == true)
        #expect(KeyboardFieldTraits(inputProfile: .twitter).shouldSuppressLearning == true)
        #expect(KeyboardFieldTraits(autocorrectionDisabled: true).shouldSuppressLearning == true)
        #expect(KeyboardFieldTraits(spellCheckingDisabled: true).shouldSuppressLearning == true)
        #expect(KeyboardFieldTraits(textContentType: .username).shouldSuppressLearning == true)
        #expect(KeyboardFieldTraits(textContentType: .sensitive).shouldSuppressLearning == true)
    }

    @Test("KeyboardVocabularyStore enforces filter and resetAllLearnedData wipes words, bigrams, and queues unlearn")
    func vocabularyStoreFilterAndReset() {
        let suite = "talkflow.test.vocabreset.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = KeyboardVocabularyStore(defaults: defaults)

        // Blocked terms cannot be learned passively or explicitly
        #expect(store.protectExplicitWord("pornhub") == false)
        #expect(store.isKnownWord("pornhub") == false)
        store.recordBigram(previousWord: "regarde", nextWord: "pornhub")
        #expect(store.nextWordPredictions(after: "regarde").isEmpty)

        // Valid words & bigrams learn cleanly
        #expect(store.protectExplicitWord("SideStore", language: .english) == true)
        #expect(store.protectExplicitWord("TalkFlow", language: .french) == true)
        store.recordBigram(previousWord: "bonjour", nextWord: "Youssef")
        #expect(store.isKnownWord("SideStore") == true)
        #expect(store.allLearnedEntries().count == 2)
        #expect(store.nextWordPredictions(after: "bonjour").contains("youssef"))

        // Full reset clears words, bigrams, bumps timestamp, and queues all words for UITextChecker.unlearnWord
        let removed = store.resetAllLearnedData(now: 1_700_000_500)
        let removedSet = Set(removed)
        #expect(removedSet.contains("SideStore"))
        #expect(removedSet.contains("TalkFlow"))
        #expect(store.allLearnedEntries().isEmpty)
        #expect(store.nextWordPredictions(after: "bonjour").isEmpty)
        #expect(store.lastResetTimestamp == 1_700_000_500)

        let pending = store.drainPendingUnlearnWords()
        let pendingSet = Set(pending)
        #expect(pendingSet.contains("SideStore"))
        #expect(pendingSet.contains("TalkFlow"))
    }

    // MARK: - Volet 3: Apple-Faithful Auto-Capitalization & Queued IPC Echoes

    @Test("shouldAutoCapitalize handles opening quotes/brackets/NBSP, nil+hasText guard, and closing quotes")
    func appleAutoCapitalizationRules() {
        // Start of document & opening wrappers
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "", mode: .sentences) == true)
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "\"", mode: .sentences) == true)
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "\u{201C}", mode: .sentences) == true)
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "«\u{00A0}", mode: .sentences) == true)
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "(", mode: .sentences) == true)
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "- ", mode: .sentences) == true)
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "Ligne 1\n- ", mode: .sentences) == true)

        // Sentence boundaries followed by opening wrappers
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "Salut. (", mode: .sentences) == true)
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "Salut. «\u{00A0}", mode: .sentences) == true)
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "Il dit \"Oui.\" ", mode: .sentences) == true)

        // Mid-sentence opening wrappers MUST stay lowercase
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "bonjour (", mode: .sentences) == false)
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "bonjour \"", mode: .sentences) == false)
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "bonjour - ", mode: .sentences) == false)
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "bonjour.", mode: .sentences) == false)

        // Rich-text IPC quirk: contextBeforeInput == nil & contextAfterInput == nil & hasText == true -> do NOT force cap
        #expect(
            KeyboardLayoutEngine.shouldAutoCapitalize(
                contextBeforeInput: nil,
                contextAfterInput: nil,
                hasText: true,
                mode: .sentences
            ) == false
        )
        // Genuine start of empty field (hasText == false) -> capitalize
        #expect(
            KeyboardLayoutEngine.shouldAutoCapitalize(
                contextBeforeInput: nil,
                contextAfterInput: nil,
                hasText: false,
                mode: .sentences
            ) == true
        )
        // Genuine start of populated field (before == nil, after == "bonjour") -> capitalize
        #expect(
            KeyboardLayoutEngine.shouldAutoCapitalize(
                contextBeforeInput: nil,
                contextAfterInput: "bonjour",
                hasText: true,
                mode: .sentences
            ) == true
        )

        // Opening punctuation does not consume .once Shift; real letters do
        #expect(KeyboardLayoutEngine.shouldDeactivateShiftAfterTyping("«\u{00A0}") == false)
        #expect(KeyboardLayoutEngine.shouldDeactivateShiftAfterTyping("(") == false)
        #expect(KeyboardLayoutEngine.shouldDeactivateShiftAfterTyping("\"") == false)
        #expect(KeyboardLayoutEngine.shouldDeactivateShiftAfterTyping("B") == true)
        #expect(KeyboardLayoutEngine.shouldDeactivateShiftAfterTyping("a") == true)
    }

    @Test("ContextSyncTracker queues rapid sequential edits so intermediate IPC echoes never reset auto-cap")
    func queuedIPCEchoes() {
        var tracker = ContextSyncTracker()

        // User rapidly types "." then " " before host IPC catches up
        tracker.recordLocalEdit(expectedContextBeforeInput: "Bonjour.")
        #expect(tracker.effectiveContextBeforeInput(proxyContext: "Bonjour") == "Bonjour.")

        tracker.recordLocalEdit(expectedContextBeforeInput: "Bonjour. ")
        #expect(tracker.effectiveContextBeforeInput(proxyContext: "Bonjour") == "Bonjour. ")

        // Host sends intermediate echo "Bonjour." first -> recognized as our own echo (NOT an external reset!)
        #expect(tracker.consumeIfExpectedEcho(actualContextBeforeInput: "Bonjour.") == true)
        // Still bridges IPC lag until final echo arrives
        #expect(tracker.effectiveContextBeforeInput(proxyContext: "Bonjour.") == "Bonjour. ")

        // Host sends final echo "Bonjour. " -> queue drains cleanly
        #expect(tracker.consumeIfExpectedEcho(actualContextBeforeInput: "Bonjour. ") == true)
        #expect(tracker.predictedContextBeforeInput == nil)

        // External host reset (e.g. Send message clears field to "") -> returns false so keyboard resyncs!
        #expect(tracker.consumeIfExpectedEcho(actualContextBeforeInput: "") == false)
    }
}
