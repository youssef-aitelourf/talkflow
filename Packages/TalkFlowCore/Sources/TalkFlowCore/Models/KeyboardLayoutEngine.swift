import Foundation

public enum KeyboardLayoutMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case azerty
    case qwerty

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .azerty:
            return "AZERTY"
        case .qwerty:
            return "QWERTY"
        }
    }
}

public enum KeyboardPage: Equatable, Sendable {
    case letters
    case numbers
    case symbols
}

public enum ShiftState: Equatable, Sendable {
    case off
    case once
    case capsLock

    public var isUppercased: Bool {
        self != .off
    }
}

public struct KeyboardSuggestion: Equatable, Sendable, Identifiable {
    public let id: String
    public let displayTitle: String
    public let replacementText: String
    public let isKeepOriginal: Bool
    public let isAutoCorrection: Bool
    /// Optional explicit character count to delete before cursor (e.g. for bigram replacements like `"ou est"` -> `"où est"`).
    /// When `nil`, replaces the current word before cursor (or inserts directly after a space for next-word predictions).
    public let replaceCharacterCount: Int?
    /// Optional subtle SF Symbol shown beside AutoFill suggestions (K6.4).
    public let sfSymbolName: String?
    /// True for homemade AutoFill suggestions (email, address, name, etc. — K6.4).
    public let isAutofill: Bool

    public init(
        displayTitle: String,
        replacementText: String,
        isKeepOriginal: Bool = false,
        isAutoCorrection: Bool = false,
        replaceCharacterCount: Int? = nil,
        sfSymbolName: String? = nil,
        isAutofill: Bool = false
    ) {
        self.id = "\(isKeepOriginal ? "keep:" : "")\(isAutoCorrection ? "auto:" : "")\(isAutofill ? "af:" : "")\(replacementText)"
        self.displayTitle = displayTitle
        self.replacementText = replacementText
        self.isKeepOriginal = isKeepOriginal
        self.isAutoCorrection = isAutoCorrection
        self.replaceCharacterCount = replaceCharacterCount
        self.sfSymbolName = sfSymbolName
        self.isAutofill = isAutofill
    }
}

/// Platform-independent snapshot of the host text field's input traits (P7 + K2 + K6).
public struct KeyboardFieldTraits: Equatable, Sendable {
    public let autocorrectionDisabled: Bool
    public let spellCheckingDisabled: Bool
    public let isSecureTextEntry: Bool
    public let isNonProseKeyboardType: Bool
    public let autocapitalization: KeyboardAutoCapitalizationMode
    public let returnKeyStyle: KeyboardReturnKeyStyle
    public let enablesReturnKeyAutomatically: Bool
    public let inputProfile: KeyboardInputProfile
    public let appearance: KeyboardColorAppearance
    public let smartQuotesEnabled: Bool
    public let smartDashesEnabled: Bool
    public let smartInsertDeleteEnabled: Bool
    public let textContentType: KeyboardTextContentType

    public init(
        autocorrectionDisabled: Bool = false,
        spellCheckingDisabled: Bool = false,
        isSecureTextEntry: Bool = false,
        isNonProseKeyboardType: Bool = false,
        autocapitalization: KeyboardAutoCapitalizationMode = .sentences,
        returnKeyStyle: KeyboardReturnKeyStyle = .default,
        enablesReturnKeyAutomatically: Bool = false,
        inputProfile: KeyboardInputProfile = .standard,
        appearance: KeyboardColorAppearance = .default,
        smartQuotesEnabled: Bool = true,
        smartDashesEnabled: Bool = true,
        smartInsertDeleteEnabled: Bool = true,
        textContentType: KeyboardTextContentType = .none
    ) {
        self.autocorrectionDisabled = autocorrectionDisabled
        self.spellCheckingDisabled = spellCheckingDisabled
        self.isSecureTextEntry = isSecureTextEntry
        self.isNonProseKeyboardType = isNonProseKeyboardType
        self.autocapitalization = autocapitalization
        self.returnKeyStyle = returnKeyStyle
        self.enablesReturnKeyAutomatically = enablesReturnKeyAutomatically
        self.inputProfile = inputProfile
        self.appearance = appearance
        self.smartQuotesEnabled = smartQuotesEnabled
        self.smartDashesEnabled = smartDashesEnabled
        self.smartInsertDeleteEnabled = smartInsertDeleteEnabled
        self.textContentType = textContentType
    }

    public static let standard = KeyboardFieldTraits()

    public var fieldContext: KeyboardFieldContext {
        inputProfile.fieldContext
    }

    /// K6.1: `.webSearch` and `.twitter` allow normal word auto-correction while P4 exclusions protect URLs, `.`, `/`, `@`, `#`.
    /// `spellCheckingType == .no` only hides red underlines (chat apps set it); it does not disable auto-correction.
    public var shouldSuppressAutoCorrection: Bool {
        if autocorrectionDisabled || isSecureTextEntry {
            return true
        }
        switch inputProfile {
        case .email, .url, .numberPad, .decimalPad, .phonePad:
            return true
        case .webSearch, .twitter:
            return false
        case .standard, .numbersAndPunctuation:
            return isNonProseKeyboardType
        }
    }

    public var shouldSuppressLearning: Bool {
        if isSecureTextEntry || autocorrectionDisabled || spellCheckingDisabled || isNonProseKeyboardType {
            return true
        }
        switch inputProfile {
        case .email, .url, .webSearch, .twitter, .numberPad, .decimalPad, .phonePad:
            return true
        case .standard, .numbersAndPunctuation:
            break
        }
        switch textContentType {
        case .username, .emailAddress, .telephoneNumber, .sensitive:
            return true
        default:
            return false
        }
    }

    public var shouldSuppressSuggestions: Bool {
        isSecureTextEntry || inputProfile.isNumericPad
    }
}

public enum KeyboardLayoutEngine {
    public static let accentVariants: [String: [String]] = [
        "e": ["é", "è", "ê", "ë"],
        "a": ["à", "â", "ä", "æ"],
        "u": ["ù", "û", "ü"],
        "i": ["î", "ï"],
        "o": ["ô", "ö", "œ"],
        "c": ["ç"],
        "n": ["ñ"],
        "y": ["ÿ"],
    ]

    public static let symbolLongPressVariants: [String: [String]] = [
        "0": ["°"],
        "-": ["–", "—", "•"],
        "€": ["$", "£", "¥"],
        "$": ["€", "£", "¥"],
        "\"": ["«", "»", "“", "”"],
        "'": ["’", "‘", "`"],
        ".": ["…"],
        "?": ["¿"],
        "!": ["¡"],
        "%": ["‰"],
    ]

    /// Long-press callout accents, in Apple's French order (the base letter is added first by the callout).
    public static let calloutAccentVariants: [String: [String]] = [
        "e": ["é", "è", "ê", "ë", "ę", "ė", "ē"],
        "a": ["à", "á", "â", "ä", "æ", "ã", "å", "ā"],
        "u": ["ù", "ú", "û", "ü", "ū"],
        "i": ["î", "ï", "í", "ī", "į", "ì"],
        "o": ["ô", "ö", "ò", "ó", "œ", "ø", "ō", "õ"],
        "c": ["ç", "ć", "č"],
        "n": ["ñ", "ń"],
        "y": ["ÿ"],
    ]

    /// `true` when the letters page shows the accent / apostrophe key after `n` (AZERTY only).
    public static func hasAccentKey(page: KeyboardPage, layout: KeyboardLayoutMode) -> Bool {
        page == .letters && layout == .azerty
    }

    public static func longPressVariants(for base: String, page: KeyboardPage, shift: ShiftState) -> [String] {
        switch page {
        case .letters:
            guard let variants = calloutAccentVariants[base.lowercased()] else { return [] }
            return shift.isUppercased ? variants.map { $0.uppercased() } : variants
        case .numbers, .symbols:
            return symbolLongPressVariants[base] ?? []
        }
    }

    public static func rows(for page: KeyboardPage, layout: KeyboardLayoutMode) -> [[String]] {
        switch page {
        case .letters:
            switch layout {
            case .azerty:
                return [
                    ["a", "z", "e", "r", "t", "y", "u", "i", "o", "p"],
                    ["q", "s", "d", "f", "g", "h", "j", "k", "l", "m"],
                    ["w", "x", "c", "v", "b", "n"],
                ]
            case .qwerty:
                return [
                    ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"],
                    ["a", "s", "d", "f", "g", "h", "j", "k", "l"],
                    ["z", "x", "c", "v", "b", "n", "m"],
                ]
            }
        case .numbers:
            return [
                ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
                ["-", "/", ":", ";", "(", ")", "€", "&", "@", "\""],
                [".", ",", "?", "!", "'"],
            ]
        case .symbols:
            return [
                ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="],
                ["_", "\\", "|", "~", "<", ">", "$", "£", "¥", "•"],
                [".", ",", "?", "!", "'"],
            ]
        }
    }

    public static func displayCharacter(_ base: String, shift: ShiftState) -> String {
        shift.isUppercased ? base.uppercased() : base
    }

    public static func accents(for base: String, shift: ShiftState) -> [String] {
        guard let variants = accentVariants[base.lowercased()] else {
            return []
        }
        return shift.isUppercased ? variants.map { $0.uppercased() } : variants
    }

    /// Evaluates Apple-faithful auto-capitalization for the current cursor context.
    /// - Walks past opening quotes, brackets, hyphens, and French non-breaking spaces (`"`, `«`, `“`, `'`, `‘`, `(`, `[`, `{`, `-`, `—`, `\u{00A0}`)
    ///   so `"Bonjour`, `«\u{00A0}Bonjour`, `(Salut`, and `Salut. "Oui` keep capitalization active.
    /// - Guards against host-app IPC quirks where `contextBeforeInput == nil` even though `hasText == true`
    ///   and `contextAfterInput == nil` (rich-text/WebView fields mid-document).
    public static func shouldAutoCapitalize(
        contextBeforeInput: String?,
        contextAfterInput: String? = nil,
        hasText: Bool? = nil,
        mode: KeyboardAutoCapitalizationMode = .sentences
    ) -> Bool {
        switch mode {
        case .none:
            return false
        case .allCharacters:
            return true
        case .words:
            if contextBeforeInput == nil && contextAfterInput == nil && hasText == true {
                return false
            }
            guard let context = contextBeforeInput, !context.isEmpty else {
                return true
            }
            guard let last = context.last else { return true }
            return !last.isLetter && !last.isNumber
        case .sentences:
            if contextBeforeInput == nil && contextAfterInput == nil && hasText == true {
                return false
            }
            guard let rawContext = contextBeforeInput, !rawContext.isEmpty else {
                return true
            }
            if rawContext.hasSuffix("\n") || rawContext.hasSuffix("\r") {
                return true
            }

            // Strip any trailing opening wrappers (quotes, brackets, hyphens, NBSP) right before the cursor
            // so `«\u{00A0}`, `(`, `"`, `“`, `- ` at start of document/sentence preserve auto-capitalization.
            let openingWrappers: Set<Character> = [
                "\"", "\u{201C}", "«", "'", "\u{2018}", "(", "[", "{", "-", "\u{2013}", "\u{2014}", "\u{00A0}",
            ]
            let spacedWrapperStarters: Set<Character> = ["«", "-", "\u{2013}", "\u{2014}"]
            var idx = rawContext.endIndex
            while idx > rawContext.startIndex {
                let prev = rawContext.index(before: idx)
                let ch = rawContext[prev]
                if openingWrappers.contains(ch) {
                    idx = prev
                } else if ch == " ", prev > rawContext.startIndex {
                    let beforeSpace = rawContext[rawContext.index(before: prev)]
                    if spacedWrapperStarters.contains(beforeSpace) {
                        idx = prev
                    } else {
                        break
                    }
                } else {
                    break
                }
            }
            let effective = String(rawContext[..<idx])
            if effective.isEmpty || effective.hasSuffix("\n") || effective.hasSuffix("\r") {
                return true
            }

            // Must have at least one space/NBSP after terminal punctuation (`. `, `! `, `? `)
            var trimEnd = effective.endIndex
            while trimEnd > effective.startIndex {
                let prev = effective.index(before: trimEnd)
                let ch = effective[prev]
                if ch == " " || ch == "\u{00A0}" || ch == "\t" {
                    trimEnd = prev
                } else {
                    break
                }
            }
            // If no trailing space was present before the wrapper (unless we stripped a wrapper right after space), no sentence break
            guard trimEnd < effective.endIndex else {
                return false
            }
            let beforeSpaces = effective[..<trimEnd]
            guard let lastNonSpace = beforeSpaces.last else {
                // Only spaces before cursor (start of field/line)
                return true
            }
            if lastNonSpace == "\n" || lastNonSpace == "\r" {
                return true
            }
            // Walk past optional closing quote/bracket immediately after terminal punctuation (e.g. `He said "Hi." `)
            let closingWrappers: Set<Character> = ["\"", "\u{201D}", "»", "'", "\u{2019}", ")", "]", "}"]
            var punctIdx = beforeSpaces.endIndex
            while punctIdx > beforeSpaces.startIndex {
                let prev = beforeSpaces.index(before: punctIdx)
                if closingWrappers.contains(beforeSpaces[prev]) {
                    punctIdx = prev
                } else {
                    break
                }
            }
            guard punctIdx > beforeSpaces.startIndex else { return false }
            let terminal = beforeSpaces[beforeSpaces.index(before: punctIdx)]
            return terminal == "." || terminal == "!" || terminal == "?" || terminal == "…"
        }
    }

    /// Returns `true` when typing `character` should consume a single-use `.once` Shift state (Apple iOS behavior).
    /// Opening quotes, brackets, and leading dashes keep Shift armed for the first actual letter.
    public static func shouldDeactivateShiftAfterTyping(_ character: String) -> Bool {
        guard let first = character.first else { return false }
        let keepShiftChars: Set<Character> = [
            "\"", "\u{201C}", "«", "'", "\u{2018}", "(", "[", "{", "-", "\u{2013}", "\u{2014}", " ", "\u{00A0}",
        ]
        if keepShiftChars.contains(first) {
            return false
        }
        return true
    }

    /// Returns `true` when typing `character` on the numbers/symbols page should automatically switch back to letters (K5).
    public static func shouldReturnToLettersAfterTyping(_ character: String, currentPage: KeyboardPage) -> Bool {
        guard currentPage != .letters else { return false }
        return character == "'" || character == "\u{2019}"
    }

    /// Top-level domain variants shown when long-pressing `.` in `.URL`, `.webSearch`, or `.emailAddress` (K6.1).
    public static func tldLongPressVariants(
        for context: KeyboardFieldContext,
        locale: Locale = .current
    ) -> [String] {
        guard context.supportsTLDLongPress else { return [] }
        var tlds = [".com", ".fr", ".org", ".net", ".io", ".eu", ".edu"]
        if context == .emailAddress {
            let region = locale.region?.identifier.uppercased()
            if region == "GB" && !tlds.contains(".co.uk") {
                tlds.insert(".co.uk", at: 2)
            } else if region == "BE" && !tlds.contains(".be") {
                tlds.insert(".be", at: 2)
            }
        }
        return tlds
    }

    /// Logical bottom-row key tokens for a given `KeyboardFieldContext` (K6.1).
    public static func bottomRowTokens(
        for context: KeyboardFieldContext,
        needsGlobe: Bool
    ) -> [String] {
        guard !context.isNumericPad else { return [] }
        var row: [String] = ["123"]
        if needsGlobe {
            row.append("globe")
        }
        if context.showsSpaceBar {
            row.append("space")
        }
        row.append(contentsOf: context.bottomRowAccessoryKeys)
        row.append("return")
        return row
    }

    /// Widths for a bottom row that shows a space bar, in token order.
    ///
    /// Apple's iOS 27 proportions at 402 pt: `123` and globe are 1.27 letter widths (42.5 pt). Without a
    /// globe, `123` also takes the place of Apple's emoji key, so the space bar starts at the same spot.
    /// Return is twice the modifier width (92 pt), accessory keys (`.`, `@`, `#`) take one letter
    /// width, and the space bar absorbs everything left so gaps stay uniform.
    public static func bottomRowWidths(
        tokens: [String],
        totalWidth: Double,
        gap: Double,
        letterWidth: Double,
        modifierWidth: Double
    ) -> [Double] {
        guard !tokens.isEmpty else { return [] }
        let fixed: [Double?] = tokens.map { token in
            switch token {
            case "space": return nil
            case "123", "globe":
                let single = (letterWidth * 1.27 * 2).rounded() / 2
                return token == "123" && !tokens.contains("globe") ? single * 2 + gap : single
            case "return": return (modifierWidth * 2.07 * 2).rounded() / 2
            default: return token.count >= 3 ? letterWidth * 1.5 : letterWidth
            }
        }
        let gaps = gap * Double(tokens.count - 1)
        let used = fixed.compactMap { $0 }.reduce(0, +)
        let spaceCount = fixed.filter { $0 == nil }.count
        let spaceWidth = spaceCount > 0
            ? max(56, (totalWidth - used - gaps) / Double(spaceCount))
            : 0
        return fixed.map { $0 ?? spaceWidth }
    }

    /// 3-column numeric keypad rows for `.numberPad`, `.decimalPad`, and `.phonePad` with locale decimal separator (K6.1).
    public static func numericPadRows(
        for profile: KeyboardInputProfile,
        locale: Locale = .current
    ) -> [[String]] {
        let bottomLeft: String
        switch profile {
        case .decimalPad:
            bottomLeft = locale.decimalSeparator ?? ","
        case .phonePad:
            bottomLeft = "+"
        default:
            bottomLeft = ""
        }
        return [
            ["1", "2", "3"],
            ["4", "5", "6"],
            ["7", "8", "9"],
            [bottomLeft, "0"],
        ]
    }

    public static func shouldInsertPeriodOnDoubleSpace(contextBeforeInput: String?) -> Bool {
        guard let context = contextBeforeInput, context.count >= 2, context.hasSuffix(" ") else {
            return false
        }
        let beforeSpaceIndex = context.index(before: context.index(before: context.endIndex))
        let charBeforeSpace = context[beforeSpaceIndex]
        return charBeforeSpace.isLetter || charBeforeSpace.isNumber || charBeforeSpace == ")" || charBeforeSpace == "\""
    }

    public static func deleteWordCharacterCount(contextBeforeInput: String?) -> Int {
        guard let before = contextBeforeInput, !before.isEmpty else {
            return 1
        }
        var count = 0
        var index = before.endIndex
        while index > before.startIndex {
            let prev = before.index(before: index)
            if !before[prev].isWhitespace {
                break
            }
            index = prev
            count += 1
        }
        while index > before.startIndex {
            let prev = before.index(before: index)
            if before[prev].isWhitespace || before[prev].isNewline {
                break
            }
            index = prev
            count += 1
        }
        return max(1, count)
    }

    public static func currentWordBeforeCursor(contextBeforeInput: String?) -> String? {
        guard let before = contextBeforeInput, !before.isEmpty else {
            return nil
        }
        guard let last = before.last, last.isLetter || last == "'" || last == "’" || last == "-" else {
            return nil
        }
        var start = before.endIndex
        while start > before.startIndex {
            let prev = before.index(before: start)
            let ch = before[prev]
            if ch.isLetter || ch == "'" || ch == "’" || ch == "-" {
                start = prev
            } else {
                break
            }
        }
        let word = String(before[start..<before.endIndex])
        return word.isEmpty ? nil : word
    }

    /// Legacy helper kept for compatibility; looks up across both safe and colliding French fast corrections.
    public static func frenchFastCorrection(for word: String) -> String? {
        let lower = word.lowercased()
        guard let replacement = BilingualFastCorrections.frenchSafe[lower]
                ?? BilingualFastCorrections.frenchColliding[lower] else {
            return nil
        }
        return matchCasing(of: replacement, to: word)
    }

    public static func matchCasing(of suggestion: String, to typed: String) -> String {
        guard let first = typed.first else { return suggestion }
        if typed == typed.uppercased() && typed.count > 1 {
            return suggestion.uppercased()
        }
        if first.isUppercase {
            return suggestion.prefix(1).uppercased() + suggestion.dropFirst()
        }
        return suggestion
    }

    /// Returns `true` when the word or surrounding raw token should NEVER be auto-corrected (P4):
    /// - Internal uppercase (`iPhone`, `OpenRouter`, `vLLM`, `macOS`)
    /// - ALL CAPS acronyms (`API`, `HTML`)
    /// - Digits (`v2`, `gpt4`)
    /// - URLs, emails, `@mentions`, `#tags`, dotted domains (`example.com`), paths (`a/b`), snake_case (`foo_bar`)
    public static func shouldExcludeFromAutoCorrection(word: String, rawToken: String?) -> Bool {
        if word.count >= 2 && word == word.uppercased() {
            return true
        }
        if word.contains(where: \.isNumber) {
            return true
        }
        // Internal uppercase (CamelCase / mixed case like iPhone, vLLM, OpenRouter)
        if word.count >= 2 {
            var idx = word.index(after: word.startIndex)
            while idx < word.endIndex {
                if word[idx].isUppercase {
                    return true
                }
                idx = word.index(after: idx)
            }
        }
        if let raw = rawToken, !raw.isEmpty {
            if raw.contains("@") || raw.contains("#") || raw.contains("/") || raw.contains("_") || raw.contains("://") {
                return true
            }
            if raw.contains(where: \.isNumber) {
                return true
            }
            // Internal dot (domains/versions like `google.com`, `v1.2`), ignoring leading/trailing punctuation
            let trimmedDots = raw.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if trimmedDots.contains(".") {
                return true
            }
        }
        return false
    }

    private static let nonFrenchElisionTokens: Set<String> = [
        "c'mon", "c’mon", "d'you", "d’you", "m'lady", "m’lady", "t'other", "t’other", "l'amore", "l’amore",
    ]

    public static func splitFrenchElision(_ word: String) -> (prefix: String, stem: String)? {
        let lower = word.lowercased()
        if nonFrenchElisionTokens.contains(lower) {
            return nil
        }
        // Never split English contractions (e.g. don't, I'm, can't, wouldn't, they're)
        let normalized = lower.replacingOccurrences(of: "\u{2019}", with: "'")
        if normalized.hasSuffix("n't") || normalized.hasSuffix("'ve") || normalized.hasSuffix("'re") || normalized.hasSuffix("'ll") {
            return nil
        }
        let prefixes = ["qu'", "qu’", "l'", "l’", "d'", "d’", "j'", "j’", "c'", "c’", "n'", "n’", "s'", "s’", "t'", "t’", "m'", "m’"]
        for p in prefixes {
            if lower.hasPrefix(p), word.count > p.count + 1 {
                let splitIdx = word.index(word.startIndex, offsetBy: p.count)
                return (String(word[..<splitIdx]), String(word[splitIdx...]))
            }
        }
        return nil
    }

    /// Builds an Apple-style 3-slot QuickType bar:
    /// - When an auto-correction is active (and not ignored by the user):
    ///   Slot 0 (left):  "typedWord" (tap to keep exact literal spelling)
    ///   Slot 1 (center): autoCorrection (highlighted — applied automatically on Space/Return/punctuation)
    ///   Slot 2 (right):  next best alternative (if available)
    /// - Otherwise: up to 3 completion/prediction candidates with no auto-correction highlight.
    public static func buildSuggestionBar(
        typedWord: String,
        autoCorrection: String?,
        alternatives: [String],
        ignoredWords: Set<String> = []
    ) -> [KeyboardSuggestion] {
        let normalizedTyped = typedWord.lowercased()
        let effectiveCorrection: String? = {
            guard let autoCorrection,
                  !ignoredWords.contains(normalizedTyped),
                  autoCorrection.caseInsensitiveCompare(typedWord) != .orderedSame
            else {
                return nil
            }
            return autoCorrection
        }()

        var slots: [KeyboardSuggestion] = []
        var seen = Set<String>()

        if let correction = effectiveCorrection {
            // Slot 0 (left): exact original word in quotes so tapping it keeps it literally
            slots.append(
                KeyboardSuggestion(
                    displayTitle: "\u{00AB}\(typedWord)\u{00BB}",
                    replacementText: typedWord,
                    isKeepOriginal: true,
                    isAutoCorrection: false
                )
            )
            seen.insert(normalizedTyped)

            // Slot 1 (center): highlighted auto-correction
            slots.append(
                KeyboardSuggestion(
                    displayTitle: correction,
                    replacementText: correction,
                    isKeepOriginal: false,
                    isAutoCorrection: true
                )
            )
            seen.insert(correction.lowercased())

            // Slot 2 (right): second-best alternative
            for alt in alternatives {
                let trimmed = alt.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let key = trimmed.lowercased()
                guard !seen.contains(key) else { continue }
                seen.insert(key)
                slots.append(
                    KeyboardSuggestion(
                        displayTitle: trimmed,
                        replacementText: trimmed,
                        isKeepOriginal: false,
                        isAutoCorrection: false
                    )
                )
                break
            }
            return slots
        }

        // Valid or ignored word: up to 3 neutral completions/predictions
        for alt in alternatives {
            let trimmed = alt.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            slots.append(
                KeyboardSuggestion(
                    displayTitle: trimmed,
                    replacementText: trimmed,
                    isKeepOriginal: false,
                    isAutoCorrection: false
                )
            )
            if slots.count >= 3 { break }
        }
        return slots
    }

    /// Extracts the contiguous non-whitespace token immediately before the cursor
    /// (used for iOS `UILexicon` Text Replacement shortcuts that may contain symbols like `@@`, `;;`, `e/`).
    public static func currentRawTokenBeforeCursor(contextBeforeInput: String?) -> String? {
        guard let context = contextBeforeInput, !context.isEmpty else { return nil }
        var chars: [Character] = []
        for ch in context.reversed() {
            if ch.isWhitespace || ch.isNewline {
                break
            }
            chars.append(ch)
            if chars.count >= 32 { break }
        }
        guard !chars.isEmpty else { return nil }
        return String(chars.reversed())
    }

    /// Diacritic- and transposition-aware Damerau-Levenshtein distance score for ranking
    /// bilingual FR/EN `UITextChecker` candidates (lower is closer):
    /// - Identical letter: 0
    /// - Accent-only difference (`e` vs `é`, `c` vs `ç`) or apostrophe insertion: 1
    /// - Substitution / insertion / deletion / adjacent transposition: 2
    public static func correctionDistanceScore(typed: String, candidate: String) -> Int {
        let a = Array(typed.lowercased())
        let b = Array(candidate.lowercased())
        let m = a.count
        let n = b.count
        if m == 0 { return n * 2 }
        if n == 0 { return m * 2 }

        let aBase = a.map(baseLetter)
        let bBase = b.map(baseLetter)

        let stride = n + 1
        var dp = [Int](repeating: 0, count: (m + 1) * stride)
        for i in 1...m { dp[i * stride] = i * 2 }
        for j in 1...n {
            let insCost = (b[j - 1] == "'" || b[j - 1] == "\u{2019}") ? 1 : 2
            dp[j] = dp[j - 1] + insCost
        }

        for i in 1...m {
            for j in 1...n {
                let subCost: Int
                if a[i - 1] == b[j - 1] {
                    subCost = 0
                } else if aBase[i - 1] == bBase[j - 1] {
                    subCost = 1
                } else {
                    subCost = 2
                }
                let delCost = 2
                let insCost = (b[j - 1] == "'" || b[j - 1] == "\u{2019}") ? 1 : 2

                var best = min(
                    dp[(i - 1) * stride + j] + delCost,
                    dp[i * stride + (j - 1)] + insCost,
                    dp[(i - 1) * stride + (j - 1)] + subCost
                )
                if i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1] {
                    best = min(best, dp[(i - 2) * stride + (j - 2)] + 2)
                }
                dp[i * stride + j] = best
            }
        }
        return dp[m * stride + n]
    }

    private static func baseLetter(_ ch: Character) -> Character {
        let folded = String(ch).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        return folded.first ?? ch
    }

    public static func dictationURL(style: DictationStyle) -> URL {
        URL(string: "talkflow://dictate?source=keyboard&style=\(style.rawValue)")!
    }

    public static func startSessionURL(style: DictationStyle) -> URL {
        URL(string: "talkflow://start-session?source=keyboard&style=\(style.rawValue)")!
    }
}
