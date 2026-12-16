import Foundation
import Testing
@testable import TalkFlowCore

struct ServerStatsTests {
    @Test("Nullable and missing fields decode with safe defaults")
    func nullableAndMissingFields() throws {
        let json = #"{"total_dictations":0,"total_words":0,"avg_wpm":null,"avg_latency_ms":null}"#
        let stats = try JSONDecoder().decode(ServerStats.self, from: Data(json.utf8))
        #expect(stats.avgWPM == nil)
        #expect(stats.avgLatencyMs == nil)
        #expect(stats.tokens == ServerStatsTokens())
        #expect(stats.byApp.isEmpty)
        #expect(stats.daily.isEmpty)
        #expect(stats.typingWPMBaseline == 40)
    }

    @Test("Cache round-trips the last response")
    func cacheRoundTrip() throws {
        let suite = "talkflow.tests.statsCache.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ServerStatsCacheStore(defaults: defaults)
        #expect(store.load() == nil)
        let json = #"{"total_dictations":3,"total_words":42,"avg_wpm":120.5,"by_app":[{"key":"Notes","dictations":3,"words":42}]}"#
        let stats = try JSONDecoder().decode(ServerStats.self, from: Data(json.utf8))
        store.save(stats)
        #expect(store.load() == stats)
        store.clear()
        #expect(store.load() == nil)
    }

    @Test("History items decode optional token, cost and app fields")
    func historyItemExtras() throws {
        let json = """
        {"id":"1","text":"Salut","model":"m","duration_seconds":1.0,"created_at":"2026-12-16T12:00:00Z","input_tokens":10,"output_tokens":4,"total_tokens":14,"cost_usd":0.0001,"app":"Slack"}
        """
        let item = try JSONDecoder().decode(ServerHistoryItem.self, from: Data(json.utf8))
        #expect(item.totalTokens == 14)
        #expect(item.costUSD == 0.0001)
        #expect(item.app == "Slack")

        let legacy = #"{"id":"2","text":"Yo","model":"m","duration_seconds":1.0,"created_at":"2026-12-16T12:00:00Z"}"#
        let old = try JSONDecoder().decode(ServerHistoryItem.self, from: Data(legacy.utf8))
        #expect(old.inputTokens == nil)
        #expect(old.app == nil)
    }

    @Test("Time saved formatting")
    func timeSaved() {
        #expect(StatsFormatting.timeSaved(seconds: 0) == "0 s")
        #expect(StatsFormatting.timeSaved(seconds: 9) == "9 s")
        #expect(StatsFormatting.timeSaved(seconds: 720) == "12 min")
        #expect(StatsFormatting.timeSaved(seconds: 8100) == "2 h 15 min")
        #expect(StatsFormatting.timeSaved(seconds: 7200) == "2 h")
        #expect(StatsFormatting.timeSaved(seconds: -5) == "0 s")
    }

    @Test("Cost formatting uses a comma and a trailing dollar sign")
    func cost() {
        #expect(StatsFormatting.cost(usd: 0.0312) == "0,03 $")
        #expect(StatsFormatting.cost(usd: 0) == "0,00 $")
        #expect(StatsFormatting.cost(usd: 0.0026) == "< 0,01 $")
        #expect(StatsFormatting.cost(usd: 12.5) == "12,50 $")
    }

    @Test("Token formatting")
    func tokens() {
        #expect(StatsFormatting.tokens(0) == "0")
        #expect(StatsFormatting.tokens(950) == "950")
        #expect(StatsFormatting.tokens(12_345) == "12,3 k")
        #expect(StatsFormatting.tokens(1_000) == "1 k")
        #expect(StatsFormatting.tokens(1_250_000) == "1,3 M")
    }

    @Test("Latency, WPM, days and device names")
    func misc() {
        #expect(StatsFormatting.latency(ms: 800) == "800 ms")
        #expect(StatsFormatting.latency(ms: 1_250) == "1,3 s")
        #expect(StatsFormatting.wordsPerMinute(100.4) == "100 mots/min")
        #expect(StatsFormatting.days(1) == "1 jour")
        #expect(StatsFormatting.days(5) == "5 jours")
        #expect(StatsFormatting.deviceName("macos") == "Mac")
        #expect(StatsFormatting.deviceName("iphone") == "iPhone")
        #expect(StatsFormatting.deviceName("keyboard") == "Clavier iPhone")
        #expect(StatsFormatting.deviceName("mac") == "Mac")
    }
}
