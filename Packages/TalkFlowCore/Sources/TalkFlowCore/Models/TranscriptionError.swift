import Foundation

public enum TranscriptionError: Error, LocalizedError, Equatable, Sendable {
    case missingAPIKey(TranscriptionProvider)
    case invalidAPIKey(TranscriptionProvider)
    case sessionExpired(TranscriptionProvider)
    case quotaExceeded(TranscriptionProvider)
    case audioTooLarge(sizeMB: Double, maxMB: Int)
    case emptyRecording
    case networkUnavailable
    case timeout
    case serverError(statusCode: Int, message: String)
    case emptyResponse
    case invalidResponse
    case invalidCredentials
    case noSpeechDetected

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey(let provider):
            if provider.usesSessionToken {
                return "Aucune session \(provider.displayName). Connecte-toi dans les Réglages."
            }
            return "Aucune clé API \(provider.displayName) configurée. Ouvre les Réglages pour l'ajouter."
        case .invalidAPIKey(let provider):
            if provider.usesSessionToken {
                return "Session \(provider.displayName) invalide. Reconnecte-toi dans les Réglages."
            }
            return "Clé API \(provider.displayName) invalide ou refusée (401/403). Vérifie-la dans les Réglages."
        case .sessionExpired(let provider):
            if provider.usesSessionToken {
                return "Session expirée. Reconnecte-toi."
            }
            return "Session \(provider.displayName) expirée. Reconnecte-toi."
        case .quotaExceeded(let provider):
            return "Quota ou crédits \(provider.displayName) dépassés (402/429). Vérifie ton solde ou change de provider."
        case .audioTooLarge(let sizeMB, let maxMB):
            let formatted = String(format: "%.1f", sizeMB)
            return "Enregistrement trop volumineux (\(formatted) Mo, limite \(maxMB) Mo). Fais des dictées plus courtes."
        case .emptyRecording:
            return "L'enregistrement audio est vide. Maintiens ou parle un peu plus longtemps avant d'arrêter."
        case .networkUnavailable:
            return "Aucune connexion réseau détectée. Vérifie le Wi-Fi ou les données mobiles puis réessaie."
        case .timeout:
            return "La requête a expiré. Vérifie ta connexion et réessaie (l'audio est conservé en mémoire)."
        case .serverError(let statusCode, let message):
            if message.isEmpty {
                return "Erreur du serveur API (HTTP \(statusCode))."
            }
            return "Erreur API (HTTP \(statusCode)) : \(message)"
        case .emptyResponse:
            return "Le modèle n'a renvoyé aucun texte. Vérifie qu'on t'entend bien et réessaie."
        case .invalidResponse:
            return "Réponse API inattendue ou illisible."
        case .invalidCredentials:
            return "Email ou mot de passe incorrect."
        case .noSpeechDetected:
            return "Aucune voix détectée. Parle plus près du micro et réessaie."
        }
    }
}
