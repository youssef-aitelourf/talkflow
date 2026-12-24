import Foundation

/// Logic of the AZERTY accent / apostrophe key (the key right of `n`, like Apple's French keyboard).
///
/// Tapping it right after an accentable letter cycles that letter through its accents
/// (`e → é → è → ê → ë → e`), except when the letter is an elision (`l'`, `d'`, `c'`, `qu'`…),
/// where it types an apostrophe. Everywhere else it types an apostrophe.
public enum AccentKeyLogic {
    public enum Outcome: Equatable, Sendable {
        /// Insert an apostrophe (typed like the apostrophe key of the 123 page).
        case insertApostrophe
        /// Replace the single character before the cursor with this string.
        case replacePrevious(String)
    }

    /// Accent cycles, base letter first. The cycle wraps around to the base letter.
    private static let cycles: [[Character]] = [
        ["e", "é", "è", "ê", "ë"],
        ["a", "à", "â", "ä"],
        ["u", "ù", "û", "ü"],
        ["i", "î", "ï"],
        ["o", "ô", "ö"],
        ["c", "ç"],
    ]

    /// Words that are an elision on their own: `l'`, `d'`, `j'`, `n'`, `s'`, `m'`, `t'`, `c'`, `qu'`.
    private static let elisionWords: Set<String> = ["l", "d", "j", "n", "s", "m", "t", "c", "qu"]

    public static func outcome(contextBefore: String?) -> Outcome {
        guard let context = contextBefore, let last = context.last, !last.isWhitespace else {
            return .insertApostrophe
        }
        if isElision(context) {
            return .insertApostrophe
        }
        guard let next = nextInCycle(after: last) else {
            return .insertApostrophe
        }
        return .replacePrevious(next)
    }

    /// `true` when the key must show the acute accent `´`, `false` for the apostrophe `'`.
    /// Empty field and after a space show `´` (like Apple); an elision shows `'` because a tap types one.
    public static func showsAcuteLabel(contextBefore: String?) -> Bool {
        guard let context = contextBefore, let last = context.last, !last.isWhitespace else {
            return true
        }
        if isElision(context) { return false }
        return cycle(containing: last) != nil
    }

    /// Options of the long-press callout: the apostrophe, then the accents of the previous letter
    /// (every form of the letter except the one already typed), keeping its case.
    public static func longPressOptions(contextBefore: String?) -> [String] {
        var options = ["'"]
        guard let last = contextBefore?.last, let cycle = cycle(containing: last) else {
            return options
        }
        let isUpper = last.isUppercase
        for candidate in cycle {
            let value = isUpper ? Character(String(candidate).uppercased()) : candidate
            if value != last {
                options.append(String(value))
            }
        }
        return options
    }

    private static func isElision(_ context: String) -> Bool {
        var letters: [Character] = []
        for ch in context.reversed() {
            guard ch.isLetter else { break }
            letters.append(ch)
            if letters.count > 3 { return false }
        }
        guard !letters.isEmpty else { return false }
        return elisionWords.contains(String(letters.reversed()).lowercased())
    }

    private static func cycle(containing character: Character) -> [Character]? {
        let lowered = Character(String(character).lowercased())
        return cycles.first { $0.contains(lowered) }
    }

    private static func nextInCycle(after character: Character) -> String? {
        guard let cycle = cycle(containing: character) else { return nil }
        let lowered = Character(String(character).lowercased())
        guard let index = cycle.firstIndex(of: lowered) else { return nil }
        let next = cycle[(index + 1) % cycle.count]
        return character.isUppercase ? String(next).uppercased() : String(next)
    }
}
