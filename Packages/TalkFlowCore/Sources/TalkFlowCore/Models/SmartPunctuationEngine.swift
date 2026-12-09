import Foundation

/// Pure-Swift smart punctuation transformer for custom iOS keyboards (K6.3).
///
/// Handles:
/// - Smart double quotes: `"` -> `«\u{00A0}` / `\u{00A0}»` in French, `“` / `”` in English.
/// - Smart single quotes: `'` -> `’` (typographic apostrophe).
/// - Smart dashes: `--` -> `—` (em-dash).
/// - Optional French non-breaking space (`\u{00A0}`) before `? ! : ;` (disabled by default).
/// - Smart insert/delete spacing around suggestion / dictation insertions.
public enum SmartPunctuationEngine {
    public struct Transformation: Equatable, Sendable {
        public let deleteCount: Int
        public let insertText: String

        public init(deleteCount: Int = 0, insertText: String) {
            self.deleteCount = deleteCount
            self.insertText = insertText
        }
    }

    private static let frenchHighPunctuation: Set<String> = ["?", "!", ":", ";"]
    private static let spaceClosingPunctuation: Set<String> = [".", ",", ")", "]", "}", "»"]

    /// Transforms a single typed character according to the host text field's smart punctuation traits,
    /// active language probabilities, and optional French high-punctuation spacing preference.
    public static func transformTypedCharacter(
        _ character: String,
        contextBeforeInput: String?,
        traits: KeyboardFieldTraits,
        languageProbabilities: LanguageProbabilities,
        frenchSpaceBeforePunctuation: Bool = false,
        justInsertedTrailingSpace: Bool = false
    ) -> Transformation {
        // Never apply smart typography in URL, email, numeric, or secure fields
        guard !traits.isSecureTextEntry && !traits.inputProfile.isNumericPad && traits.inputProfile != .url && traits.inputProfile != .email else {
            return Transformation(deleteCount: 0, insertText: character)
        }

        let context = contextBeforeInput ?? ""
        let isFrench = languageProbabilities.french >= 0.55

        // 1. Smart dashes: typing "-" right after "-" becomes em-dash "—"
        if character == "-", traits.smartDashesEnabled, context.hasSuffix("-"), !context.hasSuffix("--") {
            return Transformation(deleteCount: 1, insertText: "—")
        }

        // 2. Smart double quotes: opening vs closing, FR « » (with U+00A0) vs EN “ ”
        if character == "\"", traits.smartQuotesEnabled {
            let isOpening = isOpeningQuotePosition(contextBeforeInput: context)
            if isFrench {
                return Transformation(deleteCount: 0, insertText: isOpening ? "«\u{00A0}" : "\u{00A0}»")
            } else {
                return Transformation(deleteCount: 0, insertText: isOpening ? "\u{201C}" : "\u{201D}")
            }
        }

        // 3. Smart single quote / apostrophe: "'" -> "’"
        if character == "'", traits.smartQuotesEnabled {
            return Transformation(deleteCount: 0, insertText: "\u{2019}")
        }

        // 4. Smart insert/delete: typing closing punctuation (.,) right after a suggestion's auto-space trims the space
        if traits.smartInsertDeleteEnabled,
           justInsertedTrailingSpace,
           spaceClosingPunctuation.contains(character),
           context.hasSuffix(" ") {
            return Transformation(deleteCount: 1, insertText: character)
        }

        // 5. Optional French non-breaking space before ? ! : ;
        if frenchSpaceBeforePunctuation,
           isFrench,
           frenchHighPunctuation.contains(character) {
            if justInsertedTrailingSpace && context.hasSuffix(" ") {
                // Upgrade normal auto-space into non-breaking space
                return Transformation(deleteCount: 1, insertText: "\u{00A0}\(character)")
            }
            if let last = context.last, !last.isWhitespace && !last.isNewline && last != "\u{00A0}" {
                return Transformation(deleteCount: 0, insertText: "\u{00A0}\(character)")
            }
        }

        return Transformation(deleteCount: 0, insertText: character)
    }

    /// Computes smart leading/trailing spaces when inserting a complete snippet, suggestion, or dictated phrase.
    public static func smartInsertText(
        _ text: String,
        contextBeforeInput: String?,
        smartInsertDeleteEnabled: Bool,
        appendTrailingSpace: Bool = true
    ) -> (textToInsert: String, addedLeadingSpace: Bool, addedTrailingSpace: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", false, false) }

        var needsLeadingSpace = false
        if smartInsertDeleteEnabled, let before = contextBeforeInput, let last = before.last {
            let openingChars: Set<Character> = ["(", "[", "{", "\"", "\u{201C}", "\u{00AB}", "'", "\u{2019}", "\u{00A0}", "/"]
            if !last.isWhitespace && !last.isNewline && !openingChars.contains(last) {
                needsLeadingSpace = true
            }
        }

        var result = needsLeadingSpace ? " " + trimmed : trimmed
        let addTrailing = appendTrailingSpace && !trimmed.hasSuffix(" ")
        if addTrailing {
            result += " "
        }
        return (result, needsLeadingSpace, addTrailing)
    }

    /// Returns `true` when a `"` typed at the end of `contextBeforeInput` should be an opening quote.
    public static func isOpeningQuotePosition(contextBeforeInput: String) -> Bool {
        guard let last = contextBeforeInput.last else { return true }
        if last.isWhitespace || last.isNewline || last == "\u{00A0}" {
            return true
        }
        return last == "(" || last == "[" || last == "{" || last == "—" || last == "–"
    }
}
