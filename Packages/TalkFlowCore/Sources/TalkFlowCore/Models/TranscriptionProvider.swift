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

    /// Set to `true` to re-enable secondary models in pickers and local direct mode.
    public static let allowSecondaryModels = false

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

    public var allSuggestedModels: [String] {
        switch self {
        case .talkflowServer:
            return [
                defaultModel,
            ]
        case .googleAIStudio:
            return [
                "gemini-3.8-flash",
                "gemini-3.7-flash",
                "gemini-3.6-flash",
                "gemini-3.5-flash-lite",
                "gemini-3.1-flash-lite",
            ]
        case .openRouter:
            return [
                "google/gemini-3.8-flash",
                "google/gemini-3.6-flash",
                "openai/gpt-audio-mini",
            ]
        }
    }

    public var suggestedModels: [String] {
        Self.allowSecondaryModels ? allSuggestedModels : [defaultModel]
    }

    /// Suggested models plus the saved model when it is no longer in the catalog (legacy installs).
    public func modelPickerChoices(
        savedModel: String,
        allowSecondary: Bool = TranscriptionProvider.allowSecondaryModels
    ) -> [String] {
        guard allowSecondary else {
            return [defaultModel]
        }
        let trimmed = savedModel.trimmingCharacters(in: .whitespacesAndNewlines)
        var choices = allSuggestedModels
        if !trimmed.isEmpty, !choices.contains(trimmed) {
            choices.insert(trimmed, at: 0)
        }
        return choices
    }

    public func normalizedServerModelList(
        catalog: ServerModelsListResponse,
        savedModel: String,
        allowSecondary: Bool = TranscriptionProvider.allowSecondaryModels
    ) -> (models: [ServerModel], selectedID: String) {
        let trimmedSaved = savedModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultID = catalog.defaultModelID.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackID = defaultID.isEmpty ? defaultModel : defaultID

        var models = catalog.models
        if allowSecondary {
            if !trimmedSaved.isEmpty, !models.contains(where: { $0.id == trimmedSaved }) {
                let legacy = ServerModel(
                    id: trimmedSaved,
                    label: trimmedSaved,
                    provider: "legacy",
                    description: "Modèle enregistré localement (hors catalogue serveur).",
                    speed: "moyen",
                    costPerMinCents: 0
                )
                models.insert(legacy, at: 0)
            }

            let selected: String
            if !trimmedSaved.isEmpty {
                selected = trimmedSaved
            } else if models.contains(where: { $0.id == fallbackID }) {
                selected = fallbackID
            } else {
                selected = models.first?.id ?? fallbackID
            }
            return (models, selected)
        }

        let selected: String
        if !trimmedSaved.isEmpty, models.contains(where: { $0.id == trimmedSaved }) {
            selected = trimmedSaved
        } else if models.contains(where: { $0.id == fallbackID }) {
            selected = fallbackID
        } else {
            selected = models.first?.id ?? fallbackID
        }
        return (models, selected)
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