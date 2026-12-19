import Foundation
import NaturalLanguage

public enum BilingualLanguage: String, CaseIterable, Codable, Sendable {
    case french = "fr"
    case english = "en"
}

public enum LexicalLanguageEvidence: Equatable, Sendable {
    case frenchOnly
    case englishOnly
    case both
    case neither
}

public struct LanguageProbabilities: Equatable, Sendable {
    public let french: Double
    public let english: Double

    public init(french: Double) {
        let clamped = min(0.98, max(0.02, french))
        self.french = clamped
        self.english = 1.0 - clamped
    }

    public func probability(for language: BilingualLanguage) -> Double {
        switch language {
        case .french: return french
        case .english: return english
        }
    }

    /// Natural log penalty `-ln P(lang | context)` used by the scoring engine (P1 / P3).
    public func negativeLogProbability(for language: BilingualLanguage) -> Double {
        -Foundation.log(probability(for: language))
    }

    /// Quantized bucket (0...10) for cache key invalidation (P7).
    public var frenchBucket: Int {
        Int((french * 10.0).rounded())
    }

    public var dominant: BilingualLanguage {
        french >= 0.5 ? .french : .english
    }
}

/// Maintains dynamic sentence-level `P(fr)` / `P(en)` probabilities independent of AZERTY/QWERTY layout (P1).
///
/// Combines:
/// 1. `NLLanguageRecognizer` constrained to `[.french, .english]` over the last 8–12 words of the active sentence,
///    seeded with `languageHints` from the smoothed session prior.
/// 2. Word-level lexical evidence (e.g. `UITextChecker` / frequency dictionaries / learned-word language),
///    which is far more reliable than `NLLanguageRecognizer` on 1–3 word snippets.
/// 3. Automatic sentence-window reset on `.`, `!`, `?`, `\n` while preserving the smoothed session prior.
public final class LanguageContextModel {
    private let recognizer: NLLanguageRecognizer
    private(set) public var sessionPriorFrench: Double = 0.5
    private(set) public var currentProbabilities: LanguageProbabilities = LanguageProbabilities(french: 0.5)

    private var lastContextWordsKey: String = ""
    private var lastContextPriorFrench: Double = .nan

    /// Number of evaluations that actually ran lexical evidence + `NLLanguageRecognizer` (cache misses).
    private(set) public var contextEvaluationCount: Int = 0

    public init(initialSessionPriorFrench: Double = 0.5) {
        let rec = NLLanguageRecognizer()
        rec.languageConstraints = [.french, .english]
        self.recognizer = rec
        self.sessionPriorFrench = min(0.75, max(0.25, initialSessionPriorFrench))
        self.currentProbabilities = LanguageProbabilities(french: self.sessionPriorFrench)
    }

    /// Evaluates `P(fr)` and `P(en)` from `documentContextBeforeInput`, ignoring the unfinished token
    /// currently under the cursor so a typo being typed doesn't poison the context language.
    @discardableResult
    public func evaluate(
        contextBeforeInput: String?,
        excludingCurrentWord: Bool = true,
        lexicalEvidence: (String) -> LexicalLanguageEvidence,
        frequencyRatio: ((String) -> (frZipf: Float, enZipf: Float))? = nil
    ) -> LanguageProbabilities {
        let sentenceWords = Self.extractCurrentSentenceWords(
            from: contextBeforeInput,
            excludingTrailingIncompleteWord: excludingCurrentWord,
            maxWords: 12
        )

        // Start from weak session prior log-odds so empty/1-word starts stay stable without locking out the other language
        let priorLogOdds = Self.logit(sessionPriorFrench) * 0.55

        guard !sentenceWords.isEmpty else {
            let probs = LanguageProbabilities(french: Self.sigmoid(priorLogOdds))
            currentProbabilities = probs
            lastContextWordsKey = ""
            return probs
        }

        // The completed words before the cursor rarely change between keystrokes: skip the lexical
        // (UITextChecker) and NLLanguageRecognizer passes when neither they nor the session prior moved.
        let snippet = sentenceWords.joined(separator: " ")
        if snippet == lastContextWordsKey && sessionPriorFrench == lastContextPriorFrench {
            return currentProbabilities
        }
        contextEvaluationCount += 1

        // 1. Word-level lexical evidence over up to the last 8 completed words (recency-weighted)
        var lexicalLogOdds = 0.0
        let recentWords = Array(sentenceWords.suffix(8))
        let totalRecent = recentWords.count

        for (idx, word) in recentWords.enumerated() {
            let distanceFromEnd = totalRecent - 1 - idx
            let weight = distanceFromEnd < 3 ? 1.0 : 0.70
            let lower = word.lowercased()

            // French accented characters or French elision prefixes are an immediate strong signal
            if Self.hasFrenchDiacriticOrElision(lower) {
                lexicalLogOdds += 1.65 * weight
                continue
            }

            // Explicit English contractions (don't, I'm, can't, etc.) are an immediate strong EN signal
            if Self.isEnglishContraction(lower) {
                lexicalLogOdds -= 1.65 * weight
                continue
            }

            let evidence = lexicalEvidence(word)
            switch evidence {
            case .frenchOnly:
                lexicalLogOdds += 1.45 * weight
            case .englishOnly:
                lexicalLogOdds -= 1.45 * weight
            case .both:
                if let freq = frequencyRatio?(lower) {
                    let diff = Double(freq.frZipf - freq.enZipf)
                    if diff >= 1.6 {
                        lexicalLogOdds += min(1.0, diff * 0.38) * weight
                    } else if diff <= -1.6 {
                        lexicalLogOdds += max(-1.0, diff * 0.38) * weight
                    }
                }
            case .neither:
                break
            }
        }

        // 2. NLLanguageRecognizer over the last 8–12 words when we have enough text (>= 2 words and >= 8 chars)
        var nlLogOdds = 0.0
        if sentenceWords.count >= 2 && snippet.count >= 8 {
            recognizer.reset()
            recognizer.languageConstraints = [.french, .english]
            recognizer.languageHints = [
                .french: sessionPriorFrench,
                .english: 1.0 - sessionPriorFrench,
            ]
            recognizer.processString(snippet)
            let hypotheses = recognizer.languageHypotheses(withMaximum: 2)
            let pFR = hypotheses[.french] ?? 0.0
            let pEN = hypotheses[.english] ?? 0.0
            let total = pFR + pEN
            if total > 0.05 {
                let normFR = min(0.96, max(0.04, pFR / total))
                // Scale NL weight with phrase length (modest on 2 words, stronger on 4+ words)
                let nlWeight = sentenceWords.count >= 4 ? 1.15 : 0.65
                nlLogOdds = Self.logit(normFR) * nlWeight
            }
        }

        let combinedLogOdds = priorLogOdds + lexicalLogOdds + nlLogOdds
        let probs = LanguageProbabilities(french: Self.sigmoid(combinedLogOdds))
        currentProbabilities = probs
        lastContextWordsKey = snippet
        lastContextPriorFrench = sessionPriorFrench
        return probs
    }

    /// Forces the next `evaluate` to recompute (e.g. after the user learned a word that changes lexical evidence).
    public func invalidateContextCache() {
        lastContextWordsKey = ""
    }

    /// Updates the smoothed session prior (e.g. when completing a word or crossing a sentence boundary).
    public func updateSessionPrior(observedFrenchProbability pFrench: Double) {
        let clampedObs = min(0.95, max(0.05, pFrench))
        let updated = sessionPriorFrench * 0.78 + clampedObs * 0.22
        sessionPriorFrench = min(0.75, max(0.25, updated))
    }

    /// Resets sentence state (e.g. when clearing a field) while preserving or resetting the session prior.
    public func reset(resetSessionPrior: Bool = false) {
        lastContextWordsKey = ""
        if resetSessionPrior {
            sessionPriorFrench = 0.5
        }
        currentProbabilities = LanguageProbabilities(french: sessionPriorFrench)
    }

    // MARK: - Sentence & Token Extraction

    /// Extracts the last `maxWords` words from the current sentence (after the last `.`, `!`, `?`, or `\n`).
    public static func extractCurrentSentenceWords(
        from contextBeforeInput: String?,
        excludingTrailingIncompleteWord: Bool,
        maxWords: Int = 12
    ) -> [String] {
        guard let raw = contextBeforeInput, !raw.isEmpty else { return [] }

        // Bound work to last ~240 characters so latency is always < 0.1 ms even in huge documents
        let window: Substring = raw.count > 240 ? raw.suffix(240) : raw[...]

        // Slice after the last sentence boundary (`.`, `!`, `?`, `\n`)
        var sentenceSlice = window
        if let boundaryIdx = window.lastIndex(where: { $0 == "." || $0 == "!" || $0 == "?" || $0 == "\n" }) {
            let after = window.index(after: boundaryIdx)
            sentenceSlice = window[after...]
        }

        var working = sentenceSlice
        if excludingTrailingIncompleteWord, let last = working.last,
           last.isLetter || last == "'" || last == "\u{2019}" || last == "-" {
            // Strip the word currently being typed at the end
            while let ch = working.last, ch.isLetter || ch == "'" || ch == "\u{2019}" || ch == "-" {
                working = working.dropLast()
            }
        }

        var words: [String] = []
        var current = ""
        for ch in working {
            if ch.isLetter || ch == "'" || ch == "\u{2019}" || ch == "-" {
                current.append(ch)
            } else if !current.isEmpty {
                let cleaned = current.trimmingCharacters(in: CharacterSet(charactersIn: "'’-"))
                if !cleaned.isEmpty {
                    words.append(cleaned)
                }
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty {
            let cleaned = current.trimmingCharacters(in: CharacterSet(charactersIn: "'’-"))
            if !cleaned.isEmpty {
                words.append(cleaned)
            }
        }

        if words.count > maxWords {
            return Array(words.suffix(maxWords))
        }
        return words
    }

    /// Returns the immediately preceding completed word before the word currently being typed (or before trailing space).
    public static func previousWord(from contextBeforeInput: String?, currentWord: String?) -> String? {
        guard let raw = contextBeforeInput, !raw.isEmpty else { return nil }
        let window: Substring = raw.count > 120 ? raw.suffix(120) : raw[...]
        var trimmed = window
        if let currentWord, !currentWord.isEmpty, trimmed.hasSuffix(currentWord) {
            trimmed = trimmed.dropLast(currentWord.count)
        }
        // Must have whitespace separating previous word from current word (no sentence punctuation in between)
        var sawSpace = false
        while let last = trimmed.last, last == " " || last == "\t" {
            sawSpace = true
            trimmed = trimmed.dropLast()
        }
        guard sawSpace || currentWord == nil else { return nil }
        guard let endCh = trimmed.last, endCh.isLetter || endCh == "'" || endCh == "\u{2019}" || endCh == "-" else {
            return nil
        }
        var start = trimmed.endIndex
        while start > trimmed.startIndex {
            let prev = trimmed.index(before: start)
            let ch = trimmed[prev]
            if ch.isLetter || ch == "'" || ch == "\u{2019}" || ch == "-" {
                start = prev
            } else {
                break
            }
        }
        let word = String(trimmed[start..<trimmed.endIndex])
        return word.isEmpty ? nil : word
    }

    private static func hasFrenchDiacriticOrElision(_ lower: String) -> Bool {
        for scalar in lower.unicodeScalars where scalar.value >= 128 {
            switch scalar {
            case "é", "è", "ê", "ë", "à", "â", "ç", "ù", "û", "ô", "î", "ï", "œ", "æ", "ÿ":
                return true
            default:
                break
            }
        }
        let elisions = ["j'", "j’", "l'", "l’", "d'", "d’", "c'", "c’", "n'", "n’", "qu'", "qu’", "s'", "s’", "m'", "m’", "t'", "t’"]
        for prefix in elisions where lower.hasPrefix(prefix) && lower.count > prefix.count + 1 {
            return true
        }
        return false
    }

    private static func isEnglishContraction(_ lower: String) -> Bool {
        let normalized = lower.replacingOccurrences(of: "\u{2019}", with: "'")
        let suffixes = ["n't", "'ve", "'re", "'ll", "'m"]
        return suffixes.contains { normalized.hasSuffix($0) && normalized.count > $0.count }
    }

    private static func logit(_ p: Double) -> Double {
        let clamped = min(0.99, max(0.01, p))
        return Foundation.log(clamped / (1.0 - clamped))
    }

    private static func sigmoid(_ x: Double) -> Double {
        1.0 / (1.0 + Foundation.exp(-x))
    }
}
