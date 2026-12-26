import Foundation
import Testing
@testable import TalkFlowCore

// Test campaign additions — shared core text sanitizer, structured JSON extraction and style prompts.

@Suite("Campaign — Text sanitizer & style prompts")
struct CoreSanitizerPromptCampaignTests {
    @Test("Sanitizer converts every em/en-dash variant to punctuation-free natural text")
    func sanitizerDashesAndSpacing() {
        let cases: [(input: String, expected: String)] = [
            ("Entre 10–15 et 20 — 30 minutes", "Entre 10-15 et 20-30 minutes"),
            ("— Premier point\n– Deuxième point", "- Premier point\n- Deuxième point"),
            ("Oui : — vraiment; salut—toi", "Oui : vraiment; salut, toi"),
            ("Bonjour   le  monde", "Bonjour le monde"),
            ("  Ligne un   \n\t  Ligne deux  \n\n\n\nFin", "Ligne un\nLigne deux\n\nFin"),
            ("A\r\nB\rC", "A\nB\nC"),
            ("Oui,  bien", "Oui, bien"),
            ("Phrase – suivante", "Phrase, suivante"),
            ("Avant (— parenthèse", "Avant ( parenthèse"),
            ("Français   très   correct", "Français très correct"),
        ]

        for testCase in cases {
            let cleaned = TranscriptionClient.sanitizeOutput(testCase.input)
            #expect(cleaned == testCase.expected, "Input: \(testCase.input) -> got \(cleaned)")
        }
    }

    @Test("Sanitizer invariants hold and are idempotent across messy multiline inputs")
    func sanitizerInvariantsAndIdempotence() {
        let corpus = [
            "Texte — avec – plein — de – tirets.\n\n\n\nSuite   ici  ",
            "\r\n\t— puce une\r\n– puce deux\r\n\r\n\r\n\r\n",
            "Rapport 2026–2027 : « 3 — 5 % »   OK",
            "A—B—C\nD  E\n\nF—G",
            "Sans rien à changer.",
            "",
            "   ",
        ]

        for input in corpus {
            let once = TranscriptionClient.sanitizeOutput(input)
            let twice = TranscriptionClient.sanitizeOutput(once)
            #expect(twice == once, "sanitizeOutput must be idempotent for: \(input)")
            #expect(!once.contains("—"))
            #expect(!once.contains("–"))
            #expect(!once.contains("  "))
            #expect(!once.contains(" \n"))
            #expect(!once.contains("\n "))
            #expect(!once.contains("\r"))
            #expect(once == once.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    @Test("Inline thought tags are stripped in any count or combination")
    func thoughtTagsCombinations() {
        #expect(
            TranscriptionClient.sanitizeOutput(
                "<think>a\nb</think>Salut <thought>c</thought>le <reasoning>d</reasoning>monde"
            ) == "Salut le monde"
        )
        #expect(TranscriptionClient.sanitizeOutput("<think>1</think><think>2</think>OK") == "OK")
        #expect(TranscriptionClient.stripInlineThoughtTags("Sans balise") == "Sans balise")
        #expect(
            TranscriptionClient.sanitizeOutput("<think>x</think>{\"transcript\":\"Bonjour\"}")
            == "{\"transcript\":\"Bonjour\"}"
        )
    }

    @Test("Structured JSON extraction handles prose wrappers, escaped characters, fences and invalid JSON fallback")
    func structuredJSONExtractionEdges() {
        #expect(
            TranscriptionClient.extractTranscriptFromJSON(
                #"{"transcript":"Salut \"toi\"\nça va ?"}"#
            ) == "Salut \"toi\"\nça va ?"
        )
        #expect(
            TranscriptionClient.extractTranscriptFromJSON(
                "```JSON\n{\"transcript\":\"Propre.\"}\n```"
            ) == "Propre."
        )
        #expect(
            TranscriptionClient.extractTranscriptFromJSON(
                #"Voici le résultat : {"transcript": "Bonjour"} Merci."#
            ) == "Bonjour"
        )
        #expect(TranscriptionClient.extractTranscriptFromJSON(#"{"transcript":""}"#) == "")
        #expect(
            TranscriptionClient.extractTranscriptFromJSON("Bonjour {monde}") == "Bonjour {monde}"
        )
        #expect(
            TranscriptionClient.extractTranscriptStrict("Bonjour {monde}") == ("Bonjour {monde}", true)
        )
        #expect(
            TranscriptionClient.extractTranscriptStrict(#"{"transcript": "non terminé"#).valid == false
        )
        #expect(
            TranscriptionClient.extractTranscriptFromJSON(
                "```json\n```"
            ) == ""
        )
    }

    @Test("All four styles keep the bilingual, orthography and strict JSON contract")
    func allStylePromptInvariants() {
        #expect(!DictationStyle.natural.buildSystemPrompt().contains("Même le téléchargement, je viens de retester"))

        let expectedMarkers: [(DictationStyle, String)] = {
            [
                (.natural, "STYLE: NATURAL FLOW"),
                (.message, "STYLE: QUICK MESSAGE"),
                (.professional, "EXECUTIVE-READY WRITTEN PROSE"),
                (.verbatim, "STYLE: VERBATIM"),
            ]
        }()

        for (style, marker) in expectedMarkers {
            let prompt = style.buildSystemPrompt()
            #expect(prompt.contains(marker), "\(style.rawValue) missing marker")
            #expect(prompt.contains("BILINGUAL FR/EN (STRICT)"))
            #expect(prompt.contains("NEVER translate"))
            #expect(prompt.contains("ORTHOGRAPHY & TYPOGRAPHY (STRICT)"))
            #expect(prompt.contains("NEVER use em-dashes (—) or en-dashes (–)"))
            #expect(prompt.contains("No double spaces"))
            #expect(prompt.contains("OUTPUT (STRICT JSON)"))
            #expect(prompt.contains(#"{"transcript": ""}"#))
            #expect(!prompt.contains("CUSTOM DICTIONARY (use exact spelling/casing"))
            #expect(!prompt.contains("VOICE SNIPPETS"))
            #expect(!prompt.contains("ADDITIONAL USER INSTRUCTIONS"))
            #expect(prompt.count < 4_000)
        }
    }

    @Test("Prompt customization trims and filters empty dictionary terms, snippets and instructions")
    func promptCustomizationFiltering() {
        let snippets = [
            VoiceSnippet(trigger: " mon mail ", expansion: " youssef@example.com "),
            VoiceSnippet(trigger: "   ", expansion: "ignored"),
            VoiceSnippet(trigger: "ignored", expansion: " \n "),
        ]

        let prompt = DictationStyle.professional.buildSystemPrompt(
            customDictionary: ["  SideStore ", "", "   ", "OpenRouter"],
            snippets: snippets,
            customInstructions: "  Toujours tutoyer.  "
        )
        #expect(prompt.contains("SideStore, OpenRouter"))
        #expect(!prompt.contains(", ,"))
        #expect(prompt.contains(#"When the speaker says "mon mail", expand it exactly to: youssef@example.com"#))
        #expect(prompt.contains("VOICE SNIPPETS"))
        #expect(prompt.components(separatedBy: "When the speaker says").count == 2)
        #expect(prompt.contains("ADDITIONAL USER INSTRUCTIONS:\nToujours tutoyer."))

        let whitespaceOnly = DictationStyle.message.buildSystemPrompt(
            customDictionary: [" \n ", "\t"],
            snippets: [VoiceSnippet(trigger: " \t", expansion: "\n")],
            customInstructions: "\n\t  "
        )
        #expect(whitespaceOnly == DictationStyle.message.buildSystemPrompt())
    }

    @Test("Customization sections appear in deterministic order and preserve every active snippet")
    func promptSectionOrdering() throws {
        let prompt = DictationStyle.natural.buildSystemPrompt(
            customDictionary: ["TalkFlow"],
            snippets: [
                VoiceSnippet(trigger: "one", expansion: "1"),
                VoiceSnippet(trigger: "two", expansion: "2"),
            ],
            customInstructions: "Réponds en français."
        )
        let dictionaryRange = try #require(prompt.range(of: "CUSTOM DICTIONARY"))
        let snippetsRange = try #require(prompt.range(of: "VOICE SNIPPETS"))
        let instructionsRange = try #require(prompt.range(of: "ADDITIONAL USER INSTRUCTIONS"))
        #expect(dictionaryRange.lowerBound < snippetsRange.lowerBound)
        #expect(snippetsRange.lowerBound < instructionsRange.lowerBound)
        #expect(prompt.contains("- When the speaker says \"one\", expand it exactly to: 1"))
        #expect(prompt.contains("- When the speaker says \"two\", expand it exactly to: 2"))
    }
}
