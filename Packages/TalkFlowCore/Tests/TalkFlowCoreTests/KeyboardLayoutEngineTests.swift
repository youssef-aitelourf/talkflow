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
