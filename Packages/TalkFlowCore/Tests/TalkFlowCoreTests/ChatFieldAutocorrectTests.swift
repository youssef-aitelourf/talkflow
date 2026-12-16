import Foundation
import Testing
@testable import TalkFlowCore

@Suite("Auto-correction in chat fields")
@MainActor
struct ChatFieldAutocorrectTests {
    /// Chat apps often set `spellCheckingType = .no` to hide red underlines while keeping auto-correction.
    private let chatField = KeyboardFieldTraits(spellCheckingDisabled: true)

    @Test("spellCheckingType .no keeps auto-correction but still blocks learning")
    func spellCheckingOffKeepsAutocorrect() {
        #expect(chatField.shouldSuppressAutoCorrection == false)
        #expect(chatField.shouldSuppressLearning == true)
        #expect(KeyboardFieldTraits(autocorrectionDisabled: true).shouldSuppressAutoCorrection == true)
    }

    @Test("Typos are corrected in a field with spell checking turned off")
    func correctsInChatField() {
        let engine = BilingualCorrectionEngine()
        for (context, expected) in [("Pas de probleme", "problème"), ("Je dis bonjoir", "bonjour"), ("Je ne sais pqs", "pas")] {
            let result = engine.computeSuggestionBar(contextBeforeInput: context, layoutMode: .azerty, fieldTraits: chatField)
            #expect(result.autoCorrection == expected, "\(context)")
        }
    }

    @Test("A 1-edit candidate is not dropped when many frequent 2-edit words match")
    func closeCandidateSurvivesTruncation() {
        let engine = BilingualCorrectionEngine()
        let candidates = engine.dictionary(for: .english)?.symSpellCandidates(for: "ttped", maxDistance: 2, maxCandidates: 20) ?? []
        #expect(candidates.contains { $0.word == "typed" })
    }
}
