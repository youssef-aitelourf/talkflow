import Foundation
import Testing
@testable import TalkFlowCore

// Test campaign additions — tolerant decoding of server stats/history payloads and formatting edges.

@Suite("Campaign — Server stats & history odd payloads")
struct ServerDecodingCampaignTests {
    @Test("ServerStats decodes empty, null-filled and partial payloads with safe defaults")
    func statsOddPayloads() throws {
        let empty = try JSONDecoder().decode(ServerStats.self, from: Data("{}".utf8))
        #expect(empty.totalDictations == 0)
        #expect(empty.totalWords == 0)
        #expect(empty.totalAudioSeconds == 0)
        #expect(empty.avgWPM == nil)
        #expect(empty.timeSavedSeconds == 0)
        #expect(empty.typingWPMBaseline == 40)
        #expect(empty.wordsToday == 0)
        #expect(empty.wordsThisWeek == 0)
        #expect(empty.currentStreakDays == 0)
        #expect(empty.longestStreakDays == 0)
        #expect(empty.avgLatencyMs == nil)
        #expect(empty.tokens == ServerStatsTokens())
        #expect(empty.estimatedCostUSD == 0)
        #expect(empty.byDevice.isEmpty)
        #expect(empty.byModel.isEmpty)
        #expect(empty.byStyle.isEmpty)
        #expect(empty.byApp.isEmpty)
        #expect(empty.daily.isEmpty)

        let nullsJSON = """
        {
          "total_dictations": null, "total_words": null, "total_audio_seconds": null,
          "avg_wpm": null, "time_saved_seconds": null, "typing_wpm_baseline": null,
          "words_today": null, "words_this_week": null, "current_streak_days": null,
          "longest_streak_days": null, "avg_latency_ms": null, "tokens": null,
          "estimated_cost_usd": null, "by_device": null, "by_model": null,
          "by_style": null, "by_app": null, "daily": null
        }
        """
        let nulls = try JSONDecoder().decode(ServerStats.self, from: Data(nullsJSON.utf8))
        #expect(nulls == empty)

        // Wrong scalar/container types must fail decoding rather than silently corrupt stats.
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(ServerStats.self, from: Data(#"{"total_dictations":"3"}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(ServerStats.self, from: Data(#"{"by_device":{}}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(ServerStats.self, from: Data(#"{"tokens":{"input":3}}"#.utf8))
        }
    }

    @Test("ServerStats round-trips through JSON with breakdown items and daily points")
    func statsRoundTrip() throws {
        let json = """
        {
          "total_dictations": 3, "total_words": 42, "total_audio_seconds": 12.5,
          "avg_wpm": 120.5, "time_saved_seconds": 33.1, "typing_wpm_baseline": 38,
          "words_today": 7, "words_this_week": 20, "current_streak_days": 4,
          "longest_streak_days": 9, "avg_latency_ms": 640,
          "tokens": {"input": 900, "output": 120, "total": 1020},
          "estimated_cost_usd": 0.0042,
          "by_device": [{"key": "macos", "dictations": 1, "words": 10}],
          "by_model": [{"key": "gemini-3.8-flash", "dictations": 3, "words": 42}],
          "by_style": [{"key": "natural", "dictations": 2, "words": 30}],
          "by_app": [{"key": "Slack", "dictations": 1, "words": 12}],
          "daily": [{"date": "2024-02-29", "dictations": 1, "words": 12, "audio_seconds": 4.25}]
        }
        """
        let stats = try JSONDecoder().decode(ServerStats.self, from: Data(json.utf8))
        let encoded = try JSONEncoder().encode(stats)
        let decoded = try JSONDecoder().decode(ServerStats.self, from: encoded)
        #expect(decoded == stats)
        #expect(decoded.byApp.first?.id == "Slack")
        #expect(decoded.daily.first?.day(in: TimeZone(identifier: "Europe/Paris")!) != nil)
    }

    @Test("ServerStatsDailyPoint.day(in:) handles valid dates, timezones and malformed strings")
    func dailyPointValidAndMalformedFormat() throws {
        let paris = TimeZone(identifier: "Europe/Paris")!
        let valid = ServerStatsDailyPoint(date: "2024-02-29", dictations: 1, words: 2, audioSeconds: 3)
        let day = try #require(valid.day(in: paris))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: day)
        #expect(components.year == 2024)
        #expect(components.month == 2)
        #expect(components.day == 29)
        #expect(components.hour == 0)
        #expect(components.minute == 0)

        #expect(ServerStatsDailyPoint(date: "", dictations: 0, words: 0, audioSeconds: 0).day(in: paris) == nil)
        #expect(ServerStatsDailyPoint(date: "not-a-date", dictations: 0, words: 0, audioSeconds: 0).day(in: paris) == nil)
        #expect(ServerStatsDailyPoint(date: "2026-12-14T10:00:00Z", dictations: 0, words: 0, audioSeconds: 0).day(in: paris) == nil)
    }

    // KNOWN BUG (mineur) — `day(in:)` splits on "-" with compactMap(Int), so garbage suffixes are
    // silently ignored and out-of-range calendar components are normalized by Calendar instead of rejected.
    @Test("KNOWN BUG (mineur): ServerStatsDailyPoint.day(in:) rejects malformed or out-of-range dates")
    func dailyPointKnownBugMalformedDatesAccepted() {
        let paris = TimeZone(identifier: "Europe/Paris")!
        let withSuffix = ServerStatsDailyPoint(date: "2026-12-14-extra", dictations: 0, words: 0, audioSeconds: 0)
        let outOfRange = ServerStatsDailyPoint(date: "2026-13-45", dictations: 0, words: 0, audioSeconds: 0)
        #expect(withSuffix.day(in: paris) == nil, "Expected nil for '2026-12-14-extra'")
        #expect(outOfRange.day(in: paris) == nil, "Expected nil for '2026-13-45'")
    }

    // KNOWN BUG (mineur) — `tokens(999_950)` formats the rounded thousands as "1000 k" instead of "1 M".
    @Test("KNOWN BUG (mineur): StatsFormatting.tokens promotes rounded 1000 k to 1 M")
    func statsFormattingKnownBugTokensBoundary() {
        #expect(StatsFormatting.tokens(999_950) == "1 M")
    }

    @Test("StatsFormatting clamps negative values and handles boundary inputs")
    func statsFormattingEdgeInputs() {
        #expect(StatsFormatting.tokens(999) == "999")
        #expect(StatsFormatting.tokens(999_949) == "999,9 k")
        #expect(StatsFormatting.tokens(-10) == "0")
        #expect(StatsFormatting.cost(usd: 0.004999) == "< 0,01 $")
        #expect(StatsFormatting.cost(usd: 0.005) == "0,01 $")
        #expect(StatsFormatting.cost(usd: -1) == "0,00 $")
        #expect(StatsFormatting.timeSaved(seconds: 59) == "59 s")
        #expect(StatsFormatting.timeSaved(seconds: 90) == "2 min")
        #expect(StatsFormatting.timeSaved(seconds: 3570) == "1 h")
        #expect(StatsFormatting.latency(ms: -5) == "0 ms")
        #expect(StatsFormatting.wordsPerMinute(-3) == "0 mots/min")
        #expect(StatsFormatting.days(0) == "0 jour")
        #expect(StatsFormatting.deviceName("") == "Inconnu")
        #expect(StatsFormatting.deviceName("ANDROID") == "ANDROID")
    }

    @Test("ServerHistoryItem maps odd payloads defensively")
    func historyItemOddPayloads() throws {
        let allNulls = """
        {
          "id": "  legacy-42  ", "text": "  Bonjour  ", "style": null, "provider": null,
          "model": "m", "device": null, "duration_seconds": -4.5, "word_count": null,
          "latency_ms": null, "created_at": "2026-12-16T10:00:00+02:00",
          "input_tokens": null, "output_tokens": null, "total_tokens": null,
          "cost_usd": null, "app": null, "unexpected_field": [1, 2, 3]
        }
        """
        let item = try JSONDecoder().decode(ServerHistoryItem.self, from: Data(allNulls.utf8))
        let record = try #require(ServerHistoryMapper.transcriptionRecord(from: item))
        #expect(record.serverID == "legacy-42")
        #expect(record.id == ServerHistoryMapper.uuid(from: "legacy-42"))
        #expect(record.durationSeconds == 0)
        #expect(record.style == nil)
        #expect(record.provider == .talkflowServer)
        #expect(record.text == "  Bonjour  ")
        let expectedDate = try #require(ServerHistoryMapper.parseCreatedAt("2026-12-16T08:00:00Z"))
        #expect(record.createdAt == expectedDate)

        let blankText = """
        {"id":"x","text":"  \\n\\t ","model":"m","duration_seconds":1,"created_at":"2026-12-16T10:00:00Z"}
        """
        let blankItem = try JSONDecoder().decode(ServerHistoryItem.self, from: Data(blankText.utf8))
        #expect(ServerHistoryMapper.transcriptionRecord(from: blankItem) == nil)
    }

    @Test("ServerHistoryMapper trims style/provider, falls back on unknown values and clocks invalid dates safely")
    func historyMapperFallbacks() throws {
        let json = """
        {
          "id": "  a3f2d8b1-2c4e-5f6a-8b9c-0d1e2f3a4b5c  ",
          "text": "Texte", "style": "  natural  ", "provider": "  openRouter  ",
          "model": "m", "duration_seconds": 1.5, "created_at": " 2026-12-16T09:30:45.987654Z "
        }
        """
        let item = try JSONDecoder().decode(ServerHistoryItem.self, from: Data(json.utf8))
        let record = try #require(ServerHistoryMapper.transcriptionRecord(from: item))
        #expect(record.style == .natural)
        #expect(record.provider == .openRouter)
        #expect(record.id == UUID(uuidString: "a3f2d8b1-2c4e-5f6a-8b9c-0d1e2f3a4b5c"))
        #expect(record.serverID == "a3f2d8b1-2c4e-5f6a-8b9c-0d1e2f3a4b5c")
        #expect(ServerHistoryMapper.parseCreatedAt("  ") == nil)
        #expect(ServerHistoryMapper.parseCreatedAt("not a date") == nil)

        let unknown = """
        {"id":"id-1","text":"Yo","style":"  ","provider":"weird","model":"m","duration_seconds":1,"created_at":"garbage"}
        """
        let unknownItem = try JSONDecoder().decode(ServerHistoryItem.self, from: Data(unknown.utf8))
        let before = Date()
        let fallback = try #require(ServerHistoryMapper.transcriptionRecord(from: unknownItem))
        #expect(fallback.style == nil)
        #expect(fallback.provider == .talkflowServer)
        #expect(abs(fallback.createdAt.timeIntervalSince(before)) < 5)

        #expect(ServerHistoryMapper.uuid(from: "legacy") != ServerHistoryMapper.uuid(from: "legacy-2"))
        #expect(ServerHistoryMapper.uuid(from: "  legacy  ") == ServerHistoryMapper.uuid(from: "legacy"))

        // Missing required keys must fail decoding rather than fabricate rows.
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(ServerHistoryItem.self, from: Data(#"{"id":"1","text":"x","model":"m","created_at":"2026-12-16T10:00:00Z"}"#.utf8))
        }
    }

    @Test("ServerStatsCacheStore ignores corrupted data and clears cleanly")
    func statsCacheCorruption() throws {
        let suite = "talkflow.campaign.statsCache.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let cache = ServerStatsCacheStore(defaults: defaults, key: "campaign.stats")
        defaults.set(Data("not json".utf8), forKey: "campaign.stats")
        #expect(cache.load() == nil)
        let stats = try JSONDecoder().decode(ServerStats.self, from: Data(#"{"total_words":12}"#.utf8))
        cache.save(stats)
        #expect(cache.load() == stats)
        cache.clear()
        #expect(cache.load() == nil)
    }
}
