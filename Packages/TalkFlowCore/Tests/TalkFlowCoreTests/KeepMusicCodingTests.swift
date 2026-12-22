import Foundation
import Testing
@testable import TalkFlowCore

@Suite("Keep music coding")
struct KeepMusicCodingTests {
    @Test func settingsWithoutKeyDecodeToFalse() throws {
        let settings = try JSONDecoder().decode(TranscriptionSettings.self, from: Data("{}".utf8))
        #expect(settings.keepMusicPlaying == false)
    }

    @Test func settingsRoundTripKeepsFlag() throws {
        let original = TranscriptionSettings(keepMusicPlaying: true)
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(TranscriptionSettings.self, from: data)
        #expect(decoded.keepMusicPlaying)
        #expect(decoded == original)
    }

    @Test func healthWithoutKeyDecodesToFalse() throws {
        let json = #"{"active":true,"status":"idle","elapsedSeconds":0}"#
        let health = try JSONDecoder().decode(FlowHealthResponse.self, from: Data(json.utf8))
        #expect(health.recordsWithMusic == false)
    }

    @Test func healthRoundTripKeepsFlag() throws {
        let original = FlowHealthResponse(active: true, status: .recording, elapsedSeconds: 4, recordsWithMusic: true)
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(FlowHealthResponse.self, from: data)
        #expect(decoded == original)
        #expect(FlowHealthResponse(active: true, status: .idle).recordsWithMusic == false)
    }
}
