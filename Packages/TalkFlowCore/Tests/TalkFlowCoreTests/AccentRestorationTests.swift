import Foundation
import Testing
@testable import TalkFlowCore

/// Stands in for UITextChecker on device: every word is valid and "probleme" was learned.
@MainActor
private final class PermissiveLearnedBacking: SpellCheckerBacking {
    func isValidWord(_ word: String, language: BilingualLanguage) -> Bool { true }
    func guesses(for word: String, language: BilingualLanguage) -> [String] { [] }
    func completions(for prefix: String, language: BilingualLanguage) -> [String] { [] }
    func hasLearnedWord(_ word: String) -> Bool { word.lowercased() == "probleme" }
}

@Suite("French accent restoration")
@MainActor
struct AccentRestorationTests {
    @Test("Unaccented French words are restored in a French sentence")
    func restoresAccents() {
        let engine = BilingualCorrectionEngine()
        let cases: [(String, String)] = [
            ("Pas de probleme", "problème"),
            ("Merci pour le cafe", "café"),
            ("C'est tres", "très"),
            ("Je suis deja", "déjà"),
            ("On se voit apres", "après"),
            ("Il doit etre", "être"),
            ("On fait une reunion", "réunion"),
            ("Probleme", "Problème"),
        ]
        for (context, expected) in cases {
            let result = engine.computeSuggestionBar(contextBeforeInput: context, layoutMode: .azerty)
            #expect(result.autoCorrection == expected, "\(context)")
        }
    }

    @Test("Genuine unaccented French words and English text are left alone")
    func leavesValidPairsAlone() {
        let engine = BilingualCorrectionEngine()
        for context in ["Tu viens ou pas", "Il est la maison", "Je suis sur la route", "Le marche est ouvert", "I love this cafe", "Let me check the hotel"] {
            let result = engine.computeSuggestionBar(contextBeforeInput: context, layoutMode: .azerty)
            let typed = String(context.split(separator: " ").last!)
            #expect(result.autoCorrection == nil || result.autoCorrection == typed, "\(context) -> \(result.autoCorrection ?? "nil")")
        }
    }

    @Test("Ambiguous accent forms stay reachable from the bar")
    func ambiguousKeepsBothForms() {
        let engine = BilingualCorrectionEngine()
        let result = engine.computeSuggestionBar(contextBeforeInput: "C'est un eleve", layoutMode: .azerty)
        let offered = Set(result.bar.map(\.replacementText) + [result.autoCorrection].compactMap { $0 })
        #expect(offered.contains("élevé") && offered.contains("élève"))
    }

    @Test("A wrongly learned unaccented word no longer blocks the correction")
    func learnedWordDoesNotBlock() {
        let engine = BilingualCorrectionEngine()
        let result = engine.computeSuggestionBar(
            contextBeforeInput: "Pas de probleme",
            layoutMode: .azerty,
            backing: PermissiveLearnedBacking()
        )
        #expect(result.autoCorrection == "problème")
    }

    @Test("Contacts and the TalkFlow dictionary still win")
    func knownWordsWin() {
        let engine = BilingualCorrectionEngine()
        let result = engine.computeSuggestionBar(
            contextBeforeInput: "Pas de probleme",
            layoutMode: .azerty,
            knownWords: ["probleme": "probleme"]
        )
        #expect(result.autoCorrection == nil)
    }
}
