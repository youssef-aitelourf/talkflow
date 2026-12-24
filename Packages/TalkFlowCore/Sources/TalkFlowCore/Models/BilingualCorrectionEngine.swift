import Foundation

/// Abstraction over platform spell checkers (`UITextChecker` on iOS, or dictionary-only in macOS tests).
@MainActor
public protocol SpellCheckerBacking {
    func isValidWord(_ word: String, language: BilingualLanguage) -> Bool
    func guesses(for word: String, language: BilingualLanguage) -> [String]
    func completions(for prefix: String, language: BilingualLanguage) -> [String]
    func hasLearnedWord(_ word: String) -> Bool
}

public struct CorrectionResult: Equatable, Sendable {
    public let bar: [KeyboardSuggestion]
    public let autoCorrection: String?
    /// Explicit character count to delete when `autoCorrection` replaces a multi-word bigram (e.g. `"la bas"` -> `"là-bas"`).
    /// When `nil`, replaces the current word before cursor.
    public let autoCorrectionReplaceCount: Int?
    public let languageProbabilities: LanguageProbabilities

    public init(
        bar: [KeyboardSuggestion],
        autoCorrection: String?,
        autoCorrectionReplaceCount: Int? = nil,
        languageProbabilities: LanguageProbabilities
    ) {
        self.bar = bar
        self.autoCorrection = autoCorrection
        self.autoCorrectionReplaceCount = autoCorrectionReplaceCount
        self.languageProbabilities = languageProbabilities
    }
}

/// Unified bilingual FR/EN correction, completion, homograph, and next-word prediction engine (P1–P7).
///
/// Key properties:
/// - Layout-independent dynamic language context (`LanguageContextModel`: P1).
/// - Collision-gated FR & EN fast corrections (P2).
/// - Spatial keyboard model + mmap frequency dictionaries + SymSpell candidate generation (P3).
/// - Confidence margin & edit distance thresholds + technical/proper-noun exclusions (P4).
/// - Contextual French accented homographs + single-letter `a`/`à` & `i`/`I` handling (P5).
/// - Safe learning helpers (`isNearFrequentWord`: P6).
/// - Context-aware cache key, next-word predictions after space, elision guards, field traits (P7).
@MainActor
public final class BilingualCorrectionEngine {
    // Scoring weights: score = spatialCost - λ1 * ln P(w | lang) - λ2 * ln P(lang | context)
    private static let lambdaFrequency: Double = 0.25
    private static let lambdaLanguage: Double = 0.65
    private static let confidenceMargin: Double = 0.35
    private static let extraLetterPenalty: Double = 0.30

    public let frenchDictionary: CompactFrequencyDictionary?
    public let englishDictionary: CompactFrequencyDictionary?
    public let languageModel: LanguageContextModel

    private var cache: [String: CorrectionResult] = [:]
    private var lastDominantLanguage: BilingualLanguage = .french
    /// Spelling scores of the current keystroke, shared by auto-correction and the suggestion bar.
    private var spellingMemo: SpellingMemo?
    private var backingValidityMemo: [String: Bool]?
    /// Number of full spelling-candidate passes (memo misses), exposed for tests.
    private(set) var spellingScoringCount: Int = 0

    public init(
        frenchDictionary: CompactFrequencyDictionary? = CompactFrequencyDictionary.loadBundled(languageCode: "fr"),
        englishDictionary: CompactFrequencyDictionary? = CompactFrequencyDictionary.loadBundled(languageCode: "en"),
        languageModel: LanguageContextModel = LanguageContextModel()
    ) {
        self.frenchDictionary = frenchDictionary
        self.englishDictionary = englishDictionary
        self.languageModel = languageModel
    }

    public func clearCache() {
        cache.removeAll(keepingCapacity: false)
        languageModel.invalidateContextCache()
    }

    public func dictionary(for language: BilingualLanguage) -> CompactFrequencyDictionary? {
        switch language {
        case .french: return frenchDictionary
        case .english: return englishDictionary
        }
    }

    /// Checks whether `word` is within 1 edit of a high-frequency FR or EN word (used by P6 to avoid learning typos).
    public func isNearFrequentWord(_ word: String, minZipf: Float = 4.0) -> Bool {
        if let fr = frenchDictionary, fr.isNearFrequentWord(word, minZipf: minZipf) {
            return true
        }
        if let en = englishDictionary, en.isNearFrequentWord(word, minZipf: minZipf) {
            return true
        }
        return false
    }

    /// A French word whose accents were left out ("probleme" -> "problème", "cafe" -> "café").
    public struct AccentRestoration: Equatable, Sendable {
        /// Most frequent accented form.
        public let word: String
        /// Other plausible accented forms, kept as suggestions.
        public let alternatives: [String]
        /// False when another accented form is almost as frequent ("eleve" -> élevé / élève).
        public let isUnambiguous: Bool
        /// Frequency of the typed (unaccented) form in English, to demand a stronger French context.
        public let englishZipf: Float
    }

    /// Finds the accented French word the user meant when they typed it without accents.
    ///
    /// Only fires when the unaccented spelling is rare in French compared to the accented one,
    /// so genuine pairs such as ou/où, la/là, a/à, du/dû, sur/sûr or marche/marché are left alone.
    /// When `previousWord` is a French auxiliary, past-participle forms ending in `-é/-ée/-és/-ées`
    /// are preferred over competing accented forms (e.g. `"c'etait regle"` -> `"réglé"` instead of `"règle"`).
    public func accentRestorationCandidate(for word: String, previousWord: String? = nil) -> AccentRestoration? {
        // "l'ecole" / "j'ecoute" / "qu'elle presente": restore the stem and keep the elision prefix.
        // The prefix itself acts as the previous word ("j'" is a subject, so a finite verb is expected).
        if let (prefix, stem) = KeyboardLayoutEngine.splitFrenchElision(word),
           stem.count >= 3,
           let restored = restoreAccents(for: stem, previousWord: prefix.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")) {
            return AccentRestoration(
                word: prefix + restored.word,
                alternatives: restored.alternatives.map { prefix + $0 },
                isUnambiguous: restored.isUnambiguous,
                englishZipf: restored.englishZipf
            )
        }
        return restoreAccents(for: word, previousWord: previousWord)
    }

    private func restoreAccents(for word: String, previousWord: String?) -> AccentRestoration? {
        guard word.count >= 3,
              word.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.letters.contains($0) }),
              let fr = frenchDictionary
        else { return nil }
        let lower = word.lowercased()
        let typedZipf = fr.zipfFrequency(of: lower)
        let accented = fr.foldedMatches(for: lower)
            .filter { $0.word != lower }
            .sorted { $0.zipf > $1.zipf }
        // A long token that is neither French nor English as typed ("neocoloniale", "echographique") and has an
        // accented French spelling is a French word typed without accents, even when that word is rare.
        let unattestedWhenTyped = typedZipf < 1.0 && (englishDictionary?.zipfFrequency(of: lower) ?? 0) < 2.0
        let minimumZipf = unattestedWhenTyped && word.count >= 6 ? Self.accentRareMinZipf : Self.accentMinZipf
        guard let best = accented.first,
              best.zipf >= minimumZipf,
              best.zipf - typedZipf >= Self.accentMinGainOverTyped
        else { return nil }

        let englishZipf = englishDictionary?.zipfFrequency(of: lower) ?? 0
        // Curated fast corrections that are also accent restorations must not be hijacked by the
        // auxiliary + past-participle heuristic below ("est tres" -> "très", never "trés"; "a meme" -> "même", never "mémé").
        if lower == "tres" || lower == "meme",
           let preferred = accented.first(where: { $0.word == (lower == "tres" ? "très" : "même") }) {
            return AccentRestoration(
                word: preferred.word,
                alternatives: [],
                isUnambiguous: true,
                englishZipf: englishZipf
            )
        }
        if let prev = previousWord?.lowercased().replacingOccurrences(of: "\u{2019}", with: "'"),
           Self.frenchPastParticipleAuxiliaries.contains(prev),
           let participle = accented.first(where: {
               Self.isPastParticipleSuffix($0.word)
                   && $0.zipf >= 3.0
                   && $0.zipf - typedZipf >= Self.accentMinGainOverTyped
           }) {
            let alternatives = accented
                .filter { $0.word != participle.word && (best.zipf - $0.zipf < 1.0 || $0.zipf >= Self.accentMinZipf) }
                .prefix(2)
                .map(\.word)
            return AccentRestoration(
                word: participle.word,
                alternatives: Array(alternatives),
                isUnambiguous: true,
                englishZipf: englishZipf
            )
        }

        // A finite verb follows a subject pronoun ("il presente" -> "présente", never "présenté"): participles
        // only appear after an auxiliary, so they are excluded and the most frequent finite form wins.
        if let prev = previousWord?.lowercased().replacingOccurrences(of: "\u{2019}", with: "'"),
           Self.frenchFiniteVerbContexts.contains(prev) || prev.hasSuffix("'il") || prev.hasSuffix("'elle") || prev.hasSuffix("'on")
            || prev.hasSuffix("'ils") || prev.hasSuffix("'elles"),
           accented.contains(where: { Self.isPastParticipleSuffix($0.word) }),
           let finite = accented.first(where: {
               !Self.isPastParticipleSuffix($0.word) && $0.zipf >= 3.0 && $0.zipf - typedZipf >= Self.accentMinGainOverTyped
           }) {
            let alternatives = accented
                .filter { $0.word != finite.word && !Self.isPastParticipleSuffix($0.word) && finite.zipf - $0.zipf < 1.0 }
                .prefix(2)
                .map(\.word)
            return AccentRestoration(
                word: finite.word,
                alternatives: Array(alternatives),
                isUnambiguous: true,
                englishZipf: englishZipf
            )
        }

        let runnerUp = accented.dropFirst().first
        let isUnambiguous = runnerUp.map { best.zipf - $0.zipf >= Self.accentAmbiguityMargin } ?? true
        let alternatives = accented.dropFirst()
            .filter { best.zipf - $0.zipf < 1.0 }
            .prefix(2)
            .map(\.word)
        return AccentRestoration(
            word: best.word,
            alternatives: Array(alternatives),
            isUnambiguous: isUnambiguous,
            englishZipf: englishZipf
        )
    }

    private static let accentRareMinZipf: Float = 2.0
    private static let accentMinZipf: Float = 3.5
    private static let accentMinGainOverTyped: Float = 1.5
    private static let accentAmbiguityMargin: Float = 0.5

    private static let frenchPastParticipleAuxiliaries: Set<String> = [
        "été", "ete", "était", "etait", "étaient", "etaient",
        "est", "a", "ai", "as", "avons", "avez", "ont", "sont",
        "être", "etre", "suis", "es", "sommes", "êtes", "etes",
        "c'était", "c'etait", "c'est", "cest", "cetait",
        "j'ai", "jai", "n'est", "nest", "s'est", "sest", "n'a",
        "soit", "serait", "sera", "seront", "seraient",
        "avait", "avais", "avaient", "aura", "aurait",
    ]

    /// Words directly followed by a conjugated (finite) verb.
    private static let frenchFiniteVerbContexts: Set<String> = [
        "je", "j'", "tu", "il", "elle", "on", "ils", "elles", "nous", "vous", "qui",
        "ne", "n'", "se", "s'", "me", "m'", "te", "t'", "ça", "ca",
    ]

    /// Tokens that `wordfreq` lists as English words only because it splits contractions
    /// ("ca n't", "wo n't", "sha n't"): they are never real English words.
    static let englishTokenizerArtifacts: Set<String> = ["ca", "wo", "sha"]

    private static let frenchVenirForms: Set<String> = [
        "viens", "vient", "venons", "venez", "viennent",
        "venais", "venait", "venaient", "venir", "venu", "venue",
    ]

    private static let frenchVowelOrH: Set<Character> = [
        "a", "e", "é", "è", "ê", "i", "o", "u", "y", "h",
    ]

    private static func isPastParticipleSuffix(_ word: String) -> Bool {
        word.hasSuffix("é") || word.hasSuffix("ée") || word.hasSuffix("és") || word.hasSuffix("ées")
    }

    /// Detects `"venir de"` + vowel-initial infinitive typed without apostrophe (e.g. `"Je viens decrire"` -> `"d'écrire"`).
    private func venirDeInfinitiveCandidate(for word: String, previousWord: String?) -> (elided: String, accentAlternative: String?)? {
        guard let prev = previousWord?.lowercased().replacingOccurrences(of: "\u{2019}", with: "'"),
              Self.frenchVenirForms.contains(prev),
              let fr = frenchDictionary
        else { return nil }
        let lower = word.lowercased()
        guard lower.hasPrefix("d"), lower.count >= 5 else { return nil }
        let afterD = lower.dropFirst()
        guard let secondChar = afterD.first, Self.frenchVowelOrH.contains(secondChar) else { return nil }
        // Preserve genuine high-frequency words like "dire", "dîner", or deliberately accented "décrire".
        guard fr.zipfFrequency(of: lower) < 3.5 else { return nil }

        let rest = String(afterD)
        let infinitiveMatches = fr.foldedMatches(for: rest).filter { entry in
            entry.zipf >= 3.5
                && entry.word.count >= 4
                && entry.word != "entre"
                && (entry.word.hasSuffix("er") || entry.word.hasSuffix("ir") || entry.word.hasSuffix("re") || entry.word.hasSuffix("oir"))
        }
        guard let bestInfinitive = infinitiveMatches.first else { return nil }
        let accentAlt = fr.foldedMatches(for: lower)
            .first(where: { $0.word != lower && $0.zipf >= Self.accentMinZipf })?.word
        return ("d'\(bestInfinitive.word)", accentAlt)
    }

    /// Computes QuickType suggestions and optional auto-correction for the current cursor context.
    public func computeSuggestionBar(
        contextBeforeInput: String?,
        layoutMode: KeyboardLayoutMode,
        fieldTraits: KeyboardFieldTraits = .standard,
        lexiconReplacements: [String: String] = [:],
        knownWords: [String: String] = [:],
        vocabularyStore: KeyboardVocabularyStore? = nil,
        ignoredWords: Set<String> = [],
        touchPoints: [KeyboardTouchPoint?]? = nil,
        backing: (any SpellCheckerBacking)? = nil
    ) -> CorrectionResult {
        spellingMemo = nil
        backingValidityMemo = [:]
        defer {
            spellingMemo = nil
            backingValidityMemo = nil
        }
        if fieldTraits.shouldSuppressSuggestions {
            return CorrectionResult(
                bar: [],
                autoCorrection: nil,
                languageProbabilities: languageModel.currentProbabilities
            )
        }

        // Priority 0: Apple Text Replacement shortcuts on raw token (handles "@@", ";;", "r/")
        if !fieldTraits.shouldSuppressAutoCorrection,
           let rawToken = KeyboardLayoutEngine.currentRawTokenBeforeCursor(contextBeforeInput: contextBeforeInput),
           let shortcutExpansion = lexiconReplacements[rawToken.lowercased()],
           !ignoredWords.contains(rawToken.lowercased()) {
            let bar = KeyboardLayoutEngine.buildSuggestionBar(
                typedWord: rawToken,
                autoCorrection: shortcutExpansion,
                alternatives: [],
                ignoredWords: ignoredWords
            )
            return CorrectionResult(
                bar: bar,
                autoCorrection: shortcutExpansion,
                languageProbabilities: languageModel.currentProbabilities
            )
        }

        let currentWord = KeyboardLayoutEngine.currentWordBeforeCursor(contextBeforeInput: contextBeforeInput)

        // Evaluate P(fr) / P(en) from the active sentence (excluding unfinished word under cursor)
        let probs = evaluateLanguageContext(
            contextBeforeInput: contextBeforeInput,
            excludingCurrentWord: currentWord != nil,
            vocabularyStore: vocabularyStore,
            backing: backing
        )

        // Invalidate cache if dominant language flipped (P7)
        if probs.dominant != lastDominantLanguage {
            cache.removeAll(keepingCapacity: true)
            lastDominantLanguage = probs.dominant
        }

        // After whitespace / no active word: offer next-word predictions (P7)
        guard let word = currentWord else {
            let nextSuggestions = computeNextWordPredictions(
                contextBeforeInput: contextBeforeInput,
                languageProbabilities: probs,
                vocabularyStore: vocabularyStore
            )
            return CorrectionResult(
                bar: nextSuggestions,
                autoCorrection: nil,
                languageProbabilities: probs
            )
        }

        // Allow 1-letter words ONLY for `a`/`à` and `i`/`I` (P5)
        let lower = word.lowercased()
        if word.count == 1 && lower != "a" && lower != "i" {
            return CorrectionResult(bar: [], autoCorrection: nil, languageProbabilities: probs)
        }

        let rawToken = KeyboardLayoutEngine.currentRawTokenBeforeCursor(contextBeforeInput: contextBeforeInput)
        let prevWord = LanguageContextModel.previousWord(from: contextBeforeInput, currentWord: word)
        let isStartOfSentence = Self.isWordAtStartOfSentence(contextBeforeInput: contextBeforeInput, currentWord: word)

        // Context-aware cache key (P7): includes P(fr) bucket, prevWord, prev-prev word (contextual bigrams),
        // layout, field traits, ignored & known status
        let canCache = (touchPoints == nil || touchPoints?.isEmpty == true)
        let prevPrevLower = prevWord.flatMap {
            Self.wordBeforePrevious(in: contextBeforeInput, currentWord: word, previousWord: $0)
        }?.lowercased() ?? ""
        let cacheKey = "\(word)|\(rawToken ?? "")|\(prevWord?.lowercased() ?? "")|\(prevPrevLower)|\(probs.frenchBucket)|\(layoutMode.rawValue)|\(fieldTraits.shouldSuppressAutoCorrection)|\(isStartOfSentence)|\(ignoredWords.contains(lower))|\(vocabularyStore?.isKnownWord(word) ?? false)"
        if canCache, let hit = cache[cacheKey] {
            return hit
        }

        // 1. Check French homograph bigrams & single-letter `a`/`i` rules (P5)
        if let homographOutcome = evaluateHomographAndSingleLetter(
            word: word,
            previousWord: prevWord,
            contextBeforeInput: contextBeforeInput,
            isStartOfSentence: isStartOfSentence,
            languageProbabilities: probs,
            fieldTraits: fieldTraits,
            ignoredWords: ignoredWords
        ) {
            if canCache { storeInCache(key: cacheKey, result: homographOutcome) }
            return homographOutcome
        }

        // Single-letter `a` or `i` that did not trigger P5 stays untouched
        if word.count == 1 {
            let empty = CorrectionResult(bar: [], autoCorrection: nil, languageProbabilities: probs)
            if canCache { storeInCache(key: cacheKey, result: empty) }
            return empty
        }

        // 2. Determine auto-correction (if allowed by field traits and exclusions)
        var autoCorrection: String? = nil
        var autoReplaceCount: Int? = nil
        var prioritizedSuggestions: [KeyboardSuggestion] = []

        if !fieldTraits.shouldSuppressAutoCorrection && !ignoredWords.contains(lower) {
            let decision = resolveAutoCorrection(
                word: word,
                rawToken: rawToken,
                previousWord: prevWord,
                isStartOfSentence: isStartOfSentence,
                layoutMode: layoutMode,
                languageProbabilities: probs,
                lexiconReplacements: lexiconReplacements,
                knownWords: knownWords,
                vocabularyStore: vocabularyStore,
                touchPoints: touchPoints,
                backing: backing
            )
            autoCorrection = decision.autoCorrection
            autoReplaceCount = decision.replaceCount
            prioritizedSuggestions = decision.extraSuggestions
        }

        // 3. Collect merged, frequency+language-scored completions and spelling alternatives (P1 + P3)
        var alternatives: [String] = []
        alternatives.reserveCapacity(12)

        // Extra suggestions from P2 colliding fast corrections or low-margin candidates come first
        for extra in prioritizedSuggestions where extra.replaceCharacterCount == nil {
            alternatives.append(extra.replacementText)
        }

        // Personal daily learned vocabulary (strongest user prior)
        if let store = vocabularyStore, lower.count >= 2 {
            for daily in store.topCompletions(for: word, limit: 2) {
                alternatives.append(KeyboardLayoutEngine.matchCasing(of: daily, to: word))
            }
        }

        // Known contacts / TalkFlow custom dictionary prefix matches
        if lower.count >= 2 && alternatives.count < 4 {
            for (knownLower, display) in knownWords where knownLower.hasPrefix(lower) && knownLower != lower {
                alternatives.append(display)
                if alternatives.count >= 4 { break }
            }
        }

        // Merged bilingual completions & guesses ranked by unified score (never language-by-language cutoff!)
        let rankedBilingual = rankedCompletionsAndAlternatives(
            for: word,
            layoutMode: layoutMode,
            languageProbabilities: probs,
            touchPoints: touchPoints,
            backing: backing
        )
        alternatives.append(contentsOf: rankedBilingual)

        var bar = KeyboardLayoutEngine.buildSuggestionBar(
            typedWord: word,
            autoCorrection: autoCorrection,
            alternatives: alternatives,
            ignoredWords: ignoredWords
        )

        // Inject any multi-word bigram suggestions (e.g. "où est") at front if not auto-correcting
        if autoCorrection == nil {
            let bigramExtras = prioritizedSuggestions.filter { $0.replaceCharacterCount != nil }
            if !bigramExtras.isEmpty {
                var merged = bigramExtras
                for slot in bar where !merged.contains(where: { $0.replacementText.caseInsensitiveCompare(slot.replacementText) == .orderedSame }) {
                    merged.append(slot)
                    if merged.count >= 3 { break }
                }
                bar = Array(merged.prefix(3))
            }
        }

        let result = CorrectionResult(
            bar: bar,
            autoCorrection: autoCorrection,
            autoCorrectionReplaceCount: autoReplaceCount,
            languageProbabilities: probs
        )
        if canCache { storeInCache(key: cacheKey, result: result) }
        return result
    }

    /// Convenience shortcut to find only the auto-correction (uses the same cache & logic as `computeSuggestionBar`).
    public func findAutoCorrection(
        contextBeforeInput: String?,
        layoutMode: KeyboardLayoutMode,
        fieldTraits: KeyboardFieldTraits = .standard,
        lexiconReplacements: [String: String] = [:],
        knownWords: [String: String] = [:],
        vocabularyStore: KeyboardVocabularyStore? = nil,
        ignoredWords: Set<String> = [],
        touchPoints: [KeyboardTouchPoint?]? = nil,
        backing: (any SpellCheckerBacking)? = nil
    ) -> (replacement: String, replaceCount: Int?)? {
        let res = computeSuggestionBar(
            contextBeforeInput: contextBeforeInput,
            layoutMode: layoutMode,
            fieldTraits: fieldTraits,
            lexiconReplacements: lexiconReplacements,
            knownWords: knownWords,
            vocabularyStore: vocabularyStore,
            ignoredWords: ignoredWords,
            touchPoints: touchPoints,
            backing: backing
        )
        guard let auto = res.autoCorrection else { return nil }
        return (auto, res.autoCorrectionReplaceCount)
    }

    /// Notifies the language model that a word or sentence was committed (updates session prior smoothly).
    public func recordCommittedContext(
        contextBeforeInput: String?,
        vocabularyStore: KeyboardVocabularyStore? = nil,
        backing: (any SpellCheckerBacking)? = nil
    ) {
        // Strip trailing sentence-ending punctuation/whitespace so a just-finished sentence updates the session prior
        let trimmedForPrior = contextBeforeInput?.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n.!?"))
        let probs = evaluateLanguageContext(
            contextBeforeInput: trimmedForPrior,
            excludingCurrentWord: false,
            vocabularyStore: vocabularyStore,
            backing: backing
        )
        languageModel.updateSessionPrior(observedFrenchProbability: probs.french)
    }

    // MARK: - Language Context Evaluation (P1)

    func evaluateLanguageContext(
        contextBeforeInput: String?,
        excludingCurrentWord: Bool,
        vocabularyStore: KeyboardVocabularyStore?,
        backing: (any SpellCheckerBacking)?
    ) -> LanguageProbabilities {
        languageModel.evaluate(
            contextBeforeInput: contextBeforeInput,
            excludingCurrentWord: excludingCurrentWord,
            lexicalEvidence: { [self] token in
                // Standalone capital "I" is uniquely English
                if token == "I" {
                    return .englishOnly
                }
                // Check learned word language first (P6 -> P1)
                if let learnedLang = vocabularyStore?.learnedLanguage(for: token) {
                    return learnedLang == .french ? .frenchOnly : .englishOnly
                }
                let validFR = isValidWord(token, in: .french, backing: backing)
                let validEN = isValidWord(token, in: .english, backing: backing)
                // A French word typed without its accents ("reunion", "probleme") is not an English word
                // just because the unaccented spelling exists in English: it still carries French evidence.
                let restorable = !validFR && restorableFrenchZipf(for: token.lowercased()) > 0
                switch (validFR, validEN) {
                case (true, false): return .frenchOnly
                case (false, true): return restorable ? .both : .englishOnly
                case (true, true): return .both
                case (false, false): return restorable ? .frenchOnly : .neither
                }
            },
            frequencyRatio: { [self] lower in
                let frZ = max(frenchDictionary?.zipfFrequency(of: lower) ?? 0, restorableFrenchZipf(for: lower))
                let enZ = englishDictionary?.zipfFrequency(of: lower) ?? 0
                return (frZ, enZ)
            }
        )
    }

    /// Frequency (minus a small unaccented-typing penalty) of the most frequent French word that `lower`
    /// spells once its accents are restored, or 0 when there is none ("reunion" -> "réunion").
    func restorableFrenchZipf(for lower: String) -> Float {
        guard lower.count >= 4,
              lower.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.letters.contains($0) }),
              let fr = frenchDictionary
        else { return 0 }
        guard let best = fr.foldedMatches(for: lower).filter({ $0.word != lower }).map(\.zipf).max(), best >= 3.5 else { return 0 }
        return best - 0.7
    }

    /// `UITextChecker` lookups are the hot path's most expensive call: the same word is often checked by the
    /// context pass, the validity gate and both SymSpell passes of a single keystroke, so answers are memoized
    /// for the duration of `computeSuggestionBar` only (learned words may change between keystrokes).
    private func backingIsValidWord(
        _ word: String,
        language: BilingualLanguage,
        backing: any SpellCheckerBacking
    ) -> Bool {
        guard backingValidityMemo != nil else {
            return backing.isValidWord(word, language: language)
        }
        let key = "\(language.rawValue)|\(word)"
        if let known = backingValidityMemo?[key] {
            return known
        }
        let valid = backing.isValidWord(word, language: language)
        backingValidityMemo?[key] = valid
        return valid
    }

    func isValidWord(_ word: String, in language: BilingualLanguage, backing: (any SpellCheckerBacking)?) -> Bool {
        if language == .english, Self.englishTokenizerArtifacts.contains(word.lowercased()) {
            return false
        }
        if let backing {
            return backingIsValidWord(word, language: language, backing: backing)
        }
        guard let dict = dictionary(for: language) else { return false }
        let lower = word.lowercased()
        // Treat very low-frequency cross-language bleed as non-valid when running dictionary-only
        let myZipf = dict.zipfFrequency(of: lower)
        guard myZipf > 0 else { return false }
        let otherDict = dictionary(for: language == .french ? .english : .french)
        let otherZipf = otherDict?.zipfFrequency(of: lower) ?? 0
        // If word is overwhelmingly dominant in the opposite language (e.g. "the" in FR wordfreq) and < 4.8 here,
        // treat as foreign noise in dictionary-only mode.
        if otherZipf - myZipf >= 2.2 && myZipf < 4.8 {
            return false
        }
        return true
    }

    func isWordValidInAnyLanguage(_ word: String, backing: (any SpellCheckerBacking)?) -> Bool {
        if let backing, backing.hasLearnedWord(word) {
            return true
        }
        if isValidWord(word, in: .french, backing: backing) { return true }
        if isValidWord(word, in: .english, backing: backing) { return true }
        return false
    }

    // MARK: - Auto-Correction Resolution (P2 + P3 + P4)

    private struct AutoCorrectionDecision {
        let autoCorrection: String?
        let replaceCount: Int?
        let extraSuggestions: [KeyboardSuggestion]
    }

    /// Valid French/Franglais tokens that must never be rewritten by auto-correction.
    /// - Common French elisions the bundled dictionaries do not list as words (`m'a`, `n'a`).
    /// - Everyday French plural forms missing from the frequency dictionaries (`poulpes`).
    /// - English software-engineering terms used in Franglais sentences.
    private static let protectedValidWords: Set<String> = [
        "m'a", "n'a", "m’a", "n’a",
        // Valid short elisions the dictionaries cannot list ("n'avez qu'à", "il n'y a", "y'a", "j'en", "s'y").
        "qu'à", "qu'a", "qu'y", "qu'en", "n'y", "n'en", "j'y", "j'en", "l'y", "l'en", "d'y", "d'en", "s'y", "s'en",
        "m'y", "m'en", "t'y", "t'en", "y'a", "y'avait", "qu’à", "qu’y", "qu’en", "n’y", "n’en", "j’y", "j’en",
        "l’y", "l’en", "d’y", "d’en", "s’y", "s’en", "m’y", "m’en", "t’y", "t’en", "y’a", "y’avait",
        "poulpes",
        "refactor", "debounce", "deploy", "merge", "rebase", "commit", "push", "pull", "fetch",
        "build", "release", "staging", "backend", "frontend", "endpoint", "callback", "payload",
        "token", "cache", "debug", "hotfix", "rollback", "cherry-pick", "standup", "sprint",
        "ticket", "feature",
    ]

    private static let frenchHyphenatedFixes: [String: String] = [
        "c'est-a-dire": "c'est-à-dire",
        "peut-etre": "peut-être",
        "au-dela": "au-delà",
        "la-bas": "là-bas",
        "la-haut": "là-haut",
    ]

    private func resolveAutoCorrection(
        word: String,
        rawToken: String?,
        previousWord: String?,
        isStartOfSentence: Bool,
        layoutMode: KeyboardLayoutMode,
        languageProbabilities probs: LanguageProbabilities,
        lexiconReplacements: [String: String],
        knownWords: [String: String],
        vocabularyStore: KeyboardVocabularyStore?,
        touchPoints: [KeyboardTouchPoint?]?,
        backing: (any SpellCheckerBacking)?
    ) -> AutoCorrectionDecision {
        let lower = word.lowercased()

        // 1. Native Apple Text Replacements
        if let shortcut = lexiconReplacements[lower] {
            return AutoCorrectionDecision(autoCorrection: shortcut, replaceCount: nil, extraSuggestions: [])
        }

        let normalizedLower = lower.replacingOccurrences(of: "\u{2019}", with: "'")
        if Self.protectedValidWords.contains(lower) || Self.protectedValidWords.contains(normalizedLower) {
            return AutoCorrectionDecision(autoCorrection: nil, replaceCount: nil, extraSuggestions: [])
        }

        // 1b. Contextual "venir de" + infinitive ("Je viens decrire" -> "d'écrire") and
        // French accent restoration ("probleme" -> "problème", "c'etait regle" -> "réglé").
        // Runs before learned vocabulary and the "valid in any language" rule: an unaccented copy of a
        // common French word may have been learned by mistake, or exist in English ("cafe", "hotel").
        // Contacts and the user's TalkFlow dictionary still win.
        var accentSuggestions: [KeyboardSuggestion] = []
        if knownWords[lower] == nil,
           !KeyboardLayoutEngine.shouldExcludeFromAutoCorrection(word: word, rawToken: rawToken) {
            if probs.french >= 0.50,
               let venir = venirDeInfinitiveCandidate(for: word, previousWord: previousWord) {
                let cased = KeyboardLayoutEngine.matchCasing(of: venir.elided, to: word)
                var venirAlts: [KeyboardSuggestion] = []
                if let alt = venir.accentAlternative {
                    let casedAlt = KeyboardLayoutEngine.matchCasing(of: alt, to: word)
                    venirAlts.append(KeyboardSuggestion(displayTitle: casedAlt, replacementText: casedAlt))
                }
                return AutoCorrectionDecision(autoCorrection: cased, replaceCount: nil, extraSuggestions: venirAlts)
            }
            // "tres" / "meme" are curated fast corrections (4a/4c below): do not let the auxiliary
            // participle heuristic override them ("trés"/"mémé").
            let isCuratedAccentHomograph = lower == "tres" || lower == "meme"
            if !isCuratedAccentHomograph,
               let restoration = accentRestorationCandidate(for: word, previousWord: previousWord) {
                let requiredFrench = restoration.englishZipf >= 3.0 ? 0.85 : 0.5
                if probs.french >= requiredFrench {
                    let cased = KeyboardLayoutEngine.matchCasing(of: restoration.word, to: word)
                    if restoration.isUnambiguous {
                        let alts = restoration.alternatives.map { alt -> KeyboardSuggestion in
                            let casedAlt = KeyboardLayoutEngine.matchCasing(of: alt, to: word)
                            return KeyboardSuggestion(displayTitle: casedAlt, replacementText: casedAlt)
                        }
                        return AutoCorrectionDecision(autoCorrection: cased, replaceCount: nil, extraSuggestions: alts)
                    }
                    accentSuggestions.append(KeyboardSuggestion(displayTitle: cased, replacementText: cased))
                    for alt in restoration.alternatives {
                        let casedAlt = KeyboardLayoutEngine.matchCasing(of: alt, to: word)
                        accentSuggestions.append(KeyboardSuggestion(displayTitle: casedAlt, replacementText: casedAlt))
                    }
                }
            }
        }

        // 2. Respect user's Contacts / TalkFlow dictionary / promoted learned vocabulary
        if knownWords[lower] != nil || vocabularyStore?.isKnownWord(word) == true {
            return AutoCorrectionDecision(autoCorrection: nil, replaceCount: nil, extraSuggestions: accentSuggestions)
        }

        // 3. P4 strict exclusions: internal uppercase (iPhone, vLLM, OpenRouter), ALL CAPS, digits, URLs, emails, @/#
        if KeyboardLayoutEngine.shouldExcludeFromAutoCorrection(word: word, rawToken: rawToken) {
            return AutoCorrectionDecision(autoCorrection: nil, replaceCount: nil, extraSuggestions: [])
        }

        // 4. P2 Fast corrections gated by P(fr) / P(en) — NEVER gated by AZERTY/QWERTY!
        var extraSuggestions: [KeyboardSuggestion] = accentSuggestions

        // 4-. Hyphenated French locutions typed without accents ("c'est-a-dire", "peut-etre").
        if let hyphenated = Self.frenchHyphenatedFixes[normalizedLower], probs.french >= 0.30 {
            return AutoCorrectionDecision(
                autoCorrection: KeyboardLayoutEngine.matchCasing(of: hyphenated, to: word),
                replaceCount: nil,
                extraSuggestions: []
            )
        }

        // 4a. Safe French fast corrections (no English collision) -> auto when P(fr) >= 0.30
        if let frSafe = BilingualFastCorrections.frenchSafe[lower] {
            let cased = KeyboardLayoutEngine.matchCasing(of: frSafe, to: word)
            if probs.french >= 0.30 {
                return AutoCorrectionDecision(autoCorrection: cased, replaceCount: nil, extraSuggestions: [])
            } else {
                extraSuggestions.append(KeyboardSuggestion(displayTitle: cased, replacementText: cased))
            }
        }

        // 4b. Safe English fast corrections -> auto when P(en) >= 0.30
        if let enSafe = BilingualFastCorrections.englishSafe[lower] {
            let cased = Self.matchEnglishContractionCasing(of: enSafe, to: word)
            if probs.english >= 0.30 {
                return AutoCorrectionDecision(autoCorrection: cased, replaceCount: nil, extraSuggestions: [])
            } else {
                extraSuggestions.append(KeyboardSuggestion(displayTitle: cased, replacementText: cased))
            }
        }

        // 4c. Colliding French fast corrections (quest, nest, meme, fete, telephone, genial, voila, jen, cava, ca)
        // Auto ONLY if P(fr) >= 0.70; otherwise suggestion only (when P(fr) >= 0.25)
        if let frColliding = BilingualFastCorrections.frenchColliding[lower] {
            let cased = KeyboardLayoutEngine.matchCasing(of: frColliding, to: word)
            // A typed form that is (almost) never a real English word ("ca" -> "ça") only needs a context that
            // is not clearly English; genuine English words ("nest", "quest", "meme") keep the strict gate.
            let englishZipf = Self.englishTokenizerArtifacts.contains(lower) ? 0 : (englishDictionary?.zipfFrequency(of: lower) ?? 0)
            if probs.french >= (englishZipf < 3.0 ? 0.45 : 0.70) {
                return AutoCorrectionDecision(autoCorrection: cased, replaceCount: nil, extraSuggestions: [])
            } else if probs.french >= 0.25 {
                extraSuggestions.append(KeyboardSuggestion(displayTitle: cased, replacementText: cased))
            }
        }

        // 4d. English contractions colliding with a genuine French word (e.g. "dont")
        // Auto ONLY if P(en) >= 0.65; otherwise suggestion when P(en) >= 0.25
        if let enCollidingFR = BilingualFastCorrections.englishCollidingFrench[lower] {
            let cased = Self.matchEnglishContractionCasing(of: enCollidingFR, to: word)
            if probs.english >= 0.65 {
                return AutoCorrectionDecision(autoCorrection: cased, replaceCount: nil, extraSuggestions: [])
            } else if probs.english >= 0.25 {
                extraSuggestions.append(KeyboardSuggestion(displayTitle: cased, replacementText: cased))
            }
        }

        // 4e. English self-colliding words (wont, were, well, its, id, ill, hes, lets)
        // Suggestion only, except ultra-high-confidence EN bigram ("I wont" / "they wont" -> "won't")
        if let enSelf = BilingualFastCorrections.englishSelfColliding[lower] {
            let cased = Self.matchEnglishContractionCasing(of: enSelf, to: word)
            if lower == "wont",
               probs.english >= 0.70,
               let prev = previousWord?.lowercased(),
               Self.englishPronounSubjects.contains(prev) {
                return AutoCorrectionDecision(autoCorrection: cased, replaceCount: nil, extraSuggestions: [])
            } else if probs.english >= 0.40 {
                extraSuggestions.append(KeyboardSuggestion(displayTitle: cased, replacementText: cased))
            }
        }

        // Ambiguous accent restoration (close frequencies, no contextual rule or fast-correction settled it):
        // propose forms in the bar without forcing auto-correction in step 7.
        if !accentSuggestions.isEmpty {
            return AutoCorrectionDecision(autoCorrection: nil, replaceCount: nil, extraSuggestions: accentSuggestions)
        }

        // 4f. Contextual French elision without apostrophe ("tu mas" -> "m'as", "qu'il ma" -> "m'a", "tu mavais" -> "m'avais")
        if probs.french >= 0.70,
           let elided = contextualFrenchElision(for: word, previousWord: previousWord) {
            let cased = KeyboardLayoutEngine.matchCasing(of: elided, to: word)
            return AutoCorrectionDecision(autoCorrection: cased, replaceCount: nil, extraSuggestions: extraSuggestions)
        }

        // 5. If the typed word is valid in either FR or EN, do NOT auto-correct (P4)
        if isWordValidInAnyLanguage(word, backing: backing) {
            return AutoCorrectionDecision(autoCorrection: nil, replaceCount: nil, extraSuggestions: extraSuggestions)
        }

        // 5b. Elision typed without its apostrophe: "jarrive" -> "j'arrive", "lecole" -> "l'école".
        // Without this the spell-checker "fixes" it by dropping the clitic ("arrive"), which changes the meaning.
        if probs.french >= 0.45,
           word.count >= 5, word.count <= 18,
           word.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) }),
           let clitic = word.first.map({ String($0).lowercased() }),
           ["j", "l", "d", "n", "m", "s", "t"].contains(clitic),
           let fr = frenchDictionary {
            let rest = String(word.dropFirst())
            let restLower = rest.lowercased()
            let startsVowel = restLower.first.map { "aeiouyhàâéèêîôû".contains($0) } ?? false
            if startsVowel, rest.count >= 4 {
                var stem: String?
                if fr.zipfFrequency(of: restLower) >= 3.5 {
                    stem = rest
                } else if let restored = accentRestorationCandidate(for: restLower, previousWord: clitic + "'") {
                    stem = KeyboardLayoutEngine.matchCasing(of: restored.word, to: rest)
                }
                if let stem {
                    return AutoCorrectionDecision(
                        autoCorrection: KeyboardLayoutEngine.matchCasing(of: clitic, to: word) + "'" + stem,
                        replaceCount: nil,
                        extraSuggestions: extraSuggestions
                    )
                }
            }
        }

        // 6. French elision stem check (only when not an English contraction and P(fr) >= 0.20)
        if probs.french >= 0.20, let (prefix, stem) = KeyboardLayoutEngine.splitFrenchElision(word) {
            if knownWords[stem.lowercased()] != nil || isWordValidInAnyLanguage(stem, backing: backing) {
                return AutoCorrectionDecision(autoCorrection: nil, replaceCount: nil, extraSuggestions: extraSuggestions)
            }
            let stemPoints: [KeyboardTouchPoint?]? = {
                guard let tp = touchPoints, tp.count == word.count else { return nil }
                return Array(tp.dropFirst(prefix.count))
            }()
            let rankedStem = scoreSpellingCandidates(
                for: stem,
                layoutMode: layoutMode,
                languageProbabilities: probs,
                touchPoints: stemPoints,
                backing: backing
            )
            if let best = selectConfidentWinner(
                typedWord: stem,
                isStartOfSentence: isStartOfSentence,
                ranked: rankedStem
            ) {
                // The dictionary may already return the full elided form ("c'est-à-dire"): never double the prefix.
                let reassembled = best.word.lowercased().hasPrefix(prefix.lowercased())
                    ? KeyboardLayoutEngine.matchCasing(of: best.word, to: word)
                    : prefix + KeyboardLayoutEngine.matchCasing(of: best.word, to: stem)
                if reassembled.caseInsensitiveCompare(word) != .orderedSame {
                    return AutoCorrectionDecision(autoCorrection: reassembled, replaceCount: nil, extraSuggestions: extraSuggestions)
                }
            }
            return AutoCorrectionDecision(autoCorrection: nil, replaceCount: nil, extraSuggestions: extraSuggestions)
        }

        // 7. Full spatial + frequency + language model candidate scoring (P3 + P4)
        let ranked = scoreSpellingCandidates(
            for: word,
            layoutMode: layoutMode,
            languageProbabilities: probs,
            touchPoints: touchPoints,
            backing: backing
        )

        if let winner = selectConfidentWinner(
            typedWord: word,
            isStartOfSentence: isStartOfSentence,
            ranked: ranked,
            previousWord: previousWord
        ) {
            let cased = KeyboardLayoutEngine.matchCasing(of: winner.word, to: word)
            if cased.caseInsensitiveCompare(word) != .orderedSame {
                return AutoCorrectionDecision(autoCorrection: cased, replaceCount: nil, extraSuggestions: extraSuggestions)
            }
        }

        // Low-confidence / ambiguous: do NOT auto-apply, put top candidates in bar (neutral)
        let isMidSentenceCapitalized = !isStartOfSentence && (word.first?.isUppercase == true)
        let hasAcceptableMonoWord: Bool = {
            guard let top = ranked.first else { return false }
            if word.count <= 4 {
                return top.rawEdits <= 1 && top.spatialCost <= 1.65
            }
            return top.rawEdits <= 1 || (top.rawEdits == 2 && top.spatialCost <= 1.85)
        }()

        // 8. Compound glued-word split fallback ("ce nesgaps" -> "n'est pas", "nestpas" -> "n'est pas", "cestpas" -> "c'est pas")
        if !hasAcceptableMonoWord,
           !isMidSentenceCapitalized,
           word.count >= 5,
           word.count <= 20,
           word.allSatisfy(\.isLetter) {
            let splits = splitGluedWordCandidates(
                for: word,
                layoutMode: layoutMode,
                languageProbabilities: probs
            )
            for split in splits.prefix(2) {
                let cased = KeyboardLayoutEngine.matchCasing(of: split, to: word)
                extraSuggestions.append(KeyboardSuggestion(displayTitle: cased, replacementText: cased))
            }
        }

        for cand in ranked.prefix(2) {
            let cased = KeyboardLayoutEngine.matchCasing(of: cand.word, to: word)
            if cased.caseInsensitiveCompare(word) != .orderedSame {
                extraSuggestions.append(KeyboardSuggestion(displayTitle: cased, replacementText: cased))
            }
        }
        return AutoCorrectionDecision(autoCorrection: nil, replaceCount: nil, extraSuggestions: extraSuggestions)
    }

    // MARK: - Contextual French Elision Without Apostrophe (Bug #7) & Glued-Word Split (Bug #8)

    private static let frenchElisionSubjectContexts: Set<String> = [
        "je", "tu", "il", "elle", "on", "ça", "ca", "qui", "ne",
        "qu'il", "qu'elle", "qu'on", "nous", "vous", "ils", "elles",
    ]

    private static let frenchLElisionSubjectContexts: Set<String> = [
        "je", "tu", "il", "elle", "on", "qui", "qu'il", "qu'elle", "qu'on", "ça", "ca", "ne", "ils", "elles",
    ]

    private static let frenchElisionVerbForms: [String: String] = [
        "as": "as", "a": "a", "ai": "ai",
        "avais": "avais", "avait": "avait", "avaient": "avaient",
        "avez": "avez", "avons": "avons",
        "est": "est", "était": "était", "etait": "était",
        "en": "en", "y": "y", "ont": "ont",
        "aura": "aura", "aurait": "aurait", "aurez": "aurez",
    ]

    private static let frenchSElisionVerbForms: Set<String> = ["est", "était", "etait", "en", "y"]
    private static let frenchLElisionVerbForms: Set<String> = ["a", "as", "ai", "avais", "avait", "est", "était", "etait", "aura", "aurait"]

    private func contextualFrenchElision(for word: String, previousWord: String?) -> String? {
        guard let prev = previousWord?.lowercased().replacingOccurrences(of: "\u{2019}", with: "'"),
              Self.frenchElisionSubjectContexts.contains(prev)
        else { return nil }
        let lower = word.lowercased()
        guard lower.count >= 2, let elisionChar = lower.first else { return nil }
        let rest = String(lower.dropFirst())
        guard let normalizedVerb = Self.frenchElisionVerbForms[rest] else { return nil }

        switch elisionChar {
        case "m":
            // "je m'a/m'as/m'ai" is ungrammatical; after "je" only "m'en"/"m'y" are valid
            if prev == "je" && rest != "en" && rest != "y" { return nil }
            if prev == "nous" && rest == "avons" { return nil }
            return "m'\(normalizedVerb)"
        case "t":
            return "t'\(normalizedVerb)"
        case "s":
            // Guard against real verb forms of savoir ("savais", "savait", "savez", "savons", "saura", "saurait") and "sont"/"sa"
            guard Self.frenchSElisionVerbForms.contains(rest) else { return nil }
            return "s'\(normalizedVerb)"
        case "l":
            // Restrict l' to subject contexts and safe verb forms (never break "la" or "vous lavez")
            guard Self.frenchLElisionSubjectContexts.contains(prev),
                  Self.frenchLElisionVerbForms.contains(rest),
                  lower != "la"
            else { return nil }
            return "l'\(normalizedVerb)"
        case "n":
            return "n'\(normalizedVerb)"
        default:
            return nil
        }
    }

    private struct SplitPiece {
        let word: String
        let language: BilingualLanguage
        let zipf: Float
        let rawEdits: Int
        let spatialCost: Double
    }

    private func splitGluedWordCandidates(
        for word: String,
        layoutMode: KeyboardLayoutMode,
        languageProbabilities probs: LanguageProbabilities
    ) -> [String] {
        let lower = word.lowercased()
        let chars = Array(lower)
        guard chars.count >= 5 else { return [] }

        var candidates: [(text: String, score: Double)] = []
        let minLeftFreq2: Float = 5.0
        let minLeftFreq3: Float = 4.2

        func fastCorrectionPiece(for raw: String, allowTruncatedPrefix: Bool) -> [SplitPiece] {
            var out: [SplitPiece] = []
            if allowTruncatedPrefix && raw == "nes" && probs.french >= 0.40 {
                out.append(SplitPiece(word: "n'est", language: .french, zipf: 6.8, rawEdits: 1, spatialCost: 1.0))
            }
            if let frSafe = BilingualFastCorrections.frenchSafe[raw] {
                out.append(SplitPiece(word: frSafe, language: .french, zipf: 6.8, rawEdits: 0, spatialCost: 0.25))
            }
            if probs.french >= 0.40, let frColl = BilingualFastCorrections.frenchColliding[raw] {
                out.append(SplitPiece(word: frColl, language: .french, zipf: 6.8, rawEdits: 0, spatialCost: 0.25))
            }
            if probs.english >= 0.40 {
                if let enSafe = BilingualFastCorrections.englishSafe[raw] {
                    out.append(SplitPiece(word: enSafe, language: .english, zipf: 6.8, rawEdits: 0, spatialCost: 0.25))
                }
                if let enColl = BilingualFastCorrections.englishCollidingFrench[raw] {
                    out.append(SplitPiece(word: enColl, language: .english, zipf: 6.8, rawEdits: 0, spatialCost: 0.25))
                }
            }
            return out
        }

        func exactPieces(for raw: String, minFreq2: Float, minFreq3: Float) -> [SplitPiece] {
            var out: [SplitPiece] = []
            let minZipf = raw.count <= 2 ? minFreq2 : minFreq3
            for lang in BilingualLanguage.allCases {
                guard let dict = dictionary(for: lang) else { continue }
                if let exact = dict.exactEntry(for: raw), exact.zipf >= minZipf {
                    out.append(SplitPiece(word: exact.word, language: lang, zipf: exact.zipf, rawEdits: 0, spatialCost: 0.0))
                } else if raw.count >= 3,
                          let folded = dict.foldedMatches(for: raw).first,
                          folded.zipf >= max(minZipf, 4.5) {
                    out.append(SplitPiece(word: folded.word, language: lang, zipf: folded.zipf, rawEdits: 0, spatialCost: 0.22))
                }
            }
            return out
        }

        for splitIdx in 2..<(chars.count - 1) {
            let leftRaw = String(chars[0..<splitIdx])
            let rightRaw = String(chars[splitIdx..<chars.count])

            var leftPieces = fastCorrectionPiece(for: leftRaw, allowTruncatedPrefix: true)
            leftPieces.append(contentsOf: exactPieces(for: leftRaw, minFreq2: minLeftFreq2, minFreq3: minLeftFreq3))
            guard !leftPieces.isEmpty else { continue }

            var rightPieces = fastCorrectionPiece(for: rightRaw, allowTruncatedPrefix: false)
            rightPieces.append(contentsOf: exactPieces(for: rightRaw, minFreq2: 5.0, minFreq3: 4.2))

            // Fuzzy right-hand word match against high-frequency words (e.g. "gaps" -> "pas")
            if rightRaw.count >= 3 {
                let maxEdits = rightRaw.count <= 3 ? 1 : 2
                for lang in BilingualLanguage.allCases {
                    guard let dict = dictionary(for: lang) else { continue }
                    for entry in dict.symSpellCandidates(for: rightRaw, maxDistance: maxEdits, maxCandidates: 12) {
                        guard entry.zipf >= 4.8, entry.word != rightRaw else { continue }
                        let metrics = SpatialKeyboardModel.distance(typed: rightRaw, candidate: entry.word, layout: layoutMode)
                        guard metrics.rawEdits <= maxEdits, metrics.spatialCost <= 2.45 else { continue }
                        rightPieces.append(SplitPiece(
                            word: entry.word,
                            language: lang,
                            zipf: entry.zipf,
                            rawEdits: metrics.rawEdits,
                            spatialCost: metrics.spatialCost
                        ))
                    }
                }
            }

            // 3-word exact compound fallback (e.g. "jenesais" -> "je ne sais") when left is high-frequency exact
            if rightRaw.count >= 4,
               leftPieces.contains(where: { $0.rawEdits == 0 && $0.zipf >= 5.5 }) {
                let rChars = Array(rightRaw)
                for midIdx in 2..<(rChars.count - 1) {
                    let midRaw = String(rChars[0..<midIdx])
                    let tailRaw = String(rChars[midIdx..<rChars.count])
                    let mids = fastCorrectionPiece(for: midRaw, allowTruncatedPrefix: false)
                        + exactPieces(for: midRaw, minFreq2: 5.0, minFreq3: 5.0)
                    guard !mids.isEmpty else { continue }
                    let tails = exactPieces(for: tailRaw, minFreq2: 5.0, minFreq3: 5.0)
                    guard !tails.isEmpty else { continue }
                    for m in mids where m.rawEdits == 0 {
                        for t in tails where t.language == m.language && t.rawEdits == 0 {
                            rightPieces.append(SplitPiece(
                                word: "\(m.word) \(t.word)",
                                language: m.language,
                                zipf: min(m.zipf, t.zipf),
                                rawEdits: 0,
                                spatialCost: 0.35
                            ))
                        }
                    }
                }
            }

            for left in leftPieces {
                for right in rightPieces where right.language == left.language {
                    guard left.rawEdits + right.rawEdits <= 3 else { continue }
                    let negLogFreqLeft = (9.0 - Double(left.zipf)) * 2.302585092994046
                    let negLogFreqRight = (9.0 - Double(right.zipf)) * 2.302585092994046
                    let negLogLang = probs.negativeLogProbability(for: left.language)
                    let score = left.spatialCost
                        + right.spatialCost
                        + 0.35
                        + Self.lambdaFrequency * (negLogFreqLeft + negLogFreqRight)
                        + Self.lambdaLanguage * negLogLang
                    candidates.append(("\(left.word) \(right.word)", score))
                }
            }
        }

        var seen = Set<String>()
        return candidates
            .sorted { $0.score < $1.score }
            .compactMap { cand -> String? in
                let key = cand.text.lowercased()
                guard seen.insert(key).inserted else { return nil }
                return cand.text
            }
    }

    // MARK: - Spatial + Language + Frequency Scoring (P3)

    private struct ScoredCandidate {
        let word: String
        let language: BilingualLanguage
        let score: Double
        let spatialCost: Double
        let rawEdits: Int
        let isAccentOrApostropheOnly: Bool
        let zipf: Float
    }

    private struct SpellingMemo {
        let word: String
        let layoutMode: KeyboardLayoutMode
        let probs: LanguageProbabilities
        let touchPoints: [KeyboardTouchPoint?]?
        let result: [ScoredCandidate]
    }

    private func scoreSpellingCandidates(
        for word: String,
        layoutMode: KeyboardLayoutMode,
        languageProbabilities probs: LanguageProbabilities,
        touchPoints: [KeyboardTouchPoint?]?,
        backing: (any SpellCheckerBacking)?
    ) -> [ScoredCandidate] {
        if let memo = spellingMemo,
           memo.word == word,
           memo.layoutMode == layoutMode,
           memo.probs == probs,
           memo.touchPoints == touchPoints {
            return memo.result
        }
        let result = computeSpellingCandidates(
            for: word,
            layoutMode: layoutMode,
            languageProbabilities: probs,
            touchPoints: touchPoints,
            backing: backing
        )
        spellingMemo = SpellingMemo(
            word: word,
            layoutMode: layoutMode,
            probs: probs,
            touchPoints: touchPoints,
            result: result
        )
        return result
    }

    private func computeSpellingCandidates(
        for word: String,
        layoutMode: KeyboardLayoutMode,
        languageProbabilities probs: LanguageProbabilities,
        touchPoints: [KeyboardTouchPoint?]?,
        backing: (any SpellCheckerBacking)?
    ) -> [ScoredCandidate] {
        spellingScoringCount += 1
        let lower = word.lowercased()
        let maxEditCap = word.count <= 4 ? 1 : 2

        // Gather candidates from both languages: SymSpell mmap dictionaries + platform UITextChecker guesses
        var bestByWord: [String: ScoredCandidate] = [:]
        bestByWord.reserveCapacity(24)

        func consider(_ candidateWord: String, language: BilingualLanguage, knownZipf: Float?) {
            let candLower = candidateWord.lowercased()
            guard candLower != lower, !candLower.isEmpty else { return }
            // Quick length-difference filter
            if abs(candLower.count - lower.count) > maxEditCap + 1 { return }

            let metrics = SpatialKeyboardModel.distance(
                typed: lower,
                candidate: candLower,
                layout: layoutMode,
                touchPoints: touchPoints
            )
            guard metrics.rawEdits <= maxEditCap else { return }

            let dictZipf = knownZipf ?? dictionary(for: language)?.zipfFrequency(of: candLower) ?? 0
            let effectiveZipf: Float = dictZipf > 0 ? dictZipf : 2.2
            let negLogFreq = (9.0 - Double(effectiveZipf)) * 2.302585092994046
            let negLogLang = probs.negativeLogProbability(for: language)

            // Fast thumbs miss a key far more often than they hit an extra one ("demin" is "demain", not "demi").
            // A doubled letter ("bonnjour") stays a cheap slip.
            let isExtraLetter = candLower.count < lower.count
                && zip(lower, lower.dropFirst()).allSatisfy { $0 != $1 }
            let totalScore = metrics.spatialCost
                + (isExtraLetter ? Self.extraLetterPenalty : 0)
                + Self.lambdaFrequency * negLogFreq
                + Self.lambdaLanguage * negLogLang

            let scored = ScoredCandidate(
                word: candidateWord,
                language: language,
                score: totalScore,
                spatialCost: metrics.spatialCost,
                rawEdits: metrics.rawEdits,
                isAccentOrApostropheOnly: metrics.isAccentOrApostropheOnly,
                zipf: effectiveZipf
            )

            if let existing = bestByWord[candLower] {
                if scored.score < existing.score {
                    bestByWord[candLower] = scored
                }
            } else {
                bestByWord[candLower] = scored
            }
        }

        for lang in BilingualLanguage.allCases {
            // 1. SymSpell mmap frequency dictionary candidates (fast, frequency-aware, accent-folding)
            if let dict = dictionary(for: lang) {
                let symCandidates = dict.symSpellCandidates(for: lower, maxDistance: maxEditCap, maxCandidates: 20)
                for entry in symCandidates {
                    // When platform UITextChecker is available, ensure candidate is actually valid in that language
                    if let backing, !backingIsValidWord(entry.word, language: lang, backing: backing) {
                        continue
                    }
                    consider(entry.word, language: lang, knownZipf: entry.zipf)
                }
            }

            // 2. Platform UITextChecker guesses (captures inflections/compounds beyond 55k dict)
            if let backing {
                for guess in backing.guesses(for: word, language: lang).prefix(6) {
                    consider(guess, language: lang, knownZipf: nil)
                }
            }
        }

        return bestByWord.values.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score < rhs.score }
            return lhs.zipf > rhs.zipf
        }
    }

    private static func foldedForm(_ word: String) -> String {
        word.lowercased().folding(options: .diacriticInsensitive, locale: nil)
    }

    /// Confidence gate (P4): enforces distance caps, proper-noun protection, and best-vs-second margin.
    private func selectConfidentWinner(
        typedWord: String,
        isStartOfSentence: Bool,
        ranked: [ScoredCandidate],
        previousWord: String? = nil
    ) -> ScoredCandidate? {
        guard var best = ranked.first else { return nil }

        // Two spellings of the same letters ("fatigue" / "fatigué") are not competing words: the auxiliary before
        // them settles which one is meant, and they never block each other in the margin check below.
        let bestFolded = Self.foldedForm(best.word)
        if let prev = previousWord?.lowercased(),
           FrenchWordClasses.avoirAuxiliaries.contains(FrenchWordClasses.plain(prev))
            || FrenchWordClasses.etreAuxiliaries.contains(FrenchWordClasses.plain(prev)),
           !Self.isPastParticipleSuffix(best.word),
           let participle = ranked.prefix(4).first(where: {
               $0.language == .french && Self.isPastParticipleSuffix($0.word) && Self.foldedForm($0.word) == bestFolded
           }) {
            best = participle
        }

        // Mid-sentence capitalized words are very often proper nouns / brand names (e.g. "Ministral", "SideStore").
        // Only auto-correct them if it's purely a missing accent/apostrophe (e.g. "Francais" -> "Français").
        let isMidSentenceCapitalized = !isStartOfSentence && (typedWord.first?.isUppercase == true)
        if isMidSentenceCapitalized && !best.isAccentOrApostropheOnly {
            return nil
        }

        // Spatial & raw edit distance caps (P4)
        if typedWord.count <= 4 {
            guard best.rawEdits <= 1 && best.spatialCost <= 1.65 else { return nil }
        } else {
            guard best.rawEdits <= 2 && best.spatialCost <= 2.45 else { return nil }
        }

        // Reject corrections to very rare/obscure words unless accent-only
        if !best.isAccentOrApostropheOnly && best.zipf < 2.8 {
            return nil
        }

        // Margin check between #1 and #2 distinct candidates (P4)
        if let second = ranked.first(where: { Self.foldedForm($0.word) != bestFolded }) {
            let margin = second.score - ranked[0].score
            // Allow tight margin ONLY when best is accent/apostrophe-only (e.g. "desole" -> "désolé" vs "désolée")
            if !best.isAccentOrApostropheOnly && margin < Self.confidenceMargin {
                return nil
            }
        }

        return best
    }

    // MARK: - Merged Bilingual Completions (P1 + P3)

    private func rankedCompletionsAndAlternatives(
        for word: String,
        layoutMode: KeyboardLayoutMode,
        languageProbabilities probs: LanguageProbabilities,
        touchPoints: [KeyboardTouchPoint?]?,
        backing: (any SpellCheckerBacking)?
    ) -> [String] {
        let (prefix, stem) = (probs.french >= 0.20 ? KeyboardLayoutEngine.splitFrenchElision(word) : nil) ?? ("", word)
        let stemLower = stem.lowercased()
        let foldedStem = CompactFrequencyDictionary.foldASCIIBytes(stemLower)

        var bestCompletionScore: [String: (display: String, score: Double)] = [:]

        func considerCompletion(_ rawCompletion: String, language: BilingualLanguage, knownZipf: Float?) {
            let compLower = rawCompletion.lowercased()
            guard compLower != stemLower, compLower.count > stemLower.count else { return }
            let dictZipf = knownZipf ?? dictionary(for: language)?.zipfFrequency(of: compLower) ?? 0
            let effectiveZipf: Float = dictZipf > 0 ? dictZipf : 2.3
            let negLogFreq = (9.0 - Double(effectiveZipf)) * 2.302585092994046
            let negLogLang = probs.negativeLogProbability(for: language)

            // Penalize fuzzy completions that don't actually match the typed folded prefix
            let foldedComp = CompactFrequencyDictionary.foldASCIIBytes(compLower)
            let isStrictPrefix = foldedComp.starts(with: foldedStem)
            let prefixPenalty = isStrictPrefix ? 0.0 : 1.15

            // Small preference for slightly shorter common completions over obscure long derivations
            let lengthPenalty = Double(max(0, compLower.count - stemLower.count - 4)) * 0.04

            let score = Self.lambdaFrequency * negLogFreq
                + Self.lambdaLanguage * negLogLang
                + prefixPenalty
                + lengthPenalty

            let display = prefix + KeyboardLayoutEngine.matchCasing(of: rawCompletion, to: stem)
            let key = display.lowercased()
            if let existing = bestCompletionScore[key] {
                if score < existing.score {
                    bestCompletionScore[key] = (display, score)
                }
            } else {
                bestCompletionScore[key] = (display, score)
            }
        }

        if stemLower.count >= 2 {
            for lang in BilingualLanguage.allCases {
                // 1. Frequency-sorted completions from our mmap dictionary (solves UITextChecker alphabetical bug!)
                if let dict = dictionary(for: lang) {
                    for entry in dict.completions(forPrefix: stemLower, limit: 6) {
                        considerCompletion(entry.word, language: lang, knownZipf: entry.zipf)
                    }
                }
                // 2. Platform UITextChecker completions (re-scored by frequency + P(lang))
                if let backing {
                    for comp in backing.completions(for: stem, language: lang).prefix(6) {
                        considerCompletion(comp, language: lang, knownZipf: nil)
                    }
                }
            }
        }

        var sorted = bestCompletionScore.values
            .sorted { $0.score < $1.score }
            .prefix(5)
            .map(\.display)

        // If few completions exist (likely a typo), append top spelling guesses across both languages
        if sorted.count < 3 {
            let guesses = scoreSpellingCandidates(
                for: stem,
                layoutMode: layoutMode,
                languageProbabilities: probs,
                touchPoints: touchPoints,
                backing: backing
            )
            for guess in guesses.prefix(4) {
                let display = prefix + KeyboardLayoutEngine.matchCasing(of: guess.word, to: stem)
                if !sorted.contains(where: { $0.caseInsensitiveCompare(display) == .orderedSame }) {
                    sorted.append(display)
                }
            }
        }

        return sorted
    }

    // MARK: - French Accented Homographs & Single-Letter Words (P5)

    private static let frenchVerbSubjects: Set<String> = [
        "il", "elle", "on", "qui", "ça", "ca", "ceci", "cela", "personne", "quelqu'un", "chacun", "tout",
    ]

    /// Curated conjugated verb forms (never subject pronouns/nouns) after which `a` / `a la`
    /// is unambiguously the preposition `à` / `à la`.
    static let frenchVerbFormsBeforeA: Set<String> = [
        "vais", "vas", "va", "allons", "allez", "vont",
        "aller", "allé", "allée", "allés", "allées",
        "pense", "penses", "pensez", "pensent", "pensé",
        "arrive", "arrives", "arrivez", "arrivent", "arrivé",
        "commence", "commences", "commencez", "commencent", "commencé",
        "reste", "restes", "restent",
        "habite", "habites", "habitent",
        "travaille", "travailles", "travaillent",
        "suis", "es", "sommes", "êtes", "etes", "est", "sont",
        "viens", "vient", "venons", "venez", "viennent",
        "retourne", "retournes", "retournent",
        "parle", "parles", "parlent",
        "compte", "comptes", "comptent",
        "joue", "joues", "jouent",
        "mange", "manges", "mangent",
        "bois", "boit", "boivent",
        "cours", "court", "courent",
        "marche", "marches", "marchent",
        "monte", "montes", "montent",
        "descend", "descends", "descendent",
        "commande", "commandes", "commandent",
        "demande", "demandes", "demandent",
        "cherche", "cherches", "cherchent",
        "trouve", "trouves", "trouvent",
        "appelle", "appelles", "appellent",
        "achete", "achetes", "achetent",
        "prends", "prend", "prennent",
        "mets", "met", "mettent",
        "fais", "fait", "font",
        "dis", "dit", "disent",
        "c'est", "c’est",
    ]

    private static let standaloneBeforeBienSur: Set<String> = [
        "oui", "non", "mais", "bon", "ben", "bah", "ah", "oh", "eh", "c'est",
    ]

    private static let frenchDeterminers: Set<String> = [
        "le", "la", "les", "un", "une", "des", "du", "de",
        "mon", "ma", "mes", "ton", "ta", "tes", "son", "sa", "ses",
        "ce", "cet", "cette", "ces", "notre", "nos", "votre", "vos",
        "leur", "leurs", "au", "aux", "chaque", "plusieurs", "quelques",
    ]

    /// Last word in the context before `previousWord` (e.g. `"vais"` for `"je vais a la"` with current `"la"`).
    private static func wordBeforePrevious(
        in contextBeforeInput: String?,
        currentWord: String,
        previousWord: String
    ) -> String? {
        guard let raw = contextBeforeInput, !raw.isEmpty else { return nil }
        var trimmed = raw.count > 160 ? String(raw.suffix(160)) : raw
        if trimmed.hasSuffix(currentWord) {
            trimmed.removeLast(currentWord.count)
        }
        while let last = trimmed.last, last == " " || last == "\t" {
            trimmed.removeLast()
        }
        guard trimmed.hasSuffix(previousWord) else { return nil }
        trimmed.removeLast(previousWord.count)
        return LanguageContextModel.previousWord(from: trimmed, currentWord: nil)
    }

    private static func normalizedWord(_ word: String?) -> String? {
        word?.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
    }
    private static let englishPronounSubjects: Set<String> = [
        "i", "you", "he", "she", "it", "we", "they", "that", "this", "who",
    ]
    private static let ouInterrogativeFollowers: Set<String> = [
        "est", "sont", "es", "êtes", "etes", "va", "vas", "allez", "allons", "vont",
        "tu", "il", "elle", "on", "nous", "vous", "ils", "elles", "se", "trouver",
    ]

    private func evaluateHomographAndSingleLetter(
        word: String,
        previousWord: String?,
        contextBeforeInput: String?,
        isStartOfSentence: Bool,
        languageProbabilities probs: LanguageProbabilities,
        fieldTraits: KeyboardFieldTraits,
        ignoredWords: Set<String>
    ) -> CorrectionResult? {
        let lower = word.lowercased()
        let prevLower = Self.normalizedWord(previousWord)

        // 1. Single-letter "i" -> "I" in English context (P2 + P5)
        if lower == "i" {
            if word == "i",
               !fieldTraits.shouldSuppressAutoCorrection,
               !ignoredWords.contains("i"),
               probs.english >= 0.50 {
                let bar = KeyboardLayoutEngine.buildSuggestionBar(
                    typedWord: word,
                    autoCorrection: "I",
                    alternatives: [],
                    ignoredWords: ignoredWords
                )
                return CorrectionResult(bar: bar, autoCorrection: "I", languageProbabilities: probs)
            }
            return CorrectionResult(bar: [], autoCorrection: nil, languageProbabilities: probs)
        }

        // 2. Single-letter "a" in French: never auto-correct after verb subject ("il a"); offer "à" as neutral suggestion.
        // After a curated conjugated non-subject verb ("je vais a"), auto-correct to "à".
        if lower == "a" {
            if probs.french >= 0.50 {
                if let prevLower, Self.frenchVerbSubjects.contains(prevLower) {
                    // "[il] a" -> definitely verb avoir, leave untouched
                    return CorrectionResult(bar: [], autoCorrection: nil, languageProbabilities: probs)
                }
                let accented = word == "A" ? "À" : "à"
                if let prevLower,
                   Self.frenchVerbFormsBeforeA.contains(prevLower),
                   !fieldTraits.shouldSuppressAutoCorrection,
                   !ignoredWords.contains("a") {
                    let bar = KeyboardLayoutEngine.buildSuggestionBar(
                        typedWord: word,
                        autoCorrection: accented,
                        alternatives: [],
                        ignoredWords: ignoredWords
                    )
                    return CorrectionResult(bar: bar, autoCorrection: accented, languageProbabilities: probs)
                }
                let suggestion = KeyboardSuggestion(displayTitle: accented, replacementText: accented)
                return CorrectionResult(bar: [suggestion], autoCorrection: nil, languageProbabilities: probs)
            }
            return CorrectionResult(bar: [], autoCorrection: nil, languageProbabilities: probs)
        }

        guard probs.french >= 0.50 else { return nil }

        // `des` -> suggest "dès" (suggestion only: "il a des amis" stays untouched)
        if lower == "des" && !ignoredWords.contains("des") {
            let cased = KeyboardLayoutEngine.matchCasing(of: "dès", to: word)
            let suggestion = KeyboardSuggestion(displayTitle: cased, replacementText: cased)
            return CorrectionResult(bar: [suggestion], autoCorrection: nil, languageProbabilities: probs)
        }

        // 3. Contextual French bigrams (P5)
        if let prev = previousWord, let prevLower {
            // `ou est`, `ou sont`, `ou es`, `ou va`, ... -> suggestion "où <word>"
            if prevLower == "ou" && Self.ouInterrogativeFollowers.contains(lower) {
                let prevAccented = prev.first?.isUppercase == true ? "Où" : "où"
                let replacement = "\(prevAccented) \(word)"
                let replaceCount = prev.count + 1 + word.count
                let suggestion = KeyboardSuggestion(
                    displayTitle: replacement,
                    replacementText: replacement,
                    isKeepOriginal: false,
                    isAutoCorrection: false,
                    replaceCharacterCount: replaceCount
                )
                return CorrectionResult(bar: [suggestion], autoCorrection: nil, languageProbabilities: probs)
            }

            // `par ou` -> "où" (high confidence when P(fr) >= 0.65)
            if prevLower == "par" && lower == "ou" {
                let accented = KeyboardLayoutEngine.matchCasing(of: "où", to: word)
                if !fieldTraits.shouldSuppressAutoCorrection && !ignoredWords.contains("ou") && probs.french >= 0.65 {
                    let bar = KeyboardLayoutEngine.buildSuggestionBar(
                        typedWord: word,
                        autoCorrection: accented,
                        alternatives: [],
                        ignoredWords: ignoredWords
                    )
                    return CorrectionResult(bar: bar, autoCorrection: accented, languageProbabilities: probs)
                } else {
                    let suggestion = KeyboardSuggestion(displayTitle: accented, replacementText: accented)
                    return CorrectionResult(bar: [suggestion], autoCorrection: nil, languageProbabilities: probs)
                }
            }

            // `bien sur` -> "sûr" (high confidence when P(fr) >= 0.65).
            // Keep a suggestion only when `bien sur` is part of a longer phrase whose next word
            // can be a determiner/noun ("bien sur mon mur"), or when the preceding word is not a
            // standalone answer marker ("oui bien sur" still auto-corrects).
            if prevLower == "bien" && lower == "sur" {
                let accented = KeyboardLayoutEngine.matchCasing(of: "sûr", to: word)
                let beforeBien = Self.normalizedWord(
                    Self.wordBeforePrevious(in: contextBeforeInput, currentWord: word, previousWord: prev)
                )
                let standaloneContext = beforeBien == nil || Self.standaloneBeforeBienSur.contains(beforeBien ?? "")
                if standaloneContext,
                   !fieldTraits.shouldSuppressAutoCorrection && !ignoredWords.contains("sur") && probs.french >= 0.65 {
                    let bar = KeyboardLayoutEngine.buildSuggestionBar(
                        typedWord: word,
                        autoCorrection: accented,
                        alternatives: [],
                        ignoredWords: ignoredWords
                    )
                    return CorrectionResult(bar: bar, autoCorrection: accented, languageProbabilities: probs)
                } else {
                    let suggestion = KeyboardSuggestion(displayTitle: accented, replacementText: accented)
                    return CorrectionResult(bar: [suggestion], autoCorrection: nil, languageProbabilities: probs)
                }
            }

            // `la bas` -> "là-bas" (high confidence when P(fr) >= 0.65)
            if prevLower == "la" && lower == "bas" {
                let replacement = prev.first?.isUppercase == true ? "Là-bas" : "là-bas"
                let replaceCount = prev.count + 1 + word.count
                if !fieldTraits.shouldSuppressAutoCorrection && !ignoredWords.contains("la bas") && probs.french >= 0.65 {
                    let keep = KeyboardSuggestion(
                        displayTitle: "\u{201C}\(prev) \(word)\u{201D}",
                        replacementText: "\(prev) \(word)",
                        isKeepOriginal: true,
                        isAutoCorrection: false,
                        replaceCharacterCount: replaceCount
                    )
                    let auto = KeyboardSuggestion(
                        displayTitle: replacement,
                        replacementText: replacement,
                        isKeepOriginal: false,
                        isAutoCorrection: true,
                        replaceCharacterCount: replaceCount
                    )
                    return CorrectionResult(
                        bar: [keep, auto],
                        autoCorrection: replacement,
                        autoCorrectionReplaceCount: replaceCount,
                        languageProbabilities: probs
                    )
                } else {
                    let suggestion = KeyboardSuggestion(
                        displayTitle: replacement,
                        replacementText: replacement,
                        replaceCharacterCount: replaceCount
                    )
                    return CorrectionResult(bar: [suggestion], autoCorrection: nil, languageProbabilities: probs)
                }
            }

            // `a la` -> auto "à la" only after a curated conjugated non-subject verb
            // ("je vais a la"); otherwise neutral suggestion (NEVER auto because "il a la clé").
            if prevLower == "a" && lower == "la" {
                let prevAccented = prev.first?.isUppercase == true ? "À" : "à"
                let replacement = "\(prevAccented) \(word)"
                let replaceCount = prev.count + 1 + word.count
                let beforeA = Self.normalizedWord(
                    Self.wordBeforePrevious(in: contextBeforeInput, currentWord: word, previousWord: prev)
                )
                if let beforeA,
                   Self.frenchVerbFormsBeforeA.contains(beforeA),
                   !fieldTraits.shouldSuppressAutoCorrection,
                   !ignoredWords.contains("a la") {
                    let keep = KeyboardSuggestion(
                        displayTitle: "\u{201C}\(prev) \(word)\u{201D}",
                        replacementText: "\(prev) \(word)",
                        isKeepOriginal: true,
                        isAutoCorrection: false,
                        replaceCharacterCount: replaceCount
                    )
                    let auto = KeyboardSuggestion(
                        displayTitle: replacement,
                        replacementText: replacement,
                        isKeepOriginal: false,
                        isAutoCorrection: true,
                        replaceCharacterCount: replaceCount
                    )
                    return CorrectionResult(
                        bar: [keep, auto],
                        autoCorrection: replacement,
                        autoCorrectionReplaceCount: replaceCount,
                        languageProbabilities: probs
                    )
                }
                let suggestion = KeyboardSuggestion(
                    displayTitle: replacement,
                    replacementText: replacement,
                    replaceCharacterCount: replaceCount
                )
                return CorrectionResult(bar: [suggestion], autoCorrection: nil, languageProbabilities: probs)
            }
        }

        // 4. Ambiguous standalone French homographs -> show accented variant in suggestion bar without auto-applying
        let standaloneHomographs: [String: String] = [
            "ou": "où",
            "la": "là",
            "du": "dû",
            "sur": "sûr",
            "mur": "mûr",
        ]
        if let accented = standaloneHomographs[lower], probs.french >= 0.55 {
            let cased = KeyboardLayoutEngine.matchCasing(of: accented, to: word)
            var bar = [KeyboardSuggestion(displayTitle: cased, replacementText: cased)]
            if lower == "la",
               probs.french >= 0.70,
               let prevNormalized = prevLower?.replacingOccurrences(of: "\u{2019}", with: "'"),
               Self.frenchElisionSubjectContexts.contains(prevNormalized),
               prevNormalized != "je", prevNormalized != "tu", prevNormalized != "nous", prevNormalized != "vous", prevNormalized != "ils", prevNormalized != "elles" {
                let elided = KeyboardLayoutEngine.matchCasing(of: "l'a", to: word)
                bar.append(KeyboardSuggestion(displayTitle: elided, replacementText: elided))
            }
            return CorrectionResult(bar: bar, autoCorrection: nil, languageProbabilities: probs)
        }

        return nil
    }

    // MARK: - Next-Word Predictions After Space, Punctuation, or Empty Field (P7 + K6.5)

    private static let frenchSeedBigrams: [String: [String]] = [
        "je": ["suis", "pense", "vais"],
        "tu": ["as", "es", "peux"],
        "il": ["est", "faut", "y"],
        "elle": ["est", "a", "va"],
        "on": ["se", "va", "est"],
        "nous": ["sommes", "avons", "allons"],
        "vous": ["êtes", "avez", "pouvez"],
        "ils": ["sont", "ont", "vont"],
        "elles": ["sont", "ont", "vont"],
        "c'est": ["pas", "bon", "vrai"],
        "c’est": ["pas", "bon", "vrai"],
        "n'est": ["pas", "plus", "rien"],
        "n’est": ["pas", "plus", "rien"],
        "j'ai": ["pas", "fait", "vu"],
        "j’ai": ["pas", "fait", "vu"],
        "qu'il": ["est", "faut", "va"],
        "qu’il": ["est", "faut", "va"],
        "qu'on": ["se", "va", "puisse"],
        "qu’on": ["se", "va", "puisse"],
        "pas": ["de", "mal", "trop"],
        "de": ["la", "ne", "faire"],
        "du": ["coup", "temps", "monde"],
        "des": ["gens", "choses", "questions"],
        "pour": ["le", "la", "moi"],
        "dans": ["le", "la", "un"],
        "avec": ["le", "la", "un"],
        "sans": ["doute", "problème", "souci"],
        "sur": ["le", "la", "un"],
        "par": ["exemple", "contre", "rapport"],
        "mais": ["je", "c'est", "bon"],
        "et": ["je", "tu", "on"],
        "ou": ["bien", "pas", "alors"],
        "si": ["tu", "je", "on"],
        "que": ["je", "tu", "c'est"],
        "qui": ["est", "a", "va"],
        "est": ["ce", "pas", "bien"],
        "suis": ["pas", "là", "en"],
        "vais": ["bien", "faire", "voir"],
        "faut": ["que", "pas", "faire"],
        "peut": ["être", "faire", "pas"],
        "tout": ["le", "va", "est"],
        "très": ["bien", "bon", "vite"],
        "trop": ["bien", "bon", "tard"],
        "plus": ["tard", "vite", "de"],
        "bonjour": ["à", "comment", "je"],
        "merci": ["beaucoup", "pour", "bien"],
        "salut": ["ça", "tu", "comment"],
        "ça": ["va", "marche", "me"],
        "bien": ["sûr", "fait", "merci"],
        "à": ["demain", "plus", "bientôt"],
        "bonne": ["journée", "soirée", "nuit"],
        "bon": ["courage", "week-end", "jour"],
    ]

    private static let englishSeedBigrams: [String: [String]] = [
        "i": ["think", "have", "am"],
        "i'm": ["going", "not", "sure"],
        "i’m": ["going", "not", "sure"],
        "i've": ["been", "got", "done"],
        "i’ve": ["been", "got", "done"],
        "you": ["can", "are", "know"],
        "we": ["need", "can", "should"],
        "they": ["are", "have", "will"],
        "he": ["is", "was", "has"],
        "she": ["is", "was", "has"],
        "it": ["is", "was", "will"],
        "it's": ["not", "a", "going"],
        "it’s": ["not", "a", "going"],
        "this": ["is", "was", "will"],
        "that": ["is", "was", "would"],
        "there": ["is", "are", "was"],
        "to": ["be", "do", "see"],
        "in": ["the", "a", "my"],
        "for": ["the", "you", "me"],
        "on": ["the", "my", "this"],
        "of": ["the", "course", "my"],
        "at": ["the", "all", "least"],
        "with": ["the", "you", "my"],
        "from": ["the", "my", "here"],
        "and": ["I", "the", "we"],
        "but": ["I", "it", "we"],
        "if": ["you", "we", "it"],
        "so": ["we", "I", "it"],
        "do": ["you", "not", "it"],
        "don't": ["know", "think", "worry"],
        "don’t": ["know", "think", "worry"],
        "can": ["you", "we", "do"],
        "can't": ["wait", "believe", "do"],
        "would": ["be", "like", "you"],
        "should": ["be", "we", "have"],
        "could": ["be", "you", "we"],
        "will": ["be", "do", "have"],
        "need": ["to", "a", "the"],
        "want": ["to", "a", "it"],
        "going": ["to", "back", "out"],
        "let": ["me", "us", "you"],
        "make": ["sure", "it", "a"],
        "thank": ["you", "god", "goodness"],
        "thanks": ["for", "a", "so"],
        "see": ["you", "if", "what"],
        "good": ["morning", "idea", "point"],
    ]

    private static let frenchSentenceStarters = ["Je", "Le", "Bonjour"]
    private static let englishSentenceStarters = ["I", "The", "We"]

    private func computeNextWordPredictions(
        contextBeforeInput: String?,
        languageProbabilities probs: LanguageProbabilities,
        vocabularyStore: KeyboardVocabularyStore?
    ) -> [KeyboardSuggestion] {
        let ctx = contextBeforeInput ?? ""

        // 1. Empty field or fresh sentence start (after `. `, `! `, `? `, or `\n`): offer sentence starters (K6.5)
        let trimmedTrailing = ctx.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        if trimmedTrailing.isEmpty ||
            ctx.hasSuffix("\n") ||
            ((ctx.hasSuffix(" ") || ctx.hasSuffix("\t")) &&
             (trimmedTrailing.hasSuffix(".") || trimmedTrailing.hasSuffix("!") || trimmedTrailing.hasSuffix("?"))) {
            let starters = probs.dominant == .french ? Self.frenchSentenceStarters : Self.englishSentenceStarters
            return starters.map { word in
                KeyboardSuggestion(
                    displayTitle: word,
                    replacementText: word,
                    isKeepOriginal: false,
                    isAutoCorrection: false,
                    replaceCharacterCount: 0
                )
            }
        }

        guard ctx.hasSuffix(" ") || ctx.hasSuffix("\t") else {
            return []
        }

        // 2. Comma / semicolon clause continuation
        if trimmedTrailing.hasSuffix(",") || trimmedTrailing.hasSuffix(";") {
            let clauseWords = probs.dominant == .french ? ["et", "mais", "je"] : ["and", "but", "I"]
            return clauseWords.map { word in
                KeyboardSuggestion(
                    displayTitle: word,
                    replacementText: word,
                    isKeepOriginal: false,
                    isAutoCorrection: false,
                    replaceCharacterCount: 0
                )
            }
        }

        guard let prev = LanguageContextModel.previousWord(from: ctx, currentWord: nil) else {
            return []
        }
        let prevLower = prev.lowercased()
        var candidates: [String] = []

        // 3. User's own learned bigrams first (personal style!)
        if let store = vocabularyStore {
            candidates.append(contentsOf: store.nextWordPredictions(after: prevLower, limit: 2))
        }

        // 4. Built-in FR/EN seed bigrams ordered by current language probability
        let primaryTable = probs.dominant == .french ? Self.frenchSeedBigrams : Self.englishSeedBigrams
        let secondaryTable = probs.dominant == .french ? Self.englishSeedBigrams : Self.frenchSeedBigrams

        if let primary = primaryTable[prevLower] {
            candidates.append(contentsOf: primary)
        }
        if candidates.count < 3, let secondary = secondaryTable[prevLower] {
            candidates.append(contentsOf: secondary)
        }

        var seen = Set<String>()
        var slots: [KeyboardSuggestion] = []
        for word in candidates {
            let key = word.lowercased()
            guard seen.insert(key).inserted else { continue }
            slots.append(
                KeyboardSuggestion(
                    displayTitle: word,
                    replacementText: word,
                    isKeepOriginal: false,
                    isAutoCorrection: false,
                    replaceCharacterCount: 0
                )
            )
            if slots.count >= 3 { break }
        }
        return slots
    }

    // MARK: - Helpers

    private func storeInCache(key: String, result: CorrectionResult) {
        if cache.count > 160 {
            cache.removeAll(keepingCapacity: true)
        }
        cache[key] = result
    }

    private static func isWordAtStartOfSentence(contextBeforeInput: String?, currentWord: String) -> Bool {
        guard let context = contextBeforeInput, context.count > currentWord.count else {
            return true
        }
        let prefix = String(context.dropLast(currentWord.count))
        return KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: prefix)
    }

    private static func matchEnglishContractionCasing(of replacement: String, to typed: String) -> String {
        // Keep capital "I" in "I'm", "I've", "I'd", "I'll" even when typed lowercase
        if replacement.hasPrefix("I'") || replacement == "I" {
            if typed == typed.uppercased() && typed.count > 1 {
                return replacement.uppercased()
            }
            return replacement
        }
        return KeyboardLayoutEngine.matchCasing(of: replacement, to: typed)
    }
}
