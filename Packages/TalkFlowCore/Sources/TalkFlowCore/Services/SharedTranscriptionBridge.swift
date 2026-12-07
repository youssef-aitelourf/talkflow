import Foundation

public struct SharedKeyboardTranscriptionConfig: Codable, Equatable, Sendable {
    public let provider: TranscriptionProvider
    public let hostedAPIBaseURL: String
    public let model: String
    public let apiKey: String
    public let systemPrompt: String
    public let customDictionary: [String]
    public let snippets: [VoiceSnippet]
    public let customInstructions: String
    public let updatedAt: Date

    public init(
        provider: TranscriptionProvider = .hostedAPI,
        hostedAPIBaseURL: String = TranscriptionSettings.defaultHostedAPIBaseURL,
        model: String,
        apiKey: String,
        systemPrompt: String,
        customDictionary: [String] = [],
        snippets: [VoiceSnippet] = [],
        customInstructions: String = "",
        updatedAt: Date = Date()
    ) {
        self.provider = provider
        self.hostedAPIBaseURL = hostedAPIBaseURL
        self.model = model
        self.apiKey = apiKey
        self.systemPrompt = systemPrompt
        self.customDictionary = customDictionary
        self.snippets = snippets
        self.customInstructions = customInstructions
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case provider, hostedAPIBaseURL, model, apiKey, systemPrompt, customDictionary, snippets, customInstructions, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.provider = try c.decode(TranscriptionProvider.self, forKey: .provider)
        let decodedURL = try c.decodeIfPresent(String.self, forKey: .hostedAPIBaseURL)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.hostedAPIBaseURL = decodedURL.isEmpty ? TranscriptionSettings.defaultHostedAPIBaseURL : decodedURL
        self.model = try c.decode(String.self, forKey: .model)
        self.apiKey = try c.decode(String.self, forKey: .apiKey)
        self.systemPrompt = try c.decode(String.self, forKey: .systemPrompt)
        self.customDictionary = try c.decodeIfPresent([String].self, forKey: .customDictionary) ?? []
        self.snippets = try c.decodeIfPresent([VoiceSnippet].self, forKey: .snippets) ?? []
        self.customInstructions = try c.decodeIfPresent(String.self, forKey: .customInstructions) ?? ""
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    public var isUsable: Bool {
        let hasKey = !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if provider == .hostedAPI {
            return hasKey && !hostedAPIBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return hasKey
    }

    /// Rebuilds the prompt dynamically when the user switches tone/style right inside the keyboard menu.
    public func effectiveSystemPrompt(for style: DictationStyle) -> String {
        style.buildSystemPrompt(
            customDictionary: customDictionary,
            snippets: snippets,
            customInstructions: customInstructions
        )
    }
}

public struct SharedDictationPayload: Codable, Equatable, Sendable {
    public let id: UUID
    public let text: String
    public let createdAt: Date
    public let style: DictationStyle
    public let sourceWasKeyboard: Bool

    public init(
        id: UUID = UUID(),
        text: String,
        createdAt: Date = Date(),
        style: DictationStyle,
        sourceWasKeyboard: Bool
    ) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
        self.style = style
        self.sourceWasKeyboard = sourceWasKeyboard
    }

    public func isFresh(within seconds: TimeInterval = 180, now: Date = Date()) -> Bool {
        now.timeIntervalSince(createdAt) <= seconds
    }
}

/// Bridges state between the host app and the Custom Keyboard Extension.
/// Automatically discovers SideStore / AltStore rewritten App Groups when available,
/// and degrades gracefully when a free Apple account does not provision an App Group
/// (in which case the keyboard falls back to UIPasteboard with Full Access).
public final class SharedTranscriptionBridge {
    private static let latestPayloadKey = "talkflow.bridge.latestPayload.v1"
    private static let lastInsertedIDKey = "talkflow.bridge.lastInsertedID.v1"
    private static let preferredStyleKey = "talkflow.bridge.preferredStyle.v1"
    private static let preferredLayoutKey = "talkflow.bridge.preferredLayout.v1"
    private static let keyboardHapticsKey = "talkflow.bridge.keyboardHaptics.v1"
    private static let keyboardConfigKey = "talkflow.bridge.keyboardConfig.v1"
    private static let keyboardHistoryQueueKey = "talkflow.bridge.keyboardHistoryQueue.v1"

    public let appGroupID: String?
    private let defaults: UserDefaults?

    public init(appGroupID: String? = SharedTranscriptionBridge.discoverAppGroupID()) {
        self.appGroupID = appGroupID
        if let appGroupID, let shared = UserDefaults(suiteName: appGroupID) {
            self.defaults = shared
        } else {
            self.defaults = nil
        }
    }

    /// Testing initializer with an explicit UserDefaults suite.
    public init(defaults: UserDefaults, appGroupID: String? = "group.talkflow.test") {
        self.appGroupID = appGroupID
        self.defaults = defaults
    }

    public var isAppGroupAvailable: Bool {
        defaults != nil
    }

    public func publish(_ payload: SharedDictationPayload) {
        guard let defaults, let data = try? JSONEncoder().encode(payload) else {
            return
        }
        defaults.set(data, forKey: Self.latestPayloadKey)
    }

    public func readLatestPayload() -> SharedDictationPayload? {
        guard let defaults,
              let data = defaults.data(forKey: Self.latestPayloadKey),
              let payload = try? JSONDecoder().decode(SharedDictationPayload.self, from: data)
        else {
            return nil
        }
        return payload
    }

    public func readPendingPayload(maxAgeSeconds: TimeInterval = 180, now: Date = Date()) -> SharedDictationPayload? {
        guard let payload = readLatestPayload(),
              payload.isFresh(within: maxAgeSeconds, now: now)
        else {
            return nil
        }
        let lastInserted = defaults?.string(forKey: Self.lastInsertedIDKey)
        if lastInserted == payload.id.uuidString {
            return nil
        }
        return payload
    }

    public func markInserted(id: UUID) {
        defaults?.set(id.uuidString, forKey: Self.lastInsertedIDKey)
    }

    public func savePreferredStyle(_ style: DictationStyle) {
        defaults?.set(style.rawValue, forKey: Self.preferredStyleKey)
    }

    public func readPreferredStyle() -> DictationStyle? {
        guard let raw = defaults?.string(forKey: Self.preferredStyleKey) else {
            return nil
        }
        return DictationStyle(rawValue: raw)
    }

    public func savePreferredLayout(_ layout: KeyboardLayoutMode) {
        defaults?.set(layout.rawValue, forKey: Self.preferredLayoutKey)
    }

    public func readPreferredLayout() -> KeyboardLayoutMode? {
        guard let raw = defaults?.string(forKey: Self.preferredLayoutKey) else {
            return nil
        }
        return KeyboardLayoutMode(rawValue: raw)
    }

    public func saveKeyboardHapticsEnabled(_ enabled: Bool) {
        defaults?.set(enabled, forKey: Self.keyboardHapticsKey)
    }

    public func readKeyboardHapticsEnabled() -> Bool? {
        guard let defaults, defaults.object(forKey: Self.keyboardHapticsKey) != nil else {
            return nil
        }
        return defaults.bool(forKey: Self.keyboardHapticsKey)
    }

    public func saveKeyboardConfig(_ config: SharedKeyboardTranscriptionConfig) {
        guard let defaults, let data = try? JSONEncoder().encode(config) else {
            return
        }
        defaults.set(data, forKey: Self.keyboardConfigKey)
    }

    public func clearKeyboardConfig() {
        defaults?.removeObject(forKey: Self.keyboardConfigKey)
    }

    public func readKeyboardConfig() -> SharedKeyboardTranscriptionConfig? {
        guard let defaults,
              let data = defaults.data(forKey: Self.keyboardConfigKey),
              let config = try? JSONDecoder().decode(SharedKeyboardTranscriptionConfig.self, from: data)
        else {
            return nil
        }
        return config
    }

    /// Queues a dictation completed inside the keyboard extension so the host app imports it into History & Stats.
    public func appendKeyboardHistoryRecord(_ record: TranscriptionRecord) {
        guard let defaults else { return }
        var queue = readKeyboardHistoryQueue()
        queue.append(record)
        if queue.count > 50 {
            queue.removeFirst(queue.count - 50)
        }
        if let data = try? JSONEncoder().encode(queue) {
            defaults.set(data, forKey: Self.keyboardHistoryQueueKey)
        }
    }

    /// Drains all keyboard-originated dictation records so the host app can merge them into `TranscriptionHistoryStore`.
    public func drainKeyboardHistoryRecords() -> [TranscriptionRecord] {
        guard let defaults else { return [] }
        let records = readKeyboardHistoryQueue()
        if !records.isEmpty {
            defaults.removeObject(forKey: Self.keyboardHistoryQueueKey)
        }
        return records
    }

    private func readKeyboardHistoryQueue() -> [TranscriptionRecord] {
        guard let defaults,
              let data = defaults.data(forKey: Self.keyboardHistoryQueueKey),
              let decoded = try? JSONDecoder().decode([TranscriptionRecord].self, from: data)
        else {
            return []
        }
        return decoded
    }

    public static func discoverAppGroupID(bundle: Bundle = .main) -> String? {
        var candidates: [String] = []

        if let altGroups = bundle.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] {
            candidates.append(contentsOf: altGroups)
        }

        if let bundleID = bundle.bundleIdentifier, !bundleID.isEmpty {
            let rootBundleID: String
            if bundleID.hasSuffix(".keyboard") {
                rootBundleID = String(bundleID.dropLast(".keyboard".count))
            } else {
                rootBundleID = bundleID
            }
            candidates.append("group.\(rootBundleID)")
        }

        for candidate in candidates {
            if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: candidate) != nil {
                return candidate
            }
        }

        return nil
    }
}
