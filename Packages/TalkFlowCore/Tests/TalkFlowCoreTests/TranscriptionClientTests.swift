import Foundation
import Testing
@testable import TalkFlowCore

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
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

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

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
struct TranscriptionClientTests {
    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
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

    @Test("OpenRouter request payload & headers match input_audio schema")
    func openRouterPayloadAndHeaders() async throws {
        defer { MockURLProtocol.reset() }

        let sampleAudio = Data([0x52, 0x49, 0x46, 0x46, 0x01, 0x02, 0x03, 0x04])
        let expectedBase64 = sampleAudio.base64EncodedString()

        MockURLProtocol.setHandler { request in
            #expect(request.url == TranscriptionProvider.openRouter.endpointURL)
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-or-test")
            #expect(request.value(forHTTPHeaderField: "X-Title") == "TalkFlow")
            #expect(request.value(forHTTPHeaderField: "HTTP-Referer") != nil)

            let bodyData = try #require(requestBodyData(from: request))
            let json = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            #expect(json["model"] as? String == "google/gemini-3.8-flash")

            let messages = try #require(json["messages"] as? [[String: Any]])
            #expect(messages.count == 2)
            #expect(messages[0]["role"] as? String == "system")
            #expect(messages[1]["role"] as? String == "user")

            let parts = try #require(messages[1]["content"] as? [[String: Any]])
            #expect(parts.count == 2)
            #expect(parts[1]["type"] as? String == "input_audio")
            let inputAudio = try #require(parts[1]["input_audio"] as? [String: Any])
            #expect(inputAudio["format"] as? String == "wav")
            #expect(inputAudio["data"] as? String == expectedBase64)

            let responseJSON = """
            {
              "choices": [
                {
                  "message": {
                    "content": "  On va shipper la feature demain, let's go!  "
                  }
                }
              ]
            }
            """.data(using: .utf8)!

            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, responseJSON)
        }

        let client = TranscriptionClient(session: makeSession())
        let result = try await client.transcribe(
            audioData: sampleAudio,
            provider: .openRouter,
            model: "google/gemini-3.8-flash",
            apiKey: "sk-or-test",
            systemPrompt: TranscriptionSettings.defaultSystemPrompt
        )

        #expect(result == "On va shipper la feature demain, let's go!")
    }

    @Test("Thinking parts and inline thought tags are stripped and reasoning_effort is none on OpenRouter for Gemini 3.8")
    func stripsThinkingPartsAndUsesNoneEffort() async throws {
        defer { MockURLProtocol.reset() }

        let sampleAudio = Data([0x01, 0x02, 0x03, 0x04])
        MockURLProtocol.setHandler { request in
            let bodyData = try #require(requestBodyData(from: request))
            let json = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            #expect(json["reasoning_effort"] as? String == "none")

            let responseJSON = """
            {
              "choices": [
                {
                  "message": {
                    "content": [
                      { "type": "reasoning", "text": "The user wants a clean transcription...", "thought": true },
                      { "type": "text", "text": "<think>internal scratchpad</think>OK, ça marche bien." }
                    ]
                  }
                }
              ]
            }
            """.data(using: .utf8)!

            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, responseJSON)
        }

        let client = TranscriptionClient(session: makeSession())
        let result = try await client.transcribe(
            audioData: sampleAudio,
            provider: .openRouter,
            model: "google/gemini-3.8-flash",
            apiKey: "sk-or-test",
            systemPrompt: TranscriptionSettings.defaultSystemPrompt
        )

        #expect(result == "OK, ça marche bien.")
    }

    @Test("Google AI Studio uses native generateContent with thinkingBudget=0, includeThoughts=false & filters thought parts")
    func googleAIStudioRouting() async throws {
        defer { MockURLProtocol.reset() }

        let sampleAudio = Data([0x00, 0x01, 0x02])

        MockURLProtocol.setHandler { request in
            #expect(request.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.8-flash:generateContent")
            #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "AIza-test")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)

            let bodyData = try #require(requestBodyData(from: request))
            let json = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            let genCfg = try #require(json["generationConfig"] as? [String: Any])
            let thinkCfg = try #require(genCfg["thinkingConfig"] as? [String: Any])
            #expect(thinkCfg["thinkingBudget"] as? Int == 0)
            #expect(thinkCfg["includeThoughts"] as? Bool == false)

            let responseJSON = """
            {
              "candidates": [
                {
                  "content": {
                    "parts": [
                      {"text": "Internal English reasoning that must never appear", "thought": true},
                      {"text": "Bonjour world."}
                    ]
                  }
                }
              ]
            }
            """.data(using: .utf8)!

            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, responseJSON)
        }

        let client = TranscriptionClient(session: makeSession())
        let result = try await client.transcribe(
            audioData: sampleAudio,
            provider: .googleAIStudio,
            model: "",
            apiKey: "AIza-test",
            systemPrompt: TranscriptionSettings.defaultSystemPrompt
        )

        #expect(result == "Bonjour world.")
    }

    @Test("Missing API key fails before network call")
    func missingAPIKey() async {
        let client = TranscriptionClient(session: makeSession())
        await #expect(throws: TranscriptionError.missingAPIKey(.openRouter)) {
            try await client.transcribe(
                audioData: Data([0x01]),
                provider: .openRouter,
                model: "google/gemini-2.5-flash",
                apiKey: "   ",
                systemPrompt: "Prompt"
            )
        }
    }

    @Test("Empty audio fails before network call")
    func emptyAudio() async {
        let client = TranscriptionClient(session: makeSession())
        await #expect(throws: TranscriptionError.emptyRecording) {
            try await client.transcribe(
                audioData: Data(),
                provider: .googleAIStudio,
                model: "gemini-2.5-flash",
                apiKey: "AIza-test",
                systemPrompt: "Prompt"
            )
        }
    }

    @Test("Oversized audio fails before network call")
    func oversizedAudio() async {
        let client = TranscriptionClient(session: makeSession(), maxAudioBytes: 1024)
        let oversized = Data(repeating: 0x01, count: 2048)

        do {
            _ = try await client.transcribe(
                audioData: oversized,
                provider: .openRouter,
                model: "google/gemini-2.5-flash",
                apiKey: "sk-or-test",
                systemPrompt: "Prompt"
            )
            Issue.record("Expected audioTooLarge error")
        } catch let error as TranscriptionError {
            if case .audioTooLarge = error {
                // Expected
            } else {
                Issue.record("Unexpected TranscriptionError: \(error)")
            }
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("HTTP 401 maps to invalidAPIKey")
    func http401Mapping() async {
        defer { MockURLProtocol.reset() }

        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            let body = #"{"error":{"message":"Invalid auth"}}"#.data(using: .utf8)!
            return (response, body)
        }

        let client = TranscriptionClient(session: makeSession())
        await #expect(throws: TranscriptionError.invalidAPIKey(.openRouter)) {
            try await client.transcribe(
                audioData: Data([0x01, 0x02]),
                provider: .openRouter,
                model: "google/gemini-2.5-flash",
                apiKey: "bad-key",
                systemPrompt: "Prompt"
            )
        }
    }

    @Test("HTTP 429 maps to quotaExceeded")
    func http429Mapping() async {
        defer { MockURLProtocol.reset() }

        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil, headerFields: nil)!
            let body = #"[{"error":{"message":"Rate limit"}}]"#.data(using: .utf8)!
            return (response, body)
        }

        let client = TranscriptionClient(session: makeSession())
        await #expect(throws: TranscriptionError.quotaExceeded(.googleAIStudio)) {
            try await client.transcribe(
                audioData: Data([0x01, 0x02]),
                provider: .googleAIStudio,
                model: "gemini-2.5-flash",
                apiKey: "AIza-test",
                systemPrompt: "Prompt"
            )
        }
    }

    @Test("Offline URLError maps to networkUnavailable")
    func offlineURLErrorMapping() async {
        defer { MockURLProtocol.reset() }

        MockURLProtocol.setHandler { _ in
            throw URLError(.notConnectedToInternet)
        }

        let client = TranscriptionClient(session: makeSession())
        await #expect(throws: TranscriptionError.networkUnavailable) {
            try await client.transcribe(
                audioData: Data([0x01, 0x02]),
                provider: .googleAIStudio,
                model: "gemini-2.5-flash",
                apiKey: "AIza-test",
                systemPrompt: "Prompt"
            )
        }
    }

    @Test("Connection check succeeds on HTTP 200")
    func connectionCheckSucceeds() async throws {
        defer { MockURLProtocol.reset() }

        MockURLProtocol.setHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = #"{"candidates":[{"content":{"parts":[{"text":"OK"}]}}]}"#.data(using: .utf8)!
            return (response, body)
        }

        let client = TranscriptionClient(session: makeSession())
        try await client.testConnection(
            provider: .googleAIStudio,
            model: "gemini-2.5-flash",
            apiKey: "AIza-test"
        )
    }

    @Test("Hosted TalkFlow API sends binary multipart/form-data to /v1/transcribe and checks /v1/health")
    func hostedAPIMultipartAndHealth() async throws {
        defer { MockURLProtocol.reset() }

        let sampleAudio = Data([0x52, 0x49, 0x46, 0x46, 0x10, 0x20, 0x30, 0x40])

        MockURLProtocol.setHandler { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tf-secret-token")
            if request.url?.path == "/v1/health" {
                #expect(request.httpMethod == "GET")
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                let body = #"{"status":"ok","version":"1.0.0","default_model":"gemini-3.8-flash","records_count":3}"#.data(using: .utf8)!
                return (resp, body)
            }

            #expect(request.url?.absoluteString == "https://api.example.com/v1/transcribe")
            #expect(request.httpMethod == "POST")
            let contentType = try #require(request.value(forHTTPHeaderField: "Content-Type"))
            #expect(contentType.hasPrefix("multipart/form-data; boundary="))

            let bodyData = try #require(requestBodyData(from: request))
            let bodyString = String(decoding: bodyData, as: UTF8.self)
            #expect(bodyString.contains("name=\"style\"\r\n\r\nprofessional"))
            #expect(bodyString.contains("name=\"model\"\r\n\r\ngemini-3.8-flash"))
            #expect(bodyString.contains("name=\"device\"\r\n\r\nmacos"))
            #expect(bodyString.contains("name=\"custom_dictionary\""))
            #expect(bodyString.contains("Contabo"))
            #expect(bodyString.contains("filename=\"dictation.wav\""))
            #expect(bodyData.range(of: sampleAudio) != nil)

            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let responseJSON = #"{"id":"1","text":"Bonjour — depuis Contabo.","style":"professional","provider":"googleAIStudio","model":"gemini-3.8-flash","duration_seconds":4.0,"word_count":3,"latency_ms":500,"created_at":"2026-12-07T18:00:00Z"}"#.data(using: .utf8)!
            return (resp, responseJSON)
        }

        let client = TranscriptionClient(session: makeSession())
        try await client.testConnection(
            provider: .hostedAPI,
            apiKey: "tf-secret-token",
            baseURL: "https://api.example.com/"
        )

        let text = try await client.transcribe(
            audioData: sampleAudio,
            audioFormat: "wav",
            provider: .hostedAPI,
            model: "gemini-3.8-flash",
            apiKey: "tf-secret-token",
            baseURL: "https://api.example.com/",
            style: .professional,
            customDictionary: ["Contabo"],
            snippets: [VoiceSnippet(trigger: "mon mail", expansion: "me@example.com")],
            customInstructions: "Sois concis.",
            device: "macos",
            durationSeconds: 4.0
        )
        #expect(text == "Bonjour, depuis Contabo.")
    }

    @Test("Cloud account register, profile sync, and unified history fetch work end-to-end")
    func cloudAccountAndHistorySync() async throws {
        defer { MockURLProtocol.reset() }

        let sampleRecordID = UUID()
        MockURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            let resp = HTTPURLResponse(url: request.url!, statusCode: path == "/v1/auth/register" ? 201 : 200, httpVersion: nil, headerFields: nil)!

            if path == "/v1/auth/register" {
                let body = """
                {
                  "access_token": "session-tok-123",
                  "expires_at": "2027-06-01T00:00:00Z",
                  "user": {"id": "u1", "email": "youssef@example.com", "display_name": "Youssef", "created_at": "2026-12-07T18:00:00Z"},
                  "profile": {"style": "natural", "model": "gemini-3.8-flash", "custom_dictionary": ["Contabo"], "snippets": [], "custom_instructions": "", "updated_at": "2026-12-07T18:00:00Z"}
                }
                """.data(using: .utf8)!
                return (resp, body)
            }
            if path == "/v1/profile" {
                #expect(request.httpMethod == "PUT")
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer session-tok-123")
                let body = """
                {"style": "professional", "model": "gemini-3.8-flash", "custom_dictionary": ["Contabo", "SideStore"], "snippets": [{"trigger": "mail", "expansion": "y@example.com"}], "custom_instructions": "Concis", "updated_at": "2026-12-07T18:05:00Z"}
                """.data(using: .utf8)!
                return (resp, body)
            }
            if path == "/v1/history" {
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer session-tok-123")
                let body = """
                {
                  "items": [
                    {
                      "id": "\(sampleRecordID.uuidString.lowercased())",
                      "text": "Dictée synchronisée entre Mac et iPhone.",
                      "style": "professional",
                      "provider": "googleAIStudio",
                      "model": "gemini-3.8-flash",
                      "device": "ios-keyboard",
                      "duration_seconds": 6.5,
                      "word_count": 6,
                      "latency_ms": 950,
                      "created_at": "2026-12-07T18:10:00.123456Z"
                    }
                  ],
                  "total": 1,
                  "limit": 200,
                  "offset": 0
                }
                """.data(using: .utf8)!
                return (resp, body)
            }
            return (resp, Data("{}".utf8))
        }

        let client = TranscriptionClient(session: makeSession())
        let session = try await client.register(
            baseURL: "https://talk.contabo.youssef-aitelourf.com",
            email: "youssef@example.com",
            password: "password123",
            displayName: "Youssef",
            inviteCode: "TF-1234",
            deviceName: "Mac"
        )
        #expect(session.accessToken == "session-tok-123")
        #expect(session.user.initials == "YO")

        var profile = session.profile
        profile.style = .professional
        profile.customDictionary = ["Contabo", "SideStore"]
        let synced = try await client.updateProfile(
            baseURL: "https://talk.contabo.youssef-aitelourf.com",
            token: session.accessToken,
            profile: profile
        )
        #expect(synced.style == .professional)
        #expect(synced.snippets.first?.trigger == "mail")

        let history = try await client.fetchHistory(
            baseURL: "https://talk.contabo.youssef-aitelourf.com",
            token: session.accessToken
        )
        #expect(history.count == 1)
        #expect(history[0].id == sampleRecordID)
        #expect(history[0].deviceDisplayName == "Clavier iOS")

        // Enforce HTTPS for non-loopback remote hosts
        #expect(throws: TranscriptionError.self) {
            _ = try TranscriptionClient.hostedEndpointURL(baseURL: "http://evil.example.com", path: "/v1/health")
        }
        let localURL = try TranscriptionClient.hostedEndpointURL(baseURL: "http://127.0.0.1:8000", path: "/v1/health")
        #expect(localURL.absoluteString == "http://127.0.0.1:8000/v1/health")
    }

    @Test("Output sanitizer strips double spaces, em/en-dashes, trailing line spaces, and excess blank lines")
    func outputSanitizerCleansWhitespaceAndPromptsIncludeOrthographyRules() {
        let dirty = "La clé restera  active — vraiment — pour tout le monde.   \r\n\r\n\r\n— Premier point\n  Deuxième   paragraphe.\n"
        let cleaned = TranscriptionClient.sanitizeOutput(dirty)
        #expect(!cleaned.contains("—"))
        #expect(!cleaned.contains("–"))
        #expect(cleaned == "La clé restera active, vraiment, pour tout le monde.\n\n- Premier point\nDeuxième paragraphe.")

        let naturalPrompt = DictationStyle.natural.buildSystemPrompt()
        #expect(naturalPrompt.contains("ORTHOGRAPHY & TYPOGRAPHY"))
        #expect(naturalPrompt.contains("NEVER use em-dashes"))
        #expect(naturalPrompt.contains("PDF"))
        #expect(naturalPrompt.contains("ou quelque chose comme ça"))

        let proPrompt = DictationStyle.professional.buildSystemPrompt()
        #expect(proPrompt.contains("EXECUTIVE-READY WRITTEN PROSE"))
    }
}
