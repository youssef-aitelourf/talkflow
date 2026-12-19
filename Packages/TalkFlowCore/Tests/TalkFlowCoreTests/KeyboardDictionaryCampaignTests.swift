import Foundation
import Testing
@testable import TalkFlowCore

// Test campaign additions — large valid-word corpus for the bilingual correction engine and mmap dictionaries.

@Suite("Campaign — Keyboard dictionary & valid word protection")
@MainActor
struct KeyboardDictionaryCampaignTests {
    private let frenchWords: [String] = [
        "français", "française", "déjà", "être", "café", "hôtel", "réunion", "élève", "élevé",
        "où", "là", "très", "garçon", "leçon", "naïve", "noël", "cœur", "œil", "sœur", "forêt",
        "fenêtre", "intérêt", "problème", "système", "théâtre", "opéra", "idée", "période",
        "nécessaire", "développement", "vérifier", "répondre", "préféré", "créer", "employé",
        "étudiant", "après", "bientôt", "peut-être", "aujourd'hui", "d'accord", "quelqu'un",
        "qu'est-ce", "ça", "voilà", "même", "fête", "téléphone", "génial", "réglage", "réponse",
        "dictée", "numéro", "arrêter", "été", "avait", "était", "sûr", "dû", "mûr", "encore",
        "toujours", "nouveau", "travail", "clavier", "message", "demain", "bonjour", "merci",
        "beaucoup", "vraiment", "projet", "données", "sécurité", "qualité", "rapidité", "fiabilité",
        "expérience", "utilisateur", "application", "fonctionnalité", "information", "communication",
        "organisation", "production", "distribution", "configuration", "installation", "documentation",
        "transcription", "décision", "question", "exemple", "maintenant", "toujours", "ensemble",
        "quelque", "chose", "plusieurs", "dernier", "premier", "nouvelle", "petite", "grande",
        "franchement", "simplement", "évidemment", "malheureusement", "heureusement", "probablement",
        "récemment", "actuellement", "finalement", "normalement", "généralement", "directement",
        "particulièrement", "exactement", "complètement", "totalement", "rapidement", "lentement",
        "intéressant", "important", "nécessaire", "possible", "impossible", "disponible", "responsable",
        "connaissance", "expérience", "différence", "référence", "conférence", "préférence",
        "c'est", "n'est", "j'ai", "qu'il", "qu'elle", "qu'on", "d'où", "jusqu'à", "l'écran",
    ]

    private let englishWords: [String] = [
        "the", "and", "should", "would", "could", "because", "through", "thought", "though",
        "although", "enough", "laugh", "receive", "believe", "achieve", "necessary", "definitely",
        "separate", "occurred", "embarrass", "accommodate", "recommend", "beginning", "business",
        "calendar", "committee", "conscious", "environment", "government", "immediately",
        "independent", "knowledge", "maintenance", "opportunity", "particularly", "privilege",
        "probably", "questionnaire", "restaurant", "schedule", "successful", "surprise", "tomorrow",
        "understand", "wednesday", "february", "thursday", "actually", "already", "always",
        "another", "anything", "around", "available", "beautiful", "becoming", "better", "between",
        "carefully", "certainly", "change", "children", "clearly", "collection", "coming",
        "community", "company", "complete", "computer", "consider", "continue", "country",
        "course", "create", "current", "customer", "decision", "different", "difficult", "during",
        "early", "education", "either", "everyone", "everything", "example", "experience",
        "family", "favorite", "feeling", "finally", "financial", "friend", "future", "general",
        "getting", "important", "interest", "international", "involved", "language", "later",
        "learning", "little", "looking", "machine", "making", "management", "maybe", "meaning",
        "meeting", "member", "message", "million", "minute", "moment", "morning", "mother",
        "myself", "national", "natural", "nearly", "never", "night", "nothing", "number",
        "office", "often", "order", "other", "others", "outside", "paper", "parent", "party",
        "people", "perhaps", "person", "picture", "place", "point", "police", "policy", "possible",
        "power", "present", "president", "pretty", "probably", "problem", "process", "product",
        "program", "project", "provide", "public", "purpose", "quality", "question", "quickly",
        "rather", "ready", "really", "reason", "remember", "report", "research", "result",
        "return", "right", "school", "science", "season", "second", "section", "security", "seem",
        "sense", "series", "service", "several", "shoulder", "simple", "since", "single", "sister",
        "situation", "small", "social", "society", "something", "sometimes", "soon", "source",
        "special", "specific", "spend", "sport", "spring", "staff", "stage", "stand", "standard",
        "start", "state", "station", "stay", "story", "strategy", "street", "strong", "structure",
        "student", "study", "stuff", "style", "subject", "success", "suddenly", "summer", "support",
        "sure", "surface", "system", "table", "take", "talk", "teach", "teacher", "team",
        "technology", "television", "tell", "tend", "term", "test", "than", "thank", "their",
        "them", "themselves", "then", "theory", "there", "these", "they", "thing", "think",
        "third", "this", "those", "though", "thought", "thousand", "three", "today", "together",
        "tonight", "total", "toward", "town", "trade", "training", "travel", "treat", "treatment",
        "tree", "trial", "trip", "trouble", "true", "truth", "try", "turn", "type", "under",
        "understand", "unit", "until", "upon", "usually", "value", "various", "version", "very",
        "view", "visit", "voice", "wait", "walk", "wall", "want", "watch", "water", "way", "wear",
        "week", "weight", "well", "were", "west", "what", "whatever", "when", "where", "whether",
        "which", "while", "white", "who", "whole", "whom", "whose", "why", "wide", "wife", "will",
        "win", "wind", "window", "wish", "with", "within", "without", "woman", "wonder", "word",
        "work", "worker", "world", "worry", "worth", "would", "write", "writer", "wrong", "yard",
        "yeah", "year", "yes", "yet", "young", "your", "yourself", "its", "lets", "ill",
        "don't", "can't", "won't", "it's", "they're", "I'm", "we've", "you'll",
    ]

    private let franglaisWords: [String] = [
        "build", "meeting", "feature", "bug", "check", "push", "ship", "release", "server",
        "thread", "commit", "branch", "merge", "issue", "pull", "request", "log", "test", "run",
        "timeout", "endpoint", "payload", "token", "key", "team", "review",
        "deploy", "design", "sprint", "slack", "github", "backend", "frontend",
        "workflow", "startup", "deadline", "roadmap", "script", "sandbox", "cluster", "docker",
    ]

    private func collectAutoCorrections(
        words: [String],
        contexts: [String],
        layout: KeyboardLayoutMode,
        engine: BilingualCorrectionEngine
    ) -> [String] {
        var failures: [String] = []
        for word in words {
            for context in contexts {
                let result = engine.computeSuggestionBar(
                    contextBeforeInput: "\(context) \(word)",
                    layoutMode: layout
                )
                if let auto = result.autoCorrection, auto.caseInsensitiveCompare(word) != .orderedSame {
                    failures.append("\(layout.rawValue) '\(context) \(word)' -> '\(auto)'")
                }
            }
        }
        return failures
    }

    @Test("Large FR/EN/Franglais corpus is never rewritten and accents are preserved")
    func largeValidWordCorpus() {
        let engine = BilingualCorrectionEngine()
        let frenchFailures = collectAutoCorrections(
            words: frenchWords,
            contexts: ["je pense que"],
            layout: .azerty,
            engine: engine
        ) + collectAutoCorrections(
            words: frenchWords,
            contexts: ["je pense que"],
            layout: .qwerty,
            engine: engine
        )
        #expect(
            frenchFailures.isEmpty,
            "French valid words rewritten: \(frenchFailures.prefix(20).joined(separator: " | "))"
        )

        let englishFailures = collectAutoCorrections(
            words: englishWords,
            contexts: ["I think we should"],
            layout: .qwerty,
            engine: engine
        ) + collectAutoCorrections(
            words: englishWords,
            contexts: ["I think we should"],
            layout: .azerty,
            engine: engine
        )
        #expect(
            englishFailures.isEmpty,
            "English valid words rewritten: \(englishFailures.prefix(20).joined(separator: " | "))"
        )

        let franglaisFailures = collectAutoCorrections(
            words: franglaisWords,
            contexts: ["on va"],
            layout: .azerty,
            engine: engine
        ) + collectAutoCorrections(
            words: franglaisWords,
            contexts: ["on va"],
            layout: .qwerty,
            engine: engine
        )
        #expect(
            franglaisFailures.isEmpty,
            "Franglais valid words rewritten: \(franglaisFailures.prefix(20).joined(separator: " | "))"
        )
    }

    // KNOWN BUG (moyen) — Common English software-engineering words missing from bundled `.tfd`
    // dictionaries are auto-corrected in French/Franglais sentences (dictionary-only mode).
    @Test("KNOWN BUG (moyen): modern Franglais tech words (refactor, debounce) are not rewritten")
    func knownBugTechWordsRewritten() {
        let engine = BilingualCorrectionEngine()
        let failures = collectAutoCorrections(
            words: ["refactor", "debounce"],
            contexts: ["on va"],
            layout: .azerty,
            engine: engine
        ) + collectAutoCorrections(
            words: ["refactor", "debounce"],
            contexts: ["on va"],
            layout: .qwerty,
            engine: engine
        )
        #expect(failures.isEmpty, "Franglais tech words rewritten: \(failures.joined(separator: " | "))")
    }

    @Test("Accented words are never stripped of accents and accent restoration ignores already-accented input")
    func accentDestructionGuard() {
        let engine = BilingualCorrectionEngine()
        let accentedWords = frenchWords.filter { word in
            word.unicodeScalars.contains { !$0.isASCII }
        }
        #expect(accentedWords.count > 70)
        for word in accentedWords {
            let result = engine.computeSuggestionBar(contextBeforeInput: "je pense que \(word)", layoutMode: .azerty)
            #expect(result.autoCorrection == nil, "Accent destruction: '\(word)' -> '\(result.autoCorrection ?? "")'")
            #expect(engine.accentRestorationCandidate(for: word) == nil, "Already accented word proposed: \(word)")
        }
        #expect(engine.accentRestorationCandidate(for: "problem") == nil)
        #expect(engine.accentRestorationCandidate(for: "ab") == nil)
        #expect(engine.accentRestorationCandidate(for: "😀😀😀") == nil)
    }

    @Test("Fold ASCII, edit distance and dictionary lookups behave on edge inputs")
    func dictionaryLookupEdges() throws {
        #expect(CompactFrequencyDictionary.foldASCIIBytes("Élève") == Array("eleve".utf8))
        #expect(CompactFrequencyDictionary.foldASCIIBytes("CŒUR") == Array("coeur".utf8))
        #expect(CompactFrequencyDictionary.foldASCIIBytes("l’été") == Array("l'ete".utf8))
        #expect(CompactFrequencyDictionary.foldASCIIBytes("naïve") == Array("naive".utf8))
        #expect(CompactFrequencyDictionary.foldASCIIBytes("") == [])
        #expect(CompactFrequencyDictionary.damerauLevenshteinEdits("chekc", "check") == 1)
        #expect(CompactFrequencyDictionary.damerauLevenshteinEdits("probleme", "problème") == 0)
        #expect(CompactFrequencyDictionary.damerauLevenshteinEdits("", "abc") == 3)

        let fr = try #require(CompactFrequencyDictionary.loadBundled(languageCode: "fr"))
        let en = try #require(CompactFrequencyDictionary.loadBundled(languageCode: "en"))
        #expect(fr.wordCount >= 50_000)
        #expect(en.wordCount >= 50_000)
        #expect(fr.mappedByteCount > 1_000_000)

        #expect(fr.zipfFrequency(of: "Bonjour") > 0)
        #expect(fr.zipfFrequency(of: "BONJOUR") == fr.zipfFrequency(of: "bonjour"))
        #expect(fr.zipfFrequency(of: "") == 0)
        #expect(fr.zipfFrequency(of: "😀") == 0)
        #expect(fr.exactEntry(for: "bonjour")?.word == "bonjour")
        #expect(fr.foldedMatches(for: "").isEmpty)
        let ouForms = fr.foldedMatches(for: "ou").map(\.word)
        #expect(ouForms.contains("ou"))
        #expect(ouForms.contains("où"))
        let completions = fr.completions(forPrefix: "bonj", limit: 5)
        #expect(completions.contains { $0.word == "bonjour" })
        #expect(completions.count <= 5)
        for pair in zip(completions, completions.dropFirst()) {
            #expect(pair.0.zipfByte >= pair.1.zipfByte)
        }
        #expect(fr.completions(forPrefix: "b", limit: 5).isEmpty)
        #expect(fr.completions(forPrefix: "bonj", limit: 0).isEmpty)
        #expect(fr.symSpellCandidates(for: "bonjoir", maxDistance: 1).contains { $0.word == "bonjour" })
        #expect(fr.symSpellCandidates(for: "bonjoir", maxDistance: 1, maxCandidates: 1).count <= 1)
        #expect(fr.symSpellCandidates(for: "").isEmpty)
        #expect(fr.symSpellCandidates(for: "😀😀😀").isEmpty)
        let longQuery = String(repeating: "a", count: 80)
        #expect(fr.symSpellCandidates(for: longQuery).count <= 24)
        #expect(en.completions(forPrefix: "tomo", limit: 5).contains { $0.word == "tomorrow" })
        #expect(en.symSpellCandidates(for: "tomorow", maxDistance: 1).contains { $0.word == "tomorrow" })
    }

    @Test("CompactFrequencyDictionary rejects missing and corrupted files")
    func dictionaryCorruptFiles() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("talkflow.campaign.dict.\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let missing = dir.appendingPathComponent("missing.tfd")
        #expect(CompactFrequencyDictionary(url: missing) == nil)

        let short = dir.appendingPathComponent("short.tfd")
        try Data(repeating: 0, count: 10).write(to: short)
        #expect(CompactFrequencyDictionary(url: short) == nil)

        let badMagic = dir.appendingPathComponent("badmagic.tfd")
        try Data(repeating: 0, count: 64).write(to: badMagic)
        #expect(CompactFrequencyDictionary(url: badMagic) == nil)

        var wrongVersion = [UInt8](repeating: 0, count: 64)
        wrongVersion[0] = 0x54; wrongVersion[1] = 0x46; wrongVersion[2] = 0x44; wrongVersion[3] = 0x31
        wrongVersion[4] = 2
        let wrongVersionURL = dir.appendingPathComponent("wrongversion.tfd")
        try Data(wrongVersion).write(to: wrongVersionURL)
        #expect(CompactFrequencyDictionary(url: wrongVersionURL) == nil)

        var absurdOffsets = wrongVersion
        absurdOffsets[4] = 1
        absurdOffsets[8] = 1 // wordCount
        absurdOffsets[12] = 40 // wordIndexOffset
        absurdOffsets[16] = 44 // wordBlobOffset
        absurdOffsets[24] = 44 // deleteIndexOffset
        absurdOffsets[28] = 0xFF; absurdOffsets[29] = 0xFF // postingOffset far past EOF
        let absurdURL = dir.appendingPathComponent("absurd.tfd")
        try Data(absurdOffsets).write(to: absurdURL)
        #expect(CompactFrequencyDictionary(url: absurdURL) == nil)
    }
}
