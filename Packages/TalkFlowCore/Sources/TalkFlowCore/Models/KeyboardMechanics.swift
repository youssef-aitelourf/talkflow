import Foundation

// MARK: - K3: Configurable Keyboard Interaction Timings

/// Tunable interaction timings for backspace repeat, accent long-press, trackpad, and double-tap (K3).
/// Defaults are calibrated closer to native iOS feel (less twitchy backspace repeat & word deletion).
public struct KeyboardTimings: Equatable, Sendable {
    /// Delay before holding Backspace begins repeating character deletion (~0.50 s on iOS).
    public var backspaceHoldDelay: TimeInterval
    /// Interval between repeated single-character deletions (~100 ms on iOS).
    public var backspaceCharRepeatInterval: TimeInterval
    /// Number of single-character repeat steps before escalating to whole-word deletion (~1.5–2.0 s total).
    public var backspaceWordStepThreshold: Int
    /// Interval between repeated whole-word deletions.
    public var backspaceWordRepeatInterval: TimeInterval
    /// Hold duration before displaying the floating accent / symbol callout popup.
    public var accentLongPressDelay: TimeInterval
    /// Hold duration on Spacebar before entering trackpad cursor scrubbing mode.
    public var spaceTrackpadHoldDelay: TimeInterval
    /// Max interval for Shift double-tap (Caps Lock) and Space double-tap (period insertion).
    public var doubleTapWindow: TimeInterval

    public init(
        backspaceHoldDelay: TimeInterval = 0.50,
        backspaceCharRepeatInterval: TimeInterval = 0.100,
        backspaceWordStepThreshold: Int = 15,
        backspaceWordRepeatInterval: TimeInterval = 0.145,
        accentLongPressDelay: TimeInterval = 0.32,
        spaceTrackpadHoldDelay: TimeInterval = 0.28,
        doubleTapWindow: TimeInterval = 0.32
    ) {
        self.backspaceHoldDelay = backspaceHoldDelay
        self.backspaceCharRepeatInterval = backspaceCharRepeatInterval
        self.backspaceWordStepThreshold = backspaceWordStepThreshold
        self.backspaceWordRepeatInterval = backspaceWordRepeatInterval
        self.accentLongPressDelay = accentLongPressDelay
        self.spaceTrackpadHoldDelay = spaceTrackpadHoldDelay
        self.doubleTapWindow = doubleTapWindow
    }

    public static let `default` = KeyboardTimings()

    /// Total hold duration before backspace escalates from char-by-char to word-by-word deletion.
    public var backspaceEscalationSeconds: TimeInterval {
        backspaceHoldDelay + Double(backspaceWordStepThreshold) * backspaceCharRepeatInterval
    }
}

// MARK: - K2: Host Text Field Trait Enums

public enum KeyboardAutoCapitalizationMode: Equatable, Sendable {
    case none
    case words
    case sentences
    case allCharacters
}

public enum KeyboardReturnKeyStyle: Equatable, Sendable {
    case `default`
    case go
    case google
    case join
    case next
    case route
    case search
    case send
    case yahoo
    case done
    case emergencyCall
    case `continue`

    /// Localized FR or EN label for the Return key, or `nil` for `.default` icon (K6.2).
    public func localizedTitle(locale: Locale = .current) -> String? {
        let isEnglish = locale.language.languageCode?.identifier.lowercased() == "en"
        switch self {
        case .default: return nil
        case .go: return isEnglish ? "Go" : "Aller"
        case .google, .search, .yahoo: return isEnglish ? "Search" : "Rechercher"
        case .join: return isEnglish ? "Join" : "Rejoindre"
        case .next: return isEnglish ? "Next" : "Suivant"
        case .route: return isEnglish ? "Route" : "Itinéraire"
        case .send: return isEnglish ? "Send" : "Envoyer"
        case .done: return isEnglish ? "Done" : "OK"
        case .emergencyCall: return isEnglish ? "SOS" : "Urgence"
        case .continue: return isEnglish ? "Continue" : "Continuer"
        }
    }

    /// Backwards-compatible French default label.
    public var localizedTitle: String? {
        localizedTitle(locale: Locale(identifier: "fr_FR"))
    }

    /// True when iOS renders the Return key as a prominent blue action button (everything except `.default`, K6.2).
    public var isProminentAction: Bool {
        self != .default
    }
}

/// High-level field context derived from `UITextInputTraits.keyboardType` (K6.1).
public enum KeyboardFieldContext: Equatable, Sendable {
    case standard
    case url
    case webSearch
    case emailAddress
    case twitter
    case numberPad
    case decimalPad
    case numbersAndPunctuation

    public var isNumericPad: Bool {
        self == .numberPad || self == .decimalPad
    }

    /// Whether the letters bottom row includes a wide Space bar (false in `.url`, K6.1).
    public var showsSpaceBar: Bool {
        self != .url && !isNumericPad
    }

    /// Whether the keyboard should initially open directly on the numbers page (`.numbersAndPunctuation`, K6.1).
    public var startsOnNumbersPage: Bool {
        self == .numbersAndPunctuation
    }

    /// Whether `.` supports TLD long-press callout (`.com`, `.fr`, `.org`, `.net`, `.io`, `.eu`, `.edu`, K6.1).
    public var supportsTLDLongPress: Bool {
        self == .url || self == .webSearch || self == .emailAddress
    }

    /// Extra quick-access string keys placed on the bottom row beside Space/Return (K6.1).
    public var bottomRowAccessoryKeys: [String] {
        switch self {
        case .url: return ["/", "."]
        case .webSearch: return ["."]
        case .emailAddress: return ["@", "."]
        case .twitter: return ["@", "#"]
        case .standard, .numberPad, .decimalPad, .numbersAndPunctuation: return []
        }
    }
}

/// One-handed keyboard alignment mode (K6.8).
public enum KeyboardOneHandedMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case full
    case left
    case right

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .full: return "Plein"
        case .left: return "Gauche"
        case .right: return "Droite"
        }
    }
}

public enum KeyboardInputProfile: Equatable, Sendable {
    case standard
    case email
    case url
    case webSearch
    case twitter
    case numberPad
    case decimalPad
    case phonePad
    case numbersAndPunctuation

    public var fieldContext: KeyboardFieldContext {
        switch self {
        case .standard, .phonePad: return .standard
        case .email: return .emailAddress
        case .url: return .url
        case .webSearch: return .webSearch
        case .twitter: return .twitter
        case .numberPad: return .numberPad
        case .decimalPad: return .decimalPad
        case .numbersAndPunctuation: return .numbersAndPunctuation
        }
    }

    public var isNumericPad: Bool {
        switch self {
        case .numberPad, .decimalPad, .phonePad:
            return true
        case .standard, .email, .url, .webSearch, .twitter, .numbersAndPunctuation:
            return false
        }
    }

    /// Extra quick-access keys placed on the bottom row beside Space for specialized text fields (K2 / K6.1).
    public var bottomRowAccessoryKeys: [String] {
        fieldContext.bottomRowAccessoryKeys
    }
}

public enum KeyboardColorAppearance: Equatable, Sendable {
    case `default`
    case dark
    case light
}

// MARK: - K4: Expected Context Sync Tracker (Replaces Brittle Time-Based Echo Filter)

/// Tracks expected `documentContextBeforeInput` across local keyboard edits so `textDidChange`
/// ignores echoes of our own insertions/deletions while NEVER swallowing external edits (paste, host clear, cursor jump).
public struct ContextSyncTracker: Equatable, Sendable {
    private var expectedSuffixQueue: [String] = []
    /// Most recent predicted trailing context (up to 64 chars) from our own local edits,
    /// used to bridge 1-frame UIKit IPC lag in `textDocumentProxy.documentContextBeforeInput`
    /// during rapid typing (e.g. `.` followed immediately by `Space`, or rapid Backspace).
    public private(set) var predictedContextBeforeInput: String?

    public init() {}

    /// Records the expected trailing context immediately after a local insertion or deletion.
    public mutating func recordLocalEdit(expectedContextBeforeInput: String?) {
        let suffix = String((expectedContextBeforeInput ?? "").suffix(48))
        predictedContextBeforeInput = expectedContextBeforeInput.map { String($0.suffix(64)) } ?? ""
        expectedSuffixQueue.append(suffix)
        if expectedSuffixQueue.count > 12 {
            expectedSuffixQueue.removeFirst(expectedSuffixQueue.count - 12)
        }
    }

    /// Returns the most up-to-date context before input by preferring `predictedContextBeforeInput`
    /// while local IPC echoes are still in flight, falling back to the host proxy context otherwise.
    public func effectiveContextBeforeInput(proxyContext: String?) -> String? {
        if !expectedSuffixQueue.isEmpty, let predicted = predictedContextBeforeInput {
            return predicted
        }
        return proxyContext
    }

    /// Evaluates whether a `textDidChange` callback is merely an echo of our own local edit (`true`)
    /// or an external host change such as paste / field reset / cursor jump (`false`).
    /// Matches ANY queued intermediate or final echo so rapid `.` + ` ` never drops auto-capitalization!
    public mutating func consumeIfExpectedEcho(actualContextBeforeInput: String?) -> Bool {
        guard !expectedSuffixQueue.isEmpty else {
            return false
        }
        let actual = String((actualContextBeforeInput ?? "").suffix(48))
        // Match from oldest to newest; if a newer coalesced echo arrives, drop all older ones too.
        if let matchIndex = expectedSuffixQueue.lastIndex(where: { expected in
            actual == expected || (!expected.isEmpty && actual.hasSuffix(expected))
        }) {
            expectedSuffixQueue.removeFirst(matchIndex + 1)
            if expectedSuffixQueue.isEmpty {
                predictedContextBeforeInput = nil
            }
            return true
        }
        // Context diverged from all queued local edits (e.g., external paste, Send/clear, cursor jump) -> external change!
        reset()
        return false
    }

    public mutating func reset() {
        expectedSuffixQueue.removeAll()
        predictedContextBeforeInput = nil
    }
}

// MARK: - K5: Dynamic Hit-Target Character Bigram Model (FR + EN)

/// Compact, zero-allocation FR/EN character bigram probability table for dynamic Voronoi hit-target weighting (K5).
/// Gently expands effective touch targets for likely next letters in inter-key gaps without ever overriding a direct center tap.
public enum CharacterBigramModel {
    // High-probability next-letter sets per preceding base letter (0..25), separated for FR and EN.
    // Tier 1 = strongest followers (weight 1.0), Tier 2 = common followers (weight 0.55).
    private static let frTopFollowers: [String] = [
        /* a */ "inurslvtcp",
        /* b */ "oeiaurl",
        /* c */ "ehoauirt",
        /* d */ "eaiour",
        /* e */ "snrtlmcdpu",
        /* f */ "aeioru",
        /* g */ "eaoiru",
        /* h */ "eaiou",
        /* i */ "ensrtolcm",
        /* j */ "eoaul",
        /* k */ "eiao",
        /* l */ "eaiouls",
        /* m */ "eaiopb",
        /* n */ "teoisadnc",
        /* o */ "unirsmtvp",
        /* p */ "aeiorlu",
        /* q */ "u",
        /* r */ "eaiousrt",
        /* s */ "eaioutsp",
        /* t */ "eioarust",
        /* u */ "rnsitloe",
        /* v */ "eoaiair",
        /* w */ "eaiho",
        /* x */ "epti",
        /* y */ "aeos",
        /* z */ "eao",
    ]

    private static let enTopFollowers: [String] = [
        /* a */ "ntrlsicdm",
        /* b */ "eoyualr",
        /* c */ "ehoaktir",
        /* d */ "eioasru",
        /* e */ "rnsdatlc",
        /* f */ "oiearut",
        /* g */ "ehoaoru",
        /* h */ "eiaotru",
        /* i */ "ntscnlrdo",
        /* j */ "uoeai",
        /* k */ "einsao",
        /* l */ "eiyoaul",
        /* m */ "eaoipbu",
        /* n */ "dtgseoiac",
        /* o */ "nruwmtfsl",
        /* p */ "eorlaip",
        /* q */ "u",
        /* r */ "eoiastrd",
        /* s */ "tehioaups",
        /* t */ "heioarust",
        /* u */ "rnsltpgc",
        /* v */ "eioa",
        /* w */ "hiaeonr",
        /* x */ "ptciea",
        /* y */ "oeasit",
        /* z */ "eioa",
    ]

    private static let frStartLetters = "dclpqesmajntbrvf"
    private static let enStartLetters = "tashwiofbcmprdnl"

    /// Returns a normalized likelihood score in `[0.0, 1.0]` for `nextLetter` following `previousCharacter`,
    /// weighted by the current dynamic `LanguageProbabilities` (P1 + K5).
    public static func nextLetterScore(
        candidate: String,
        after previousCharacter: Character?,
        languageProbabilities: LanguageProbabilities = LanguageProbabilities(french: 0.5)
    ) -> Double {
        guard let candASCII = CompactFrequencyDictionary.foldASCIIBytes(candidate).first,
              candASCII >= 97 && candASCII <= 122 else {
            return 0.0
        }
        let candScalar = Character(UnicodeScalar(candASCII))

        let frScore: Double
        let enScore: Double

        if let prev = previousCharacter,
           let prevASCII = CompactFrequencyDictionary.foldASCIIBytes(String(prev)).first,
           prevASCII >= 97 && prevASCII <= 122 {
            let idx = Int(prevASCII - 97)
            frScore = rankScore(of: candScalar, in: frTopFollowers[idx])
            enScore = rankScore(of: candScalar, in: enTopFollowers[idx])
        } else {
            // Start of word
            frScore = rankScore(of: candScalar, in: frStartLetters) * 0.65
            enScore = rankScore(of: candScalar, in: enStartLetters) * 0.65
        }

        return languageProbabilities.french * frScore + languageProbabilities.english * enScore
    }

    /// Converts bigram likelihood into a subtle point-distance bias (0..5.5 pt) for edge/gap Voronoi resolution.
    public static func hitTargetBiasPoints(
        candidate: String,
        after previousCharacter: Character?,
        languageProbabilities: LanguageProbabilities = LanguageProbabilities(french: 0.5),
        maxBonusPoints: Double = 5.5
    ) -> Double {
        let s = nextLetterScore(
            candidate: candidate,
            after: previousCharacter,
            languageProbabilities: languageProbabilities
        )
        return s * maxBonusPoints
    }

    private static func rankScore(of char: Character, in ranked: String) -> Double {
        var pos = 0
        for ch in ranked {
            if ch == char {
                switch pos {
                case 0: return 1.0
                case 1: return 0.85
                case 2: return 0.70
                case 3...5: return 0.50
                default: return 0.30
                }
            }
            pos += 1
        }
        return 0.0
    }
}
