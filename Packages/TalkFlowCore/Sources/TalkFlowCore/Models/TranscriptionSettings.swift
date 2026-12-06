import Foundation

public struct TranscriptionSettings: Codable, Equatable, Sendable {
    public static let defaultSystemPrompt = DictationStyle.natural.buildSystemPrompt()
    public static let defaultMaxRecordingSeconds = 300

    public var provider: TranscriptionProvider
    public var modelByProvider: [String: String]
    public var style: DictationStyle
    public var customDictionary: [String]
    public var customInstructions: String
    public var autoCopyToClipboard: Bool
    public var autoInsertFromKeyboard: Bool
    public var maxRecordingSeconds: Int

    public init(
        provider: TranscriptionProvider = .googleAIStudio,
        modelByProvider: [String: String] = [:],
        style: DictationStyle = .natural,
        customDictionary: [String] = [],
        customInstructions: String = "",
        autoCopyToClipboard: Bool = true,
        autoInsertFromKeyboard: Bool = true,
        maxRecordingSeconds: Int = TranscriptionSettings.defaultMaxRecordingSeconds
    ) {
        self.provider = provider
        self.modelByProvider = modelByProvider
        self.style = style
        self.customDictionary = customDictionary
        self.customInstructions = customInstructions
        self.autoCopyToClipboard = autoCopyToClipboard
        self.autoInsertFromKeyboard = autoInsertFromKeyboard
        self.maxRecordingSeconds = maxRecordingSeconds
    }

    private enum CodingKeys: String, CodingKey {
        case provider
        case modelByProvider
        case style
        case customDictionary
        case customInstructions
        case autoCopyToClipboard
        case autoInsertFromKeyboard
        case maxRecordingSeconds
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.provider = try container.decodeIfPresent(TranscriptionProvider.self, forKey: .provider) ?? .googleAIStudio
        self.modelByProvider = try container.decodeIfPresent([String: String].self, forKey: .modelByProvider) ?? [:]
        self.style = try container.decodeIfPresent(DictationStyle.self, forKey: .style) ?? .natural
        self.customDictionary = try container.decodeIfPresent([String].self, forKey: .customDictionary) ?? []
        self.customInstructions = try container.decodeIfPresent(String.self, forKey: .customInstructions) ?? ""
        self.autoCopyToClipboard = try container.decodeIfPresent(Bool.self, forKey: .autoCopyToClipboard) ?? true
        self.autoInsertFromKeyboard = try container.decodeIfPresent(Bool.self, forKey: .autoInsertFromKeyboard) ?? true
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
            customInstructions: customInstructions
        )
    }
}
