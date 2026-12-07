import Foundation

public struct TranscriptionRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public let text: String
    public let durationSeconds: TimeInterval
    public let provider: TranscriptionProvider
    public let model: String
    public let style: DictationStyle?
    public let device: String?

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        text: String,
        durationSeconds: TimeInterval,
        provider: TranscriptionProvider,
        model: String,
        style: DictationStyle? = nil,
        device: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.text = text
        self.durationSeconds = durationSeconds
        self.provider = provider
        self.model = model
        self.style = style
        self.device = device
    }

    public var wordCount: Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    public var deviceDisplayName: String? {
        guard let raw = device?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            return nil
        }
        switch raw {
        case "macos", "mac": return "Mac"
        case "ios", "iphone": return "iPhone"
        case "ios-keyboard", "keyboard": return "Clavier iOS"
        default: return raw
        }
    }
}

/// Exports the user's local dictation history as structured, ISO-8601 pretty-printed JSON
/// (ready for backup or future personal tone/style analysis).
public enum TranscriptionHistoryExporter {
    public struct ExportEnvelope: Codable, Sendable {
        public struct ExportItem: Codable, Sendable {
            public let id: UUID
            public let createdAt: Date
            public let text: String
            public let wordCount: Int
            public let durationSeconds: TimeInterval
            public let style: String
            public let provider: String
            public let model: String
        }

        public let exportedAt: Date
        public let totalRecords: Int
        public let totalWords: Int
        public let records: [ExportItem]
    }

    public static func exportJSONData(records: [TranscriptionRecord], exportedAt: Date = Date()) throws -> Data {
        let items = records.map { record in
            ExportEnvelope.ExportItem(
                id: record.id,
                createdAt: record.createdAt,
                text: record.text,
                wordCount: record.wordCount,
                durationSeconds: record.durationSeconds,
                style: (record.style ?? .natural).rawValue,
                provider: record.provider.rawValue,
                model: record.model
            )
        }
        let totalWords = items.reduce(0) { $0 + $1.wordCount }
        let envelope = ExportEnvelope(
            exportedAt: exportedAt,
            totalRecords: items.count,
            totalWords: totalWords,
            records: items
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(envelope)
    }

    public static func exportJSONString(records: [TranscriptionRecord], exportedAt: Date = Date()) throws -> String {
        let data = try exportJSONData(records: records, exportedAt: exportedAt)
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}
