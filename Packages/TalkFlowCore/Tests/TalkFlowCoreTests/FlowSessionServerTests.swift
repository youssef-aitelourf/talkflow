import Foundation
import Testing
@testable import TalkFlowCore

private actor MockFlowHandler: FlowSessionRequestHandling {
    private var status: FlowSessionStatus = .idle
    private var recordedStyle: DictationStyle?

    func lastStyle() -> DictationStyle? {
        recordedStyle
    }

    func handleHealth() async -> FlowHealthResponse {
        FlowHealthResponse(active: true, status: status, elapsedSeconds: status == .recording ? 3 : 0)
    }

    func handleStart(style: DictationStyle?) async -> FlowActionResponse {
        status = .recording
        recordedStyle = style
        return FlowActionResponse(ok: true)
    }

    func handleStop() async -> FlowActionResponse {
        status = .idle
        return FlowActionResponse(ok: true, text: "Rendez-vous lundi 19h.")
    }

    func handleCancel() async -> FlowActionResponse {
        status = .idle
        return FlowActionResponse(ok: true)
    }
}

@Suite(.serialized)
struct FlowSessionServerTests {
    @Test("Loopback FlowSessionServer handles health, start, stop, and cancel end-to-end")
    func endToEndLoopbackFlow() async throws {
        let handler = MockFlowHandler()
        let server = FlowSessionServer(port: 0, handler: handler)
        try server.start()
        defer { server.stop() }

        var boundPort: UInt16?
        for _ in 0..<40 {
            if let p = server.activePort {
                boundPort = p
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        let port = try #require(boundPort)

        let client = FlowSessionClient(port: port)

        let health1 = try #require(await client.checkHealth(timeout: 2.0))
        #expect(health1.active)
        #expect(health1.status == .idle)

        let startResp = try #require(await client.startRecording(style: .message))
        #expect(startResp.ok)
        #expect(await handler.lastStyle() == .message)

        let health2 = try #require(await client.checkHealth(timeout: 2.0))
        #expect(health2.status == .recording)
        #expect(health2.elapsedSeconds == 3)

        let stopResp = try #require(await client.stopAndTranscribe())
        #expect(stopResp.ok)
        #expect(stopResp.text == "Rendez-vous lundi 19h.")

        let cancelResp = try #require(await client.cancelRecording())
        #expect(cancelResp.ok)
    }
}
