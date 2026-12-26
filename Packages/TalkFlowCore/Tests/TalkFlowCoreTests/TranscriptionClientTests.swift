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
            #expect(json["temperature"] as? Double == 0.0)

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

    @Test("Thinking parts and inline thought tags are stripped and reasoning_effort is minimal on OpenRouter for Gemini 3.8")
    func stripsThinkingPartsAndUsesMinimalEffortForGemini38() async throws {
        defer { MockURLProtocol.reset() }

        let sampleAudio = Data([0x01, 0x02, 0x03, 0x04])
        MockURLProtocol.setHandler { request in
            let bodyData = try #require(requestBodyData(from: request))
            let json = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            #expect(json["reasoning_effort"] as? String == "minimal")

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

    @Test("Google AI Studio uses native generateContent with JSON mode (no schema on 3.8), thinkingBudget=0 & filters thought parts")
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
            #expect(genCfg["temperature"] as? Double == 0.0)
            #expect(genCfg["responseMimeType"] as? String == "application/json")
            #expect(genCfg["responseSchema"] == nil)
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
                      {"text": "{\\"transcript\\": \\"Bonjour world.\\"}"}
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

    @Test("Google AI Studio switches automatically to Gemini Files API for large audio and deletes temp file")
    func googleAIStudioFilesAPIForLargeAudio() async throws {
        defer { MockURLProtocol.reset() }

        let lock = NSLock()
        var didInitUpload = false
        var didFinalizeUpload = false
        var didUseFileData = false
        var didDeleteFile = false

        MockURLProtocol.setHandler { request in
            let urlStr = request.url?.absoluteString ?? ""
            if urlStr == "https://generativelanguage.googleapis.com/upload/v1beta/files" {
                lock.withLock { didInitUpload = true }
                let resp = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["X-Goog-Upload-URL": "https://upload.example.com/session-99"]
                )!
                return (resp, Data())
            }
            if urlStr == "https://upload.example.com/session-99" {
                lock.withLock { didFinalizeUpload = true }
                let body = #"{"file":{"name":"files/long123","uri":"https://generativelanguage.googleapis.com/v1beta/files/long123"}}"#.data(using: .utf8)!
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, body)
            }
            if urlStr.contains(":generateContent") {
                let bodyData = try #require(requestBodyData(from: request))
                let json = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
                let contents = try #require(json["contents"] as? [[String: Any]])
                let parts = try #require(contents[0]["parts"] as? [[String: Any]])
                let fileData = try #require(parts[1]["fileData"] as? [String: Any])
                if (fileData["fileUri"] as? String)?.hasSuffix("/files/long123") == true {
                    lock.withLock { didUseFileData = true }
                }
                let respBody = #"{"candidates":[{"content":{"parts":[{"text":"{\"transcript\":\"Longue dictée 22 minutes réussie.\"}"}]}}]}"#.data(using: .utf8)!
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, respBody)
            }
            if urlStr == "https://generativelanguage.googleapis.com/v1beta/files/long123" && request.httpMethod == "DELETE" {
                lock.withLock { didDeleteFile = true }
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data("{}".utf8))
            }
            throw URLError(.badURL)
        }

        let client = TranscriptionClient(session: makeSession(), inlineAudioThresholdBytes: 8)
        let text = try await client.transcribe(
            audioData: Data(repeating: 0x2A, count: 32),
            provider: .googleAIStudio,
            model: "gemini-3.8-flash",
            apiKey: "AIza-test",
            systemPrompt: TranscriptionSettings.defaultSystemPrompt
        )

        #expect(text == "Longue dictée 22 minutes réussie.")
        #expect(didInitUpload)
        #expect(didFinalizeUpload)
        #expect(didUseFileData)
        #expect(didDeleteFile)
    }

    @Test("Structured JSON extractor handles clean JSON, fenced JSON, and empty silence")
    func structuredJSONExtraction() {
        #expect(TranscriptionClient.extractTranscriptFromJSON(#"{"transcript":"Salut !"}"#) == "Salut !")
        #expect(TranscriptionClient.extractTranscriptFromJSON("```json\n{\"transcript\":\"Propre.\"}\n```") == "Propre.")
        #expect(TranscriptionClient.extractTranscriptFromJSON(#"{"transcript":""}"#) == "")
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

    @Test("thinkingConfig picks thinkingLevel minimal for lite/preview models and budget 0 elsewhere")
    func thinkingConfigPerModel() throws {
        let minimal = GeminiThinkingConfig(thinkingLevel: "minimal", includeThoughts: false)
        let budgetZero = GeminiThinkingConfig(thinkingBudget: 0, includeThoughts: false)

        #expect(TranscriptionClient.thinkingConfig(for: "gemini-3.5-flash-lite") == minimal)
        #expect(TranscriptionClient.thinkingConfig(for: "gemini-3.1-flash-lite") == minimal)
        #expect(TranscriptionClient.thinkingConfig(for: "gemini-3-flash-preview") == minimal)
        #expect(TranscriptionClient.thinkingConfig(for: "gemini-3.6-flash") == minimal)
        #expect(TranscriptionClient.thinkingConfig(for: "gemini-3.8-flash") == budgetZero)
        #expect(TranscriptionClient.thinkingConfig(for: "gemini-3.7-flash") == budgetZero)
        #expect(TranscriptionClient.thinkingConfig(for: "gemini-2.5-flash") == budgetZero)
        #expect(TranscriptionClient.thinkingConfig(for: "gemini-2.5-flash-lite") == budgetZero)
        #expect(TranscriptionClient.thinkingConfig(for: "gemma-3-27b") == nil)

        let liteJSON = String(decoding: try JSONEncoder().encode(minimal), as: UTF8.self)
        #expect(liteJSON.contains(#""thinkingLevel":"minimal""#))
        #expect(!liteJSON.contains("thinkingBudget"))
        let flashJSON = String(decoding: try JSONEncoder().encode(budgetZero), as: UTF8.self)
        #expect(flashJSON.contains(#""thinkingBudget":0"#))
        #expect(!flashJSON.contains("thinkingLevel"))
    }

    @Test("Google AI Studio sends the per-model thinkingConfig and retries once without it on HTTP 400")
    func googleRetriesWithoutThinkingConfigOn400() async throws {
        defer { MockURLProtocol.reset() }
        let bodies = LockedBodies()
        MockURLProtocol.setHandler { request in
            let body = String(decoding: requestBodyData(from: request) ?? Data(), as: UTF8.self)
            let attempt = bodies.append(body)
            if attempt == 1 {
                let response = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
                return (response, Data(#"{"error":{"message":"Thinking level is not supported"}}"#.utf8))
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let payload = #"{"candidates":[{"content":{"parts":[{"text":"{\"transcript\":\"Bonjour\"}"}]}}]}"#
            return (response, Data(payload.utf8))
        }

        let client = TranscriptionClient(session: makeSession())
        let text = try await client.transcribe(
            audioData: Data([0x01, 0x02]),
            provider: .googleAIStudio,
            model: "gemini-3.5-flash-lite",
            apiKey: "AIza-test",
            systemPrompt: "Prompt"
        )
        #expect(text == "Bonjour")
        let sent = bodies.values
        try #require(sent.count == 2)
        #expect(sent[0].contains(#""thinkingLevel":"minimal""#))
        #expect(!sent[0].contains("thinkingBudget"))
        #expect(!sent[1].contains("thinkingConfig"))
    }

    @Test("Natural prompt stays compact while keeping every rule")
    func naturalPromptIsCompact() {
        let prompt = DictationStyle.natural.buildSystemPrompt()
        #expect(prompt.count < 2_500)
        #expect(prompt.contains("SELF-CORRECTIONS"))
        #expect(prompt.contains("retroactively"))
        #expect(prompt.contains("NEVER translate"))
        #expect(prompt.contains("Franglais"))
        #expect(prompt.contains("NEVER use em-dashes (—) or en-dashes (–)"))
        #expect(prompt.contains(#"{"transcript": ""}"#))
        #expect(prompt.contains("euh"))
    }

    @Test("sanitizeOutput strips inline thought tags with precompiled regexes")
    func sanitizeStripsThoughtTags() {
        let raw = "<think>reasoning</think>Bonjour  le monde<thought>x\ny</thought>."
        #expect(TranscriptionClient.sanitizeOutput(raw) == "Bonjour le monde.")
        #expect(TranscriptionClient.stripInlineThoughtTags("Sans balise") == "Sans balise")
    }

    @Test("sanitizeOutput keeps numeric en-dash ranges as ASCII ranges")
    func sanitizeNumericRanges() {
        #expect(TranscriptionClient.sanitizeOutput("Entre 10–15 minutes") == "Entre 10-15 minutes")
        #expect(TranscriptionClient.sanitizeOutput("Pages 3 – 7") == "Pages 3-7")
        #expect(TranscriptionClient.sanitizeOutput("Oui – bien sûr") == "Oui, bien sûr")
    }

    @Test("extractTranscriptStrict handles priority keys, lists, single-key dicts, plain text braces, and rejects malformed JSON")
    func extractTranscriptStrictVariants() {
        #expect(TranscriptionClient.extractTranscriptStrict(#"{"transcript":"Bonjour"}"#) == ("Bonjour", true))
        #expect(TranscriptionClient.extractTranscriptStrict(#"{"transcription":"Salut"}"#) == ("Salut", true))
        #expect(TranscriptionClient.extractTranscriptStrict(#"{"cleaned_text":["Ligne 1","Ligne 2"]}"#) == ("Ligne 1\nLigne 2", true))
        #expect(TranscriptionClient.extractTranscriptStrict(#"{"output":{"text":"Imbriqué"}}"#) == ("Imbriqué", true))
        #expect(TranscriptionClient.extractTranscriptStrict(#"{"transcript":null}"#) == ("", true))
        #expect(TranscriptionClient.extractTranscriptStrict(#"{"custom_single":"Unique"}"#) == ("Unique", true))
        #expect(TranscriptionClient.extractTranscriptStrict(#"{"custom_single":null}"#) == ("", true))
        #expect(TranscriptionClient.extractTranscriptStrict(#"[{"transcript":"Un"},{"text":"Deux"}]"#) == ("Un\nDeux", true))
        #expect(TranscriptionClient.extractTranscriptStrict(#"[{"transcript":"Seul"}]"#) == ("Seul", true))
        #expect(TranscriptionClient.extractTranscriptStrict(#"["Alpha","Beta"]"#) == ("Alpha\nBeta", true))
        #expect(TranscriptionClient.extractTranscriptStrict("Bonjour {monde}") == ("Bonjour {monde}", true))
        #expect(TranscriptionClient.extractTranscriptStrict("Tableau [1, 2] ok") == ("Tableau [1, 2] ok", true))

        #expect(TranscriptionClient.extractTranscriptStrict(#"{"transcript": "coupé"#).valid == false)
        #expect(TranscriptionClient.extractTranscriptStrict("```json\n{\"transcript\": \"coupé").valid == false)
        #expect(TranscriptionClient.extractTranscriptStrict(#"[{"transcript": "coupé"#).valid == false)
        #expect(TranscriptionClient.extractTranscriptStrict(#"Voici: "transcript": "cassé"#).valid == false)
        #expect(TranscriptionClient.extractTranscriptStrict(#"{"error": 500, "detail": "bad"}"#).valid == false)
        #expect(TranscriptionClient.extractTranscriptStrict(#"{"count": 42}"#).valid == false)
        #expect(TranscriptionClient.extractTranscriptStrict(#"{}"#).valid == false)
        #expect(TranscriptionClient.extractTranscriptStrict(#"[]"#).valid == false)
    }

    @Test("transcribeDetailed rejects malformed/truncated JSON with invalidResponse")
    func transcribeDetailedRejectsTruncatedJSON() async {
        defer { MockURLProtocol.reset() }

        MockURLProtocol.setHandler { request in
            let responseJSON = #"{"candidates":[{"finishReason":"STOP","content":{"parts":[{"text":"{\"transcript\":\"Tronqué sans fin"}]}}]}"#
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(responseJSON.utf8))
        }

        let client = TranscriptionClient(session: makeSession())
        await #expect(throws: TranscriptionError.invalidResponse) {
            _ = try await client.transcribeDetailed(
                audioData: Data([0x01, 0x02]),
                provider: .googleAIStudio,
                model: "gemini-3.8-flash",
                apiKey: "AIza-test",
                systemPrompt: "Prompt"
            )
        }
    }

    @Test("Google AI Studio checks candidate finishReason and throws 502 when non-STOP")
    func googleFinishReasonValidation() async throws {
        defer { MockURLProtocol.reset() }

        MockURLProtocol.setHandler { request in
            let payload = #"{"candidates":[{"finishReason":"MAX_TOKENS","content":{"parts":[{"text":"{\"transcript\":\"Partiel\"}"}]}}]}"#
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(payload.utf8))
        }

        let client = TranscriptionClient(session: makeSession())
        await #expect(
            throws: TranscriptionError.serverError(
                statusCode: 502,
                message: "Réponse incomplète du modèle (MAX_TOKENS)"
            )
        ) {
            _ = try await client.transcribe(
                audioData: Data([0x01, 0x02]),
                provider: .googleAIStudio,
                model: "gemini-3.8-flash",
                apiKey: "AIza-test",
                systemPrompt: "Prompt"
            )
        }

        MockURLProtocol.setHandler { request in
            let payload = #"{"candidates":[{"finishReason":"STOP","content":{"parts":[{"text":"{\"transcript\":\"Complet.\"}"}]}}]}"#
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(payload.utf8))
        }
        let ok = try await client.transcribe(
            audioData: Data([0x01, 0x02]),
            provider: .googleAIStudio,
            model: "gemini-3.8-flash",
            apiKey: "AIza-test",
            systemPrompt: "Prompt"
        )
        #expect(ok == "Complet.")
    }

    @Test("transcribeDetailed catches prompt leaks across providers at Core layer")
    func transcribeDetailedCatchesPromptLeaks() async {
        defer { MockURLProtocol.reset() }

        MockURLProtocol.setHandler { request in
            let payload = #"{"candidates":[{"content":{"parts":[{"text":"{\"transcript\":\"STYLE: NATURAL FLOW - SELF-CORRECTIONS (HIGHEST PRIORITY)\"}"}]}}]}"#
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(payload.utf8))
        }

        let client = TranscriptionClient(session: makeSession())
        await #expect(
            throws: TranscriptionError.serverError(
                statusCode: 502,
                message: "Réponse invalide du modèle — audio sauvegardé"
            )
        ) {
            _ = try await client.transcribeDetailed(
                audioData: Data([0x01, 0x02]),
                provider: .googleAIStudio,
                model: "gemini-3.8-flash",
                apiKey: "AIza-test",
                systemPrompt: "Prompt"
            )
        }
    }

    @Test("OpenRouter skips response_format for gpt-audio and voxtral models and retries 400 on response_format/reasoning")
    func openRouterAudioModelsAnd400Fallbacks() async throws {
        defer { MockURLProtocol.reset() }

        // 1. gpt-audio-mini omits response_format upfront
        let bodies = LockedBodies()
        MockURLProtocol.setHandler { request in
            let body = String(decoding: requestBodyData(from: request) ?? Data(), as: UTF8.self)
            _ = bodies.append(body)
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let payload = #"{"choices":[{"message":{"content":"{\"transcript\":\"Audio direct.\"}"}}]}"#
            return (resp, Data(payload.utf8))
        }

        let client = TranscriptionClient(session: makeSession())
        let out1 = try await client.transcribe(
            audioData: Data([0x01, 0x02]),
            provider: .openRouter,
            model: "openai/gpt-audio-mini",
            apiKey: "sk-or-test",
            systemPrompt: "Prompt"
        )
        #expect(out1 == "Audio direct.")
        try #require(bodies.values.count == 1)
        #expect(!bodies.values[0].contains("response_format"))

        // 2. HTTP 400 mentioning response_format then reasoning_effort steps cleanly to success
        let retryBodies = LockedBodies()
        MockURLProtocol.setHandler { request in
            let body = String(decoding: requestBodyData(from: request) ?? Data(), as: UTF8.self)
            let attempt = retryBodies.append(body)
            if attempt == 1 {
                let resp = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
                return (resp, Data(#"{"error":{"message":"response_format json_object is not supported"}}"#.utf8))
            }
            if attempt == 2 {
                let resp = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
                return (resp, Data(#"{"error":{"message":"reasoning_effort 'none' is not valid"}}"#.utf8))
            }
            if attempt == 3 {
                let resp = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
                return (resp, Data(#"{"error":{"message":"reasoning parameter unsupported"}}"#.utf8))
            }
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"choices":[{"message":{"content":"{\"transcript\":\"Fallback réussi.\"}"}}]}"#.utf8))
        }

        let out2 = try await client.transcribe(
            audioData: Data([0x01, 0x02]),
            provider: .openRouter,
            model: "google/gemini-3.6-flash",
            apiKey: "sk-or-test",
            systemPrompt: "Prompt"
        )
        #expect(out2 == "Fallback réussi.")
        let attempts = retryBodies.values
        try #require(attempts.count == 4)
        #expect(attempts[0].contains("response_format"))
        #expect(attempts[0].contains(#""reasoning_effort":"none""#))
        #expect(!attempts[1].contains("response_format"))
        #expect(attempts[1].contains(#""reasoning_effort":"none""#))
        #expect(attempts[2].contains(#""reasoning_effort":"minimal""#))
        #expect(!attempts[3].contains("reasoning_effort"))
    }

    @Test("extractTranscriptStrict rejects single-key error and language metadata JSON objects")
    func extractTranscriptStrictRejectsMetadataKeys() {
        for payload in [
            #"{"error":"bad audio"}"#,
            #"{"errors":"timeout"}"#,
            #"{"status":"ok"}"#,
            #"{"code":"500"}"#,
            #"{"language":"fr"}"#,
            #"{"lang":"en"}"#,
        ] {
            let result = TranscriptionClient.extractTranscriptStrict(payload)
            #expect(!result.valid, "Expected invalid for \(payload)")
        }
    }

    @Test("TranscriptionProvider locks pickers to Gemini 3.8 Flash by default and re-enables secondary models via flag")
    func providerSingleModelLockAndReenable() {
        #expect(TranscriptionProvider.allowSecondaryModels == false)
        #expect(TranscriptionProvider.talkflowServer.suggestedModels == ["gemini-3.8-flash"])
        #expect(TranscriptionProvider.googleAIStudio.suggestedModels == ["gemini-3.8-flash"])
        #expect(TranscriptionProvider.openRouter.suggestedModels == ["google/gemini-3.8-flash"])
        #expect(TranscriptionProvider.googleAIStudio.allSuggestedModels.count > 1)
        #expect(TranscriptionProvider.googleAIStudio.modelPickerChoices(savedModel: "gemini-3.6-flash") == ["gemini-3.8-flash"])
        #expect(TranscriptionProvider.googleAIStudio.modelPickerChoices(savedModel: "custom-model", allowSecondary: true).first == "custom-model")

        let catalog = ServerModelsListResponse(
            defaultModelID: "gemini-3.8-flash",
            models: [
                ServerModel(
                    id: "gemini-3.8-flash",
                    label: "Gemini 3.8 Flash",
                    provider: "gemini",
                    description: "Défaut",
                    speed: "moyen",
                    costPerMinCents: 0.26
                ),
            ]
        )

        let locked = TranscriptionProvider.talkflowServer.normalizedServerModelList(
            catalog: catalog,
            savedModel: "gemini-3.6-flash"
        )
        #expect(locked.models.map(\.id) == ["gemini-3.8-flash"])
        #expect(locked.selectedID == "gemini-3.8-flash")

        let unlocked = TranscriptionProvider.talkflowServer.normalizedServerModelList(
            catalog: catalog,
            savedModel: "gemini-3.6-flash",
            allowSecondary: true
        )
        #expect(unlocked.models.map(\.id) == ["gemini-3.6-flash", "gemini-3.8-flash"])
        #expect(unlocked.selectedID == "gemini-3.6-flash")
    }
}

private final class LockedBodies: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []

    /// Appends and returns the 1-based attempt number.
    func append(_ body: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        stored.append(body)
        return stored.count
    }

    var values: [String] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}
