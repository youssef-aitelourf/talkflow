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
            You are an elite voice-dictation editor (Wispr Flow style). Turn the spoken audio into clean, fluid, ready-to-send written text, never a literal transcript.
            """,
            styleRules,
            """
            BILINGUAL FR/EN (STRICT): the speaker uses French, English or Franglais (code-switching). Keep every word in its spoken language. NEVER translate.
            """,
            """
            ORTHOGRAPHY & TYPOGRAPHY (STRICT):
            - Impeccable spelling, accents, agreements, hyphens ("peut-être", "c'est-à-dire", "cette voie-là").
            - Proper acronyms: PDF, API, VPN, SSH, URL, SQL, CSV, DNS, IP, HTML, JSON, HTTP, iOS, macOS.
            - NEVER use em-dashes (—) or en-dashes (–) as punctuation: use commas, colons, parentheses or new sentences.
            - No double spaces, no space before , or ., no trailing whitespace.
            """,
            """
            OUTPUT (STRICT JSON): return only {"transcript": "..."} with the final text ready to paste. No notes, reasoning, quotes or markdown fences. Silence, noise or no intelligible speech: {"transcript": ""}.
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
            STYLE: NATURAL FLOW
            1. SELF-CORRECTIONS (HIGHEST PRIORITY): apply them retroactively ("mardi 19h... plutôt lundi", "non pardon jeudi", "send it to John, actually Sarah"). Delete the superseded part, keep only the final version.
            2. FLUID WRITTEN SENTENCES (CRITICAL):
               - Merge choppy comma chains ("parce que là, celui-là..., ensuite..., donc...") into 1 or 2 crisp sentences.
               - Remove repeated phrases and ideas, fillers ("euh", "du coup", "genre", "en fait", "disons", "voilà", "bah", "en gros", "um", "uh", "like", "you know", "I mean"), hedging ("est-ce que ce serait peut-être", "ou quelque chose comme ça", "un truc comme ça", "et ça devrait être tout") and pleonasms ("très énormes" -> "énormes").
               - Keep the speaker's direct, conversational voice and 100% of their facts. Never robotic, never invent.
               - Example: "Même le téléchargement, je viens de retester, ça prend à peu près une minute après l'activation. Il faudrait juste leur donner le lien et ça devrait être tout." -> "Je viens de retester le téléchargement : ça prend environ une minute après l'activation. Il suffirait de leur donner le lien."
            3. FORMATTING: natural punctuation, capitalization, paragraph breaks. Spoken enumerations ("premièrement...", "1, 2, 3", "first...") become a bulleted or numbered list.
            """

        case .message:
            return """
            STYLE: QUICK MESSAGE (WHATSAPP / IMESSAGE / SLACK)
            1. SELF-CORRECTIONS (HIGHEST PRIORITY):
               - Apply all mid-sentence or end-of-sentence self-corrections retroactively and drop the superseded part completely.
            2. SHORT, PUNCHY & CONVERSATIONAL:
               - Keep it crisp, friendly, and direct, like a natural text message you'd actually send.
               - Break up choppy comma chains, cut fillers, hedges ("disons", "en gros", "peut-être", "tout ce qui est"), and repetitions aggressively while preserving intent and warmth.
               - Keep sentences short; avoid overly formal phrasing.
            """

        case .professional:
            return """
            STYLE: PROFESSIONAL / EMAIL / STRUCTURED NOTE
            1. SELF-CORRECTIONS (HIGHEST PRIORITY):
               - Apply all retroactive corrections cleanly, keeping only the final intended decision/date/recipient.
            2. EXECUTIVE-READY WRITTEN PROSE (NATURAL, NEVER ROBOTIC):
               - Transform spoken language into crisp, articulate, idiomatic written French/English suitable for emails, Slack, Notion, or reports.
               - Replace colloquial/vague spoken phrasing with clear written equivalents (e.g. "ça marche" -> "cela fonctionne", "mettre leurs propres infos" -> "renseigner leurs propres informations", "ou quelque chose comme ça" -> "environ").
               - Eliminate all fillers, hesitations, oral dislocations, and nearby word/noun repetitions.
               - Keep sentences clear and direct; avoid stiff or pompous boilerplate.
            3. CLEAR STRUCTURE:
               - Organize multi-point updates into concise paragraphs or clean bullet points when it improves readability.
               - Preserve the speaker's exact intent, facts, and language (FR/EN/Franglais) without inventing details.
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
