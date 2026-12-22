import Foundation
import Testing
@testable import TalkFlowCore

// Test campaign additions — TalkFlowServerClient error mapping (401/413/422/5xx), URL security and M4A multipart framing.

private final class CampaignMockURLProtocol: URLProtocol, @unchecked Sendable {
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
struct ServerClientErrorCampaignTests {
    private let base = "https://talk.test.example.com"

    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CampaignMockURLProtocol.self]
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

    @Test("Static HTTP error mapping covers 401, 403, 409, 410, 413, 422, 429 and 5xx")
    func staticErrorMapping() {
        let unauthorized = TalkFlowServerClient.mapServerHTTPError(
            statusCode: 401,
            data: Data(#"{"detail":"Token invalide"}"#.utf8),
            path: "/v1/auth/me"
        )
        #expect(unauthorized == .sessionExpired(.talkflowServer))
        #expect(
            TalkFlowServerClient.mapServerHTTPError(statusCode: 401, data: Data(), path: "/v1/auth/login")
                == .invalidCredentials
        )
        #expect(
            TalkFlowServerClient.mapServerHTTPError(statusCode: 413, data: Data(), path: "/v1/transcribe")
                == .audioTooLarge(sizeMB: 0, maxMB: 50)
        )
        #expect(
            TalkFlowServerClient.mapServerHTTPError(
                statusCode: 429,
                data: Data(#"{"detail":"slow down"}"#.utf8),
                path: "/v1/history"
            ) == .serverError(statusCode: 429, message: "slow down")
        )
        #expect(
            TalkFlowServerClient.mapServerHTTPError(statusCode: 429, data: Data(), path: "/v1/history")
                == .quotaExceeded(.talkflowServer)
        )
        #expect(
            TalkFlowServerClient.mapServerHTTPError(
                statusCode: 403,
                data: Data(#"{"detail":"Admin requis"}"#.utf8),
                path: "/v1/admin/users"
            ) == .serverError(statusCode: 403, message: "Admin requis")
        )
        #expect(
            TalkFlowServerClient.mapServerHTTPError(statusCode: 403, data: Data(), path: "/v1/admin/users")
                == .serverError(statusCode: 403, message: "Accès refusé.")
        )
        #expect(
            TalkFlowServerClient.mapServerHTTPError(statusCode: 409, data: Data(), path: "/v1/meetings/x")
                == .serverError(statusCode: 409, message: "Conflit de version avec le serveur.")
        )
        #expect(
            TalkFlowServerClient.mapServerHTTPError(
                statusCode: 410,
                data: Data(#"{"detail":"supprimée"}"#.utf8),
                path: "/v1/meetings/x"
            ) == .serverError(statusCode: 410, message: "supprimée")
        )
        #expect(
            TalkFlowServerClient.mapServerHTTPError(statusCode: 410, data: Data(), path: "/v1/meetings/x")
                == .serverError(statusCode: 410, message: "Cette réunion a été supprimée sur le serveur.")
        )
        #expect(
            TalkFlowServerClient.mapServerHTTPError(
                statusCode: 503,
                data: Data(#"{"detail":"Service indisponible"}"#.utf8),
                path: "/v1/stats"
            ) == .serverError(statusCode: 503, message: "Service indisponible")
        )
        #expect(
            TalkFlowServerClient.mapServerHTTPError(statusCode: 500, data: Data(), path: "/v1/stats")
                == .serverError(statusCode: 500, message: "")
        )
    }

    @Test("FastAPI validation and API error bodies become readable messages and binary bodies stay empty")
    func errorMessageExtraction() {
        let detail = Data(#"{"detail":"Email ou mot de passe incorrect"}"#.utf8)
        #expect(TalkFlowServerClient.extractAPIErrorMessage(from: detail) == "Email ou mot de passe incorrect")

        let validation = Data(#"{"detail":[{"loc":["body","email"],"msg":"  invalid email  "},{"loc":["body"],"msg":"Field required"},{"loc":["body",0],"msg":"   "}]}"#.utf8)
        #expect(TalkFlowServerClient.extractAPIErrorMessage(from: validation) == "email : invalid email ; Field required")

        let openRouter = Data(#"{"error":{"message":"Quota exceeded"}}"#.utf8)
        #expect(TalkFlowServerClient.extractAPIErrorMessage(from: openRouter) == "Quota exceeded")

        let plain = Data(String(repeating: "x", count: 500).utf8)
        let truncated = TalkFlowServerClient.extractAPIErrorMessage(from: plain)
        #expect(truncated.count == 400)
        #expect(TalkFlowServerClient.extractAPIErrorMessage(from: Data("  \n ".utf8)) == "")
        #expect(TalkFlowServerClient.extractAPIErrorMessage(from: Data([0xFF, 0xFE, 0xFD])) == "")

        let validationError = TalkFlowServerClient.mapServerHTTPError(statusCode: 422, data: validation, path: "/v1/profile")
        #expect(validationError == .serverError(statusCode: 422, message: "email : invalid email ; Field required"))
    }

    @Test("endpointURL enforces HTTPS except loopback and trims trailing slashes")
    func endpointURLSecurity() throws {
        let https = try TalkFlowServerClient.endpointURL(baseURL: "  https://talk.test.example.com///  ", path: "/v1/history")
        #expect(https.absoluteString == "https://talk.test.example.com/v1/history")

        let loopback4 = try TalkFlowServerClient.endpointURL(baseURL: "http://127.0.0.1:8080", path: "/health")
        #expect(loopback4.absoluteString == "http://127.0.0.1:8080/health")
        let loopbackName = try TalkFlowServerClient.endpointURL(baseURL: "http://localhost:3000/", path: "/health")
        #expect(loopbackName.absoluteString == "http://localhost:3000/health")
        let uppercaseScheme = try TalkFlowServerClient.endpointURL(baseURL: "HTTPS://talk.test.example.com", path: "/health")
        #expect(uppercaseScheme.scheme?.lowercased() == "https")

        for badBase in ["http://talk.test.example.com", "ftp://talk.test.example.com", "   ", "https://", "not a url", "http://127.0.0.1.evil.com"] {
            #expect(throws: TranscriptionError.self, "Expected rejection for \(badBase)") {
                _ = try TalkFlowServerClient.endpointURL(baseURL: badBase, path: "/health")
            }
        }
    }

    @Test("Login 401 maps to invalidCredentials while authenticated 401 maps to sessionExpired")
    func loginVsSessionExpiredAsync() async {
        defer { CampaignMockURLProtocol.reset() }
        CampaignMockURLProtocol.setHandler { request in
            if request.url?.path == "/v1/auth/login" {
                #expect(request.httpMethod == "POST")
                let body = try #require(requestBodyData(from: request))
                let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                #expect(json["email"] as? String == "user@example.com")
                #expect(json["password"] as? String == "secret")
            } else {
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer trimmed-token")
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"detail":"nope"}"#.utf8))
        }
        let client = TalkFlowServerClient(session: makeSession())
        await #expect(throws: TranscriptionError.invalidCredentials) {
            _ = try await client.login(
                baseURL: base,
                email: " user@example.com ",
                password: "secret",
                deviceName: "Mac"
            )
        }
        await #expect(throws: TranscriptionError.sessionExpired(.talkflowServer)) {
            _ = try await client.fetchMe(baseURL: base, token: "  trimmed-token \n")
        }
    }

    @Test("Transcribe maps 413 with the uploaded payload size and trims response ids")
    func transcribe413AndIdTrimming() async throws {
        defer { CampaignMockURLProtocol.reset() }

        let audio = Data(repeating: 0x2A, count: 2 * 1024 * 1024)
        var firstCall = true
        CampaignMockURLProtocol.setHandler { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
            if firstCall {
                firstCall = false
                let response = HTTPURLResponse(url: request.url!, statusCode: 413, httpVersion: nil, headerFields: nil)!
                return (response, Data("too big".utf8))
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"text":"Salut","id":"  row-123  "}"#.utf8))
        }

        let client = TalkFlowServerClient(session: makeSession())
        do {
            _ = try await client.transcribe(
                baseURL: base,
                token: " tok ",
                audioData: audio,
                model: "m",
                style: .natural,
                systemPrompt: "p",
                device: "macos",
                durationSeconds: 1
            )
            Issue.record("Expected audioTooLarge")
        } catch let error as TranscriptionError {
            #expect(error == .audioTooLarge(sizeMB: 2.0, maxMB: 50))
        }

        let result = try await client.transcribe(
            baseURL: base,
            token: "tok",
            audioData: Data([1]),
            model: "m",
            style: .natural,
            systemPrompt: "p",
            device: "macos",
            durationSeconds: 1
        )
        #expect(result == ServerTranscriptionResult(text: "Salut", id: "row-123"))
    }

    @Test("Meeting chunk transcribe maps 413 with chunk size and frames empty format as M4A audio/mp4")
    func meetingChunk413AndM4AMultipart() async throws {
        defer { CampaignMockURLProtocol.reset() }

        let audio = Data(repeating: 0x55, count: 1_572_864) // 1.5 MB
        var firstCall = true
        CampaignMockURLProtocol.setHandler { request in
            if firstCall {
                firstCall = false
                let response = HTTPURLResponse(url: request.url!, statusCode: 413, httpVersion: nil, headerFields: nil)!
                return (response, Data("too big".utf8))
            }
            let body = try #require(requestBodyData(from: request))
            let text = String(decoding: body, as: UTF8.self)
            #expect(request.url?.path == "/v1/meetings/transcribe-chunk")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
            #expect(text.contains("filename=\"chunk_0.m4a\""))
            #expect(text.contains("Content-Type: audio/mp4"))
            #expect(text.contains("duration_seconds"))
            // Assert on the field's own value: the random multipart boundary may contain "-3".
            let durationValue = text
                .components(separatedBy: "name=\"duration_seconds\"\r\n\r\n")
                .dropFirst().first?
                .components(separatedBy: "\r\n").first
            let duration = try #require(durationValue)
            #expect(duration == "0.00" || duration == "0,00" || duration == "0" || duration == "0.0")
            #expect(!duration.hasPrefix("-"))
            #expect(body.contains(audio))
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = #"{"segments":[{"start_seconds":0,"end_seconds":2.5,"speaker":"A","text":"Bonjour"}],"provider":"gemini","model":"m","usage":{"input_tokens":10,"output_tokens":5}}"#
            return (response, Data(json.utf8))
        }

        let client = TalkFlowServerClient(session: makeSession())
        let chunk = MeetingAudioChunk(
            data: audio,
            audioFormat: "",
            offsetSeconds: 0,
            durationSeconds: -3,
            chunkIndex: 0,
            totalChunks: 1
        )
        do {
            _ = try await client.transcribeMeetingChunk(
                baseURL: base,
                token: "tok",
                chunk: chunk,
                participants: [],
                meetingContext: "",
                previousContext: "",
                model: "m"
            )
            Issue.record("Expected audioTooLarge")
        } catch let error as TranscriptionError {
            #expect(error == .audioTooLarge(sizeMB: 1.5, maxMB: 50))
        }

        let result = try await client.transcribeMeetingChunk(
            baseURL: base,
            token: "tok",
            chunk: chunk,
            participants: [MeetingParticipant(name: "Alice", role: "PM")],
            meetingContext: "Contexte",
            previousContext: "Précédent",
            model: "m"
        )
        #expect(result.segments.count == 1)
        #expect(result.segments.first?.text == "Bonjour")
        #expect(result.usage.inputTokens == 10)
        #expect(result.usage.outputTokens == 5)
        #expect(result.usage.totalTokens == 15)
        #expect(result.provider == "gemini")
    }

    @Test("Dictation M4A multipart preserves binary payload and uses audio/mp4 headers")
    func dictationM4AMultipartHeaders() async throws {
        defer { CampaignMockURLProtocol.reset() }

        let m4aBytes = Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x4D, 0x34, 0x41, 0x20, 0x0D, 0x0A, 0xFF, 0x00]) + Data(repeating: 0xAB, count: 1009)
        #expect(m4aBytes.count == 1025)

        CampaignMockURLProtocol.setHandler { request in
            let body = try #require(requestBodyData(from: request))
            let text = String(decoding: body, as: UTF8.self)
            #expect(text.contains("filename=\"dictation.m4a\""))
            #expect(text.contains("Content-Type: audio/mp4"))
            #expect(body.contains(m4aBytes))
            #expect(text.hasPrefix("--Boundary-"))
            #expect(text.hasSuffix("--\r\n"))
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"text":"OK","id":"   "}"#.utf8))
        }

        let client = TalkFlowServerClient(session: makeSession())
        let result = try await client.transcribe(
            baseURL: base,
            token: "tok",
            audioData: m4aBytes,
            model: "   ",
            style: .professional,
            systemPrompt: "prompt",
            device: "macos",
            durationSeconds: -2,
            audioFormat: "M4A"
        )
        #expect(result == ServerTranscriptionResult(text: "OK", id: nil))
    }

    @Test("422 summarize, 5xx stats/list, invalid 200 JSON and URL error mapping")
    func asyncErrorPaths() async throws {
        defer { CampaignMockURLProtocol.reset() }

        let validationBody = Data(#"{"detail":[{"loc":["body","meeting_context"],"msg":"too long"}]}"#.utf8)
        var mode = 0
        CampaignMockURLProtocol.setHandler { request in
            switch mode {
            case 0:
                let response = HTTPURLResponse(url: request.url!, statusCode: 422, httpVersion: nil, headerFields: nil)!
                return (response, validationBody)
            case 1:
                let response = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
                return (response, Data(#"{"detail":"boom"}"#.utf8))
            case 2:
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data("not json".utf8))
            case 3:
                throw URLError(.timedOut)
            case 4:
                throw URLError(.notConnectedToInternet)
            default:
                let response = HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
                return (response, Data(#"{"detail":"Service indisponible"}"#.utf8))
            }
        }
        let client = TalkFlowServerClient(session: makeSession())

        mode = 0
        await #expect(throws: TranscriptionError.serverError(statusCode: 422, message: "meeting_context : too long")) {
            _ = try await client.summarizeMeeting(
                baseURL: base,
                token: "tok",
                transcript: "t",
                participants: [],
                meetingContext: "m",
                model: "m"
            )
        }

        mode = 1
        await #expect(throws: TranscriptionError.serverError(statusCode: 500, message: "boom")) {
            _ = try await client.fetchStats(baseURL: base, token: "tok")
        }

        mode = 2
        await #expect(throws: TranscriptionError.invalidResponse) {
            _ = try await client.fetchStats(baseURL: base, token: "tok")
        }

        mode = 3
        await #expect(throws: TranscriptionError.timeout) {
            _ = try await client.fetchMe(baseURL: base, token: "tok")
        }

        mode = 2
        await #expect(throws: TranscriptionError.invalidResponse) {
            _ = try await client.fetchMe(baseURL: base, token: "tok")
        }

        mode = 4
        await #expect(throws: TranscriptionError.networkUnavailable) {
            _ = try await client.listHistory(baseURL: base, token: "tok")
        }

        mode = 5
        await #expect(throws: TranscriptionError.serverError(statusCode: 503, message: "Service indisponible")) {
            _ = try await client.listHistory(baseURL: base, token: "tok")
        }

        // Empty/whitespace tokens fail locally without hitting the network.
        mode = 99
        await #expect(throws: TranscriptionError.missingAPIKey(.talkflowServer)) {
            _ = try await client.fetchMe(baseURL: base, token: "   ")
        }
    }
}
