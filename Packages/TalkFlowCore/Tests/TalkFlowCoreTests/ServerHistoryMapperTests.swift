import Foundation
import Testing
@testable import TalkFlowCore

@Suite
struct ServerHistoryMapperTests {
    private func decodeItem(_ json: String) throws -> ServerHistoryItem {
        try JSONDecoder().decode(ServerHistoryItem.self, from: Data(json.utf8))
    }

    @Test("UUID strings map directly")
    func uuidStringMapping() throws {
        let raw = "a3f2d8b1-2c4e-5f6a-8b9c-0d1e2f3a4b5c"
        let item = try decodeItem(
            """
            {"id":"\(raw)","text":"Bonjour","style":"natural","provider":"talkflowServer","model":"gemini-3.8-flash","device":"iphone","duration_seconds":2.5,"word_count":1,"latency_ms":320,"created_at":"2026-12-16T10:00:00.123456Z"}
            """
        )
        let record = ServerHistoryMapper.transcriptionRecord(from: item)
        #expect(record?.id == UUID(uuidString: raw))
        #expect(record?.style == .natural)
        #expect(record?.provider == .talkflowServer)
        #expect(record?.durationSeconds == 2.5)
    }

    @Test("Non-UUID ids map deterministically")
    func deterministicNonUUID() throws {
        let item = try decodeItem(
            """
            {"id":"legacy-row-42","text":"Test","style":"message","provider":null,"model":"gemini-3.8-flash","device":"keyboard","duration_seconds":1,"word_count":1,"latency_ms":null,"created_at":"2026-12-16T10:00:00Z"}
            """
        )
        let first = ServerHistoryMapper.transcriptionRecord(from: item)
        let second = ServerHistoryMapper.transcriptionRecord(from: item)
        #expect(first?.id == second?.id)
        #expect(UUID(uuidString: "legacy-row-42") == nil)
    }

    @Test("ISO8601 with and without fractional seconds")
    func iso8601Parsing() throws {
        let withFraction = try #require(
            ServerHistoryMapper.parseCreatedAt("2026-12-16T09:30:45.987654Z")
        )
        let withoutFraction = try #require(
            ServerHistoryMapper.parseCreatedAt("2026-12-16T09:30:45Z")
        )
        #expect(withFraction.timeIntervalSince1970 > withoutFraction.timeIntervalSince1970)
    }

    @Test("Invalid style becomes nil")
    func unknownStyleNil() throws {
        let item = try decodeItem(
            """
            {"id":"\(UUID().uuidString)","text":"Texte","style":"unknown_tone","provider":"talkflowServer","model":"gemini-3.8-flash","device":null,"duration_seconds":0,"word_count":0,"latency_ms":null,"created_at":"2026-12-16T00:00:00Z"}
            """
        )
        #expect(ServerHistoryMapper.transcriptionRecord(from: item)?.style == nil)
    }
}