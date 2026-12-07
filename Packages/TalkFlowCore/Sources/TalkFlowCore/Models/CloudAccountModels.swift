import Foundation

public struct CloudUser: Codable, Equatable, Sendable {
    public let id: String
    public let email: String
    public let displayName: String
    public let createdAt: String

    public init(id: String, email: String, displayName: String, createdAt: String) {
        self.id = id
        self.email = email
        self.displayName = displayName
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case email
        case displayName = "display_name"
        case createdAt = "created_at"
    }

    public var initials: String {
        let base = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = base.split(whereSeparator: { $0.isWhitespace || $0 == "." || $0 == "-" || $0 == "_" })
        if parts.count >= 2 {
            return "\(parts[0].prefix(1))\(parts[1].prefix(1))".uppercased()
        }
        return String(base.prefix(2)).uppercased()
    }
}

public struct CloudSnippetWire: Codable, Equatable, Sendable {
    public let trigger: String
    public let expansion: String

    public init(trigger: String, expansion: String) {
        self.trigger = trigger
        self.expansion = expansion
    }

    public init(from snippet: VoiceSnippet) {
        self.trigger = snippet.trigger
        self.expansion = snippet.expansion
    }

    public func toVoiceSnippet() -> VoiceSnippet {
        VoiceSnippet(trigger: trigger, expansion: expansion)
    }
}

public struct CloudUserProfile: Codable, Equatable, Sendable {
    public var style: DictationStyle
    public var model: String
    public var customDictionary: [String]
    public var snippets: [CloudSnippetWire]
    public var customInstructions: String
    public var updatedAt: String

    public init(
        style: DictationStyle = .natural,
        model: String = "gemini-3.8-flash",
        customDictionary: [String] = [],
        snippets: [CloudSnippetWire] = [],
        customInstructions: String = "",
        updatedAt: String = ""
    ) {
        self.style = style
        self.model = model
        self.customDictionary = customDictionary
        self.snippets = snippets
        self.customInstructions = customInstructions
        self.updatedAt = updatedAt
    }

    public init(from settings: TranscriptionSettings) {
        self.style = settings.style
        self.model = settings.activeModel
        self.customDictionary = settings.customDictionary
        self.snippets = settings.snippets.map(CloudSnippetWire.init(from:))
        self.customInstructions = settings.customInstructions
        self.updatedAt = ""
    }

    enum CodingKeys: String, CodingKey {
        case style
        case model
        case customDictionary = "custom_dictionary"
        case snippets
        case customInstructions = "custom_instructions"
        case updatedAt = "updated_at"
    }

    public func apply(to settings: inout TranscriptionSettings) {
        settings.provider = .hostedAPI
        settings.style = style
        settings.setModel(model, for: .hostedAPI)
        settings.customDictionary = customDictionary
        settings.snippets = snippets.map { $0.toVoiceSnippet() }
        settings.customInstructions = customInstructions
    }
}

public struct CloudAuthSession: Codable, Equatable, Sendable {
    public let accessToken: String
    public let expiresAt: String
    public let user: CloudUser
    public let profile: CloudUserProfile

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case expiresAt = "expires_at"
        case user
        case profile
    }
}

public struct CloudMeResponse: Codable, Equatable, Sendable {
    public let user: CloudUser
    public let profile: CloudUserProfile
}

public struct HostedTranscriptionResult: Equatable, Sendable {
    public let id: UUID
    public let text: String
    public let style: DictationStyle
    public let model: String
    public let device: String?
    public let durationSeconds: TimeInterval
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        text: String,
        style: DictationStyle,
        model: String,
        device: String? = nil,
        durationSeconds: TimeInterval,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.text = text
        self.style = style
        self.model = model
        self.device = device
        self.durationSeconds = durationSeconds
        self.createdAt = createdAt
    }
}

public final class CloudAccountStore {
    private let defaults: UserDefaults
    private let userKey: String

    public init(
        defaults: UserDefaults = .standard,
        userKey: String = "talkflow.cloudAccount.user.v1"
    ) {
        self.defaults = defaults
        self.userKey = userKey
    }

    public func loadUser() -> CloudUser? {
        guard let data = defaults.data(forKey: userKey),
              let user = try? JSONDecoder().decode(CloudUser.self, from: data)
        else {
            return nil
        }
        return user
    }

    public func saveUser(_ user: CloudUser) {
        if let data = try? JSONEncoder().encode(user) {
            defaults.set(data, forKey: userKey)
        }
    }

    public func clear() {
        defaults.removeObject(forKey: userKey)
    }
}
