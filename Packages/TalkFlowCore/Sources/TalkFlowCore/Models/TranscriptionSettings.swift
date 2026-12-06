import Foundation

public struct TranscriptionSettings: Codable, Equatable, Sendable {
    public static let defaultSystemPrompt = DictationStyle.natural.buildSystemPrompt()
    public static let defaultMaxRecordingSeconds = 300

    public var provider: TranscriptionProvider
    public var modelByProvider: [String: String]
    public var style: DictationStyle
    public var keyboardLayout: KeyboardLayoutMode
    public var customDictionary: [String]
    public var snippets: [VoiceSnippet]
    public var customInstructions: String
    public var autoCopyToClipboard: Bool
    public var autoInsertFromKeyboard: Bool
    public var keyboardHapticsEnabled: Bool
    public var maxRecordingSeconds: Int

    public init(
        provider: TranscriptionProvider = .googleAIStudio,
        modelByProvider: [String: String] = [:],
        style: DictationStyle = .natural,
        keyboardLayout: KeyboardLayoutMode = .azerty,
        customDictionary: [String] = [],
        snippets: [VoiceSnippet] = [],
        customInstructions: String = "",
        autoCopyToClipboard: Bool = true,
        autoInsertFromKeyboard: Bool = true,
        keyboardHapticsEnabled: Bool = true,
        maxRecordingSeconds: Int = TranscriptionSettings.defaultMaxRecordingSeconds
    ) {
        self.provider = provider
        self.modelByProvider = modelByProvider
        self.style = style
        self.keyboardLayout = keyboardLayout
        self.customDictionary = customDictionary
        self.snippets = snippets
        self.customInstructions = customInstructions
        self.autoCopyToClipboard = autoCopyToClipboard
        self.autoInsertFromKeyboard = autoInsertFromKeyboard
        self.keyboardHapticsEnabled = keyboardHapticsEnabled
        self.maxRecordingSeconds = maxRecordingSeconds
    }

    private enum CodingKeys: String, CodingKey {
        case provider
        case modelByProvider
        case style
        case keyboardLayout
        case customDictionary
        case snippets
        case customInstructions
        case autoCopyToClipboard
        case autoInsertFromKeyboard
        case keyboardHapticsEnabled
        case maxRecordingSeconds
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.provider = try container.decodeIfPresent(TranscriptionProvider.self, forKey: .provider) ?? .googleAIStudio
        self.modelByProvider = try container.decodeIfPresent([String: String].self, forKey: .modelByProvider) ?? [:]
        self.style = try container.decodeIfPresent(DictationStyle.self, forKey: .style) ?? .natural
        self.keyboardLayout = try container.decodeIfPresent(KeyboardLayoutMode.self, forKey: .keyboardLayout) ?? .azerty
        self.customDictionary = try container.decodeIfPresent([String].self, forKey: .customDictionary) ?? []
        self.snippets = try container.decodeIfPresent([VoiceSnippet].self, forKey: .snippets) ?? []
        self.customInstructions = try container.decodeIfPresent(String.self, forKey: .customInstructions) ?? ""
        self.autoCopyToClipboard = try container.decodeIfPresent(Bool.self, forKey: .autoCopyToClipboard) ?? true
        self.autoInsertFromKeyboard = try container.decodeIfPresent(Bool.self, forKey: .autoInsertFromKeyboard) ?? true
        self.keyboardHapticsEnabled = try container.decodeIfPresent(Bool.self, forKey: .keyboardHapticsEnabled) ?? true
        self.maxRecordingSeconds = try container.decodeIfPresent(Int.self, forKey: .maxRecordingSeconds) ?? Self.defaultMaxRecordingSeconds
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
}
