import CryptoKit
import Foundation
import Security

public struct SharedKeyboardTranscriptionConfig: Codable, Equatable, Sendable {
    public let provider: TranscriptionProvider
    public let model: String
    public let apiKey: String
    public let serverBaseURL: String?
    public let systemPrompt: String
    public let customDictionary: [String]
    public let snippets: [VoiceSnippet]
    public let customInstructions: String
    public let updatedAt: Date

    public init(
        provider: TranscriptionProvider,
        model: String,
        apiKey: String,
        serverBaseURL: String? = nil,
        systemPrompt: String,
        customDictionary: [String] = [],
        snippets: [VoiceSnippet] = [],
        customInstructions: String = "",
        updatedAt: Date = Date()
    ) {
        self.provider = provider
        self.model = model
        self.apiKey = apiKey
        self.serverBaseURL = serverBaseURL
        self.systemPrompt = systemPrompt
        self.customDictionary = customDictionary
        self.snippets = snippets
        self.customInstructions = customInstructions
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case provider, model, apiKey, serverBaseURL, systemPrompt, customDictionary, snippets, customInstructions, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.provider = (try? c.decode(TranscriptionProvider.self, forKey: .provider)) ?? .googleAIStudio
        self.model = try c.decode(String.self, forKey: .model)
        self.apiKey = try c.decode(String.self, forKey: .apiKey)
        self.serverBaseURL = try c.decodeIfPresent(String.self, forKey: .serverBaseURL)
        self.systemPrompt = try c.decode(String.self, forKey: .systemPrompt)
        self.customDictionary = try c.decodeIfPresent([String].self, forKey: .customDictionary) ?? []
        self.snippets = try c.decodeIfPresent([VoiceSnippet].self, forKey: .snippets) ?? []
        self.customInstructions = try c.decodeIfPresent(String.self, forKey: .customInstructions) ?? ""
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    public var isUsable: Bool {
        let tokenOK = !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard tokenOK else { return false }
        if provider == .talkflowServer {
            let url = (serverBaseURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return !url.isEmpty
        }
        return true
    }

    public var resolvedServerBaseURL: String {
        let trimmed = (serverBaseURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? TranscriptionSettings.defaultTalkflowServerBaseURL : trimmed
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
    private static let keyboardHapticsIntensityKey = "talkflow.bridge.keyboardHapticsIntensity.v1"
    private static let frenchSpacePunctuationKey = "talkflow.bridge.frenchSpacePunctuation.v1"
    private static let oneHandedModeKey = "talkflow.bridge.oneHandedMode.v1"
    private static let keyboardConfigKey = "talkflow.bridge.keyboardConfig.v1"
    private static let userProfileKey = "talkflow.bridge.userProfile.v1"
    private static let keyboardHistoryQueueKey = "talkflow.bridge.keyboardHistoryQueue.v1"
    private static let encryptedConfigFileName = "kb_config.enc"
    private static let encryptedProfileFileName = "kb_profile.enc"
    private static let keyboardHistoryQueueFileName = "kb_history_queue.json"
    private static let latestPayloadFileName = "kb_latest_payload.json"
    private static let keyboardHapticsFileName = "kb_haptics.json"
    private static let bridgeKeyFileName = "bridge.key"
    private static let bridgeAuthTokenFileName = "flow_bridge.tok"

    public let appGroupID: String?
    private let defaults: UserDefaults?
    private let secureContainerDir: URL?

    public init(appGroupID: String? = SharedTranscriptionBridge.discoverAppGroupID()) {
        self.appGroupID = appGroupID
        if let appGroupID, let shared = UserDefaults(suiteName: appGroupID) {
            self.defaults = shared
            self.secureContainerDir = FileManager.default
                .containerURL(forSecurityApplicationGroupIdentifier: appGroupID)?
                .appendingPathComponent("SecureBridge", isDirectory: true)
        } else {
            self.defaults = nil
            self.secureContainerDir = nil
        }
    }

    /// Testing initializer with an explicit UserDefaults suite and optional container directory.
    public init(defaults: UserDefaults, appGroupID: String? = "group.talkflow.test", containerDir: URL? = nil) {
        self.appGroupID = appGroupID
        self.defaults = defaults
        self.secureContainerDir = containerDir
    }

    public var isAppGroupAvailable: Bool {
        defaults != nil || secureContainerDir != nil
    }

    public func publish(_ payload: SharedDictationPayload) {
        guard let data = try? JSONEncoder().encode(payload) else {
            return
        }
        // Write atomically to the shared App Group container first (instant cross-process visibility, zero cfprefsd lag)
        if let dir = ensureSecureContainerDir() {
            let fileURL = dir.appendingPathComponent(Self.latestPayloadFileName)
            try? data.write(to: fileURL, options: Self.secureWriteOptions)
            Self.excludeFromBackup(fileURL)
        }
        defaults?.set(data, forKey: Self.latestPayloadKey)
    }

    public func readLatestPayload() -> SharedDictationPayload? {
        var filePayload: SharedDictationPayload?
        if let dir = secureContainerDir {
            let fileURL = dir.appendingPathComponent(Self.latestPayloadFileName)
            if let data = try? Data(contentsOf: fileURL),
               let decoded = try? JSONDecoder().decode(SharedDictationPayload.self, from: data) {
                filePayload = decoded
            }
        }
        var defaultsPayload: SharedDictationPayload?
        if let defaults,
           let data = defaults.data(forKey: Self.latestPayloadKey),
           let decoded = try? JSONDecoder().decode(SharedDictationPayload.self, from: data) {
            defaultsPayload = decoded
        }
        switch (filePayload, defaultsPayload) {
        case let (f?, d?):
            return f.createdAt >= d.createdAt ? f : d
        case let (f?, nil):
            return f
        case let (nil, d?):
            return d
        case (nil, nil):
            return nil
        }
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

    /// Haptic prefs are mirrored into a small file in the App Group container: the keyboard
    /// extension process can keep serving a stale cfprefsd value for `UserDefaults`, so a new
    /// intensity chosen in the app would otherwise never reach the keyboard until it is killed.
    private struct KeyboardHapticsFile: Codable {
        var enabled: Bool?
        var intensity: Double?
    }

    private func readKeyboardHapticsFile() -> KeyboardHapticsFile? {
        guard let dir = secureContainerDir,
              let data = try? Data(contentsOf: dir.appendingPathComponent(Self.keyboardHapticsFileName))
        else { return nil }
        return try? JSONDecoder().decode(KeyboardHapticsFile.self, from: data)
    }

    private func updateKeyboardHapticsFile(_ mutate: (inout KeyboardHapticsFile) -> Void) {
        guard let dir = ensureSecureContainerDir() else { return }
        var file = readKeyboardHapticsFile() ?? KeyboardHapticsFile()
        mutate(&file)
        guard let data = try? JSONEncoder().encode(file) else { return }
        let fileURL = dir.appendingPathComponent(Self.keyboardHapticsFileName)
        try? data.write(to: fileURL, options: Self.secureWriteOptions)
        Self.excludeFromBackup(fileURL)
    }

    public func saveKeyboardHapticsEnabled(_ enabled: Bool) {
        updateKeyboardHapticsFile { $0.enabled = enabled }
        defaults?.set(enabled, forKey: Self.keyboardHapticsKey)
    }

    public func readKeyboardHapticsEnabled() -> Bool? {
        if let enabled = readKeyboardHapticsFile()?.enabled {
            return enabled
        }
        guard let defaults, defaults.object(forKey: Self.keyboardHapticsKey) != nil else {
            return nil
        }
        return defaults.bool(forKey: Self.keyboardHapticsKey)
    }

    public func saveKeyboardHapticsIntensity(_ intensity: Double) {
        let clamped = TranscriptionSettings.clampedKeyboardHapticsIntensity(intensity)
        updateKeyboardHapticsFile { $0.intensity = clamped }
        defaults?.set(clamped, forKey: Self.keyboardHapticsIntensityKey)
    }

    public func readKeyboardHapticsIntensity() -> Double? {
        if let intensity = readKeyboardHapticsFile()?.intensity {
            return TranscriptionSettings.clampedKeyboardHapticsIntensity(intensity)
        }
        guard let defaults, defaults.object(forKey: Self.keyboardHapticsIntensityKey) != nil else {
            return nil
        }
        return TranscriptionSettings.clampedKeyboardHapticsIntensity(
            defaults.double(forKey: Self.keyboardHapticsIntensityKey)
        )
    }

    public func saveFrenchSpaceBeforePunctuation(_ enabled: Bool) {
        defaults?.set(enabled, forKey: Self.frenchSpacePunctuationKey)
    }

    public func readFrenchSpaceBeforePunctuation() -> Bool {
        defaults?.bool(forKey: Self.frenchSpacePunctuationKey) ?? false
    }

    public func saveOneHandedMode(_ mode: KeyboardOneHandedMode) {
        defaults?.set(mode.rawValue, forKey: Self.oneHandedModeKey)
    }

    public func readOneHandedMode() -> KeyboardOneHandedMode {
        guard let raw = defaults?.string(forKey: Self.oneHandedModeKey),
              let mode = KeyboardOneHandedMode(rawValue: raw) else {
            return .full
        }
        return mode
    }

    /// Saves personal user AutoFill profile encrypted with AES-GCM inside the App Group SecureBridge container (K6.4).
    /// Never logged, never transmitted over the network, excluded from iCloud/iTunes backup.
    public func saveUserProfile(_ profile: UserProfileInfo) {
        guard let data = try? JSONEncoder().encode(profile) else { return }
        defaults?.removeObject(forKey: Self.userProfileKey)
        if let dir = ensureSecureContainerDir(),
           let key = loadOrCreateBridgeKey(in: dir),
           let sealed = try? AES.GCM.seal(data, using: key).combined {
            let fileURL = dir.appendingPathComponent(Self.encryptedProfileFileName)
            try? sealed.write(to: fileURL, options: Self.secureWriteOptions)
            Self.excludeFromBackup(fileURL)
            return
        }
        // Fallback for unit-test UserDefaults suites without a filesystem container
        defaults?.set(data, forKey: Self.userProfileKey)
    }

    public func readUserProfile() -> UserProfileInfo {
        if let dir = secureContainerDir {
            let fileURL = dir.appendingPathComponent(Self.encryptedProfileFileName)
            if let sealedData = try? Data(contentsOf: fileURL),
               let key = loadBridgeKey(in: dir),
               let box = try? AES.GCM.SealedBox(combined: sealedData),
               let plaintext = try? AES.GCM.open(box, using: key),
               let profile = try? JSONDecoder().decode(UserProfileInfo.self, from: plaintext) {
                return profile
            }
        }
        if let defaults,
           let data = defaults.data(forKey: Self.userProfileKey),
           let profile = try? JSONDecoder().decode(UserProfileInfo.self, from: data) {
            return profile
        }
        return UserProfileInfo()
    }

    public func saveKeyboardConfig(_ config: SharedKeyboardTranscriptionConfig) {
        guard let data = try? JSONEncoder().encode(config) else {
            return
        }
        // Always scrub any legacy plaintext copy from UserDefaults
        defaults?.removeObject(forKey: Self.keyboardConfigKey)

        if let dir = ensureSecureContainerDir(),
           let key = loadOrCreateBridgeKey(in: dir),
           let sealed = try? AES.GCM.seal(data, using: key).combined {
            let fileURL = dir.appendingPathComponent(Self.encryptedConfigFileName)
            try? sealed.write(to: fileURL, options: Self.secureWriteOptions)
            Self.excludeFromBackup(fileURL)
            return
        }
        // Fallback for unit-test UserDefaults suites without an App Group filesystem container
        defaults?.set(data, forKey: Self.keyboardConfigKey)
    }

    public func clearKeyboardConfig() {
        defaults?.removeObject(forKey: Self.keyboardConfigKey)
        if let dir = secureContainerDir {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(Self.encryptedConfigFileName))
        }
    }

    public func readKeyboardConfig() -> SharedKeyboardTranscriptionConfig? {
        if let dir = secureContainerDir {
            let fileURL = dir.appendingPathComponent(Self.encryptedConfigFileName)
            if let sealedData = try? Data(contentsOf: fileURL),
               let key = loadBridgeKey(in: dir),
               let box = try? AES.GCM.SealedBox(combined: sealedData),
               let plaintext = try? AES.GCM.open(box, using: key),
               let config = try? JSONDecoder().decode(SharedKeyboardTranscriptionConfig.self, from: plaintext) {
                return config
            }
        }
        // Seamless one-time migration from legacy UserDefaults cache (and unit-test fallback)
        guard let defaults,
              let data = defaults.data(forKey: Self.keyboardConfigKey),
              let config = try? JSONDecoder().decode(SharedKeyboardTranscriptionConfig.self, from: data)
        else {
            return nil
        }
        if secureContainerDir != nil {
            saveKeyboardConfig(config)
        }
        return config
    }

    /// Per-install random 256-bit secret shared strictly between TalkFlowApp and TalkFlowKeyboard
    /// to authenticate local loopback FlowSessionServer calls.
    /// When no App Group container or UserDefaults suite is provisioned (e.g. free SideStore builds),
    /// falls back to a deterministic per-install token derived from the root bundle identifier.
    public func loadOrCreateFlowBridgeToken() -> String {
        if let dir = ensureSecureContainerDir() {
            let tokenURL = dir.appendingPathComponent(Self.bridgeAuthTokenFileName)
            if let existing = try? String(contentsOf: tokenURL, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
               existing.count >= 32 {
                return existing
            }
            let generated = Self.randomHexToken(byteCount: 32)
            try? Data(generated.utf8).write(to: tokenURL, options: Self.secureWriteOptions)
            Self.excludeFromBackup(tokenURL)
            return generated
        }
        if let defaults {
            let fallbackKey = "talkflow.bridge.flowToken.v1"
            if let existing = defaults.string(forKey: fallbackKey), existing.count >= 32 {
                return existing
            }
            let generated = Self.randomHexToken(byteCount: 32)
            defaults.set(generated, forKey: fallbackKey)
            return generated
        }
        return Self.derivedFallbackBridgeToken(bundleIdentifier: Bundle.main.bundleIdentifier)
    }

    public static func normalizedRootBundleID(from bundleIdentifier: String?) -> String {
        let trimmed = (bundleIdentifier ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "com.youssef.talkflow" }
        let segments = trimmed.split(separator: ".").filter { $0 != "keyboard" }
        let normalized = segments.joined(separator: ".")
        return normalized.isEmpty ? "com.youssef.talkflow" : normalized
    }

    public static func derivedFallbackBridgeToken(bundleIdentifier: String?) -> String {
        let rootBundleID = normalizedRootBundleID(from: bundleIdentifier)
        let digest = SHA256.hash(data: Data("talkflow.sidestore.loopback.v1:\(rootBundleID)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func ensureSecureContainerDir() -> URL? {
        guard let dir = secureContainerDir else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Self.excludeFromBackup(dir)
        return dir
    }

    private func loadBridgeKey(in dir: URL) -> SymmetricKey? {
        let keyURL = dir.appendingPathComponent(Self.bridgeKeyFileName)
        guard let raw = try? Data(contentsOf: keyURL), raw.count == 32 else { return nil }
        return SymmetricKey(data: raw)
    }

    private func loadOrCreateBridgeKey(in dir: URL) -> SymmetricKey? {
        if let existing = loadBridgeKey(in: dir) {
            return existing
        }
        let key = SymmetricKey(size: .bits256)
        let keyData = key.withUnsafeBytes { Data($0) }
        let keyURL = dir.appendingPathComponent(Self.bridgeKeyFileName)
        do {
            try keyData.write(to: keyURL, options: Self.secureWriteOptions)
            Self.excludeFromBackup(keyURL)
            return key
        } catch {
            return nil
        }
    }

    private static var secureWriteOptions: Data.WritingOptions {
        #if os(iOS)
        return [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        return [.atomic]
        #endif
    }

    private static func excludeFromBackup(_ url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }

    private static func randomHexToken(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Queues a dictation completed inside the keyboard extension so the host app imports it into History & Stats.
    /// Writes atomically to a file in the shared App Group container (with `UserDefaults` fallback) so records
    /// survive immediate keyboard extension termination and are visible instantaneously to the host app.
    public func appendKeyboardHistoryRecord(_ record: TranscriptionRecord) {
        var queue = readKeyboardHistoryQueue()
        if !queue.contains(where: { $0.id == record.id }) {
            queue.append(record)
        }
        if queue.count > 100 {
            queue.removeFirst(queue.count - 100)
        }
        guard let data = try? JSONEncoder().encode(queue) else { return }
        if let dir = ensureSecureContainerDir() {
            let fileURL = dir.appendingPathComponent(Self.keyboardHistoryQueueFileName)
            try? data.write(to: fileURL, options: Self.secureWriteOptions)
            Self.excludeFromBackup(fileURL)
            defaults?.removeObject(forKey: Self.keyboardHistoryQueueKey)
        } else {
            defaults?.set(data, forKey: Self.keyboardHistoryQueueKey)
        }
    }

    /// Drains all keyboard-originated dictation records (both atomic file and legacy `UserDefaults` queue)
    /// so the host app can merge them reliably into `TranscriptionHistoryStore`.
    public func drainKeyboardHistoryRecords() -> [TranscriptionRecord] {
        let records = readKeyboardHistoryQueue()
        if let dir = secureContainerDir {
            let fileURL = dir.appendingPathComponent(Self.keyboardHistoryQueueFileName)
            try? FileManager.default.removeItem(at: fileURL)
        }
        defaults?.removeObject(forKey: Self.keyboardHistoryQueueKey)
        return records
    }

    private func readKeyboardHistoryQueue() -> [TranscriptionRecord] {
        var merged: [TranscriptionRecord] = []
        var seen = Set<UUID>()

        if let dir = secureContainerDir {
            let fileURL = dir.appendingPathComponent(Self.keyboardHistoryQueueFileName)
            if let data = try? Data(contentsOf: fileURL),
               let decoded = try? JSONDecoder().decode([TranscriptionRecord].self, from: data) {
                for rec in decoded where seen.insert(rec.id).inserted {
                    merged.append(rec)
                }
            }
        }
        if let defaults,
           let data = defaults.data(forKey: Self.keyboardHistoryQueueKey),
           let decoded = try? JSONDecoder().decode([TranscriptionRecord].self, from: data) {
            for rec in decoded where seen.insert(rec.id).inserted {
                merged.append(rec)
            }
        }
        return merged.sorted { $0.createdAt < $1.createdAt }
    }

    public static func discoverAppGroupID(bundle: Bundle = .main) -> String? {
        var candidates: [String] = []

        if let altGroups = bundle.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] {
            candidates.append(contentsOf: altGroups)
        }

        if let bundleID = bundle.bundleIdentifier, !bundleID.isEmpty {
            let rootBundleID = normalizedRootBundleID(from: bundleID)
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
