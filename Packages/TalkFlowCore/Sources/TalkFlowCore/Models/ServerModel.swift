import Foundation

public struct ServerModel: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let label: String
    public let provider: String
    public let description: String
    public let speed: String
    public let costPerMinCents: Double

    public init(
        id: String,
        label: String,
        provider: String,
        description: String,
        speed: String,
        costPerMinCents: Double
    ) {
        self.id = id
        self.label = label
        self.provider = provider
        self.description = description
        self.speed = speed
        self.costPerMinCents = costPerMinCents
    }

    enum CodingKeys: String, CodingKey {
        case id
        case label
        case provider
        case description
        case speed
        case costPerMinCents = "cost_per_min_cents"
    }

    public var speedDisplayName: String {
        switch speed.lowercased() {
        case "rapide":
            return "Rapide"
        case "moyen":
            return "Moyen"
        case "lent":
            return "Lent"
        default:
            return speed.capitalized
        }
    }

    public var pickerDetailLine: String {
        let costText = Self.formatCostPerMinute(costPerMinCents)
        return "\(speedDisplayName) · \(costText)"
    }

    public static func formatCostPerMinute(_ cents: Double) -> String {
        if cents == cents.rounded() && abs(cents) < 100 {
            return String(format: "~%.0f ¢/min", cents)
        }
        return String(format: "~%.2f ¢/min", cents)
    }
}

public struct ServerModelsListResponse: Codable, Equatable, Sendable {
    public let defaultModelID: String
    public let models: [ServerModel]

    enum CodingKeys: String, CodingKey {
        case defaultModelID = "default"
        case models
    }
}