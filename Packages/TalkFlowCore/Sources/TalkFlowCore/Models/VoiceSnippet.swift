import Foundation

public struct VoiceSnippet: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var trigger: String
    public var expansion: String

    public init(id: UUID = UUID(), trigger: String, expansion: String) {
        self.id = id
        self.trigger = trigger
        self.expansion = expansion
    }

    enum CodingKeys: String, CodingKey {
        case id
        case trigger
        case expansion
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        self.trigger = try container.decode(String.self, forKey: .trigger)
        self.expansion = try container.decode(String.self, forKey: .expansion)
    }
}

public struct DictationStats: Equatable, Sendable {
    public let totalDictations: Int
    public let totalWords: Int
    public let totalSpeakingSeconds: TimeInterval
    public let estimatedSavedMinutes: Double

    public init(records: [TranscriptionRecord]) {
        self.totalDictations = records.count
        let words = records.reduce(0) { count, record in
            count + record.text.split(whereSeparator: \.isWhitespace).count
        }
        self.totalWords = words
        let speaking = records.reduce(0.0) { $0 + max(0, recordDuration($1)) }
        self.totalSpeakingSeconds = speaking

        // Average phone typing speed ~38 words/min
        let typingMinutes = Double(words) / 38.0
        let speakingMinutes = speaking / 60.0
        self.estimatedSavedMinutes = max(0, typingMinutes - speakingMinutes)
    }
}

private func recordDuration(_ record: TranscriptionRecord) -> TimeInterval {
    record.durationSeconds
}
