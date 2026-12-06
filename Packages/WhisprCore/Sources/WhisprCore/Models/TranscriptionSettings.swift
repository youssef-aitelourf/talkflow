import Foundation

public struct TranscriptionSettings: Codable, Equatable, Sendable {
    public static let defaultSystemPrompt = """
    Transcris l'audio puis nettoie le texte : ajoute la ponctuation naturelle, corrige la mise en forme et supprime les hésitations (« euh », « um », « like », « genre », répétitions et faux départs) sans jamais changer le sens. \
    Le locuteur parle en français, en anglais ou mélange les deux (franglais / code-switching) : conserve exactement chaque mot et expression dans sa langue d'origine, sans jamais traduire. \
    Renvoie uniquement le texte final prêt à être collé, sans commentaire, sans préface et sans guillemets.
    """

    public static let defaultMaxRecordingSeconds = 300

    public var provider: TranscriptionProvider
    public var modelByProvider: [String: String]
    public var systemPrompt: String
    public var autoCopyToClipboard: Bool
    public var maxRecordingSeconds: Int

    public init(
        provider: TranscriptionProvider = .googleAIStudio,
        modelByProvider: [String: String] = [:],
        systemPrompt: String = TranscriptionSettings.defaultSystemPrompt,
        autoCopyToClipboard: Bool = true,
        maxRecordingSeconds: Int = TranscriptionSettings.defaultMaxRecordingSeconds
    ) {
        self.provider = provider
        self.modelByProvider = modelByProvider
        self.systemPrompt = systemPrompt
        self.autoCopyToClipboard = autoCopyToClipboard
        self.maxRecordingSeconds = maxRecordingSeconds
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
        let trimmed = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? Self.defaultSystemPrompt : trimmed
    }
}
