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

    public static func shouldAutoCapitalize(contextBeforeInput: String?) -> Bool {
        guard let context = contextBeforeInput, !context.isEmpty else {
            return true
        }
        if context.hasSuffix("\n") {
            return true
        }
        let trimmedTrailingSpaces = context.replacingOccurrences(of: #" +$"#, with: "", options: .regularExpression)
        guard trimmedTrailingSpaces.count < context.count else {
            return false
        }
        guard let lastNonSpace = trimmedTrailingSpaces.last else {
            return true
        }
        return lastNonSpace == "." || lastNonSpace == "!" || lastNonSpace == "?"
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

    public static func dictationURL(style: DictationStyle) -> URL {
        URL(string: "talkflow://dictate?source=keyboard&style=\(style.rawValue)")!
    }

    public static func startSessionURL(style: DictationStyle) -> URL {
        URL(string: "talkflow://start-session?source=keyboard&style=\(style.rawValue)")!
    }
}
