import CryptoKit
import Foundation

public struct ServerHistoryListResponse: Decodable, Sendable, Equatable {
    public let items: [ServerHistoryItem]
    public let total: Int
    public let limit: Int
    public let offset: Int
}

public struct ServerHistoryItem: Decodable, Sendable, Equatable {
    public let id: String
    public let text: String
    public let style: String?
    public let provider: String?
    public let model: String
    public let device: String?
    public let durationSeconds: Double
    public let wordCount: Int?
    public let latencyMs: Int?
    public let createdAt: String
    public let inputTokens: Int?
    public let outputTokens: Int?
    public let totalTokens: Int?
    public let costUSD: Double?
    public let app: String?

    private enum CodingKeys: String, CodingKey {
        case id, text, style, provider, model, device, app
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case totalTokens = "total_tokens"
        case costUSD = "cost_usd"
        case durationSeconds = "duration_seconds"
        case wordCount = "word_count"
        case latencyMs = "latency_ms"
        case createdAt = "created_at"
    }
}

public enum ServerHistoryMapper {
    // ISO8601DateFormatter is documented thread-safe but not marked Sendable.
    private nonisolated(unsafe) static let fractionalISOFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private nonisolated(unsafe) static let plainISOFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    public static func parseCreatedAt(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let date = fractionalISOFormatter.date(from: trimmed) {
            return date
        }
        if let date = plainISOFormatter.date(from: trimmed) {
            return date
        }
        return nil
    }

    public static func uuid(from id: String) -> UUID {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = UUID(uuidString: trimmed) {
            return parsed
        }
        let hash = SHA256.hash(data: Data(trimmed.utf8))
        var bytes = Array(hash.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    public static func transcriptionRecord(from item: ServerHistoryItem) -> TranscriptionRecord? {
        let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        let style: DictationStyle?
        if let rawStyle = item.style?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawStyle.isEmpty,
           let parsed = DictationStyle(rawValue: rawStyle) {
            style = parsed
        } else {
            style = nil
        }

        let provider: TranscriptionProvider
        if let rawProvider = item.provider?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawProvider.isEmpty,
           let parsed = TranscriptionProvider(rawValue: rawProvider) {
            provider = parsed
        } else {
            provider = .talkflowServer
        }

        let createdAt = parseCreatedAt(item.createdAt) ?? Date()

        return TranscriptionRecord(
            id: uuid(from: item.id),
            createdAt: createdAt,
            text: item.text,
            durationSeconds: max(0, item.durationSeconds),
            provider: provider,
            model: item.model,
            style: style,
            isKept: false,
            serverID: item.id.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}