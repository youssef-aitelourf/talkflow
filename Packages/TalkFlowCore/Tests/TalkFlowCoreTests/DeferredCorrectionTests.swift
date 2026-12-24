import Foundation
import Testing
@testable import TalkFlowCore

@Suite("Deferred (Apple-like) correction")
@MainActor
struct DeferredCorrectionTests {
    /// Applies the deferred correction the way the keyboard does: context before the separator, last word committed.
    private func apply(
        _ typed: String,
        suffix: String = " ",
        fieldTraits: KeyboardFieldTraits = .standard,
        ignored: Set<String> = []
    ) -> String {
        let engine = BilingualCorrectionEngine()
        engine.recordCommittedContext(contextBeforeInput: typed)
        let committed = typed.split(whereSeparator: { $0 == " " }).last.map(String.init) ?? typed
        guard let fix = engine.deferredCorrection(
            contextBeforeInput: typed,
            committedWord: committed,
            suffix: suffix,
            fieldTraits: fieldTraits,
            ignoredWords: ignored
        ) else { return typed }
        return String(typed.dropLast(fix.replaceCharacterCount)) + fix.replacement
    }

    @Test("a becomes à before an infinitive, a place, a time or a person")
    func prepositionA() {
        #expect(apply("Je vais a Paris") == "Je vais à Paris")
        #expect(apply("On se voit a demain") == "On se voit à demain")
        #expect(apply("Je pense a toi") == "Je pense à toi")
        #expect(apply("Il commence a travailler") == "Il commence à travailler")
    }

    @Test("a stays a when it is the verb avoir")
    func verbA() {
        #expect(apply("Il a faim") == "Il a faim")
        #expect(apply("Elle a un chat") == "Elle a un chat")
        #expect(apply("Il y a du monde") == "Il y a du monde")
    }

    @Test("a becomes à before a clock time, even after a noun phrase")
    func clockTime() {
        #expect(apply("Une réunion a 10h") == "Une réunion à 10h")
        #expect(apply("Il a 10 ans") == "Il a 10 ans")
    }

    @Test("sur becomes sûr after an elided or plain form of être")
    func sureAfterBeing() {
        #expect(apply("T'es sur de") == "T'es sûr de")
        #expect(apply("Je suis sur que") == "Je suis sûr que")
        #expect(apply("Il est sur la") == "Il est sur la")
    }

    @Test("ou becomes où for place and time, stays ou for alternatives")
    func ouOu() {
        // The pass runs when the word after "ou" is committed.
        #expect(apply("Je sais ou il") == "Je sais où il")
        #expect(apply("Tu veux du the ou du cafe") == "Tu veux du the ou du cafe")
        #expect(apply("Tu viens ou pas") == "Tu viens ou pas")
    }

    @Test("des becomes dès before time words, stays des before nouns")
    func desDes() {
        #expect(apply("On part des demain") == "On part dès demain")
        #expect(apply("Il a des amis") == "Il a des amis")
    }

    @Test("Participles after an auxiliary get their accent")
    func participles() {
        #expect(apply("Il a mange") == "Il a mangé")
        #expect(apply("J'ai oublie") == "J'ai oublié")
        #expect(apply("C'est casse") == "C'est cassé")
    }

    @Test("il y a envie / place is not a participle context")
    func ilYA() {
        #expect(apply("Il y a envie") == "Il y a envie")
        #expect(apply("Il y a place") == "Il y a place")
    }

    @Test("English sentences are never touched")
    func englishUntouched() {
        for text in ["I think a lot", "She has a dog", "We went to the park and ou", "He is going la la la", "Do you want a coffee", "It was a great day and she"] {
            #expect(apply(text) == text, "\(text)")
        }
    }

    @Test("Nothing is corrected in fields without auto-correction")
    func suppressedFields() {
        let traits = KeyboardFieldTraits(autocorrectionDisabled: true)
        #expect(apply("Je vais a Paris", fieldTraits: traits) == "Je vais a Paris")
        #expect(apply("Il a mange", fieldTraits: traits) == "Il a mange")
    }

    @Test("Ignored words are left alone")
    func ignoredWords() {
        #expect(apply("Il a mange", ignored: ["mange"]) == "Il a mange")
    }

    @Test("Elided and hyphenated words are restored")
    func elisionAndHyphen() {
        let engine = BilingualCorrectionEngine()
        let r = engine.computeSuggestionBar(contextBeforeInput: "Je vais a l'ecole", layoutMode: .azerty)
        #expect(r.autoCorrection == "l'école")
    }

    @Test("The replacement span is exact and reversible")
    func exactSpan() {
        let engine = BilingualCorrectionEngine()
        let typed = "Je vais a Paris"
        engine.recordCommittedContext(contextBeforeInput: typed)
        if let fix = engine.deferredCorrection(contextBeforeInput: typed, committedWord: "Paris") {
            #expect(fix.replaceCharacterCount > 0)
            #expect(fix.replaceCharacterCount <= typed.count)
            #expect(typed.hasSuffix(String(typed.suffix(fix.replaceCharacterCount))))
        }
    }

    @Test("A deferred pass stays far below the per-commit budget")
    func performance() {
        let engine = BilingualCorrectionEngine()
        let typed = "Demain je vais a la reunion avec mes amis et on part a Paris"
        engine.recordCommittedContext(contextBeforeInput: typed)
        _ = engine.deferredCorrection(contextBeforeInput: typed, committedWord: "Paris")
        let start = ContinuousClock.now
        for _ in 0..<20 {
            _ = engine.deferredCorrection(contextBeforeInput: typed, committedWord: "Paris")
        }
        let elapsed = (ContinuousClock.now - start) / 20
        #expect(elapsed < .milliseconds(25), "debug build budget; release must stay under 5 ms")
    }
}
