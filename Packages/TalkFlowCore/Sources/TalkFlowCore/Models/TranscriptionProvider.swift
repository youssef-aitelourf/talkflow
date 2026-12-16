import Foundation

public enum TranscriptionProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    case talkflowServer
    case googleAIStudio
    case openRouter

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .talkflowServer:
            return "Serveur TalkFlow"
        case .googleAIStudio:
            return "Google AI Studio"
        case .openRouter:
            return "OpenRouter"
        }
    }

    public var shortName: String {
        switch self {
        case .talkflowServer:
            return "Serveur"
        case .googleAIStudio:
            return "AI Studio"
        case .openRouter:
            return "OpenRouter"
        }
    }

    /// Whether credentials are a session Bearer token (not a third-party API key).
    public var usesSessionToken: Bool {
        self == .talkflowServer
    }

    public var endpointURL: URL {
        switch self {
        case .talkflowServer:
            return URL(string: TranscriptionSettings.defaultTalkflowServerBaseURL)!
        case .googleAIStudio:
            return URL(string: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")!
        case .openRouter:
            return URL(string: "https://openrouter.ai/api/v1/chat/completions")!
        }
    }

    public var defaultModel: String {
        switch self {
        case .talkflowServer:
            return "gemini-3.8-flash"
        case .googleAIStudio:
            return "gemini-3.8-flash"
        case .openRouter:
            return "google/gemini-3.8-flash"
        }
    }

    public var suggestedModels: [String] {
        switch self {
        case .talkflowServer:
            return [
                "gemini-3.8-flash",
            ]
        case .googleAIStudio:
            return [
                "gemini-3.8-flash",
                "gemini-3.5-flash",
                "gemini-3.5-flash-lite",
                "gemini-flash-latest",
            ]
        case .openRouter:
            return [
                "google/gemini-3.8-flash",
                "google/gemini-3.5-flash",
                "google/gemini-3.5-flash-lite",
            ]
        }
    }

    /// Keychain account for API keys or, for `.talkflowServer`, the session Bearer token.
    public var keychainAccount: String {
        "apiKey.\(rawValue)"
    }

    public var apiKeyPlaceholder: String {
        switch self {
        case .talkflowServer:
            return "Connexion email / mot de passe"
        case .googleAIStudio:
            return "AIza..."
        case .openRouter:
            return "sk-or-v1-..."
        }
    }

    public var helperDescription: String {
        switch self {
        case .talkflowServer:
            return "Backend TalkFlow sur ton VPS : pas de clé Gemini à saisir, session sécurisée par compte."
        case .googleAIStudio:
            return "Compatible avec les crédits API Gemini (Google AI Pro / AI Studio). Recommandé : gemini-3.8-flash (~0,0013 $/paragraphe)."
        case .openRouter:
            return "Routeur multi-modèles (Gemini Flash, etc.) facturé à l'usage avec ta clé OpenRouter."
        }
    }

    public var extraHeaders: [String: String] {
        switch self {
        case .talkflowServer, .googleAIStudio:
            return [:]
        case .openRouter:
            return [
                "HTTP-Referer": "https://talkflow.local",
                "X-Title": "TalkFlow",
            ]
        }
    }
}