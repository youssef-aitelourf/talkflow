import Foundation

public struct ServerUser: Codable, Equatable, Sendable {
    public let id: String
    public let email: String
    public let displayName: String
    public let createdAt: String
    public let isAdmin: Bool

    public init(
        id: String,
        email: String,
        displayName: String,
        createdAt: String,
        isAdmin: Bool
    ) {
        self.id = id
        self.email = email
        self.displayName = displayName
        self.createdAt = createdAt
        self.isAdmin = isAdmin
    }

    enum CodingKeys: String, CodingKey {
        case id
        case email
        case displayName = "display_name"
        case createdAt = "created_at"
        case isAdmin = "is_admin"
    }
}

public struct ServerUserProfile: Codable, Equatable, Sendable {
    public var style: DictationStyle?
    public var model: String?
    public var customDictionary: [String]?
    public var snippets: [VoiceSnippet]?
    public var customInstructions: String?
    public var updatedAt: String?

    public init(
        style: DictationStyle? = nil,
        model: String? = nil,
        customDictionary: [String]? = nil,
        snippets: [VoiceSnippet]? = nil,
        customInstructions: String? = nil,
        updatedAt: String? = nil
    ) {
        self.style = style
        self.model = model
        self.customDictionary = customDictionary
        self.snippets = snippets
        self.customInstructions = customInstructions
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case style
        case model
        case customDictionary = "custom_dictionary"
        case snippets
        case customInstructions = "custom_instructions"
        case updatedAt = "updated_at"
    }
}

/// Login response from `POST /v1/auth/login`.
public struct ServerSession: Codable, Equatable, Sendable {
    public let accessToken: String
    public let expiresAt: String
    public let user: ServerUser
    public let profile: ServerUserProfile

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case expiresAt = "expires_at"
        case user
        case profile
    }
}

public struct ServerMeResponse: Codable, Equatable, Sendable {
    public let user: ServerUser
    public let profile: ServerUserProfile
}

public struct AdminUserSummary: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let email: String
    public let displayName: String
    public let isAdmin: Bool
    public let disabled: Bool
    public let createdAt: String
    public let totalDictations: Int

    enum CodingKeys: String, CodingKey {
        case id
        case email
        case displayName = "display_name"
        case isAdmin = "is_admin"
        case disabled
        case createdAt = "created_at"
        case totalDictations = "total_dictations"
    }
}

public struct AdminUsersListResponse: Codable, Equatable, Sendable {
    public let users: [AdminUserSummary]
}

public struct AdminCreateUserResponse: Codable, Equatable, Sendable {
    public let user: ServerUser
    public let temporaryPassword: String

    enum CodingKeys: String, CodingKey {
        case user
        case temporaryPassword = "temporary_password"
    }
}

public struct AdminPatchUserResponse: Codable, Equatable, Sendable {
    public let user: AdminUserSummary
    public let temporaryPassword: String?

    enum CodingKeys: String, CodingKey {
        case user
        case temporaryPassword = "temporary_password"
    }
}

/// Cached display info for Settings (token stays in Keychain).
public final class ServerAccountSnapshotStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let userKey: String

    public init(defaults: UserDefaults = .standard, userKey: String = "talkflow.serverAccount.user.v1") {
        self.defaults = defaults
        self.userKey = userKey
    }

    public func loadUser() -> ServerUser? {
        guard let data = defaults.data(forKey: userKey),
              let user = try? JSONDecoder().decode(ServerUser.self, from: data)
        else {
            return nil
        }
        return user
    }

    public func saveUser(_ user: ServerUser) {
        if let data = try? JSONEncoder().encode(user) {
            defaults.set(data, forKey: userKey)
        }
    }

    public func clear() {
        defaults.removeObject(forKey: userKey)
    }
}