import Foundation

/// A correction decided one word late, once the following word is known (what Apple's keyboard does):
/// typing "il pense a" leaves `a` alone, but "il pense a toi" + space revisits `a` and fixes it to `à`.
///
/// The pass is a pure function of the text before the cursor: it never edits anything itself. The caller
/// deletes `replaceCharacterCount` characters and inserts `replacement`.
public struct DeferredCorrection: Equatable, Sendable {
    /// Number of characters before the cursor to delete (covers the revisited word through the committed word).
    public let replaceCharacterCount: Int
    /// Text that replaces those characters (same words and separators, with the corrected word(s) changed).
    public let replacement: String

    public init(replaceCharacterCount: Int, replacement: String) {
        self.replaceCharacterCount = replaceCharacterCount
        self.replacement = replacement
    }
}

extension BilingualCorrectionEngine {
    // MARK: - Tokens

    fileprivate struct DeferredToken {
        let text: String
        let plain: String
        let start: Int
        let end: Int
        var isNumber: Bool { text.first?.isNumber == true }
    }

    fileprivate enum DeferredBoundary {
        /// Beginning of the text, or a sentence terminator (`. ! ? newline`) before the first token.
        case sentence
        /// A comma, quote or similar before the first token.
        case clause
        /// More than 5 tokens back: unknown.
        case unknown
    }

    fileprivate struct DeferredWindow {
        let chars: [Character]
        /// Chronological, only separated by blanks. The last token ends at the cursor.
        let tokens: [DeferredToken]
        let boundary: DeferredBoundary
    }

    private static func isDeferredTokenCharacter(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "'" || c == "\u{2019}" || c == "-"
    }

    private static func isDeferredBlank(_ c: Character) -> Bool {
        c == " " || c == "\t" || c == "\u{00A0}" || c == "\u{202F}"
    }

    fileprivate static func deferredWindow(for context: String) -> DeferredWindow? {
        let chars = Array(context.suffix(240))
        var tokens: [DeferredToken] = []
        var boundary: DeferredBoundary = .unknown
        var end = chars.count
        while tokens.count < 5 {
            var start = end
            while start > 0, isDeferredTokenCharacter(chars[start - 1]) { start -= 1 }
            if start == end { break }
            let text = String(chars[start..<end])
            if text.contains(where: { $0.isLetter || $0.isNumber }) {
                tokens.append(DeferredToken(text: text, plain: FrenchWordClasses.plain(text), start: start, end: end))
            } else {
                break
            }
            var gap = start
            while gap > 0, isDeferredBlank(chars[gap - 1]) { gap -= 1 }
            if gap == 0 {
                boundary = .sentence
                break
            }
            if gap == start {
                // Glued to a non-letter, non-blank character such as "«" or "(".
                boundary = .clause
                break
            }
            let before = chars[gap - 1]
            if isDeferredTokenCharacter(before) {
                end = gap
                continue
            }
            boundary = (before == "." || before == "!" || before == "?" || before == "\n" || before == "\u{2026}") ? .sentence : .clause
            break
        }
        guard !tokens.isEmpty else { return nil }
        return DeferredWindow(chars: chars, tokens: tokens.reversed(), boundary: boundary)
    }

    // MARK: - Public API

    /// Revisits the word before `committedWord` (and `committedWord` itself) now that more context exists.
    ///
    /// - Parameters:
    ///   - contextBeforeInput: text before the cursor, ending with `committedWord` (the immediate auto-correction
    ///     has already been applied) and *without* the separator being typed.
    ///   - committedWord: the word the user just finished.
    ///   - suffix: the separator being typed (`" "`, `"."`, `","`, `"\n"` ...). Clause-final punctuation lets a
    ///     word that cannot end a clause (`la`, `sur` after `c'est`) be settled.
    /// - Returns: the span to replace and its replacement, or `nil` when nothing should change. Nothing is
    ///   changed in fields where auto-correction is off, for learned/ignored words, and in English context.
    public func deferredCorrection(
        contextBeforeInput: String?,
        committedWord: String,
        suffix: String = " ",
        fieldTraits: KeyboardFieldTraits = .standard,
        knownWords: [String: String] = [:],
        vocabularyStore: KeyboardVocabularyStore? = nil,
        ignoredWords: Set<String> = [],
        backing: (any SpellCheckerBacking)? = nil
    ) -> DeferredCorrection? {
        guard !fieldTraits.shouldSuppressAutoCorrection,
              !fieldTraits.shouldSuppressSuggestions,
              let context = contextBeforeInput,
              !committedWord.isEmpty,
              context.hasSuffix(committedWord),
              let window = Self.deferredWindow(for: context),
              let last = window.tokens.last,
              last.text.hasSuffix(committedWord)
        else { return nil }

        let probs = evaluateLanguageContext(
            contextBeforeInput: String(window.chars),
            excludingCurrentWord: false,
            vocabularyStore: vocabularyStore,
            backing: backing
        )
        let state = DeferredState(
            window: window,
            probs: probs,
            suffix: suffix,
            knownWords: knownWords,
            vocabularyStore: vocabularyStore,
            ignoredWords: ignoredWords,
            backing: backing
        )
        return state.isClearlyEnglish ? nil : deferredDecision(state)
    }

    // MARK: - State

    fileprivate struct DeferredState {
        let window: DeferredWindow
        let probs: LanguageProbabilities
        let suffix: String
        let knownWords: [String: String]
        let vocabularyStore: KeyboardVocabularyStore?
        let ignoredWords: Set<String>
        let backing: (any SpellCheckerBacking)?

        var tokens: [DeferredToken] { window.tokens }
        var isClearlyEnglish: Bool { probs.french < 0.35 }
        var isFrench: Bool { probs.french >= 0.55 }
        var endsClause: Bool { [".", "!", "?", "\n", "\u{2026}"].contains(suffix) }

        func token(_ index: Int) -> DeferredToken? {
            index >= 0 && index < tokens.count ? tokens[index] : nil
        }
    }

    private struct DeferredEdit {
        let tokenIndex: Int
        /// Last token replaced (merges such as "la bas" -> "là-bas" replace two tokens).
        let throughTokenIndex: Int
        let replacement: String
    }

    // MARK: - Decision

    private func deferredDecision(_ state: DeferredState) -> DeferredCorrection? {
        let lastIndex = state.tokens.count - 1
        var edits: [DeferredEdit] = []

        // 1. The committed word as a participle after an auxiliary ("il a mange" -> "mangé").
        if let fix = participleAfterAuxiliary(state, index: lastIndex) {
            edits.append(DeferredEdit(tokenIndex: lastIndex, throughTokenIndex: lastIndex, replacement: fix))
        }

        // 1b. "à cause de", "à côté de", "à propos de": the locution is settled by the `de`.
        if lastIndex >= 2, state.isFrench,
           let article = state.token(lastIndex), article.plain == "de" || article.plain == "du" || article.plain == "des" || article.plain.hasPrefix("d'"),
           let noun = state.token(lastIndex - 1), FrenchWordClasses.locutionNouns.contains(noun.plain),
           let a = state.token(lastIndex - 2), a.text == "a" || a.text == "A", isUsable(a, state),
           a.text == "a" || lastIndex == 2,
           !(state.token(lastIndex - 3).map { FrenchWordClasses.isSubjectLike($0.plain) } ?? false) {
            edits.append(DeferredEdit(
                tokenIndex: lastIndex - 2,
                throughTokenIndex: lastIndex - 2,
                replacement: KeyboardLayoutEngine.matchCasing(of: "à", to: a.text)
            ))
        }

        // 2. The word before it, using the committed word as right context. A number between them
        // ("a 9 heures") makes the earlier word the one that needs the right context.
        var pairs: [(w: Int, n: Int?)] = []
        if lastIndex >= 1 { pairs.append((lastIndex - 1, lastIndex)) }
        if lastIndex >= 2, state.tokens[lastIndex - 1].isNumber { pairs.append((lastIndex - 2, lastIndex - 1)) }
        if state.endsClause { pairs.append((lastIndex, nil)) }
        for pair in pairs where !edits.contains(where: { $0.tokenIndex <= pair.w && $0.throughTokenIndex >= pair.w }) {
            if let edit = revisitedWord(state, w: pair.w, n: pair.n) {
                edits.append(edit)
                break
            }
        }

        guard !edits.isEmpty else { return nil }
        let chars = state.window.chars
        let start = edits.map { state.tokens[$0.tokenIndex].start }.min() ?? chars.count
        var output = ""
        var cursor = start
        for edit in edits.sorted(by: { $0.tokenIndex < $1.tokenIndex }) {
            let first = state.tokens[edit.tokenIndex]
            let through = state.tokens[edit.throughTokenIndex]
            guard first.start >= cursor else { continue }
            output += String(chars[cursor..<first.start]) + edit.replacement
            cursor = through.end
        }
        output += String(chars[cursor..<chars.count])
        let original = String(chars[start..<chars.count])
        guard output != original else { return nil }
        return DeferredCorrection(replaceCharacterCount: chars.count - start, replacement: output)
    }

    private func isUsable(_ token: DeferredToken, _ state: DeferredState) -> Bool {
        let lower = token.text.lowercased()
        if state.ignoredWords.contains(lower) || state.knownWords[lower] != nil { return false }
        if state.vocabularyStore?.isKnownWord(token.text) == true { return false }
        if token.text.count >= 2 && token.text == token.text.uppercased() { return false }
        return true
    }

    private func revisitedWord(_ state: DeferredState, w: Int, n: Int?) -> DeferredEdit? {
        guard let word = state.token(w), isUsable(word, state) else { return nil }
        let isCapitalized = word.text.first?.isUppercase == true
        let atClauseStart = w == 0
        // A capitalized word in the middle of a clause is a name or a title: never touch it.
        if isCapitalized && !atClauseStart { return nil }
        if let n, let next = state.token(n), isEnglishOnly(next.text, state.backing) { return nil }

        func edit(_ replacement: String, through: Int? = nil) -> DeferredEdit {
            DeferredEdit(
                tokenIndex: w,
                throughTokenIndex: through ?? w,
                replacement: KeyboardLayoutEngine.matchCasing(of: replacement, to: word.text)
            )
        }

        if state.isFrench {
            switch word.text.lowercased() {
            case "a":
                if let n, decideA(state, w: w, n: n) { return edit("à") }
            case "ou":
                if decideOu(state, w: w, n: n) { return edit("où") }
            case "la":
                if let merged = decideLa(state, w: w, n: n) {
                    return edit(merged.text, through: merged.through)
                }
            case "du":
                if decideDu(state, w: w, n: n) { return edit("dû") }
            case "des":
                if let n, decideDes(state, w: w, n: n) { return edit("dès") }
            case "sur":
                if decideSur(state, w: w, n: n) { return edit("sûr") }
            default:
                break
            }
        }
        if let n, n > w, let better = restoredWithRicherContext(state, w: w) {
            return edit(better)
        }
        return nil
    }

    private func isEnglishOnly(_ word: String, _ backing: (any SpellCheckerBacking)?) -> Bool {
        word.count >= 2
            && isValidWord(word, in: .english, backing: backing)
            && !isValidWord(word, in: .french, backing: backing)
    }

    // MARK: - Word-class helpers

    /// The curated conjugated forms of the engine, in plain form.
    private static let frenchVerbFormsBeforeAPlain = Set(frenchVerbFormsBeforeA.map(FrenchWordClasses.plain))

    private func frenchZipf(_ word: String) -> Float {
        frenchDictionary?.zipfFrequency(of: word.lowercased()) ?? 0
    }

    /// Infinitive of a regular verb, recognised through its participle in the dictionary
    /// ("parler" -> "parlé", "partir" -> "parti", "rendre" -> "rendu"); irregular ones come from a closed list.
    private func isInfinitive(_ word: String) -> Bool {
        let plain = FrenchWordClasses.plain(word)
        if plain.contains("'") || plain.contains("-") { return false }
        if FrenchWordClasses.irregularInfinitives.contains(plain) { return true }
        guard plain.count >= 4, let fr = frenchDictionary else { return false }
        let probe: String
        let ending: String
        if plain.hasSuffix("er") {
            probe = String(plain.dropLast(2)) + "e"   // parler -> parle -> parlé
            ending = "é"
        } else if plain.hasSuffix("ir") {
            probe = String(plain.dropLast(1))         // partir -> parti
            ending = "i"
        } else if plain.hasSuffix("dre") {
            probe = String(plain.dropLast(2)) + "u"   // rendre -> rendu
            ending = "u"
        } else {
            return false
        }
        return fr.foldedMatches(for: probe).contains { $0.zipf >= 2.5 && $0.word.hasSuffix(ending) }
    }

    /// Past participle (accent-aware: `né`/`dû` are participles, `ne`/`du` are not).
    private func isPastParticiple(_ word: String) -> Bool {
        let lower = word.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        if ["né", "née", "nés", "nées", "dû", "dus", "mû"].contains(lower) { return true }
        let plain = FrenchWordClasses.plain(lower)
        if FrenchWordClasses.irregularParticiples.contains(plain) && plain != "ne" && plain != "du" { return true }
        if lower.hasSuffix("tenu") || lower.hasSuffix("venu") || lower.hasSuffix("tenue") || lower.hasSuffix("venue") { return true }
        // Regular -dre verbs: rendu / rendue(s) / rendus -> rendre.
        if lower.count >= 5, let (_, cut) = [("dues", 3), ("due", 2), ("dus", 2), ("du", 1)].first(where: { lower.hasSuffix($0.0) }),
           frenchZipf(String(lower.dropLast(cut)) + "re") >= 3.0 {
            return true
        }
        for ending in ["é", "ée", "és", "ées"] where lower.hasSuffix(ending) && lower.count >= 4 {
            let stem = String(lower.dropLast(ending.count))
            return frenchZipf(stem + "er") >= 3.0
        }
        if lower.hasSuffix("i"), lower.count >= 4 {
            return frenchZipf(String(lower.dropLast(1)) + "ir") >= 3.0
        }
        return false
    }

    /// A conjugated verb form ("vais", "arrive", "pensent", "allons").
    private func isFiniteVerbForm(_ word: String) -> Bool {
        let plain = FrenchWordClasses.plain(word)
        if Self.frenchVerbFormsBeforeAPlain.contains(plain) { return true }
        guard plain.count >= 3, let fr = frenchDictionary else { return false }
        func hasInfinitive(_ stem: String, _ endings: [String]) -> Bool {
            endings.contains { ending in
                fr.foldedMatches(for: stem + ending).contains { $0.zipf >= 3.0 && $0.word.count == stem.count + ending.count }
            }
        }
        if plain.hasSuffix("ent") { return hasInfinitive(String(plain.dropLast(3)), ["er"]) }
        if plain.hasSuffix("es") { return hasInfinitive(String(plain.dropLast(2)), ["er"]) }
        if plain.hasSuffix("ons") || plain.hasSuffix("ez") {
            let cut = plain.hasSuffix("ons") ? 3 : 2
            return hasInfinitive(String(plain.dropLast(cut)), ["er", "ir"])
        }
        if plain.hasSuffix("e") { return hasInfinitive(String(plain.dropLast(1)), ["er"]) }
        return false
    }

    /// Words after which `a` is `avoir`: a participle ("a été"), a lexical phrase ("a lieu", "a besoin"), `ne`.
    private func isVerbFollower(_ token: DeferredToken) -> Bool {
        if token.isNumber { return false }
        if FrenchWordClasses.afterAvoir.contains(token.plain) { return true }
        if token.plain.hasPrefix("n'") { return true }
        return isPastParticiple(token.text)
    }

    // MARK: - a / à

    private func decideA(_ state: DeferredState, w: Int, n: Int) -> Bool {
        guard let next = state.token(n) else { return false }
        if isVerbFollower(next) { return false }

        // A clause-initial `a` has no subject before it: it is the preposition ("A la fin", "A demain").
        guard let prev = state.token(w - 1) else { return true }
        let p = prev.plain
        if FrenchWordClasses.isSubjectLike(p) { return false }
        // "a accuse", "a rapporte": a participle typed without its accent can only follow the verb `a`.
        if participleCandidate(forTyped: next.text, minimumZipf: 1.5) != nil { return false }
        // The locution nouns ("à cause de", "à côté de") are settled by the `de` that follows them.
        if FrenchWordClasses.locutionNouns.contains(next.plain) && FrenchWordClasses.afterPreposition.contains(next.plain) == false {
            if !(isFiniteVerbForm(prev.text) || FrenchWordClasses.headsBeforeA.contains(p)) { return false }
        }
        if FrenchWordClasses.coordinators.contains(p) { return true }
        // A clock time never follows `avoir`: "une réunion à 10h", "un call à 14h30".
        if next.text.wholeMatch(of: /\d{1,2}[hH]\d{0,2}/) != nil { return true }

        // A noun phrase before `a` is its subject: "le pays a une", "Paul a un chat", "l'homme a".
        if let beforePrev = state.token(w - 2), FrenchWordClasses.determiners.contains(beforePrev.plain),
           !FrenchWordClasses.determiners.contains(p) {
            return false
        }
        if prev.text.first?.isUppercase == true && state.token(w - 2) != nil { return false }
        if let apostrophe = prev.text.firstIndex(where: { $0 == "'" || $0 == "\u{2019}" }),
           prev.text.distance(from: apostrophe, to: prev.text.endIndex) > 1 {
            let clitic = FrenchWordClasses.plain(String(prev.text[...apostrophe]))
            let stem = String(prev.text[prev.text.index(after: apostrophe)...])
            if ["l'", "s'", "m'", "t'", "n'"].contains(clitic) {
                // Clitic + verb ("l'oblige a", "s'attaquer a") needs `à`; clitic + noun ("l'homme a") is a subject.
                return isFiniteVerbForm(stem) || isInfinitive(stem) || isPastParticiple(stem)
            }
            if p == "c'est" || p == "c'etait" { return true }
            return false
        }

        // Words that take a complement introduced by `à`.
        if FrenchWordClasses.headsBeforeA.contains(p) { return true }
        if isFiniteVerbForm(prev.text) || isInfinitive(prev.text) || isPastParticiple(prev.text) { return true }

        // Unknown word before: rely on what follows. A subject noun would have a determiner or a capital before it.
        if next.isNumber { return true }
        let n1 = next.plain
        // `lui`, `leur`, `elle(s)`, `nous`, `vous` can also be clitics right after the verb `a` ("a lui dit").
        let clitics: Set<String> = ["lui", "leur", "elle", "elles", "nous", "vous"]
        if !clitics.contains(n1),
           FrenchWordClasses.tonicPronouns.contains(n1) || FrenchWordClasses.afterPreposition.contains(n1) { return true }
        if FrenchWordClasses.determinersAfterPreposition.contains(n1) || n1.hasPrefix("l'") { return true }
        if next.text.first?.isUppercase == true { return true }
        if isInfinitive(next.text) { return true }
        return false
    }

    /// A participle typed without its accent ("mange", "accuse", "rapportes", "fermee") with the participle's
    /// dictionary entry, when the matching `-er` infinitive exists.
    private func participleCandidate(forTyped word: String, minimumZipf: Float) -> CompactFrequencyDictionary.Entry? {
        let lower = word.lowercased()
        guard lower.count >= 4,
              lower.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.letters.contains($0) }),
              lower.hasSuffix("e") || lower.hasSuffix("es") || lower.hasSuffix("ee") || lower.hasSuffix("ees"),
              let fr = frenchDictionary
        else { return nil }
        return fr.foldedMatches(for: lower)
            .filter { entry in
                guard entry.word != lower, entry.zipf >= minimumZipf,
                      let suffix = ["ées", "ée", "és", "é"].first(where: { entry.word.hasSuffix($0) })
                else { return false }
                return frenchZipf(String(entry.word.dropLast(suffix.count)) + "er") >= 3.0
            }
            .max(by: { $0.zipf < $1.zipf })
    }

    // MARK: - ou / où

    private static let ouInterrogativeHeads: Set<String> = Set([
        "est", "sont", "es", "etes", "etais", "etait", "etaient", "va", "vas", "vais", "allez", "allons", "vont",
        "habites", "habitez", "habite", "travailles", "travaillez", "travaille", "se", "peut", "peux", "puis",
    ])

    private static let placeAndTimeNouns: Set<String> = Set([
        "endroit", "endroits", "lieu", "lieux", "ville", "villes", "pays", "moment", "moments", "jour", "jours",
        "fois", "epoque", "annee", "maison", "restaurant", "village", "region", "quartier", "rue", "soir", "matin",
        "semaine", "mois", "cas", "situation", "monde", "point", "instant", "hotel", "bar", "magasin", "salle", "piece",
        "direction", "coin", "etage", "ecole", "appartement", "bureau", "plage", "parc", "zone", "site", "temps",
        "minute", "heure", "siecle", "periode", "saison", "partout", "part", "la",
    ])

    private static let subjectStarters: Set<String> = Set([
        "il", "elle", "on", "nous", "vous", "ils", "elles", "je", "tu", "ca", "ce", "l'on", "j'", "c'", "t'",
    ])

    private func decideOu(_ state: DeferredState, w: Int, n: Int?) -> Bool {
        let prev = state.token(w - 1)
        guard let n, let next = state.token(n) else {
            // Clause-final "tu vas où ?": only after verbs that ask for a place.
            guard state.suffix == "?", let prev else { return false }
            return FrenchWordClasses.motionAndLocationVerbs.contains(prev.plain)
        }
        let head = next.plain.split(separator: "-").first.map(String.init) ?? next.plain
        if Self.ouInterrogativeHeads.contains(head) && head != "peut" && head != "peux" && head != "puis" { return true }
        guard let prev else { return false }
        let p = prev.plain
        let startsSubject = Self.subjectStarters.contains(next.plain)
            || Self.subjectStarters.contains(where: { $0.hasSuffix("'") && next.plain.hasPrefix($0) })
        if Self.placeAndTimeNouns.contains(p) && (startsSubject || p == "la" || p == "partout") { return true }
        // "dans le pays où la", "la ville où une": a place noun followed by a determiner that opens a relative clause.
        let relativeDeterminers: Set<String> = [
            "le", "la", "les", "un", "une", "mon", "ma", "mes", "son", "sa", "ses", "notre", "nos", "leur", "leurs",
        ]
        if Self.placeAndTimeNouns.contains(p), relativeDeterminers.contains(next.plain) || next.plain.hasPrefix("l'") {
            return true
        }
        // Relative `où` after a noun or adjective and before a subject pronoun ("Angers où il", "natal où elle"):
        // a conjunction `ou` would join two like items, and a subject pronoun starts a new clause.
        if startsSubject,
           !isFiniteVerbForm(prev.text), !isInfinitive(prev.text),
           !FrenchWordClasses.isSubjectLike(p), !FrenchWordClasses.tonicPronouns.contains(p),
           !FrenchWordClasses.headsBeforeA.contains(p), !FrenchWordClasses.coordinators.contains(p),
           !FrenchWordClasses.determiners.contains(p) {
            return true
        }
        if FrenchWordClasses.motionAndLocationVerbs.contains(p) && (startsSubject || FrenchWordClasses.determiners.contains(next.plain)) {
            return true
        }
        return false
    }

    // MARK: - la / là

    private static let hyphenatedAdverbs: Set<String> = Set(["bas", "haut", "dedans", "dessus", "dessous", "dehors"])

    private func decideLa(_ state: DeferredState, w: Int, n: Int?) -> (text: String, through: Int)? {
        guard let n, let next = state.token(n) else {
            // `la` right before sentence-ending punctuation cannot be an article.
            guard state.endsClause, let prev = state.token(w - 1),
                  !["do", "re", "mi", "fa", "sol", "si"].contains(prev.plain) else { return nil }
            return ("là", w)
        }
        if Self.hyphenatedAdverbs.contains(next.plain), next.text == next.text.lowercased() {
            return ("là-\(next.text)", n)
        }
        if FrenchWordClasses.neverAfterDeterminer.contains(next.plain) || next.plain.hasPrefix("qu'") {
            return ("là", w)
        }
        return nil
    }

    // MARK: - du / dû

    private func decideDu(_ state: DeferredState, w: Int, n: Int?) -> Bool {
        guard let n, let next = state.token(n) else { return false }
        // "dû à la pluie": `du` can never be followed by `à`.
        if next.text == "à" || next.text == "a" || next.text == "À" { return true }
        // "il a dû partir": auxiliary avoir + infinitive.
        guard let prev = state.token(w - 1), FrenchWordClasses.avoirAuxiliaries.contains(prev.plain) else { return false }
        return isInfinitive(next.text) && !FrenchWordClasses.determiners.contains(next.plain)
    }

    // MARK: - des / dès

    private static let desFollowers: Set<String> = Set([
        "le", "la", "les", "un", "une", "ce", "cet", "cette", "ces", "mon", "ma", "mes", "ton", "ta", "tes", "son",
        "sa", "ses", "notre", "nos", "votre", "vos", "que", "lors", "maintenant", "aujourd'hui", "demain", "present",
        "l'", "qu'",
    ])

    private func decideDes(_ state: DeferredState, w: Int, n: Int) -> Bool {
        guard let next = state.token(n), next.text.first?.isLowercase == true else { return false }
        // `des` is always followed by a noun or adjective: a determiner, `que`, or a time word proves it is `dès`.
        if Self.desFollowers.contains(next.plain) || next.plain.hasPrefix("l'") || next.plain.hasPrefix("qu'") { return true }
        if FrenchWordClasses.weekdaysAndMonths.contains(next.plain) { return true }
        return false
    }

    // MARK: - sur / sûr

    private static let sureSubjects: Set<String> = Set([
        "il", "elle", "on", "je", "tu", "nous", "vous", "ils", "elles", "ca", "ce", "oui", "non", "merci", "pas",
    ])

    private func decideSur(_ state: DeferredState, w: Int, n: Int?) -> Bool {
        guard let prev = state.token(w - 1) else { return false }
        // "t'es", "n'est", "qu'il n'est": the elided clitic does not change the verb.
        let p = ["c'est", "l'est"].contains(prev.plain) ? prev.plain : (prev.plain.split(separator: "'").last.map(String.init) ?? prev.plain)
        let beingVerbs: Set<String> = ["est", "suis", "es", "sommes", "etes", "sont", "c'est", "etait", "sera", "pas", "peu"]
        guard let n, let next = state.token(n) else {
            guard state.endsClause else { return false }
            return beingVerbs.contains(p) || p == "bien"
        }
        if next.plain == "que" || next.plain.hasPrefix("qu'") { return true }
        if p == "bien" { return Self.sureSubjects.contains(next.plain) }
        if next.plain == "de" || next.plain.hasPrefix("d'") {
            return ["suis", "es", "sommes", "etes", "pas"].contains(p)
        }
        return false
    }

    // MARK: - Participle after an auxiliary ("il a mange" -> "mangé")

    private func participleAfterAuxiliary(_ state: DeferredState, index: Int) -> String? {
        guard state.isFrench, index >= 1,
              let word = state.token(index), let aux = state.token(index - 1),
              isUsable(word, state),
              word.text.count >= 4,
              word.text.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.letters.contains($0) }),
              let fr = frenchDictionary
        else { return nil }
        let isAvoir = FrenchWordClasses.avoirAuxiliaries.contains(aux.plain)
        let isEtre = FrenchWordClasses.etreAuxiliaries.contains(aux.plain)
        guard isAvoir || isEtre else { return nil }
        if aux.plain == "a" {
            // Bare `a` needs a subject before it, and "il y a place" must stay a noun.
            guard let subject = state.token(index - 2), subject.plain != "y", !subject.plain.hasSuffix("'y") else { return nil }
        }
        let lower = word.text.lowercased()
        guard lower.hasSuffix("e") || lower.hasSuffix("es") || lower.hasSuffix("ee") || lower.hasSuffix("ees") else { return nil }
        let typedZipf = fr.zipfFrequency(of: lower)
        // After avoir, only a participle can follow; after être an adjective ("c'est vide") is as likely, so the
        // participle has to be nearly as frequent as the typed word.
        let allowedLoss: Float = isAvoir ? 1.0 : 0.6
        guard let candidate = participleCandidate(forTyped: lower, minimumZipf: 3.0),
              candidate.zipf >= typedZipf - allowedLoss
        else { return nil }
        _ = fr
        return KeyboardLayoutEngine.matchCasing(of: candidate.word, to: word.text)
    }

    // MARK: - Accent restoration with richer context

    /// Re-runs the accent / colliding-correction gate for the word before the committed one, now that the
    /// language probabilities include the committed word ("reunion demain" is French even though "reunion"
    /// alone is not).
    private func restoredWithRicherContext(_ state: DeferredState, w: Int) -> String? {
        guard let word = state.token(w), word.text.count >= 3,
              word.text.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.letters.contains($0)) || $0 == "'" })
        else { return nil }
        let lower = word.text.lowercased()
        let previous = state.token(w - 1)?.text
        if let colliding = BilingualFastCorrections.frenchColliding[lower] {
            let englishZipf = Self.englishTokenizerArtifacts.contains(lower) ? 0 : (englishDictionary?.zipfFrequency(of: lower) ?? 0)
            return state.probs.french >= (englishZipf < 3.0 ? 0.45 : 0.70) ? colliding : nil
        }
        if let safe = BilingualFastCorrections.frenchSafe[lower] {
            return state.probs.french >= 0.30 ? safe : nil
        }
        guard let restoration = accentRestorationCandidate(for: word.text, previousWord: previous),
              restoration.isUnambiguous
        else { return nil }
        let required = restoration.englishZipf >= 3.0 ? 0.85 : 0.5
        return state.probs.french >= required ? restoration.word : nil
    }
}
