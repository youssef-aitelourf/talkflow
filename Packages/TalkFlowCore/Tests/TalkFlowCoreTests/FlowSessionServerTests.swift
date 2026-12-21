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

    @Test("SharedTranscriptionBridge uses ephemeral random token without App Group until paired")
    func randomAndPairedBridgeTokenWithoutAppGroup() {
        let random1 = SharedTranscriptionBridge.generateRandomBridgeToken()
        let random2 = SharedTranscriptionBridge.generateRandomBridgeToken()
        #expect(random1.count == 64)
        #expect(random2.count == 64)
        #expect(random1 != random2)
        #expect(SharedTranscriptionBridge.isValidBridgeToken(random1))
        #expect(!SharedTranscriptionBridge.isValidBridgeToken("not-a-hex-token"))

        let appPairStore = InMemorySecretStore()
        let kbPairStore = InMemorySecretStore()
        let appBridge = SharedTranscriptionBridge(appGroupID: nil, pairSecretStore: appPairStore)
        let kbBridge = SharedTranscriptionBridge(appGroupID: nil, pairSecretStore: kbPairStore)

        // Before pairing, app and keyboard have distinct ephemeral 256-bit tokens
        let unPairedAppToken = appBridge.loadOrCreateFlowBridgeToken()
        let unPairedKbToken = kbBridge.loadOrCreateFlowBridgeToken()
        #expect(unPairedAppToken.count == 64)
        #expect(unPairedKbToken.count == 64)
        #expect(unPairedAppToken != unPairedKbToken)

        // 1-tap TFPAIR:<64hex> extraction and persistence
        let pairedToken = SharedTranscriptionBridge.generateRandomBridgeToken()
        #expect(SharedTranscriptionBridge.extractPairingToken(from: "TFPAIR:\(pairedToken)") == pairedToken)
        #expect(SharedTranscriptionBridge.extractPairingToken(from: "TFPAIR:short") == nil)

        #expect(kbBridge.savePairedBridgeToken(pairedToken))
        #expect(appBridge.savePairedBridgeToken(pairedToken))
        #expect(kbBridge.readPairedBridgeToken() == pairedToken)
        #expect(appBridge.loadOrCreateFlowBridgeToken() == pairedToken)
        #expect(kbBridge.loadOrCreateFlowBridgeToken() == pairedToken)
    }

    @Test("SharedTranscriptionBridge keeps both paired keyboard tokens with newest first")
    func pairedBridgeTokensKeepsBothKeyboards() {
        let store = InMemorySecretStore()
        let bridge = SharedTranscriptionBridge(appGroupID: nil, pairSecretStore: store)
        let first = SharedTranscriptionBridge.generateRandomBridgeToken()
        let second = SharedTranscriptionBridge.generateRandomBridgeToken()

        #expect(bridge.savePairedBridgeToken(first))
        #expect(bridge.savePairedBridgeToken(second))
        #expect(bridge.readPairedBridgeToken() == second)
        #expect(bridge.readPairedBridgeTokens() == [second, first])
        #expect(bridge.savePairedBridgeToken(second))
        #expect(bridge.readPairedBridgeTokens() == [second, first])

        bridge.clearPairedBridgeToken()
        #expect(bridge.readPairedBridgeTokens().isEmpty)
        #expect(bridge.readPairedBridgeToken() == nil)
    }

    @Test("Pairing payloads distinguish TalkFlow from TalkFlow Voix while staying TFPAIR:<64hex> compatible")
    func pairingRoleParsing() {
        let token = SharedTranscriptionBridge.generateRandomBridgeToken()
        let legacy = "TFPAIR:\(token)"
        let voice = "TFPAIR:\(token):voice"

        #expect(SharedTranscriptionBridge.extractPairingToken(from: legacy) == token)
        #expect(SharedTranscriptionBridge.extractPairingRole(from: legacy) == .full)
        #expect(SharedTranscriptionBridge.extractPairingToken(from: voice) == token)
        #expect(SharedTranscriptionBridge.extractPairingRole(from: voice) == .voice)
        #expect(SharedTranscriptionBridge.extractPairingRole(from: "TFPAIR:short") == .full)

        // The app field already contains "TFPAIR:"; the keyboard must append only the payload.
        let voiceField = "TFPAIR:" + SharedTranscriptionBridge.pairingInsertionPayload(for: token, role: .voice)
        #expect(voiceField == "TFPAIR:\(token):voice")
        #expect(SharedTranscriptionBridge.extractPairingToken(from: voiceField) == token)
        #expect(SharedTranscriptionBridge.extractPairingRole(from: voiceField) == .voice)
        let fullField = "TFPAIR:" + SharedTranscriptionBridge.pairingInsertionPayload(for: token, role: .full)
        #expect(fullField == "TFPAIR:\(token)")
        #expect(SharedTranscriptionBridge.extractPairingToken(from: fullField) == token)
        #expect(SharedTranscriptionBridge.extractPairingRole(from: fullField) == .full)
    }

    @Test("SharedTranscriptionBridge tracks separate paired tokens per keyboard and migrates legacy pairing")
    func pairedBridgeTokensPerKeyboardRole() {
        let legacyStore = InMemorySecretStore()
        let legacyBridge = SharedTranscriptionBridge(appGroupID: nil, pairSecretStore: legacyStore)
        let legacyToken = SharedTranscriptionBridge.generateRandomBridgeToken()
        #expect(legacyBridge.savePairedBridgeToken(legacyToken))
        #expect(legacyBridge.pairedKeyboardRoles() == [.full])
        #expect(legacyBridge.pairedBridgeToken(for: .full) == legacyToken)
        #expect(legacyBridge.pairedBridgeToken(for: .voice) == nil)

        let store = InMemorySecretStore()
        let bridge = SharedTranscriptionBridge(appGroupID: nil, pairSecretStore: store)
        let mainToken = SharedTranscriptionBridge.generateRandomBridgeToken()
        let voiceToken = SharedTranscriptionBridge.generateRandomBridgeToken()
        #expect(bridge.savePairedBridgeToken(mainToken, role: .full))
        #expect(bridge.savePairedBridgeToken(voiceToken, role: .voice))
        #expect(bridge.pairedKeyboardRoles() == [.full, .voice])
        #expect(bridge.pairedBridgeToken(for: .full) == mainToken)
        #expect(bridge.pairedBridgeToken(for: .voice) == voiceToken)
        #expect(Set(bridge.readPairedBridgeTokens()) == Set([mainToken, voiceToken]))

        // Re-pairing TalkFlow Voix must replace only its own token and keep TalkFlow paired.
        let repariedVoiceToken = SharedTranscriptionBridge.generateRandomBridgeToken()
        #expect(bridge.savePairedBridgeToken(repariedVoiceToken, role: .voice))
        #expect(bridge.pairedBridgeToken(for: .full) == mainToken)
        #expect(bridge.pairedBridgeToken(for: .voice) == repariedVoiceToken)
        #expect(bridge.readPairedBridgeTokens().contains(voiceToken) == false)
        #expect(Set(bridge.readPairedBridgeTokens()) == Set([mainToken, repariedVoiceToken]))
    }

    @Test("TalkFlow Voix can fetch config with its own token while TalkFlow stays paired")
    func voiceKeyboardFetchesConfigWithItsOwnToken() async throws {
        let store = InMemorySecretStore()
        let bridge = SharedTranscriptionBridge(appGroupID: nil, pairSecretStore: store)
        let mainToken = SharedTranscriptionBridge.generateRandomBridgeToken()
        let voiceToken = SharedTranscriptionBridge.generateRandomBridgeToken()
        #expect(bridge.savePairedBridgeToken(mainToken, role: .full))
        #expect(bridge.savePairedBridgeToken(voiceToken, role: .voice))
        #expect(bridge.loadOrCreateFlowBridgeToken() == voiceToken)

        let handler = MockFlowHandler()
        let primary = bridge.loadOrCreateFlowBridgeToken()
        let additional = bridge.readPairedBridgeTokens().filter { $0 != primary }
        let server = FlowSessionServer(
            port: 0,
            authToken: primary,
            additionalAuthTokens: additional,
            handler: handler
        )
        try server.start()
        defer { server.stop() }

        var boundPort: UInt16?
        for _ in 0..<40 {
            if let port = server.activePort {
                boundPort = port
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        let port = try #require(boundPort)

        for token in [mainToken, voiceToken] {
            let client = FlowSessionClient(port: port, authToken: token)
            if case .config(let config) = await client.fetchConfigResult(timeout: 2.0) {
                #expect(config.apiKey == "test-key")
            } else {
                Issue.record("Expected config for paired keyboard token")
            }
        }
        let unknown = FlowSessionClient(port: port, authToken: SharedTranscriptionBridge.generateRandomBridgeToken())
        #expect(await unknown.fetchConfigResult(timeout: 1.0) == .unauthorized)
    }

    @Test("Keyboard connection prompt tells an unpaired keyboard to pair instead of asking to log in")
    func keyboardConnectionPromptDistinguishesUnpairedFromLoggedOut() {
        let config = SharedKeyboardTranscriptionConfig(
            provider: .talkflowServer,
            model: "m",
            apiKey: "tok",
            serverBaseURL: "https://example.com",
            systemPrompt: "p"
        )

        #expect(
            KeyboardConnectionPrompt.resolve(
                configResult: .config(config),
                hasUsableConfig: true,
                hasRemoteSession: false
            ) == .connected
        )
        // A cached session keeps working even if the loopback probe is unauthorized or unreachable.
        #expect(
            KeyboardConnectionPrompt.resolve(
                configResult: .unauthorized,
                hasUsableConfig: true,
                hasRemoteSession: false
            ) == .connected
        )
        #expect(
            KeyboardConnectionPrompt.resolve(
                configResult: .unreachable,
                hasUsableConfig: true,
                hasRemoteSession: false
            ) == .connected
        )
        // No cache: 401 means the app is running and logged in, but this keyboard is not paired yet.
        let unpaired = KeyboardConnectionPrompt.resolve(
            configResult: .unauthorized,
            hasUsableConfig: false,
            hasRemoteSession: false
        )
        #expect(unpaired == .pairKeyboard)
        #expect(unpaired.message?.contains("Appaire") == true)
        // 404 means the app is reachable but logged out.
        let signedOut = KeyboardConnectionPrompt.resolve(
            configResult: .noSession,
            hasUsableConfig: false,
            hasRemoteSession: false
        )
        #expect(signedOut == .signIn)
        #expect(signedOut.message == "Connecte-toi dans l'app TalkFlow")
        // Unreachable app: open it once so it can serve the session (or prompt pairing when opened).
        #expect(
            KeyboardConnectionPrompt.resolve(
                configResult: .unreachable,
                hasUsableConfig: false,
                hasRemoteSession: false
            ) == .openApp
        )
        #expect(
            KeyboardConnectionPrompt.resolve(
                configResult: nil,
                hasUsableConfig: false,
                hasRemoteSession: false
            ) == .openApp
        )
    }

    @Test("FlowSessionServer accepts additional paired tokens and rejects unknown tokens")
    func serverAcceptsAdditionalAuthTokens() async throws {
        let handler = MockFlowHandler()
        let primary = SharedTranscriptionBridge.generateRandomBridgeToken()
        let secondary = SharedTranscriptionBridge.generateRandomBridgeToken()
        let server = FlowSessionServer(
            port: 0,
            authToken: primary,
            additionalAuthTokens: [secondary],
            handler: handler
        )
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

        let secondaryClient = FlowSessionClient(port: port, authToken: secondary)
        let health = try #require(await secondaryClient.checkHealth(timeout: 2.0))
        #expect(health.active)

        let unknownClient = FlowSessionClient(
            port: port,
            authToken: SharedTranscriptionBridge.generateRandomBridgeToken()
        )
        #expect(await unknownClient.checkHealth(timeout: 1.0) == nil)
        #expect(await unknownClient.fetchConfigResult(timeout: 1.0) == .unauthorized)
    }

    @Test("SharedTranscriptionBridge.readPendingPayload only returns keyboard-originated payloads")
    func pendingPayloadFiltersKeyboardOrigin() {
        let suiteName = "talkflow.test.pendingfilter.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let bridge = SharedTranscriptionBridge(defaults: defaults)

        let inAppPayload = SharedDictationPayload(text: "Dictée dans l'app", style: .natural, sourceWasKeyboard: false)
        bridge.publish(inAppPayload)
        #expect(bridge.readPendingPayload() == nil)
        #expect(bridge.readLatestPayload()?.text == "Dictée dans l'app")

        let kbPayload = SharedDictationPayload(text: "Dictée clavier", style: .message, sourceWasKeyboard: true)
        bridge.publish(kbPayload)
        let pending = bridge.readPendingPayload()
        #expect(pending?.id == kbPayload.id)
        #expect(pending?.text == "Dictée clavier")

        #expect(!bridge.isMarkedInserted(id: kbPayload.id))
        bridge.markInserted(id: kbPayload.id)
        #expect(bridge.isMarkedInserted(id: kbPayload.id))
        #expect(bridge.readPendingPayload() == nil)
    }

    @Test("FlowSessionClient.fetchConfigResult distinguishes 200, 404, 401, and unreachable")
    func fetchConfigResultDistinguishesErrors() async throws {
        let bridgeToken = SharedTranscriptionBridge.generateRandomBridgeToken()

        final class ToggleHandler: FlowSessionRequestHandling, @unchecked Sendable {
            var returnConfig = true
            func handleHealth() async -> FlowHealthResponse {
                FlowHealthResponse(active: true, status: .idle)
            }
            func handleStart(style: DictationStyle?) async -> FlowActionResponse { FlowActionResponse(ok: true) }
            func handleStop() async -> FlowActionResponse { FlowActionResponse(ok: true) }
            func handleCancel() async -> FlowActionResponse { FlowActionResponse(ok: true) }
            func handleConfig() async -> SharedKeyboardTranscriptionConfig? {
                returnConfig
                    ? SharedKeyboardTranscriptionConfig(provider: .talkflowServer, model: "m", apiKey: "tok", serverBaseURL: "https://example.com", systemPrompt: "p")
                    : nil
            }
        }

        let handler = ToggleHandler()
        let server = FlowSessionServer(port: 0, authToken: bridgeToken, handler: handler)
        try server.start()

        var boundPort: UInt16?
        for _ in 0..<40 {
            if let p = server.activePort {
                boundPort = p
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        let port = try #require(boundPort)

        let authedClient = FlowSessionClient(port: port, authToken: bridgeToken)
        let unauthedClient = FlowSessionClient(port: port, authToken: "wrong")

        if case .config(let cfg) = await authedClient.fetchConfigResult(timeout: 2.0) {
            #expect(cfg.apiKey == "tok")
        } else {
            Issue.record("Expected .config")
        }

        #expect(await unauthedClient.fetchConfigResult(timeout: 2.0) == .unauthorized)

        handler.returnConfig = false
        #expect(await authedClient.fetchConfigResult(timeout: 2.0) == .noSession)

        server.stop()
        try await Task.sleep(for: .milliseconds(50))
        #expect(await authedClient.fetchConfigResult(timeout: 0.5) == .unreachable)
    }

    @Test("FlowActionResponse decodes backward-compatibly with and without payloadID")
    func flowActionResponseBackwardCompatibleDecoding() throws {
        let legacyJSON = Data(#"{"ok":true,"text":"Bonjour","needsForeground":false}"#.utf8)
        let legacy = try JSONDecoder().decode(FlowActionResponse.self, from: legacyJSON)
        #expect(legacy.ok)
        #expect(legacy.text == "Bonjour")
        #expect(legacy.payloadID == nil)

        let modernJSON = Data(#"{"ok":true,"text":"Salut","needsForeground":false,"payloadID":"11111111-2222-4333-8444-555555556666"}"#.utf8)
        let modern = try JSONDecoder().decode(FlowActionResponse.self, from: modernJSON)
        #expect(modern.payloadID == "11111111-2222-4333-8444-555555556666")
    }
}
