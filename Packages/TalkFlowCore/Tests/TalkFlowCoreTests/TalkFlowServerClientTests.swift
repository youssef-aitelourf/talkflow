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
        #expect(text == "Bonjour le monde")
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
        #expect(text == "ok")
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
}