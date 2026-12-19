import Foundation

/// One row of a `by_device` / `by_model` / `by_style` / `by_app` breakdown.
public struct ServerStatsBreakdownItem: Codable, Sendable, Equatable, Identifiable {
    public let key: String
    public let dictations: Int
    public let words: Int

    public var id: String { key }

    public init(key: String, dictations: Int, words: Int) {
        self.key = key
        self.dictations = dictations
        self.words = words
    }
}

public struct ServerStatsTokens: Codable, Sendable, Equatable {
    public let input: Int
    public let output: Int
    public let total: Int

    public init(input: Int = 0, output: Int = 0, total: Int = 0) {
        self.input = input
        self.output = output
        self.total = total
    }
}

public struct ServerStatsDailyPoint: Codable, Sendable, Equatable, Identifiable {
    /// Calendar day in the requested time zone, `yyyy-MM-dd`.
    public let date: String
    public let dictations: Int
    public let words: Int
    public let audioSeconds: Double

    public var id: String { date }

    public init(date: String, dictations: Int, words: Int, audioSeconds: Double) {
        self.date = date
        self.dictations = dictations
        self.words = words
        self.audioSeconds = audioSeconds
    }

    private enum CodingKeys: String, CodingKey {
        case date, dictations, words
        case audioSeconds = "audio_seconds"
    }

    /// Start of the day described by `date`, interpreted in `timeZone`.
    public func day(in timeZone: TimeZone = .current) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = date.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4,
              parts[1].count == 2,
              parts[2].count == 2,
              parts.allSatisfy({ part in
                  part.allSatisfy { $0.isASCII && $0.isNumber }
              }),
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              (1...12).contains(month),
              day >= 1,
              let monthStart = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let daysInMonth = calendar.range(of: .day, in: .month, for: monthStart),
              daysInMonth.contains(day)
        else { return nil }
        return calendar.date(from: DateComponents(year: year, month: month, day: day))
    }
}

/// Response of `GET /v1/stats`.
public struct ServerStats: Codable, Sendable, Equatable {
    public let totalDictations: Int
    public let totalWords: Int
    public let totalAudioSeconds: Double
    public let avgWPM: Double?
    public let timeSavedSeconds: Double
    public let typingWPMBaseline: Int
    public let wordsToday: Int
    public let wordsThisWeek: Int
    public let currentStreakDays: Int
    public let longestStreakDays: Int
    public let avgLatencyMs: Int?
    public let tokens: ServerStatsTokens
    public let estimatedCostUSD: Double
    public let byDevice: [ServerStatsBreakdownItem]
    public let byModel: [ServerStatsBreakdownItem]
    public let byStyle: [ServerStatsBreakdownItem]
    public let byApp: [ServerStatsBreakdownItem]
    public let daily: [ServerStatsDailyPoint]

    private enum CodingKeys: String, CodingKey {
        case totalDictations = "total_dictations"
        case totalWords = "total_words"
        case totalAudioSeconds = "total_audio_seconds"
        case avgWPM = "avg_wpm"
        case timeSavedSeconds = "time_saved_seconds"
        case typingWPMBaseline = "typing_wpm_baseline"
        case wordsToday = "words_today"
        case wordsThisWeek = "words_this_week"
        case currentStreakDays = "current_streak_days"
        case longestStreakDays = "longest_streak_days"
        case avgLatencyMs = "avg_latency_ms"
        case tokens
        case estimatedCostUSD = "estimated_cost_usd"
        case byDevice = "by_device"
        case byModel = "by_model"
        case byStyle = "by_style"
        case byApp = "by_app"
        case daily
    }

    /// Tolerant decoding: counters default to zero and lists to empty when the server omits them.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        totalDictations = try c.decodeIfPresent(Int.self, forKey: .totalDictations) ?? 0
        totalWords = try c.decodeIfPresent(Int.self, forKey: .totalWords) ?? 0
        totalAudioSeconds = try c.decodeIfPresent(Double.self, forKey: .totalAudioSeconds) ?? 0
        avgWPM = try c.decodeIfPresent(Double.self, forKey: .avgWPM)
        timeSavedSeconds = try c.decodeIfPresent(Double.self, forKey: .timeSavedSeconds) ?? 0
        typingWPMBaseline = try c.decodeIfPresent(Int.self, forKey: .typingWPMBaseline) ?? 40
        wordsToday = try c.decodeIfPresent(Int.self, forKey: .wordsToday) ?? 0
        wordsThisWeek = try c.decodeIfPresent(Int.self, forKey: .wordsThisWeek) ?? 0
        currentStreakDays = try c.decodeIfPresent(Int.self, forKey: .currentStreakDays) ?? 0
        longestStreakDays = try c.decodeIfPresent(Int.self, forKey: .longestStreakDays) ?? 0
        avgLatencyMs = try c.decodeIfPresent(Int.self, forKey: .avgLatencyMs)
        tokens = try c.decodeIfPresent(ServerStatsTokens.self, forKey: .tokens) ?? ServerStatsTokens()
        estimatedCostUSD = try c.decodeIfPresent(Double.self, forKey: .estimatedCostUSD) ?? 0
        byDevice = try c.decodeIfPresent([ServerStatsBreakdownItem].self, forKey: .byDevice) ?? []
        byModel = try c.decodeIfPresent([ServerStatsBreakdownItem].self, forKey: .byModel) ?? []
        byStyle = try c.decodeIfPresent([ServerStatsBreakdownItem].self, forKey: .byStyle) ?? []
        byApp = try c.decodeIfPresent([ServerStatsBreakdownItem].self, forKey: .byApp) ?? []
        daily = try c.decodeIfPresent([ServerStatsDailyPoint].self, forKey: .daily) ?? []
    }
}

/// Last successful `/v1/stats` response, kept for offline display (the token stays in the Keychain).
public final class ServerStatsCacheStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "talkflow.serverStats.cache.v1") {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> ServerStats? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(ServerStats.self, from: data)
    }

    public func save(_ stats: ServerStats) {
        if let data = try? JSONEncoder().encode(stats) {
            defaults.set(data, forKey: key)
        }
    }

    public func clear() {
        defaults.removeObject(forKey: key)
    }
}

/// SwiftUI-free display formatting for stats (French conventions, locale independent).
public enum StatsFormatting {
    /// `9` → "9 s", `720` → "12 min", `8100` → "2 h 15 min", `7200` → "2 h".
    public static func timeSaved(seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 { return "\(total) s" }
        let minutes = (total + 30) / 60
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }

    /// `0.0312` → "0,03 $"; any positive amount under one cent → "< 0,01 $".
    public static func cost(usd: Double) -> String {
        let value = max(0, usd)
        if value > 0 && value < 0.005 { return "< 0,01 $" }
        return "\(decimal(value, digits: 2)) $"
    }

    /// `950` → "950", `12_345` → "12,3 k", `1_250_000` → "1,3 M".
    public static func tokens(_ count: Int) -> String {
        let value = max(0, count)
        if value < 1_000 { return "\(value)" }
        if value < 1_000_000 {
            let roundedThousands = (Double(value) / 1_000 * 10).rounded(.toNearestOrAwayFromZero)
            if roundedThousands < 10_000 {
                return "\(compact(Double(value) / 1_000)) k"
            }
            return "\(compact(Double(value) / 1_000_000)) M"
        }
        return "\(compact(Double(value) / 1_000_000)) M"
    }

    /// `800` → "800 ms", `1_250` → "1,3 s".
    public static func latency(ms: Int) -> String {
        let value = max(0, ms)
        if value < 1_000 { return "\(value) ms" }
        return "\(decimal(Double(value) / 1_000, digits: 1)) s"
    }

    /// `100.4` → "100 mots/min".
    public static func wordsPerMinute(_ wpm: Double) -> String {
        "\(max(0, Int(wpm.rounded()))) mots/min"
    }

    /// `1` → "1 jour", `5` → "5 jours".
    public static func days(_ count: Int) -> String {
        count > 1 ? "\(count) jours" : "\(max(0, count)) jour"
    }

    /// Pretty names for the keys the server returns in `by_device`.
    public static func deviceName(_ key: String) -> String {
        switch key.lowercased() {
        case "keyboard": return "Clavier iPhone"
        case "iphone": return "iPhone"
        case "macos", "mac": return "Mac"
        case "ipad": return "iPad"
        default: return key.isEmpty ? "Inconnu" : key
        }
    }

    private static func compact(_ value: Double) -> String {
        let text = decimal(value, digits: 1)
        return text.hasSuffix(",0") ? String(text.dropLast(2)) : text
    }

    private static func decimal(_ value: Double, digits: Int) -> String {
        let scale = pow(10.0, Double(digits))
        let rounded = (value * scale).rounded(.toNearestOrAwayFromZero) / scale
        return String(format: "%.\(digits)f", locale: Locale(identifier: "en_US_POSIX"), rounded)
            .replacingOccurrences(of: ".", with: ",")
    }
}
