import Foundation

public enum DictationStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case natural
    case message
    case professional
    case verbatim

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .natural:
            return "Naturel"
        case .message:
            return "Message"
        case .professional:
            return "Pro"
        case .verbatim:
            return "Brut"
        }
    }

    public var subtitle: String {
        switch self {
        case .natural:
            return "Auto-corrections, concis, listes auto (façon Wispr Flow)"
        case .message:
            return "Court et naturel pour WhatsApp, iMessage, Slack"
        case .professional:
            return "Structuré et soigné pour emails, Notion, LinkedIn"
        case .verbatim:
            return "Fidèle mot pour mot, ponctuation uniquement"
        }
    }

    public var systemImage: String {
        switch self {
        case .natural:
            return "sparkles"
        case .message:
            return "bubble.left.fill"
        case .professional:
            return "briefcase.fill"
        case .verbatim:
            return "quote.opening"
        }
    }

    public func buildSystemPrompt(
        customDictionary: [String] = [],
        snippets: [VoiceSnippet] = [],
        customInstructions: String = ""
    ) -> String {
        var sections: [String] = [
            """
            You are an elite voice-dictation post-processor inspired by Wispr Flow. Listen to the audio and output ONLY the final, clean, ready-to-paste text.
            """,
            styleRules,
            """
            BILINGUAL FR/EN & CODE-SWITCHING (STRICT):
            - The speaker speaks French, English, or mixes both (Franglais / code-switching).
            - Preserve EVERY word and expression in its original spoken language. NEVER translate between French and English.
            """,
            """
            OUTPUT CONSTRAINTS (STRICT):
            - Return ONLY the polished text ready to paste into another app.
            - No preamble, no quotes around the output, no markdown code fences, no commentary.
            """,
        ]

        let cleanedTerms = customDictionary
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !cleanedTerms.isEmpty {
            sections.append(
                """
                CUSTOM DICTIONARY (use exact spelling/casing when these terms, names, or products are spoken):
                \(cleanedTerms.joined(separator: ", "))
                """
            )
        }

        let activeSnippets = snippets.filter {
            !$0.trigger.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !$0.expansion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if !activeSnippets.isEmpty {
            let lines = activeSnippets.map { snippet in
                "- When the speaker says \"\(snippet.trigger.trimmingCharacters(in: .whitespacesAndNewlines))\", expand it exactly to: \(snippet.expansion.trimmingCharacters(in: .whitespacesAndNewlines))"
            }
            sections.append(
                """
                VOICE SNIPPETS (replace trigger phrases with their exact expansion):
                \(lines.joined(separator: "\n"))
                """
            )
        }

        let trimmedExtra = customInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedExtra.isEmpty {
            sections.append(
                """
                ADDITIONAL USER INSTRUCTIONS:
                \(trimmedExtra)
                """
            )
        }

        return sections.joined(separator: "\n\n")
    }

    private var styleRules: String {
        switch self {
        case .natural:
            return """
            STYLE: NATURAL FLOW (WISPR FLOW DEFAULT)
            1. SELF-CORRECTIONS & COURSE CHANGES (HIGHEST PRIORITY):
               - Speakers frequently correct themselves mid-sentence or at the end (e.g. "mardi prochain vers 19h ... plutôt lundi 19h", "non pardon jeudi", "send it to John, actually make that Sarah", "wait make that 10").
               - ALWAYS apply corrections retroactively: DELETE the superseded phrase and integrate ONLY the final intended version naturally into the sentence.
            2. CONCISENESS & ANTI-REDUNDANCY:
               - Remove verbal fillers ("euh", "du coup", "genre", "en fait", "disons", "voilà", "bah", "um", "uh", "like", "you know", "I mean"), false starts, stutters, and clumsy word repetitions (e.g. "développement et planification des étapes de développement suivantes" -> "développement et planifier les prochaines étapes").
               - Keep the speaker's authentic tone and complete meaning; never invent facts.
            3. SMART FORMATTING:
               - Add natural punctuation, capitalization, and paragraph breaks.
               - If the speaker enumerates items ("premièrement... deuxièmement...", "1... 2... 3...", "first... second..."), format as a clean bulleted or numbered list.
            """

        case .message:
            return """
            STYLE: QUICK MESSAGE (WHATSAPP / IMESSAGE / SLACK)
            1. SELF-CORRECTIONS (HIGHEST PRIORITY):
               - Apply all mid-sentence or end-of-sentence self-corrections retroactively and drop the superseded part completely.
            2. SHORT, PUNCHY & CONVERSATIONAL:
               - Keep it crisp, friendly, and direct—like a natural text message you'd actually send.
               - Remove all fillers, hedges ("disons", "en gros", "tout ce qui est"), and repetitions aggressively while preserving intent and warmth.
               - Keep sentences short; avoid overly formal phrasing.
            """

        case .professional:
            return """
            STYLE: PROFESSIONAL / EMAIL / STRUCTURED NOTE
            1. SELF-CORRECTIONS (HIGHEST PRIORITY):
               - Apply all retroactive corrections cleanly, keeping only the final intended decision/date/recipient.
            2. POLISHED & WELL-STRUCTURED:
               - Produce clear, articulate, executive-ready prose with impeccable grammar and punctuation.
               - Eliminate all colloquial fillers, hesitations, and redundancies.
               - Structure multi-point updates into clear paragraphs or concise bullet points when appropriate.
               - Preserve the speaker's meaning and language (FR/EN/Franglais) without inventing details.
            """

        case .verbatim:
            return """
            STYLE: VERBATIM (LIGHT CLEANUP)
            - Transcribe faithfully what was spoken, preserving the speaker's exact wording and structure.
            - Only add punctuation, capitalization, and remove pure non-lexical hesitations ("euh", "um", "uh").
            - Do not rephrase or condense sentences.
            """
        }
    }
}
