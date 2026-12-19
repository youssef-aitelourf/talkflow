import Foundation
import Testing
@testable import TalkFlowCore

@Suite("Autocorrect campaign regressions")
@MainActor
struct AutocorrectCampaignRegressionTests {
    @Test("a auto-corrects to à after curated conjugated verbs, never after subjects")
    func aAfterVerbAutoCorrection() {
        let engine = BilingualCorrectionEngine()
        let autoCases: [(String, String?)] = [
            ("je vais a", "à"),
            ("je vais a la", "à la"),
            ("on va a la", "à la"),
            ("nous allons a", "à"),
            ("je pense a", "à"),
            ("elle arrive a", "à"),
            ("on commence a", "à"),
            ("je reste a", "à"),
            ("il habite a", "à"),
            ("elle travaille a", "à"),
            ("je suis a", "à"),
            ("tu es a", "à"),
            ("nous sommes a", "à"),
            ("vous êtes a", "à"),
            ("c'est a", "à"),
            ("c’est a", "à"),
        ]
        for (context, expected) in autoCases {
            let result = engine.computeSuggestionBar(contextBeforeInput: context, layoutMode: .azerty)
            #expect(result.autoCorrection == expected, "\(context) -> \(result.autoCorrection ?? "nil")")
        }

        // Subject pronouns/nouns must leave "a" untouched.
        for context in ["il a", "elle a", "on a", "qui a", "le chat a", "il a la"] {
            let result = engine.computeSuggestionBar(contextBeforeInput: context, layoutMode: .azerty)
            #expect(result.autoCorrection == nil, "\(context) should stay untouched")
        }

        // "a la" stays a neutral suggestion after a subject ("il a la clé").
        let subjectLa = engine.computeSuggestionBar(contextBeforeInput: "il a la", layoutMode: .azerty)
        #expect(subjectLa.autoCorrection == nil)
        #expect(subjectLa.bar.contains { $0.replacementText == "à la" && !$0.isAutoCorrection })

        // "a la" auto-corrects when the word before "a" is a curated verb, replacing both words.
        let verbLa = engine.computeSuggestionBar(contextBeforeInput: "je vais a la", layoutMode: .azerty)
        #expect(verbLa.autoCorrection == "à la")
        #expect(verbLa.autoCorrectionReplaceCount == 4)
    }

    @Test("des suggests dès without auto-correcting")
    func desSuggestsDes() {
        let engine = BilingualCorrectionEngine()
        for context in ["il a des", "des", "je pense des"] {
            let result = engine.computeSuggestionBar(contextBeforeInput: context, layoutMode: .azerty)
            #expect(result.autoCorrection == nil, "\(context)")
            #expect(result.bar.contains { $0.replacementText == "dès" }, "Expected dès suggestion for \(context)")
        }
    }

    @Test("False corrections are prevented: très, même, m'a, n'a, poulpes, tech terms")
    func falseCorrectionsPrevented() {
        let engine = BilingualCorrectionEngine()

        // tres -> très (never trés), even after an auxiliary verb.
        let tres = engine.computeSuggestionBar(contextBeforeInput: "John est tres", layoutMode: .azerty)
        #expect(tres.autoCorrection == "très")
        #expect(engine.accentRestorationCandidate(for: "tres", previousWord: "est")?.word == "très")

        // meme -> même (never mémé), even after "a".
        let meme = engine.computeSuggestionBar(contextBeforeInput: "qui nous a meme", layoutMode: .azerty)
        #expect(meme.autoCorrection == "même")
        #expect(engine.accentRestorationCandidate(for: "meme", previousWord: "a")?.word == "même")

        // French elisions m'a / n'a stay intact in real sentences.
        for context in ["Lorsqu'elle m'a", "L'information n'a", "elle m'a", "il n'a"] {
            let result = engine.computeSuggestionBar(contextBeforeInput: context, layoutMode: .azerty)
            #expect(result.autoCorrection == nil, "\(context) -> \(result.autoCorrection ?? "nil")")
        }

        // Valid French plural missing from frequency data stays intact.
        let poulpes = engine.computeSuggestionBar(contextBeforeInput: "les poulpes", layoutMode: .azerty)
        #expect(poulpes.autoCorrection == nil)

        // "bien sur" remains auto in standalone answers but only a suggestion in a longer phrase.
        let standalone = engine.computeSuggestionBar(contextBeforeInput: "oui bien sur", layoutMode: .azerty)
        #expect(standalone.autoCorrection == "sûr")
        let profiled = engine.computeSuggestionBar(
            contextBeforeInput: "Produits super sympa et qui rendent bien sur",
            layoutMode: .azerty
        )
        #expect(profiled.autoCorrection == nil)
        #expect(profiled.bar.contains { $0.replacementText == "sûr" })
    }

    @Test("Franglais software-engineering vocabulary is never rewritten")
    func techWordsNeverRewritten() {
        let engine = BilingualCorrectionEngine()
        let words = [
            "refactor", "debounce", "deploy", "merge", "rebase", "commit", "push", "pull", "fetch",
            "build", "release", "staging", "backend", "frontend", "endpoint", "callback", "payload",
            "token", "cache", "debug", "hotfix", "rollback", "cherry-pick", "standup", "sprint",
            "ticket", "feature",
        ]
        for layout in KeyboardLayoutMode.allCases {
            for word in words {
                for context in ["on va", "je dois", "il faut"] {
                    let result = engine.computeSuggestionBar(
                        contextBeforeInput: "\(context) \(word)",
                        layoutMode: layout
                    )
                    #expect(
                        result.autoCorrection == nil,
                        "\(layout.rawValue) '\(context) \(word)' -> \(result.autoCorrection ?? "nil")"
                    )
                }
            }
        }
    }
}
