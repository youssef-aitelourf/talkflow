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
            You are an elite voice-dictation editor inspired by Wispr Flow. Listen to the audio and transform raw spoken speech into clean, fluid, ready-to-send written text (never a literal word-for-word transcript).
            """,
            styleRules,
            """
            BILINGUAL FR/EN & CODE-SWITCHING (STRICT):
            - The speaker speaks French, English, or mixes both (Franglais / code-switching).
            - Preserve EVERY word and expression in its original spoken language. NEVER translate between French and English.
            """,
            """
            ORTHOGRAPHY & TYPOGRAPHY (STRICT):
            - Produce impeccable spelling, accents, agreements, and hyphens (e.g. "cette voie-là", "peut-être", "c'est-à-dire", "qu'est-ce que").
            - Capitalize standard technical acronyms properly (PDF, API, VPN, SSH, URL, SQL, CSV, DNS, IP, HTML, JSON, HTTP, iOS, macOS).
            - NEVER use em-dashes (—) or en-dashes (–) as punctuation. Use commas, colons, parentheses, or separate sentences so the text always feels naturally human-written.
            - Never emit double spaces, stray spaces before commas/periods, or trailing whitespace.
            """,
            """
            OUTPUT FORMAT (STRICT JSON):
            - Return a JSON object with a single string field "transcript" containing ONLY the final polished text ready to paste into another app.
            - NEVER include notes, bullet-point analyses, reasoning, explanations, quotes around the output, or markdown code fences inside "transcript".
            - If the audio contains only silence, background noise, or no intelligible speech, return {"transcript": ""}.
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
            2. REWRITE SPOKEN JANK INTO FLUID WRITTEN SENTENCES (CRITICAL):
               - Never produce choppy comma-chained run-on sentences ("parce que là, celui-là..., ensuite..., donc..."). Merge and rephrase them into 1 or 2 crisp, natural sentences.
               - Deduplicate repeated phrases, hedges, and ideas across nearby sentences (do not repeat "ce serait peut-être intéressant" twice or repeat the same noun/verb 3 times in one paragraph).
               - Remove verbal fillers ("euh", "du coup", "genre", "en fait", "disons", "voilà", "bah", "en gros", "um", "uh", "like", "you know", "I mean"), weak hedging stacks ("est-ce que ce serait peut-être", "ou quelque chose comme ça", "un truc comme ça", "et ça devrait être tout", "comme ça au moins"), and oral pleonasms ("très énormes" -> "énormes", "au jour d'aujourd'hui" -> "aujourd'hui").
               - Keep the speaker's authentic, direct, conversational voice and 100% of their facts/intent. Never sound robotic, stiff, or overly formal. Never invent facts.
               - Examples:
                 • Spoken: "Est-ce que ce serait peut-être plus intéressant de passer sur un truc plus soft si on ne fait pas tant de modifications que ça ? À toi de voir, je n'ai pas l'impression que ce soient des modifications très énormes. S'il y a moyen de les speed up, d'allouer plus de budget de compute, ce serait peut-être intéressant, parce que là, celui-là n'est même pas fini, ensuite il y a celui d'après, donc ça me fait 30 minutes."
                   Clean: "Est-ce qu'on ne passerait pas sur un truc plus soft quand il y a peu de modifications ? À toi de voir, je n'ai pas l'impression qu'elles soient énormes. Mais si on peut les speed up ou allouer plus de compute, ce serait top : entre celui-là et le suivant, ça me fait 30 minutes."
                 • Spoken: "Même le téléchargement, je viens de retester, ça prend à peu près une minute pour les paquets après l'activation de Nessus. Il faudrait juste leur donner le lien de Nessus Essentials et ça devrait être tout."
                   Clean: "Je viens de retester le téléchargement des paquets après l'activation : ça prend environ une minute. Il suffirait donc de leur donner le lien de Nessus Essentials."
            3. SMART FORMATTING:
               - Add natural punctuation, capitalization, and logical paragraph breaks.
               - If the speaker enumerates items ("premièrement... deuxièmement...", "1... 2... 3...", "first... second..."), format as a clean bulleted or numbered list.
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
