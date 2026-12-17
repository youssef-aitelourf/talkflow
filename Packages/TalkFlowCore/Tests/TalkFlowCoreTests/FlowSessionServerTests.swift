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

    func handleConfig() async -> SharedKeyboardTranscriptionConfig? {
        SharedKeyboardTranscriptionConfig(
            provider: .googleAIStudio,
            model: "gemini-3.8-flash",
            apiKey: "test-key",
            systemPrompt: "Clean prompt"
        )
    }
}

@Suite(.serialized)
struct FlowSessionServerTests {
    @Test("Loopback FlowSessionServer enforces auth token, rejects Origin CSRF, and handles flow end-to-end")
    func endToEndLoopbackFlow() async throws {
        let handler = MockFlowHandler()
        let bridgeToken = "test-bridge-secret-token-1234567890"
        let server = FlowSessionServer(port: 0, authToken: bridgeToken, handler: handler)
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

        // Unauthorized caller must be rejected (401)
        let unauthClient = FlowSessionClient(port: port, authToken: "wrong-token")
        #expect(await unauthClient.checkHealth(timeout: 1.0) == nil)
        #expect(await unauthClient.fetchConfig(timeout: 1.0) == nil)

        // Cross-origin browser request must be rejected (403) even with valid token
        var csrfReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/config")!)
        csrfReq.setValue("https://evil.example", forHTTPHeaderField: "Origin")
        csrfReq.setValue(bridgeToken, forHTTPHeaderField: FlowSessionServer.authHeaderName)
        let (_, csrfResp) = try await URLSession.shared.data(for: csrfReq)
        #expect((csrfResp as? HTTPURLResponse)?.statusCode == 403)

        let client = FlowSessionClient(port: port, authToken: bridgeToken)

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

        let cfg = try #require(await client.fetchConfig(timeout: 2.0))
        #expect(cfg.provider == .googleAIStudio)
        #expect(cfg.model == "gemini-3.8-flash")
        #expect(cfg.apiKey == "test-key")
    }

    @Test("WAVEncoder produces valid 44-byte RIFF/WAVE header for 16kHz mono PCM")
    func wavEncoderHeader() {
        let pcm = Data(repeating: 0x01, count: 3200)
        let wav = WAVEncoder.encodePCM16Mono(pcmData: pcm, sampleRate: 16_000)
        #expect(wav.count == 44 + 3200)
        #expect(String(data: wav.subdata(in: 0..<4), encoding: .ascii) == "RIFF")
        #expect(String(data: wav.subdata(in: 8..<12), encoding: .ascii) == "WAVE")
        #expect(String(data: wav.subdata(in: 12..<16), encoding: .ascii) == "fmt ")
        #expect(String(data: wav.subdata(in: 36..<40), encoding: .ascii) == "data")
    }

    @Test("SpeechActivityMonitor auto-stops after 5s trailing silence and auto-cancels after 5.5s initial silence")
    func speechActivityMonitorAutoStop() {
        // Case 1: Silence from the start -> autoCancelNoSpeech at 5.5s
        var silentMonitor = SpeechActivityMonitor(startedAt: 100.0)
        #expect(silentMonitor.ingest(level: 0.002, now: 103.0) == .continueRecording)
        #expect(silentMonitor.hasDetectedSpeech == false)
        #expect(silentMonitor.evaluate(now: 105.6) == .autoCancelNoSpeech)

        // Case 2: Speech heard at t=101s, then 5s silence -> autoStopWithSpeech at t=106s
        var activeMonitor = SpeechActivityMonitor(startedAt: 100.0)
        #expect(activeMonitor.ingest(level: 0.08, now: 101.0) == .continueRecording)
        #expect(activeMonitor.hasDetectedSpeech == true)
        #expect(activeMonitor.ingest(level: 0.003, now: 105.5) == .continueRecording)
        #expect(activeMonitor.ingest(level: 0.002, now: 106.0) == .autoStopWithSpeech)

        // Case 3: PCM16 RMS helper distinguishes silence vs voice signal
        let silentPCM = Data(repeating: 0, count: 640)
        #expect(SpeechActivityMonitor.computePCM16RMS(silentPCM) == 0)

        var loudSamples = [Int16](repeating: 8000, count: 320)
        let loudPCM = Data(bytes: &loudSamples, count: loudSamples.count * MemoryLayout<Int16>.size)
        #expect(SpeechActivityMonitor.computePCM16RMS(loudPCM) > 0.2)

        // Case 4: Silence guard rejects 1s of silence/room hum, accepts short spoken burst
        let quietRoom = Data(repeating: 0, count: 32_000)
        #expect(SpeechActivityMonitor.containsSpeech(inPCM16: quietRoom) == false)

        var spokenBuffer = [Int16](repeating: 0, count: 16_000)
        for i in 4000..<7000 { spokenBuffer[i] = 3500 } // ~180 ms spoken word inside 1s clip
        let spokenPCM = Data(bytes: &spokenBuffer, count: spokenBuffer.count * MemoryLayout<Int16>.size)
        #expect(SpeechActivityMonitor.containsSpeech(inPCM16: spokenPCM) == true)
    }

    @Test("SharedTranscriptionBridge queues and drains keyboard history records cleanly")
    func keyboardHistoryBridgeQueue() {
        let suiteName = "talkflow.test.kbhistory.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let bridge = SharedTranscriptionBridge(defaults: defaults)
        let r1 = TranscriptionRecord(text: "Premier test clavier", durationSeconds: 3, provider: .googleAIStudio, model: "gemini-3.8-flash")
        let r2 = TranscriptionRecord(text: "Deuxième test clavier", durationSeconds: 4, provider: .googleAIStudio, model: "gemini-3.8-flash")
        bridge.appendKeyboardHistoryRecord(r1)
        bridge.appendKeyboardHistoryRecord(r2)

        let drained = bridge.drainKeyboardHistoryRecords()
        #expect(drained.count == 2)
        #expect(drained.map(\.text) == ["Premier test clavier", "Deuxième test clavier"])
        #expect(bridge.drainKeyboardHistoryRecords().isEmpty)
    }

    @Test("SharedTranscriptionBridge derives matching 64-char hex fallback token across app and keyboard")
    func derivedFallbackBridgeToken() {
        let sideStoreAppToken = SharedTranscriptionBridge.derivedFallbackBridgeToken(bundleIdentifier: "com.youssef.talkflow.ABC123DEF4")
        let sideStoreKeyboardToken = SharedTranscriptionBridge.derivedFallbackBridgeToken(bundleIdentifier: "com.youssef.talkflow.keyboard.ABC123DEF4")
        let altStoreKeyboardToken = SharedTranscriptionBridge.derivedFallbackBridgeToken(bundleIdentifier: "com.youssef.talkflow.ABC123DEF4.keyboard")
        let xcodeAppToken = SharedTranscriptionBridge.derivedFallbackBridgeToken(bundleIdentifier: "com.youssef.talkflow")
        let xcodeKeyboardToken = SharedTranscriptionBridge.derivedFallbackBridgeToken(bundleIdentifier: "com.youssef.talkflow.keyboard")
        let otherInstallToken = SharedTranscriptionBridge.derivedFallbackBridgeToken(bundleIdentifier: "com.youssef.talkflow.XYZ789")
        let defaultFallbackToken = SharedTranscriptionBridge.derivedFallbackBridgeToken(bundleIdentifier: nil)

        #expect(sideStoreAppToken == sideStoreKeyboardToken)
        #expect(sideStoreAppToken == altStoreKeyboardToken)
        #expect(xcodeAppToken == xcodeKeyboardToken)
        #expect(sideStoreAppToken.count == 64)
        #expect(sideStoreAppToken.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) })
        #expect(sideStoreAppToken != otherInstallToken)
        #expect(sideStoreAppToken != xcodeAppToken)
        #expect(defaultFallbackToken == xcodeAppToken)
        #expect(defaultFallbackToken.count == 64)

        let noGroupBridge = SharedTranscriptionBridge(appGroupID: nil)
        #expect(noGroupBridge.loadOrCreateFlowBridgeToken() == SharedTranscriptionBridge.derivedFallbackBridgeToken(bundleIdentifier: Bundle.main.bundleIdentifier))
    }
}
