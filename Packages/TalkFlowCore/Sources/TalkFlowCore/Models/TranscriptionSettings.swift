import Foundation

/// Controls how long TalkFlow keeps the background audio session warm after a dictation.
/// Matches Wispr Flow's "Flow Session" duration preference.
public enum BackgroundSessionDuration: String, CaseIterable, Codable, Identifiable, Sendable {
    case closeImmediately = "immediate"
    case fiveMinutes = "5m"
    case fifteenMinutes = "15m"
    case thirtyMinutes = "30m"

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .closeImmediately: "Immédiat"
        case .fiveMinutes: "5 min"
        case .fifteenMinutes: "15 min"
        case .thirtyMinutes: "30 min"
        }
    }

    public var displayTitle: String {
        switch self {
        case .closeImmediately: "Fermer après chaque dictée"
        case .fiveMinutes: "Garder ouverte 5 min"
        case .fifteenMinutes: "Garder ouverte 15 min"
        case .thirtyMinutes: "Garder ouverte 30 min"
        }
    }

    public var helperDescription: String {
        switch self {
        case .closeImmediately:
            "Le micro se coupe instantanément dès que tu arrêtes de parler (aucun indicateur Dynamic Island en arrière-plan)."
        case .fiveMinutes, .fifteenMinutes, .thirtyMinutes:
            "Garde la session prête pendant \(shortLabel) pour dicter directement depuis le clavier sans rouvrir TalkFlow (indicateur micro actif sur la Dynamic Island)."
        }
    }

    public var keepsSessionWarm: Bool {
        self != .closeImmediately
    }

    public var timeoutSeconds: TimeInterval? {
        switch self {
        case .closeImmediately: nil
        case .fiveMinutes: 5 * 60
        case .fifteenMinutes: 15 * 60
        case .thirtyMinutes: 30 * 60
        }
    }
}

/// Impact generator weight for a keyboard tap (maps to `UIImpactFeedbackGenerator.FeedbackStyle`).
public enum KeyboardHapticWeight: String, Sendable, CaseIterable {
    case light
    case medium
    case heavy
}

/// Turns the 0.40–1.0 intensity slider into a perceptible haptic. Only scaling the
/// amplitude of a `.light` impact is barely felt on iPhone, so the slider walks
/// through three real weights, with the amplitude rising inside each tier.
public struct KeyboardHapticFeedback: Equatable, Sendable {
    public let weight: KeyboardHapticWeight
    public let intensity: Double

    public init(sliderValue: Double, strong: Bool = false) {
        let range = TranscriptionSettings.keyboardHapticsIntensityRange
        let clamped = TranscriptionSettings.clampedKeyboardHapticsIntensity(sliderValue)
        let t = (clamped - range.lowerBound) / (range.upperBound - range.lowerBound)
        let tier = min(2, Int(t * 3))
        let local = t * 3 - Double(tier)
        let base = 0.5 + 0.5 * local
        weight = KeyboardHapticWeight.allCases[tier]
        intensity = strong ? min(1, base + 0.14) : base
    }
}

public struct TranscriptionSettings: Codable, Equatable, Sendable {
    public static let defaultSystemPrompt = DictationStyle.natural.buildSystemPrompt()
    public static let defaultTalkflowServerBaseURL = "https://talk.contabo.youssef-aitelourf.com"
    public static let defaultMaxRecordingSeconds = 300
    /// Letter-key impact on `UIImpactFeedbackGenerator(.light)`. iOS 27 only exposes keyboard haptics as on/off; 0.68 sits a step above the previous 0.58 tick.
    public static let defaultKeyboardHapticsIntensity = 0.68
    public static let keyboardHapticsIntensityRange: ClosedRange<Double> = 0.40...1.0

    public static func clampedKeyboardHapticsIntensity(_ value: Double) -> Double {
        min(max(value, keyboardHapticsIntensityRange.lowerBound), keyboardHapticsIntensityRange.upperBound)
    }

    public var provider: TranscriptionProvider
    public var talkflowServerBaseURL: String
    public var modelByProvider: [String: String]
    public var style: DictationStyle
    public var keyboardLayout: KeyboardLayoutMode
    public var customDictionary: [String]
    public var snippets: [VoiceSnippet]
    public var customInstructions: String
    public var autoCopyToClipboard: Bool
    public var autoInsertFromKeyboard: Bool
    public var keyboardHapticsEnabled: Bool
    public var keyboardHapticsIntensity: Double
    public var frenchSpaceBeforePunctuation: Bool
    public var keyboardOneHandedMode: KeyboardOneHandedMode
    public var backgroundSessionDuration: BackgroundSessionDuration
    public var maxRecordingSeconds: Int
    /// Keeps music playing during keyboard dictation: the app records for the keyboard from a mixable "music standby" session, with the iPhone's built-in mic.
    public var keepMusicPlaying: Bool
    /// Deletes history entries older than 7 days unless the user kept them.
    public var historyAutoDeleteAfterWeek: Bool

    public init(
        provider: TranscriptionProvider = .googleAIStudio,
        talkflowServerBaseURL: String = TranscriptionSettings.defaultTalkflowServerBaseURL,
        modelByProvider: [String: String] = [:],
        style: DictationStyle = .natural,
        keyboardLayout: KeyboardLayoutMode = .azerty,
        customDictionary: [String] = [],
        snippets: [VoiceSnippet] = [],
        customInstructions: String = "",
        autoCopyToClipboard: Bool = true,
        autoInsertFromKeyboard: Bool = true,
        keyboardHapticsEnabled: Bool = true,
        keyboardHapticsIntensity: Double = TranscriptionSettings.defaultKeyboardHapticsIntensity,
        frenchSpaceBeforePunctuation: Bool = false,
        keyboardOneHandedMode: KeyboardOneHandedMode = .full,
        backgroundSessionDuration: BackgroundSessionDuration = .closeImmediately,
        maxRecordingSeconds: Int = TranscriptionSettings.defaultMaxRecordingSeconds,
        historyAutoDeleteAfterWeek: Bool = true,
        keepMusicPlaying: Bool = false
    ) {
        self.provider = provider
        self.talkflowServerBaseURL = talkflowServerBaseURL
        self.modelByProvider = modelByProvider
        self.style = style
        self.keyboardLayout = keyboardLayout
        self.customDictionary = customDictionary
        self.snippets = snippets
        self.customInstructions = customInstructions
        self.autoCopyToClipboard = autoCopyToClipboard
        self.autoInsertFromKeyboard = autoInsertFromKeyboard
        self.keyboardHapticsEnabled = keyboardHapticsEnabled
        self.keyboardHapticsIntensity = Self.clampedKeyboardHapticsIntensity(keyboardHapticsIntensity)
        self.frenchSpaceBeforePunctuation = frenchSpaceBeforePunctuation
        self.keyboardOneHandedMode = keyboardOneHandedMode
        self.backgroundSessionDuration = backgroundSessionDuration
        self.maxRecordingSeconds = maxRecordingSeconds
        self.historyAutoDeleteAfterWeek = historyAutoDeleteAfterWeek
        self.keepMusicPlaying = keepMusicPlaying
    }

    private enum CodingKeys: String, CodingKey {
        case provider
        case talkflowServerBaseURL
        case modelByProvider
        case style
        case keyboardLayout
        case customDictionary
        case snippets
        case customInstructions
        case autoCopyToClipboard
        case autoInsertFromKeyboard
        case keyboardHapticsEnabled
        case keyboardHapticsIntensity
        case frenchSpaceBeforePunctuation
        case keyboardOneHandedMode
        case backgroundSessionDuration
        case maxRecordingSeconds
        case historyAutoDeleteAfterWeek
        case keepMusicPlaying
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.provider = (try? container.decodeIfPresent(TranscriptionProvider.self, forKey: .provider)) ?? .googleAIStudio
        self.talkflowServerBaseURL = try container.decodeIfPresent(String.self, forKey: .talkflowServerBaseURL)
            ?? Self.defaultTalkflowServerBaseURL
        self.modelByProvider = try container.decodeIfPresent([String: String].self, forKey: .modelByProvider) ?? [:]
        self.style = try container.decodeIfPresent(DictationStyle.self, forKey: .style) ?? .natural
        self.keyboardLayout = try container.decodeIfPresent(KeyboardLayoutMode.self, forKey: .keyboardLayout) ?? .azerty
        self.customDictionary = try container.decodeIfPresent([String].self, forKey: .customDictionary) ?? []
        self.snippets = try container.decodeIfPresent([VoiceSnippet].self, forKey: .snippets) ?? []
        self.customInstructions = try container.decodeIfPresent(String.self, forKey: .customInstructions) ?? ""
        self.autoCopyToClipboard = try container.decodeIfPresent(Bool.self, forKey: .autoCopyToClipboard) ?? true
        self.autoInsertFromKeyboard = try container.decodeIfPresent(Bool.self, forKey: .autoInsertFromKeyboard) ?? true
        self.keyboardHapticsEnabled = try container.decodeIfPresent(Bool.self, forKey: .keyboardHapticsEnabled) ?? true
        let storedIntensity = try container.decodeIfPresent(Double.self, forKey: .keyboardHapticsIntensity)
        self.keyboardHapticsIntensity = Self.clampedKeyboardHapticsIntensity(storedIntensity ?? Self.defaultKeyboardHapticsIntensity)
        self.frenchSpaceBeforePunctuation = try container.decodeIfPresent(Bool.self, forKey: .frenchSpaceBeforePunctuation) ?? false
        self.keyboardOneHandedMode = (try? container.decodeIfPresent(KeyboardOneHandedMode.self, forKey: .keyboardOneHandedMode)) ?? .full
        self.backgroundSessionDuration = try container.decodeIfPresent(BackgroundSessionDuration.self, forKey: .backgroundSessionDuration) ?? .closeImmediately
        self.maxRecordingSeconds = try container.decodeIfPresent(Int.self, forKey: .maxRecordingSeconds) ?? Self.defaultMaxRecordingSeconds
        self.historyAutoDeleteAfterWeek = try container.decodeIfPresent(Bool.self, forKey: .historyAutoDeleteAfterWeek) ?? true
        self.keepMusicPlaying = try container.decodeIfPresent(Bool.self, forKey: .keepMusicPlaying) ?? false
    }

    public var activeModel: String {
        get {
            model(for: provider)
        }
        set {
            setModel(newValue, for: provider)
        }
    }

    public func model(for provider: TranscriptionProvider) -> String {
        let trimmed = modelByProvider[provider.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? provider.defaultModel : trimmed
    }

    public mutating func setModel(_ value: String, for provider: TranscriptionProvider) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            modelByProvider.removeValue(forKey: provider.rawValue)
        } else {
            modelByProvider[provider.rawValue] = trimmed
        }
    }

    public var effectiveSystemPrompt: String {
        style.buildSystemPrompt(
            customDictionary: customDictionary,
            snippets: snippets,
            customInstructions: customInstructions
        )
    }

    public var resolvedTalkflowServerBaseURL: String {
        let trimmed = talkflowServerBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? Self.defaultTalkflowServerBaseURL : trimmed
    }
}
