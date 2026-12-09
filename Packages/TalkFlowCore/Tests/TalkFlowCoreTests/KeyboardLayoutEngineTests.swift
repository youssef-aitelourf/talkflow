import Foundation
import Testing
@testable import TalkFlowCore

@Suite
struct KeyboardLayoutEngineTests {
    @Test("AZERTY and QWERTY letter rows have expected layouts")
    func letterLayouts() {
        let azerty = KeyboardLayoutEngine.rows(for: .letters, layout: .azerty)
        #expect(azerty.count == 3)
        #expect(azerty[0].prefix(6) == ["a", "z", "e", "r", "t", "y"])
        #expect(azerty[1].first == "q")
        #expect(azerty[1].last == "m")

        let qwerty = KeyboardLayoutEngine.rows(for: .letters, layout: .qwerty)
        #expect(qwerty[0].prefix(6) == ["q", "w", "e", "r", "t", "y"])
        #expect(qwerty[1].first == "a")
        #expect(qwerty[2].last == "m")
    }

    @Test("French accent variants respect shift state")
    func accentVariants() {
        #expect(KeyboardLayoutEngine.accents(for: "e", shift: .off) == ["é", "è", "ê", "ë"])
        #expect(KeyboardLayoutEngine.accents(for: "e", shift: .once) == ["É", "È", "Ê", "Ë"])
        #expect(KeyboardLayoutEngine.accents(for: "c", shift: .capsLock) == ["Ç"])
        #expect(KeyboardLayoutEngine.accents(for: "k", shift: .off).isEmpty)
        #expect(KeyboardLayoutEngine.longPressVariants(for: "€", page: .numbers, shift: .off).contains("$"))
        #expect(KeyboardLayoutEngine.longPressVariants(for: ".", page: .numbers, shift: .off) == ["…"])
    }

    @Test("Auto-capitalization triggers at start of document, newline, and sentence boundaries")
    func autoCapitalization() {
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: nil))
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: ""))
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "Bonjour.\n"))
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "Salut. "))
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "Vraiment ? "))
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "Top ! "))
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "Bonjour ") == false)
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "Bonjour") == false)
    }

    @Test("Double space period rule triggers only after word + single space")
    func doubleSpacePeriod() {
        #expect(KeyboardLayoutEngine.shouldInsertPeriodOnDoubleSpace(contextBeforeInput: "Bonjour "))
        #expect(KeyboardLayoutEngine.shouldInsertPeriodOnDoubleSpace(contextBeforeInput: "19h "))
        #expect(KeyboardLayoutEngine.shouldInsertPeriodOnDoubleSpace(contextBeforeInput: "Bonjour. ") == false)
        #expect(KeyboardLayoutEngine.shouldInsertPeriodOnDoubleSpace(contextBeforeInput: "Bonjour  ") == false)
        #expect(KeyboardLayoutEngine.shouldInsertPeriodOnDoubleSpace(contextBeforeInput: " ") == false)
    }

    @Test("Current word extraction before cursor handles French apostrophes and boundaries")
    func currentWordExtraction() {
        #expect(KeyboardLayoutEngine.currentWordBeforeCursor(contextBeforeInput: "Bonjour clvaier") == "clvaier")
        #expect(KeyboardLayoutEngine.currentWordBeforeCursor(contextBeforeInput: "d'accord") == "d'accord")
        #expect(KeyboardLayoutEngine.currentWordBeforeCursor(contextBeforeInput: "Bonjour ") == nil)
        #expect(KeyboardLayoutEngine.currentWordBeforeCursor(contextBeforeInput: "Salut.") == nil)
        #expect(KeyboardLayoutEngine.currentWordBeforeCursor(contextBeforeInput: nil) == nil)
    }

    @Test("Dictation URL encodes keyboard source and style cleanly")
    func dictationURL() {
        let url = KeyboardLayoutEngine.dictationURL(style: .professional)
        #expect(url.absoluteString == "talkflow://dictate?source=keyboard&style=professional")
    }

    @Test("Apple-style QuickType bar puts quoted literal on left, highlighted auto-correct in center")
    func suggestionBarAutoCorrectAndKeepOriginal() {
        let bar = KeyboardLayoutEngine.buildSuggestionBar(
            typedWord: "prochiakn",
            autoCorrection: "prochain",
            alternatives: ["prochain", "prochaine", "prochains"],
            ignoredWords: []
        )
        #expect(bar.count == 3)
        #expect(bar[0].isKeepOriginal == true)
        #expect(bar[0].replacementText == "prochiakn")
        #expect(bar[0].displayTitle == "\u{201C}prochiakn\u{201D}")
        #expect(bar[1].isAutoCorrection == true)
        #expect(bar[1].replacementText == "prochain")
        #expect(bar[2].replacementText == "prochaine")
        #expect(bar[2].isAutoCorrection == false)

        // When user ignored/kept the original word, auto-correction is suppressed
        let ignoredBar = KeyboardLayoutEngine.buildSuggestionBar(
            typedWord: "prochiakn",
            autoCorrection: "prochain",
            alternatives: ["prochain", "prochaine"],
            ignoredWords: ["prochiakn"]
        )
        #expect(ignoredBar.allSatisfy { !$0.isAutoCorrection && !$0.isKeepOriginal })
    }

    @Test("French elision splitter preserves prefix and extracts stem")
    func frenchElisionSplitter() {
        let res1 = KeyboardLayoutEngine.splitFrenchElision("j'ecris")
        #expect(res1?.prefix == "j'")
        #expect(res1?.stem == "ecris")

        let res2 = KeyboardLayoutEngine.splitFrenchElision("Qu’est")
        #expect(res2?.prefix == "Qu’")
        #expect(res2?.stem == "est")

        #expect(KeyboardLayoutEngine.splitFrenchElision("bonjour") == nil)
    }

    @Test("French fast corrections handle common contractions and unaccented words preserving casing")
    func frenchFastCorrections() {
        #expect(KeyboardLayoutEngine.frenchFastCorrection(for: "ca") == "ça")
        #expect(KeyboardLayoutEngine.frenchFastCorrection(for: "Ca") == "Ça")
        #expect(KeyboardLayoutEngine.frenchFastCorrection(for: "cest") == "c'est")
        #expect(KeyboardLayoutEngine.frenchFastCorrection(for: "Cest") == "C'est")
        #expect(KeyboardLayoutEngine.frenchFastCorrection(for: "jai") == "j'ai")
        #expect(KeyboardLayoutEngine.frenchFastCorrection(for: "Meme") == "Même")
        #expect(KeyboardLayoutEngine.frenchFastCorrection(for: "daccord") == "d'accord")
        #expect(KeyboardLayoutEngine.frenchFastCorrection(for: "bonjour") == nil)
    }

    @Test("Raw token extractor supports symbol Text Replacement shortcuts and bilingual distance ranks FR/EN accurately")
    func rawTokensAndCorrectionDistance() {
        #expect(KeyboardLayoutEngine.currentRawTokenBeforeCursor(contextBeforeInput: "Mon mail @@") == "@@")
        #expect(KeyboardLayoutEngine.currentRawTokenBeforeCursor(contextBeforeInput: "Hello ") == nil)
        #expect(KeyboardLayoutEngine.currentRawTokenBeforeCursor(contextBeforeInput: "r/") == "r/")

        // Accent-only difference ("desole" -> "désolé") scores closer than a full substitution
        let accentScore = KeyboardLayoutEngine.correctionDistanceScore(typed: "desole", candidate: "désolé")
        let subScore = KeyboardLayoutEngine.correctionDistanceScore(typed: "desole", candidate: "devoir")
        #expect(accentScore < subScore)

        // English typo ("tomorow" -> "tomorrow") & transposition ("recieve" -> "receive") score 2
        #expect(KeyboardLayoutEngine.correctionDistanceScore(typed: "tomorow", candidate: "tomorrow") == 2)
        #expect(KeyboardLayoutEngine.correctionDistanceScore(typed: "recieve", candidate: "receive") == 2)
        #expect(KeyboardLayoutEngine.correctionDistanceScore(typed: "cest", candidate: "c'est") == 1)
    }

    @Test("KeyboardVocabularyStore learns safe words after 3 uses, rejects near-dictionary typos, tracks language & unlearn")
    func dailyVocabularyStoreLearning() {
        let suiteName = "talkflow.test.vocab.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = KeyboardVocabularyStore(defaults: defaults, maxEntries: 100)
        // 1st and 2nd passive uses do NOT promote yet (P6: requires >= 3 safe uses)
        #expect(store.recordTypedWord("Nessus", language: .english, isNearFrequentWord: false, now: 100) == false)
        #expect(store.isKnownWord("nessus") == false)
        #expect(store.recordTypedWord("Nessus", language: .english, isNearFrequentWord: false, now: 200) == false)
        #expect(store.isKnownWord("nessus") == false)
        // 3rd safe use promotes it & retains its associated language
        #expect(store.recordTypedWord("Nessus", language: .english, isNearFrequentWord: false, now: 250) == true)
        #expect(store.isKnownWord("nessus") == true)
        #expect(store.learnedLanguage(for: "nessus") == .english)

        // Typo within edit distance <= 1 of a frequent word is NEVER passively promoted
        for step in 1...5 {
            #expect(store.recordTypedWord("bonjoir", language: .french, isNearFrequentWord: true, now: Double(step * 10)) == false)
        }
        #expect(store.isKnownWord("bonjoir") == false)

        // Frequency ranking for prefix completions ("ta" -> "TalkFlow" > "tableau")
        for t in [100.0, 110.0, 115.0] {
            store.recordTypedWord("tableau", language: .french, isNearFrequentWord: false, now: t)
        }
        for t in [120.0, 130.0, 140.0, 150.0] {
            store.recordTypedWord("TalkFlow", language: .english, isNearFrequentWord: false, now: t)
        }
        let completions = store.topCompletions(for: "ta", limit: 2)
        #expect(completions == ["TalkFlow", "tableau"])

        // Explicit keep protects immediately & flushes to persistence
        store.protectExplicitWord("franglais", language: .french, now: 300)
        let reloaded = KeyboardVocabularyStore(defaults: defaults, maxEntries: 100)
        #expect(reloaded.isKnownWord("franglais") == true)
        #expect(reloaded.isKnownWord("nessus") == true)
        #expect(reloaded.learnedLanguage(for: "franglais") == .french)

        // Removing a learned word deletes it and queues it for UITextChecker.unlearnWord
        reloaded.removeLearnedWord("franglais")
        #expect(reloaded.isKnownWord("franglais") == false)
        let pendingUnlearn = reloaded.drainPendingUnlearnWords()
        #expect(pendingUnlearn.contains("franglais"))
        #expect(reloaded.drainPendingUnlearnWords().isEmpty)
    }

    @Test("Voice snippets and stats work cleanly")
    func snippetsAndStats() {
        let snippet = VoiceSnippet(trigger: "mon mail", expansion: "youssef@example.com")
        let prompt = DictationStyle.natural.buildSystemPrompt(
            customDictionary: ["TalkFlow", "SideStore"],
            snippets: [snippet]
        )
        #expect(prompt.contains("VOICE SNIPPETS"))
        #expect(prompt.contains("mon mail"))
        #expect(prompt.contains("youssef@example.com"))

        let records = [
            TranscriptionRecord(
                text: "Un deux trois quatre cinq six sept huit neuf dix",
                durationSeconds: 4,
                provider: .googleAIStudio,
                model: "gemini-3.8-flash"
            ),
        ]
        let stats = DictationStats(records: records)
        #expect(stats.totalDictations == 1)
        #expect(stats.totalWords == 10)
        #expect(stats.estimatedSavedMinutes > 0)
    }
}
