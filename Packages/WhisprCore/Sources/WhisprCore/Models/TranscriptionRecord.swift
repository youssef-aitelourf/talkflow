import Foundation

public struct TranscriptionRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public let text: String
    public let durationSeconds: TimeInterval
    public let provider: TranscriptionProvider
    public let model: String

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        text: String,
        durationSeconds: TimeInterval,
        provider: TranscriptionProvider,
        model: String
    ) {
        self.id = id
        self.createdAt = createdAt
        self.text = text
        self.durationSeconds = durationSeconds
        self.provider = provider
        self.model = model
    }
}
