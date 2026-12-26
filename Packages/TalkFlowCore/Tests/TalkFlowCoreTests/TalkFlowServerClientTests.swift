import Foundation
import Testing
@testable import TalkFlowCore

private final class ServerMockURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    static func setHandler(_ newHandler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) {
        lock.lock()
        defer { lock.unlock() }
        handler = newHandler
    }

    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        handler = nil
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let currentHandler = Self.handler
        Self.lock.unlock()
        guard let currentHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try currentHandler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite(.serialized)
struct TalkFlowServerClientTests {
    private let base = "https://talk.test.example.com"

    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ServerMockURLProtocol.self]
        return URLSession(configuration: config)
    }

    private func requestBodyData(from request: URLRequest) -> Data? {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: bufferSize)
            if read > 0 {
                data.append(buffer, count: read)
            } else {
                break
            }
        }
        return data
    }

    @Test("Login decodes access token and user")
    func loginDecode() async throws {
        defer { ServerMockURLProtocol.reset() }
        let json = """
        {"access_token":"tok_abc","expires_at":"2099-01-01T00:00:00Z","user":{"id":"u1","email":"a@b.c","display_name":"Y","created_at":"2020-01-01","is_admin":false},"profile":{}}
        """
        ServerMockURLProtocol.setHandler { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.path == "/v1/auth/login")
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data(json.utf8))
        }

        let client = TalkFlowServerClient(session: makeSession())
        let session = try await client.login(
            baseURL: base,
            email: "a@b.c",
            password: "secret",
            deviceName: "iPhone Test"
        )
        #expect(session.accessToken == "tok_abc")
        #expect(session.user.email == "a@b.c")
        #expect(session.user.isAdmin == false)
    }

    @Test("Transcribe multipart includes audio, system_prompt and Bearer")
    func transcribeMultipart() async throws {
        defer { ServerMockURLProtocol.reset() }
        let audio = Data([0x52, 0x49, 0x46, 0x46, 0x01, 0x02])
        let prompt = "SYSTEM_PROMPT_MARKER"
        ServerMockURLProtocol.setHandler { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer session_token")
            #expect(request.httpMethod == "POST")
            let body = try #require(requestBodyData(from: request))
            let bodyText = String(decoding: body, as: UTF8.self)
            #expect(bodyText.contains("name=\"audio\""))
            #expect(bodyText.contains("dictation.wav"))
            #expect(bodyText.contains("name=\"system_prompt\""))
            #expect(bodyText.contains(prompt))
            #expect(body.contains(audio))
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"text":"Bonjour le monde"}"#.utf8))
        }

        let client = TalkFlowServerClient(session: makeSession())
        let text = try await client.transcribe(
            baseURL: base,
            token: "session_token",
            audioData: audio,
            model: "gemini-3.8-flash",
            style: .natural,
            systemPrompt: prompt,
            device: "keyboard",
            durationSeconds: 3.5
        )
        #expect(text.text == "Bonjour le monde")
        #expect(text.id == nil)
    }

    @Test("List models decodes catalog and default id")
    func listModelsDecode() async throws {
        defer { ServerMockURLProtocol.reset() }
        let json = """
        {"default":"gemini-3.8-flash","models":[{"id":"gemini-3.8-flash","label":"Gemini 3.8 Flash","provider":"gemini","description":"Rapide","speed":"rapide","cost_per_min_cents":0.26}]}
        """
        ServerMockURLProtocol.setHandler { request in
            #expect(request.httpMethod == "GET")
            #expect(request.url?.path == "/v1/models")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer session_token")
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(json.utf8))
        }

        let client = TalkFlowServerClient(session: makeSession())
        let catalog = try await client.listModels(baseURL: base, token: "session_token")
        #expect(catalog.defaultModelID == "gemini-3.8-flash")
        #expect(catalog.models.count == 1)
        #expect(catalog.models[0].label == "Gemini 3.8 Flash")
        #expect(catalog.models[0].costPerMinCents == 0.26)
    }

    @Test("Transcribe multipart includes model field")
    func transcribeIncludesModelField() async throws {
        defer { ServerMockURLProtocol.reset() }
        let audio = Data([0x01])
        ServerMockURLProtocol.setHandler { request in
            let body = try #require(requestBodyData(from: request))
            let bodyText = String(decoding: body, as: UTF8.self)
            #expect(bodyText.contains("name=\"model\""))
            #expect(bodyText.contains("gemini-3.6-flash"))
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"text":"ok"}"#.utf8))
        }

        let client = TalkFlowServerClient(session: makeSession())
        let text = try await client.transcribe(
            baseURL: base,
            token: "session_token",
            audioData: audio,
            model: "gemini-3.6-flash",
            style: .natural,
            systemPrompt: "p",
            device: "iphone",
            durationSeconds: 1
        )
        #expect(text.text == "ok")
    }

    @Test("Profile PUT sends model json body")
    func updateProfileModelBody() async throws {
        defer { ServerMockURLProtocol.reset() }
        ServerMockURLProtocol.setHandler { request in
            #expect(request.httpMethod == "PUT")
            #expect(request.url?.path == "/v1/profile")
            let body = try #require(requestBodyData(from: request))
            let json = try JSONSerialization.jsonObject(with: body) as? [String: Any]
            #expect(json?["model"] as? String == "gemini-3.8-flash")
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"model":"gemini-3.8-flash"}"#.utf8))
        }

        let client = TalkFlowServerClient(session: makeSession())
        let profile = try await client.updateProfileModel(
            baseURL: base,
            token: "session_token",
            model: "gemini-3.8-flash"
        )
        #expect(profile.model == "gemini-3.8-flash")
    }

    @Test("401 maps to sessionExpired")
    func unauthorizedMapsSessionExpired() async {
        defer { ServerMockURLProtocol.reset() }
        ServerMockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"detail":"Token invalide"}"#.utf8))
        }
        let client = TalkFlowServerClient(session: makeSession())
        await #expect(throws: TranscriptionError.sessionExpired(.talkflowServer)) {
            _ = try await client.fetchMe(baseURL: base, token: "bad")
        }
    }

    @Test("List history decodes items envelope")
    func listHistoryDecode() async throws {
        defer { ServerMockURLProtocol.reset() }
        let rowID = UUID().uuidString
        let json = """
        {"items":[{"id":"\(rowID)","text":"Salut","style":"professional","provider":"talkflowServer","model":"gemini-3.8-flash","device":"keyboard","duration_seconds":3.2,"word_count":1,"latency_ms":90,"created_at":"2026-12-16T12:00:00.000001Z"}],"total":1,"limit":200,"offset":0}
        """
        ServerMockURLProtocol.setHandler { request in
            #expect(request.httpMethod == "GET")
            #expect(request.url?.path == "/v1/history")
            #expect(request.url?.query?.contains("limit=200") == true)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(json.utf8))
        }

        let client = TalkFlowServerClient(session: makeSession())
        let list = try await client.listHistory(baseURL: base, token: "tok", limit: 200)
        #expect(list.total == 1)
        #expect(list.items[0].id == rowID)
        let record = ServerHistoryMapper.transcriptionRecord(from: list.items[0])
        #expect(record?.style == .professional)
    }

    @Test("Transcribe sends app field only when provided, capped at 128 chars")
    func transcribeAppField() async throws {
        defer { ServerMockURLProtocol.reset() }
        let longName = String(repeating: "A", count: 300)
        var bodies: [String] = []
        ServerMockURLProtocol.setHandler { request in
            let body = try #require(requestBodyData(from: request))
            bodies.append(String(decoding: body, as: UTF8.self))
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"text":"ok"}"#.utf8))
        }
        let client = TalkFlowServerClient(session: makeSession())
        for app in [nil, longName] as [String?] {
            _ = try await client.transcribe(
                baseURL: base,
                token: "tok",
                audioData: Data([1, 2, 3]),
                model: "m",
                style: .natural,
                systemPrompt: "p",
                device: "macos",
                durationSeconds: 1,
                app: app
            )
        }
        #expect(bodies[0].contains("name=\"device\"\r\n\r\nmacos"))
        #expect(!bodies[0].contains("name=\"app\""))
        #expect(bodies[1].contains("name=\"app\"\r\n\r\n\(String(repeating: "A", count: 128))\r\n"))
        #expect(!bodies[1].contains(String(repeating: "A", count: 129)))
    }

    @Test("Fetch stats sends tz/days and decodes the full payload")
    func fetchStatsDecode() async throws {
        defer { ServerMockURLProtocol.reset() }
        let json = """
        {"total_dictations":2,"total_words":10,"total_audio_seconds":6.0,"avg_wpm":100.0,"time_saved_seconds":9.0,"typing_wpm_baseline":40,"words_today":5,"words_this_week":10,"current_streak_days":2,"longest_streak_days":2,"avg_latency_ms":800,"tokens":{"input":100,"output":20,"total":120},"estimated_cost_usd":0.0026,"by_device":[{"key":"iphone","dictations":1,"words":5}],"by_model":[{"key":"gemini-3.8-flash","dictations":2,"words":10}],"by_style":[{"key":"natural","dictations":2,"words":10}],"by_app":[{"key":"Slack","dictations":1,"words":5}],"daily":[{"date":"2026-12-14","dictations":0,"words":0,"audio_seconds":0.0},{"date":"2026-12-15","dictations":2,"words":10,"audio_seconds":6.0}]}
        """
        ServerMockURLProtocol.setHandler { request in
            #expect(request.httpMethod == "GET")
            #expect(request.url?.path == "/v1/stats")
            let query = request.url?.query ?? ""
            #expect(query.contains("tz=Europe/Paris") || query.contains("tz=Europe%2FParis"))
            #expect(query.contains("days=30"))
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(json.utf8))
        }
        let client = TalkFlowServerClient(session: makeSession())
        let stats = try await client.fetchStats(
            baseURL: base,
            token: "tok",
            timeZone: TimeZone(identifier: "Europe/Paris")!,
            days: 30
        )
        #expect(stats.totalDictations == 2)
        #expect(stats.totalWords == 10)
        #expect(stats.avgWPM == 100)
        #expect(stats.timeSavedSeconds == 9)
        #expect(stats.wordsToday == 5)
        #expect(stats.currentStreakDays == 2)
        #expect(stats.avgLatencyMs == 800)
        #expect(stats.tokens == ServerStatsTokens(input: 100, output: 20, total: 120))
        #expect(stats.estimatedCostUSD == 0.0026)
        #expect(stats.byApp.first?.key == "Slack")
        #expect(stats.byDevice.first?.words == 5)
        #expect(stats.daily.count == 2)
        #expect(stats.daily[1].audioSeconds == 6)
        #expect(stats.daily[1].day(in: TimeZone(identifier: "Europe/Paris")!) != nil)
    }

    @Test("Delete history item uses DELETE path")
    func deleteHistoryItemRequest() async throws {
        defer { ServerMockURLProtocol.reset() }
        let targetID = UUID().uuidString
        ServerMockURLProtocol.setHandler { request in
            #expect(request.httpMethod == "DELETE")
            #expect(request.url?.path == "/v1/history/\(targetID)")
            let response = HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }
        let client = TalkFlowServerClient(session: makeSession())
        try await client.deleteHistoryItem(baseURL: base, token: "tok", id: targetID)
    }

    @Test("Transcribe surfaces the created history record id")
    func transcribeReturnsRecordID() async throws {
        defer { ServerMockURLProtocol.reset() }
        ServerMockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"text":"Salut","id":"0f8c9a2e-1111-4222-8333-444455556666"}"#.utf8))
        }
        let client = TalkFlowServerClient(session: makeSession())
        let result = try await client.transcribe(
            baseURL: base, token: "tok", audioData: Data([1]), model: "m",
            style: .natural, systemPrompt: "p", device: "iphone", durationSeconds: 1
        )
        #expect(result == ServerTranscriptionResult(text: "Salut", id: "0f8c9a2e-1111-4222-8333-444455556666"))
    }

    @Test("Transcribe maps HTTP 413 to audioTooLarge")
    func transcribe413() async throws {
        defer { ServerMockURLProtocol.reset() }
        ServerMockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 413, httpVersion: nil, headerFields: nil)!
            return (response, Data("Request Entity Too Large".utf8))
        }
        let client = TalkFlowServerClient(session: makeSession())
        do {
            _ = try await client.transcribe(
                baseURL: base, token: "tok", audioData: Data([1]), model: "m",
                style: .natural, systemPrompt: "p", device: "iphone", durationSeconds: 1
            )
            Issue.record("expected error")
        } catch let error as TranscriptionError {
            guard case .audioTooLarge = error else {
                Issue.record("unexpected \(error)")
                return
            }
        }
    }

    @Test("Login 401 means wrong credentials, other 401 means session expired")
    func login401Mapping() async throws {
        defer { ServerMockURLProtocol.reset() }
        ServerMockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"detail":"Invalid credentials"}"#.utf8))
        }
        let client = TalkFlowServerClient(session: makeSession())
        await #expect(throws: TranscriptionError.invalidCredentials) {
            _ = try await client.login(baseURL: base, email: "a@b.c", password: "x", deviceName: "iPhone")
        }
        #expect(TranscriptionError.invalidCredentials.errorDescription == "Email ou mot de passe incorrect.")
        await #expect(throws: TranscriptionError.sessionExpired(.talkflowServer)) {
            _ = try await client.fetchMe(baseURL: base, token: "tok")
        }
    }

    @Test("FastAPI 422 detail arrays become a readable message")
    func validationErrorMessage() {
        let body = Data(#"{"detail":[{"loc":["body","new_password"],"msg":"String should have at least 10 characters","type":"string_too_short"},{"loc":["body",0],"msg":"Field required"}]}"#.utf8)
        let message = TalkFlowServerClient.extractAPIErrorMessage(from: body)
        #expect(message == "new_password : String should have at least 10 characters ; Field required")
        let error = TalkFlowServerClient.mapServerHTTPError(statusCode: 422, data: body, path: "/v1/auth/change-password")
        #expect(error == .serverError(statusCode: 422, message: message))
        #expect(TalkFlowServerClient.mapServerHTTPError(statusCode: 413, data: Data(), path: "/v1/transcribe") == .audioTooLarge(sizeMB: 0, maxMB: 50))
    }

    @Test("Admin patch decodes temporary_password and percent-encodes the user id")
    func adminPatchDecode() async throws {
        defer { ServerMockURLProtocol.reset() }
        let json = """
        {"user":{"id":"u 2/x","email":"t@t.c","display_name":"T","is_admin":false,"disabled":false,"created_at":"2020-01-01","total_dictations":3},"temporary_password":"Reset-Pass-123"}
        """
        ServerMockURLProtocol.setHandler { request in
            #expect(request.httpMethod == "PATCH")
            let raw = request.url?.absoluteString ?? ""
            #expect(raw.hasSuffix("/v1/admin/users/u%202%2Fx"))
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(json.utf8))
        }
        let client = TalkFlowServerClient(session: makeSession())
        let patched = try await client.patchAdminUser(baseURL: base, token: "tok", userID: "u 2/x", resetPassword: true)
        #expect(patched.temporaryPassword == "Reset-Pass-123")
        #expect(patched.user.totalDictations == 3)
    }

    @Test("Admin create user decodes temporary password")
    func adminCreateDecode() async throws {
        defer { ServerMockURLProtocol.reset() }
        let json = """
        {"user":{"id":"u2","email":"t@t.c","display_name":"Testeur","created_at":"2020-01-01","is_admin":false},"temporary_password":"TempPass-12345678"}
        """
        ServerMockURLProtocol.setHandler { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.path == "/v1/admin/users")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer admin_tok")
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(json.utf8))
        }

        let client = TalkFlowServerClient(session: makeSession())
        let created = try await client.createAdminUser(
            baseURL: base,
            token: "admin_tok",
            email: "t@t.c",
            displayName: "Testeur"
        )
        #expect(created.temporaryPassword == "TempPass-12345678")
        #expect(created.user.email == "t@t.c")
    }

    @Test("Transcribe uses audioFormat for the multipart filename and Content-Type")
    func transcribeAudioFormat() async throws {
        defer { ServerMockURLProtocol.reset() }
        let recorder = RequestRecorder()
        ServerMockURLProtocol.setHandler { request in
            recorder.record(request, body: requestBodyData(from: request))
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"text":"Salut"}"#.utf8))
        }

        let client = TalkFlowServerClient(session: makeSession())
        _ = try await client.transcribe(
            baseURL: base,
            token: "tok",
            audioData: Data([0x00, 0x01]),
            model: "gemini-3.8-flash",
            style: .natural,
            systemPrompt: "P",
            device: "iphone",
            durationSeconds: 1,
            audioFormat: "M4A"
        )
        _ = try await client.transcribe(
            baseURL: base,
            token: "tok",
            audioData: Data([0x00, 0x01]),
            model: "gemini-3.8-flash",
            style: .natural,
            systemPrompt: "P",
            device: "iphone",
            durationSeconds: 1
        )

        let bodies = recorder.bodies.map { String(decoding: $0, as: UTF8.self) }
        try #require(bodies.count == 2)
        #expect(bodies[0].contains("filename=\"dictation.m4a\""))
        #expect(bodies[0].contains("Content-Type: audio/mp4"))
        #expect(!bodies[0].contains("audio/wav"))
        #expect(bodies[1].contains("filename=\"dictation.wav\""))
        #expect(bodies[1].contains("Content-Type: audio/wav"))
    }

    @Test("TranscriptionClient forwards audioFormat to the TalkFlow server")
    func transcriptionClientForwardsAudioFormat() async throws {
        defer { ServerMockURLProtocol.reset() }
        let recorder = RequestRecorder()
        ServerMockURLProtocol.setHandler { request in
            recorder.record(request, body: requestBodyData(from: request))
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"text":"Salut"}"#.utf8))
        }

        let client = TranscriptionClient(session: makeSession())
        _ = try await client.transcribe(
            audioData: Data([0x00, 0x01]),
            audioFormat: "m4a",
            provider: .talkflowServer,
            model: "gemini-3.8-flash",
            apiKey: "tok",
            systemPrompt: "P",
            baseURL: base
        )
        let body = String(decoding: try #require(recorder.bodies.first), as: UTF8.self)
        #expect(body.contains("filename=\"dictation.m4a\""))
        #expect(body.contains("Content-Type: audio/mp4"))
    }

    @Test("listMeetings sends updated_since only when provided")
    func listMeetingsUpdatedSince() async throws {
        defer { ServerMockURLProtocol.reset() }
        let recorder = RequestRecorder()
        ServerMockURLProtocol.setHandler { request in
            recorder.record(request, body: nil)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"items":[],"total":0}"#.utf8))
        }

        let client = TalkFlowServerClient(session: makeSession())
        let since = Date(timeIntervalSince1970: 1_797_000_000.25)
        _ = try await client.listMeetings(baseURL: base, token: "tok", updatedSince: since)
        _ = try await client.listMeetings(baseURL: base, token: "tok")

        let urls = recorder.urls
        try #require(urls.count == 2)
        let items = URLComponents(url: urls[0], resolvingAgainstBaseURL: false)?.queryItems ?? []
        let value = try #require(items.first(where: { $0.name == "updated_since" })?.value)
        #expect(value == "2026-12-11T14:40:00.250Z")
        #expect(ServerHistoryMapper.parseCreatedAt(value) == since)
        #expect(urls[1].query?.contains("updated_since") == false)
    }

    @Test("listHistory sends since only when provided")
    func listHistorySince() async throws {
        defer { ServerMockURLProtocol.reset() }
        let recorder = RequestRecorder()
        ServerMockURLProtocol.setHandler { request in
            recorder.record(request, body: nil)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"items":[],"total":0,"limit":200,"offset":0}"#.utf8))
        }

        let client = TalkFlowServerClient(session: makeSession())
        _ = try await client.listHistory(baseURL: base, token: "tok", since: "2026-12-18T10:00:00Z")
        _ = try await client.listHistory(baseURL: base, token: "tok", since: "  ")

        let urls = recorder.urls
        try #require(urls.count == 2)
        let items = URLComponents(url: urls[0], resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.first(where: { $0.name == "since" })?.value == "2026-12-18T10:00:00Z")
        #expect(urls[1].query?.contains("since") == false)
    }

    @Test("warmUpConnection issues a short GET /health and swallows errors")
    func warmUpConnection() async throws {
        defer { ServerMockURLProtocol.reset() }
        let recorder = RequestRecorder()
        ServerMockURLProtocol.setHandler { request in
            recorder.record(request, body: nil)
            throw URLError(.cannotConnectToHost)
        }

        let client = TalkFlowServerClient(session: makeSession())
        await client.warmUpConnection(baseURL: base)
        await client.warmUpConnection(baseURL: "not a url")

        let requests = recorder.requests
        try #require(requests.count == 1)
        #expect(requests[0].httpMethod == "GET")
        #expect(requests[0].url?.path == "/health")
        #expect(requests[0].timeoutInterval == 5)
    }

    @Test("updateProfile sends style, dictionary, snippets (without id), instructions and decodes ServerUserProfile.snippets")
    func updateProfileFullPayloadAndSnippetsDecoding() async throws {
        defer { ServerMockURLProtocol.reset() }
        let recorder = RequestRecorder()
        let responsePayload = """
        {
          "style": "professional",
          "model": "gemini-3.8-flash",
          "custom_dictionary": ["TalkFlow", "SideStore"],
          "snippets": [{"trigger": "mon mail", "expansion": "youssef@example.com"}],
          "custom_instructions": "Toujours tutoyer."
        }
        """
        ServerMockURLProtocol.setHandler { request in
            recorder.record(request, body: requestBodyData(from: request))
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(responsePayload.utf8))
        }

        let client = TalkFlowServerClient(session: makeSession())
        let localID = UUID()
        let updated = try await client.updateProfile(
            baseURL: base,
            token: "tok_profile",
            style: .professional,
            model: "gemini-3.8-flash",
            customDictionary: ["TalkFlow", "SideStore"],
            snippets: [VoiceSnippet(id: localID, trigger: "mon mail", expansion: "youssef@example.com")],
            customInstructions: "Toujours tutoyer."
        )

        #expect(updated.style == .professional)
        #expect(updated.model == "gemini-3.8-flash")
        #expect(updated.customDictionary == ["TalkFlow", "SideStore"])
        #expect(updated.customInstructions == "Toujours tutoyer.")
        #expect(updated.snippets?.count == 1)
        #expect(updated.snippets?.first?.trigger == "mon mail")
        #expect(updated.snippets?.first?.expansion == "youssef@example.com")

        let req = try #require(recorder.requests.first)
        #expect(req.httpMethod == "PUT")
        #expect(req.url?.path == "/v1/profile")
        let sentBody = try #require(recorder.bodies.first)
        let sentJSON = try #require(JSONSerialization.jsonObject(with: sentBody) as? [String: Any])
        #expect(sentJSON["style"] as? String == "professional")
        #expect(sentJSON["model"] as? String == "gemini-3.8-flash")
        #expect(sentJSON["custom_dictionary"] as? [String] == ["TalkFlow", "SideStore"])
        #expect(sentJSON["custom_instructions"] as? String == "Toujours tutoyer.")
        let sentSnippets = try #require(sentJSON["snippets"] as? [[String: Any]])
        #expect(sentSnippets.count == 1)
        #expect(sentSnippets[0]["trigger"] as? String == "mon mail")
        #expect(sentSnippets[0]["expansion"] as? String == "youssef@example.com")
        #expect(sentSnippets[0]["id"] == nil)

        // Backward-compatible decoding when snippets is absent + VoiceSnippet preserves explicit UUID when present
        let legacyProfile = try JSONDecoder().decode(ServerUserProfile.self, from: Data(#"{"model":"gemini-3.8-flash"}"#.utf8))
        #expect(legacyProfile.snippets == nil)
        let roundTrippedSnippet = try JSONDecoder().decode(
            VoiceSnippet.self,
            from: try JSONEncoder().encode(VoiceSnippet(id: localID, trigger: "t", expansion: "e"))
        )
        #expect(roundTrippedSnippet.id == localID)
    }

    @Test("transcribeMeetingChunk caps request timeout at 205s under Caddy read_timeout")
    func transcribeMeetingChunkCapsTimeoutAt205() async throws {
        defer { ServerMockURLProtocol.reset() }
        let recorder = RequestRecorder()
        ServerMockURLProtocol.setHandler { request in
            recorder.record(request, body: nil)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let payload = #"{"segments":[{"start_seconds":0.0,"end_seconds":2.0,"speaker":"A","text":"Bonjour"}]}"#
            return (response, Data(payload.utf8))
        }

        let chunk = MeetingAudioChunk(
            data: Data([0x01, 0x02]),
            audioFormat: "m4a",
            offsetSeconds: 0,
            durationSeconds: 10,
            chunkIndex: 0,
            totalChunks: 1
        )

        let highTimeoutClient = TalkFlowServerClient(session: makeSession(), timeoutSeconds: 240)
        _ = try await highTimeoutClient.transcribeMeetingChunk(
            baseURL: base,
            token: "tok",
            chunk: chunk,
            participants: [],
            meetingContext: "",
            previousContext: "",
            model: "gemini-3.8-flash"
        )

        let defaultTimeoutClient = TalkFlowServerClient(session: makeSession(), timeoutSeconds: 90)
        _ = try await defaultTimeoutClient.transcribeMeetingChunk(
            baseURL: base,
            token: "tok",
            chunk: chunk,
            participants: [],
            meetingContext: "",
            previousContext: "",
            model: "gemini-3.8-flash"
        )

        try #require(recorder.requests.count == 2)
        #expect(recorder.requests[0].timeoutInterval == 205)
        #expect(recorder.requests[1].timeoutInterval == 180)
    }
}

private final class RequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storedRequests: [URLRequest] = []
    private var storedBodies: [Data] = []

    func record(_ request: URLRequest, body: Data?) {
        lock.lock()
        defer { lock.unlock() }
        storedRequests.append(request)
        if let body { storedBodies.append(body) }
    }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return storedRequests
    }

    var urls: [URL] { requests.compactMap(\.url) }

    var bodies: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return storedBodies
    }
}