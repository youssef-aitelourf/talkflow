import Foundation
import Testing
@testable import TalkFlowCore

private func makeTempDir() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("talkflow.vault.\(UUID().uuidString)", isDirectory: true)
}

@Suite(.serialized)
struct PendingAudioVaultTests {
    @Test("markTranscribed keeps the audio file and stores text, server id, and clears the error")
    func markTranscribedKeepsAudio() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PendingAudioStore(directoryURL: dir)
        let audio = Data(repeating: 0x41, count: 512)

        let saved = try #require(store.save(audioData: audio, durationSeconds: 2, style: .natural, lastError: "Offline"))
        #expect(saved.status == .pending)
        #expect(store.pendingRecords().map(\.id) == [saved.id])
        #expect(store.savedTranscribedRecords().isEmpty)

        let updated = store.markTranscribed(id: saved.id, text: "Bonjour", serverRecordID: "srv-1")
        let record = try #require(updated.first)
        #expect(record.status == .transcribed)
        #expect(record.transcriptionText == "Bonjour")
        #expect(record.serverRecordID == "srv-1")
        #expect(record.lastError.isEmpty)

        #expect(store.readAudioData(for: saved.id) == audio)
        #expect(store.pendingRecords().isEmpty)
        #expect(store.savedTranscribedRecords().map(\.id) == [saved.id])
        #expect(store.record(forServerRecordID: "srv-1")?.id == saved.id)
        #expect(store.record(forServerRecordID: "nope") == nil)

        let afterSync = store.markSyncedToHostApp(id: saved.id)
        #expect(afterSync.first?.syncedToHostApp == true)
    }

    @Test("audioFileURL(for:) returns the file only while it exists")
    func audioFileURLChecksExistence() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PendingAudioStore(directoryURL: dir)
        let saved = try #require(store.save(audioData: Data(repeating: 1, count: 64), durationSeconds: 1, style: .message, lastError: ""))

        let url = try #require(store.audioFileURL(for: saved.id))
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(store.audioFileURL(for: UUID()) == nil)

        try FileManager.default.removeItem(at: url)
        #expect(store.audioFileURL(for: saved.id) == nil)
    }

    @Test("upsertBackup is deduplicated by id and never duplicates the audio file")
    func upsertBackupDeduplicates() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PendingAudioStore(directoryURL: dir)
        let id = UUID()
        let audio = Data(repeating: 0x7F, count: 300)

        let first = try #require(store.upsertBackup(
            id: id, audioData: audio, durationSeconds: 3, style: .professional, lastError: "HTTP 500"
        ))
        #expect(first.status == .pending)
        #expect(first.sourceWasKeyboard)
        #expect(first.syncedToHostApp)
        #expect(first.audioFormat == "wav")

        let second = try #require(store.upsertBackup(
            id: id, audioData: Data(repeating: 0, count: 10), durationSeconds: 3, style: .professional,
            status: .transcribed, transcriptionText: "Salut", serverRecordID: "srv-9"
        ))
        #expect(second.id == id)
        #expect(second.status == .transcribed)
        #expect(second.transcriptionText == "Salut")
        #expect(second.serverRecordID == "srv-9")
        #expect(second.lastError.isEmpty)

        #expect(store.load().count == 1)
        #expect(store.readAudioData(for: id) == audio)
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".wav") }
        #expect(files.count == 1)

        // A late pending re-send must not downgrade a transcribed recording.
        let third = try #require(store.upsertBackup(
            id: id, audioData: audio, durationSeconds: 3, style: .professional, status: .pending, lastError: "again"
        ))
        #expect(third.status == .transcribed)
        #expect(third.lastError.isEmpty)

        #expect(store.upsertBackup(id: UUID(), audioData: Data(), durationSeconds: 1, style: .natural) == nil)
    }

    @Test("Legacy index JSON without vault fields still decodes with safe defaults")
    func legacyIndexDecodes() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let id = UUID()
        let fileName = "\(id.uuidString).wav"
        try Data(repeating: 9, count: 100).write(to: dir.appendingPathComponent(fileName))
        let legacy = """
        [{"id":"\(id.uuidString)","createdAt":700000000,"durationSeconds":4.5,"style":"message",
          "audioFormat":"wav","lastError":"Timeout","fileName":"\(fileName)","sourceWasKeyboard":true}]
        """
        try Data(legacy.utf8).write(to: dir.appendingPathComponent("pending_audio_index.json"))

        let store = PendingAudioStore(directoryURL: dir)
        let record = try #require(store.load().first)
        #expect(record.id == id)
        #expect(record.status == .pending)
        #expect(record.transcriptionText == nil)
        #expect(record.serverRecordID == nil)
        #expect(record.syncedToHostApp == false)
        #expect(record.sourceWasKeyboard)
        #expect(store.pendingRecords().count == 1)
    }

    @Test("Count cap evicts the oldest transcribed recordings before any pending one")
    func evictionPrefersTranscribed() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PendingAudioStore(directoryURL: dir, maxEntries: 3)
        let now = Date()
        func put(_ age: TimeInterval, status: SavedAudioStatus) throws -> PendingAudioRecord {
            try #require(store.upsertBackup(
                id: UUID(), createdAt: now.addingTimeInterval(-age), audioData: Data(repeating: 1, count: 50),
                durationSeconds: 1, style: .natural, status: status
            ))
        }
        let oldestPending = try put(500, status: .pending)
        let oldTranscribed = try put(400, status: .transcribed)
        let newerTranscribed = try put(300, status: .transcribed)
        #expect(store.load().count == 3)

        let incomingPending = try put(10, status: .pending)
        let ids = Set(store.load().map(\.id))
        #expect(ids == [oldestPending.id, newerTranscribed.id, incomingPending.id])
        #expect(store.audioFileURL(for: oldTranscribed.id) == nil)

        // Another one: the remaining transcribed goes, pendings stay.
        let another = try put(5, status: .pending)
        let ids2 = Set(store.load().map(\.id))
        #expect(ids2 == [oldestPending.id, incomingPending.id, another.id])

        // Only pending left: last resort evicts the oldest pending.
        let last = try put(1, status: .pending)
        let ids3 = Set(store.load().map(\.id))
        #expect(ids3 == [incomingPending.id, another.id, last.id])
    }

    @Test("Byte cap evicts transcribed first and defaults match the vault limits")
    func byteCapEviction() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PendingAudioStore(directoryURL: dir, maxEntries: 30, maxTotalBytes: 1_000)
        let now = Date()
        let pending = try #require(store.upsertBackup(
            id: UUID(), createdAt: now.addingTimeInterval(-300), audioData: Data(repeating: 1, count: 400),
            durationSeconds: 1, style: .natural, status: .pending
        ))
        let transcribed = try #require(store.upsertBackup(
            id: UUID(), createdAt: now.addingTimeInterval(-200), audioData: Data(repeating: 2, count: 400),
            durationSeconds: 1, style: .natural, status: .transcribed
        ))
        let newest = try #require(store.upsertBackup(
            id: UUID(), createdAt: now, audioData: Data(repeating: 3, count: 400),
            durationSeconds: 1, style: .natural, status: .pending
        ))
        #expect(Set(store.load().map(\.id)) == [pending.id, newest.id])
        #expect(store.audioFileURL(for: transcribed.id) == nil)
    }

    @Test("purgeExpired defaults to 7 days")
    func purgeDefaultsToSevenDays() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PendingAudioStore(directoryURL: dir)
        let now = Date()
        let fresh = try #require(store.upsertBackup(
            id: UUID(), createdAt: now.addingTimeInterval(-6 * 86_400), audioData: Data(repeating: 1, count: 10),
            durationSeconds: 1, style: .natural
        ))
        _ = try #require(store.upsertBackup(
            id: UUID(), createdAt: now.addingTimeInterval(-8 * 86_400), audioData: Data(repeating: 2, count: 10),
            durationSeconds: 1, style: .natural
        ))
        #expect(store.purgeExpired(now: now).map(\.id) == [fresh.id])
    }
}

private actor BackupRecordingHandler: FlowSessionRequestHandling {
    private(set) var received: [FlowAudioBackupPayload] = []

    func handleHealth() async -> FlowHealthResponse { FlowHealthResponse(active: true, status: .idle) }
    func handleStart(style: DictationStyle?) async -> FlowActionResponse { FlowActionResponse(ok: true) }
    func handleStop() async -> FlowActionResponse { FlowActionResponse(ok: true) }
    func handleCancel() async -> FlowActionResponse { FlowActionResponse(ok: true) }

    func handleAudioBackup(_ payload: FlowAudioBackupPayload) async -> FlowActionResponse {
        received.append(payload)
        return FlowActionResponse(ok: true)
    }
}

private actor LegacyHandler: FlowSessionRequestHandling {
    func handleHealth() async -> FlowHealthResponse { FlowHealthResponse(active: true, status: .idle) }
    func handleStart(style: DictationStyle?) async -> FlowActionResponse { FlowActionResponse(ok: true) }
    func handleStop() async -> FlowActionResponse { FlowActionResponse(ok: true) }
    func handleCancel() async -> FlowActionResponse { FlowActionResponse(ok: true) }
}

@Suite(.serialized)
struct AudioBackupBridgeTests {
    private let token = "audio-backup-test-token-0123456789"

    private func startServer(handler: any FlowSessionRequestHandling) async throws -> (FlowSessionServer, UInt16) {
        let server = FlowSessionServer(port: 0, authToken: token, handler: handler)
        try server.start()
        for _ in 0..<40 {
            if let port = server.activePort { return (server, port) }
            try await Task.sleep(for: .milliseconds(25))
        }
        server.stop()
        throw CancellationError()
    }

    private func patternedAudio(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        var state: UInt32 = 0x1234_5678
        for i in 0..<count {
            state = state &* 1_664_525 &+ 1_013_904_223
            bytes[i] = UInt8(truncatingIfNeeded: state >> 24)
        }
        return Data(bytes)
    }

    @Test("POST /audio-backup delivers a multi-chunk body byte for byte with its metadata")
    func multiChunkUploadIntegrity() async throws {
        let handler = BackupRecordingHandler()
        let (server, port) = try await startServer(handler: handler)
        defer { server.stop() }

        let audio = patternedAudio(count: 700 * 1024)
        let id = UUID()
        let text = "Café & crème = 5+5 😀 " + String(repeating: "mot ", count: 200)
        let payload = FlowAudioBackupPayload(
            id: id, audioData: audio, audioFormat: "wav", durationSeconds: 12.5, style: .professional,
            status: .transcribed, lastError: "", transcriptionText: text, serverRecordID: "srv-42"
        )

        let client = FlowSessionClient(port: port, authToken: token)
        #expect(await client.uploadAudioBackup(payload))

        let received = try #require(await handler.received.first)
        #expect(await handler.received.count == 1)
        #expect(received.audioData == audio)
        #expect(received.id == id)
        #expect(received.audioFormat == "wav")
        #expect(received.durationSeconds == 12.5)
        #expect(received.style == .professional)
        #expect(received.status == .transcribed)
        #expect(received.serverRecordID == "srv-42")
        #expect(received.transcriptionText == text)
    }

    @Test("POST /audio-backup truncates text to 4000 characters and carries pending errors")
    func textTruncationAndError() async throws {
        let handler = BackupRecordingHandler()
        let (server, port) = try await startServer(handler: handler)
        defer { server.stop() }

        var components = URLComponents(string: "http://127.0.0.1:\(port)/audio-backup")!
        components.queryItems = [
            URLQueryItem(name: "id", value: UUID().uuidString),
            URLQueryItem(name: "style", value: "message"),
            URLQueryItem(name: "error", value: "Timeout"),
            URLQueryItem(name: "text", value: String(repeating: "a", count: 6_000)),
        ]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.httpBody = Data(repeating: 5, count: 2_000)
        request.setValue(token, forHTTPHeaderField: FlowSessionServer.authHeaderName)
        let (_, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)

        let received = try #require(await handler.received.first)
        #expect(received.transcriptionText?.count == 4_000)
        #expect(received.lastError == "Timeout")
        #expect(received.status == .pending)
        #expect(received.audioFormat == "wav")
    }

    @Test("POST /audio-backup requires the token (401), rejects Origin (403) and empty bodies (400)")
    func authOriginAndEmptyBody() async throws {
        let handler = BackupRecordingHandler()
        let (server, port) = try await startServer(handler: handler)
        defer { server.stop() }

        let url = URL(string: "http://127.0.0.1:\(port)/audio-backup?id=\(UUID().uuidString)&style=natural")!
        func status(token: String?, origin: String? = nil, body: Data) async throws -> Int? {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.httpBody = body
            if let token { request.setValue(token, forHTTPHeaderField: FlowSessionServer.authHeaderName) }
            if let origin { request.setValue(origin, forHTTPHeaderField: "Origin") }
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode
        }

        let audio = patternedAudio(count: 100 * 1024)
        #expect(try await status(token: nil, body: audio) == 401)
        #expect(try await status(token: "wrong", body: audio) == 401)
        #expect(try await status(token: token, origin: "https://evil.example", body: audio) == 403)
        #expect(try await status(token: token, body: Data()) == 400)
        #expect(await handler.received.isEmpty)

        let badClient = FlowSessionClient(port: port, authToken: "wrong")
        let payload = FlowAudioBackupPayload(id: UUID(), audioData: audio, durationSeconds: 1, style: .natural)
        #expect(await badClient.uploadAudioBackup(payload) == false)
        #expect(await handler.received.isEmpty)
    }

    @Test("POST /audio-backup rejects Content-Length above 25 MB with a failure and no handler call")
    func oversizedBodyRejected() async throws {
        let handler = BackupRecordingHandler()
        let (server, port) = try await startServer(handler: handler)
        defer { server.stop() }

        let client = FlowSessionClient(port: port, authToken: token)
        let huge = FlowAudioBackupPayload(
            id: UUID(), audioData: Data(repeating: 1, count: 26 * 1024 * 1024), durationSeconds: 1, style: .natural
        )
        #expect(await client.uploadAudioBackup(huge) == false)
        #expect(await handler.received.isEmpty)
    }

    @Test("Handlers that do not implement audio backups answer Unsupported")
    func defaultHandlerIsUnsupported() async throws {
        let (server, port) = try await startServer(handler: LegacyHandler())
        defer { server.stop() }
        let client = FlowSessionClient(port: port, authToken: token)
        let payload = FlowAudioBackupPayload(id: UUID(), audioData: Data(repeating: 1, count: 10), durationSeconds: 1, style: .natural)
        #expect(await client.uploadAudioBackup(payload) == false)
        #expect(await client.checkHealth(timeout: 2) != nil)
    }
}

struct AudioVaultModelsTests {
    @Test("looksLikePromptLeak flags echoed system prompts and spares normal sentences")
    func promptLeakDetection() {
        #expect(TranscriptionClient.looksLikePromptLeak("Voice-Dictation Editor Standard Protocol"))
        #expect(TranscriptionClient.looksLikePromptLeak("Processing audio input into structured JSON."))
        #expect(TranscriptionClient.looksLikePromptLeak("structured JSON format with refined transcript text"))
        #expect(TranscriptionClient.looksLikePromptLeak("You are an elite voice-dictation editor. Return a JSON object with a single string field."))
        #expect(TranscriptionClient.looksLikePromptLeak("  VOICE   DICTATION EDITOR STANDARD PROTOCOL \n"))
        #expect(TranscriptionClient.looksLikePromptLeak("STYLE: NATURAL FLOW"))
        #expect(TranscriptionClient.looksLikePromptLeak("STYLE: QUICK MESSAGE (WHATSAPP)"))
        #expect(TranscriptionClient.looksLikePromptLeak("STYLE: PROFESSIONAL / EMAIL"))
        #expect(TranscriptionClient.looksLikePromptLeak("STYLE: VERBATIM"))
        #expect(TranscriptionClient.looksLikePromptLeak("1. SELF-CORRECTIONS (HIGHEST PRIORITY)"))
        #expect(TranscriptionClient.looksLikePromptLeak("2. FLUID WRITTEN SENTENCES (CRITICAL)"))
        #expect(TranscriptionClient.looksLikePromptLeak("ORTHOGRAPHY & TYPOGRAPHY (STRICT)"))
        #expect(TranscriptionClient.looksLikePromptLeak("BILINGUAL FR/EN (STRICT)"))
        #expect(TranscriptionClient.looksLikePromptLeak("OUTPUT (STRICT JSON)"))
        #expect(TranscriptionClient.looksLikePromptLeak("EXECUTIVE-READY WRITTEN PROSE"))
        #expect(TranscriptionClient.looksLikePromptLeak("ADDITIONAL USER INSTRUCTIONS: tutoyer"))
        #expect(TranscriptionClient.looksLikePromptLeak("MOROCCAN DARIJA (STRICT)"))
        #expect(TranscriptionClient.looksLikePromptLeak("Transcribe and clean this audio dictation into JSON."))
        #expect(TranscriptionClient.looksLikePromptLeak("Turn the spoken audio into clean, ready-to-send written text."))
        #expect(TranscriptionClient.looksLikePromptLeak("CUSTOM DICTIONARY (use exact spelling/casing): TalkFlow"))
        #expect(TranscriptionClient.looksLikePromptLeak("CUSTOM DICTIONARY (exact spelling/casing): TalkFlow"))
        #expect(TranscriptionClient.looksLikePromptLeak("VOICE SNIPPETS (replace trigger phrases)"))
        #expect(TranscriptionClient.looksLikePromptLeak("Je viens de retester le téléchargement : ça prend environ une minute."))
        #expect(TranscriptionClient.looksLikePromptLeak("mardi 19h... plutôt lundi"))
        #expect(TranscriptionClient.looksLikePromptLeak("send it to John, actually Sarah"))
        #expect(TranscriptionClient.looksLikePromptLeak("bghit nmchi 3lach"))

        #expect(!TranscriptionClient.looksLikePromptLeak(""))
        #expect(!TranscriptionClient.looksLikePromptLeak("refined transcript text"))
        #expect(!TranscriptionClient.looksLikePromptLeak("Rendez-vous lundi à 19h devant le cinéma."))
        #expect(!TranscriptionClient.looksLikePromptLeak("On se voit mardi 19h devant le resto."))
        #expect(!TranscriptionClient.looksLikePromptLeak("Je dois éditer le protocole standard demain matin."))
        #expect(!TranscriptionClient.looksLikePromptLeak("Can you send me the JSON object with the audio input tomorrow?"))
        #expect(!TranscriptionClient.looksLikePromptLeak("The editor said the dictation went fine, thanks."))
    }

    @Test("ServerHistoryItem decodes has_audio when present and defaults to false when absent")
    func historyItemHasAudio() throws {
        func json(_ extra: String) -> Data {
            Data("""
            {"id":"abc","text":"Bonjour","model":"m","duration_seconds":2.5,"created_at":"2026-12-01T10:00:00Z"\(extra)}
            """.utf8)
        }
        let with = try JSONDecoder().decode(ServerHistoryItem.self, from: json(",\"has_audio\":true"))
        #expect(with.hasAudio)
        let without = try JSONDecoder().decode(ServerHistoryItem.self, from: json(""))
        #expect(!without.hasAudio)
        #expect(ServerHistoryMapper.transcriptionRecord(from: with)?.hasAudio == true)
        #expect(ServerHistoryMapper.transcriptionRecord(from: without)?.hasAudio == false)
    }

    @Test("TranscriptionRecord decodes legacy JSON without hasAudio")
    func transcriptionRecordLegacy() throws {
        let id = UUID()
        let legacy = Data("""
        {"id":"\(id.uuidString)","createdAt":700000000,"text":"Salut","durationSeconds":1,"provider":"talkflowServer","model":"m"}
        """.utf8)
        let record = try JSONDecoder().decode(TranscriptionRecord.self, from: legacy)
        #expect(!record.hasAudio)
        var withAudio = record
        withAudio.hasAudio = true
        let roundTripped = try JSONDecoder().decode(TranscriptionRecord.self, from: JSONEncoder().encode(withAudio))
        #expect(roundTripped.hasAudio)
    }

    @Test("ServerAudioBackup decodes snake_case JSON with parsed date and style")
    func audioBackupDecoding() throws {
        let data = Data("""
        {"id":"b1","created_at":"2026-12-01T10:00:00.250Z","duration_seconds":8.25,"style":"professional",
         "device":"iphone","audio_format":"m4a","last_error":"Timeout"}
        """.utf8)
        let backup = try JSONDecoder().decode(ServerAudioBackup.self, from: data)
        #expect(backup.id == "b1")
        #expect(backup.durationSeconds == 8.25)
        #expect(backup.device == "iphone")
        #expect(backup.audioFormat == "m4a")
        #expect(backup.lastError == "Timeout")
        #expect(backup.parsedStyle == .professional)
        #expect(ServerHistoryMapper.parseCreatedAt(backup.createdAt) == backup.parsedCreatedAt)

        let minimal = try JSONDecoder().decode(ServerAudioBackup.self, from: Data(#"{"id":"b2"}"#.utf8))
        #expect(minimal.parsedStyle == .natural)
        #expect(minimal.audioFormat == "wav")
    }
}
