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

/// Identifies which keyboard extension owns a paired loopback token.
/// Both extensions live in separate Keychains without an App Group, so each one pairs separately.
public enum KeyboardPairingRole: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case full
    case voice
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

    private static let pairedBridgeTokenAccount = "paired_bridge_token"
    private static let pairedBridgeTokensAccount = "paired_bridge_tokens"
    private static let pairedBridgeRolesAccount = "paired_bridge_roles"
    private static let maxPairedBridgeTokens = 4
    public static let pairKeychainService = "com.youssef.talkflow.bridge.pair"

    public let appGroupID: String?
    private let defaults: UserDefaults?
    private let secureContainerDir: URL?
    private let pairSecretStore: (any SecretStoring)?
    private let ephemeralBridgeToken: String

    public init(
        appGroupID: String? = SharedTranscriptionBridge.discoverAppGroupID(),
        pairSecretStore: (any SecretStoring)? = KeychainSecretStore(service: SharedTranscriptionBridge.pairKeychainService)
    ) {
        self.appGroupID = appGroupID
        self.pairSecretStore = pairSecretStore
        self.ephemeralBridgeToken = Self.generateRandomBridgeToken()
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
    public init(
        defaults: UserDefaults,
        appGroupID: String? = "group.talkflow.test",
        containerDir: URL? = nil,
        pairSecretStore: (any SecretStoring)? = nil
    ) {
        self.appGroupID = appGroupID
        self.defaults = defaults
        self.secureContainerDir = containerDir
        self.pairSecretStore = pairSecretStore
        self.ephemeralBridgeToken = Self.generateRandomBridgeToken()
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
              payload.sourceWasKeyboard == true,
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

    public func isMarkedInserted(id: UUID) -> Bool {
        defaults?.string(forKey: Self.lastInsertedIDKey) == id.uuidString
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

    public static func generateRandomBridgeToken() -> String {
        randomHexToken(byteCount: 32)
    }

    public static func isValidBridgeToken(_ token: String) -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.count == 64 else { return false }
        return trimmed.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    public static func extractPairingToken(from text: String) -> String? {
        let marker = "TFPAIR:"
        guard let range = text.range(of: marker) else { return nil }
        let suffix = text[range.upperBound...]
        guard suffix.count >= 64 else { return nil }
        let candidate = String(suffix.prefix(64)).lowercased()
        return isValidBridgeToken(candidate) ? candidate : nil
    }

    /// Text the keyboard must insert right after the `TFPAIR:` prefix already present in the app field.
    /// Never include `TFPAIR:` here: the keyboard appends to the field, it does not replace it.
    public static func pairingInsertionPayload(for token: String, role: KeyboardPairingRole) -> String {
        switch role {
        case .full:
            return token
        case .voice:
            return "\(token):voice"
        }
    }

    /// `TalkFlow Voix` appends `:voice` after its 64-hex token so the app can track both keyboards separately.
    public static func extractPairingRole(from text: String) -> KeyboardPairingRole {
        let marker = "TFPAIR:"
        guard let range = text.range(of: marker) else { return .full }
        let suffix = text[range.upperBound...]
        guard suffix.count > 64 else { return .full }
        let trailing = suffix.dropFirst(64).lowercased()
        return trailing.hasPrefix(":voice") ? .voice : .full
    }

    /// Legacy entry point: keeps every previously paired token (up to 4) without role tracking.
    @discardableResult
    public func savePairedBridgeToken(_ token: String) -> Bool {
        let normalized = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.isValidBridgeToken(normalized) else { return false }
        let previousSingleToken = readPairedBridgeToken()
        var tokens = storedPairedBridgeTokens()
        if tokens.isEmpty, let previousSingleToken, previousSingleToken != normalized {
            tokens.append(previousSingleToken)
        }
        tokens.removeAll { $0 == normalized }
        tokens.insert(normalized, at: 0)
        let ordered = Array(tokens.prefix(Self.maxPairedBridgeTokens))
        do {
            try pairSecretStore?.saveSecret(normalized, for: Self.pairedBridgeTokenAccount)
            try pairSecretStore?.saveSecret(ordered.joined(separator: ","), for: Self.pairedBridgeTokensAccount)
            return true
        } catch {
            return false
        }
    }

    /// Tracks which keyboard extension (TalkFlow or TalkFlow Voix) owns each paired token.
    @discardableResult
    public func savePairedBridgeToken(_ token: String, role: KeyboardPairingRole) -> Bool {
        let normalized = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.isValidBridgeToken(normalized) else { return false }
        let previousSingleToken = readPairedBridgeToken()
        var roles = storedPairedBridgeRoles()
        if roles.isEmpty, let previousSingleToken {
            roles[.full] = previousSingleToken
        }
        let previousTokenForRole = roles[role]
        roles[role] = normalized
        var tokens = [normalized]
        for stored in storedPairedBridgeTokens()
        where stored != normalized && stored != previousTokenForRole && !tokens.contains(stored) {
            tokens.append(stored)
        }
        for roleToken in roles.values.sorted()
        where !tokens.contains(roleToken) {
            tokens.append(roleToken)
        }
        if tokens.count == 1, let previousSingleToken,
           previousSingleToken != normalized, previousTokenForRole == nil {
            tokens.append(previousSingleToken)
        }
        let ordered = Array(tokens.prefix(Self.maxPairedBridgeTokens))
        let encodedRoles = roles.reduce(into: [String: String]()) { $0[$1.key.rawValue] = $1.value }
        let rolesJSON = (try? JSONEncoder().encode(encodedRoles)).flatMap { String(data: $0, encoding: .utf8) }
        do {
            try pairSecretStore?.saveSecret(normalized, for: Self.pairedBridgeTokenAccount)
            try pairSecretStore?.saveSecret(ordered.joined(separator: ","), for: Self.pairedBridgeTokensAccount)
            try pairSecretStore?.saveSecret(rolesJSON ?? "{}", for: Self.pairedBridgeRolesAccount)
            return true
        } catch {
            return false
        }
    }

    public func readPairedBridgeToken() -> String? {
        guard let raw = try? pairSecretStore?.readSecret(for: Self.pairedBridgeTokenAccount) else {
            return nil
        }
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return Self.isValidBridgeToken(normalized) ? normalized : nil
    }

    /// Returns the token paired with a specific keyboard extension.
    /// Installations paired before multi-keyboard support only have the single legacy token: it belongs to `TalkFlow`.
    public func pairedBridgeToken(for role: KeyboardPairingRole) -> String? {
        let roles = storedPairedBridgeRoles()
        if !roles.isEmpty {
            return roles[role]
        }
        return role == .full ? readPairedBridgeToken() : nil
    }

    public func pairedKeyboardRoles() -> Set<KeyboardPairingRole> {
        let roles = storedPairedBridgeRoles()
        if !roles.isEmpty {
            return Set(roles.keys)
        }
        return readPairedBridgeToken() == nil ? [] : [.full]
    }

    public func readPairedBridgeTokens() -> [String] {
        var result = storedPairedBridgeTokens()
        for token in storedPairedBridgeRoles().values.sorted() where !result.contains(token) {
            result.append(token)
        }
        if result.isEmpty, let single = readPairedBridgeToken() {
            return [single]
        }
        return Array(result.prefix(Self.maxPairedBridgeTokens))
    }

    private func storedPairedBridgeTokens() -> [String] {
        guard let raw = try? pairSecretStore?.readSecret(for: Self.pairedBridgeTokensAccount) else {
            return []
        }
        var result: [String] = []
        for part in raw.split(separator: ",") {
            let normalized = String(part).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard Self.isValidBridgeToken(normalized), !result.contains(normalized) else { continue }
            result.append(normalized)
        }
        return Array(result.prefix(Self.maxPairedBridgeTokens))
    }

    private func storedPairedBridgeRoles() -> [KeyboardPairingRole: String] {
        guard let raw = try? pairSecretStore?.readSecret(for: Self.pairedBridgeRolesAccount),
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data)
        else {
            return [:]
        }
        var result: [KeyboardPairingRole: String] = [:]
        for (key, value) in decoded {
            let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard let role = KeyboardPairingRole(rawValue: key), Self.isValidBridgeToken(normalized) else { continue }
            result[role] = normalized
        }
        return result
    }

    public func clearPairedBridgeToken() {
        try? pairSecretStore?.deleteSecret(for: Self.pairedBridgeTokenAccount)
        try? pairSecretStore?.deleteSecret(for: Self.pairedBridgeTokensAccount)
        try? pairSecretStore?.deleteSecret(for: Self.pairedBridgeRolesAccount)
    }

    /// Per-install random 256-bit secret shared strictly between TalkFlowApp and TalkFlowKeyboard
    /// to authenticate local loopback FlowSessionServer calls.
    /// When no App Group container or UserDefaults suite is provisioned (e.g. free SideStore builds),
    /// uses the paired 256-bit secret stored in the dedicated Keychain, or falls back to an
    /// ephemeral per-instance random secret (unknown to any other app until 1-tap pairing).
    public func loadOrCreateFlowBridgeToken() -> String {
        if let dir = ensureSecureContainerDir() {
            let tokenURL = dir.appendingPathComponent(Self.bridgeAuthTokenFileName)
            if let existing = try? String(contentsOf: tokenURL, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
               existing.count >= 32 {
                return existing
            }
            let generated = Self.generateRandomBridgeToken()
            try? Data(generated.utf8).write(to: tokenURL, options: Self.secureWriteOptions)
            Self.excludeFromBackup(tokenURL)
            return generated
        }
        if let defaults {
            let fallbackKey = "talkflow.bridge.flowToken.v1"
            if let existing = defaults.string(forKey: fallbackKey), existing.count >= 32 {
                return existing
            }
            let generated = Self.generateRandomBridgeToken()
            defaults.set(generated, forKey: fallbackKey)
            return generated
        }
        if let paired = readPairedBridgeToken() {
            return paired
        }
        return ephemeralBridgeToken
    }

    public static func normalizedRootBundleID(from bundleIdentifier: String?) -> String {
        let trimmed = (bundleIdentifier ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "com.youssef.talkflow" }
        let segments = trimmed.split(separator: ".").filter { $0 != "keyboard" }
        let normalized = segments.joined(separator: ".")
        return normalized.isEmpty ? "com.youssef.talkflow" : normalized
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
