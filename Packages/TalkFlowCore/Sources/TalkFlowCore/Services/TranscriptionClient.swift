import Foundation

public struct TranscriptionClient: Sendable {
    public static let defaultMaxAudioBytes = 10 * 1024 * 1024 // 10 MB (~5 min of 16 kHz mono WAV)
    public static let defaultTimeoutSeconds: TimeInterval = 60

    private let session: URLSession
    private let maxAudioBytes: Int
    private let timeoutSeconds: TimeInterval

    public init(
        session: URLSession = .shared,
        maxAudioBytes: Int = TranscriptionClient.defaultMaxAudioBytes,
        timeoutSeconds: TimeInterval = TranscriptionClient.defaultTimeoutSeconds
    ) {
        self.session = session
        self.maxAudioBytes = maxAudioBytes
        self.timeoutSeconds = timeoutSeconds
    }

    public func transcribe(
        audioData: Data,
        audioFormat: String = "wav",
        provider: TranscriptionProvider,
        model: String,
        apiKey: String,
        systemPrompt: String
    ) async throws -> String {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw TranscriptionError.missingAPIKey(provider)
        }

        guard !audioData.isEmpty else {
            throw TranscriptionError.emptyRecording
        }

        if audioData.count > maxAudioBytes {
            let sizeMB = Double(audioData.count) / (1024.0 * 1024.0)
            let maxMB = max(1, maxAudioBytes / (1024 * 1024))
            throw TranscriptionError.audioTooLarge(sizeMB: sizeMB, maxMB: maxMB)
        }

        let resolvedModel = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? provider.defaultModel
            : model.trimmingCharacters(in: .whitespacesAndNewlines)

        let text: String
        switch provider {
        case .googleAIStudio:
            text = try await sendNativeGeminiGenerateContent(
                model: resolvedModel,
                apiKey: trimmedKey,
                systemPrompt: systemPrompt,
                userText: "Transcribe and clean this audio dictation.",
                audioData: audioData,
                audioFormat: audioFormat,
                temperature: 0.1,
                maxOutputTokens: nil
            )
        case .openRouter:
            let reasoningEffort = Self.defaultReasoningEffort(for: resolvedModel, provider: provider)
            let payload = ChatCompletionRequest(
                model: resolvedModel,
                temperature: 0.1,
                reasoningEffort: reasoningEffort,
                messages: [
                    .text(role: "system", text: systemPrompt),
                    .multimodal(
                        role: "user",
                        parts: [
                            .text("Transcribe and clean this audio dictation."),
                            .inputAudio(
                                data: audioData.base64EncodedString(),
                                format: audioFormat
                            ),
                        ]
                    ),
                ]
            )
            text = try await sendOpenAICompat(payload: payload, provider: provider, apiKey: trimmedKey)
        }

        let cleaned = Self.sanitizeOutput(text)
        guard !cleaned.isEmpty else {
            throw TranscriptionError.emptyResponse
        }
        return cleaned
    }

    public func testConnection(
        provider: TranscriptionProvider,
        model: String,
        apiKey: String
    ) async throws {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw TranscriptionError.missingAPIKey(provider)
        }

        let resolvedModel = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? provider.defaultModel
            : model.trimmingCharacters(in: .whitespacesAndNewlines)

        let responseText: String
        switch provider {
        case .googleAIStudio:
            responseText = try await sendNativeGeminiGenerateContent(
                model: resolvedModel,
                apiKey: trimmedKey,
                systemPrompt: nil,
                userText: "Reply with OK.",
                audioData: nil,
                audioFormat: "wav",
                temperature: 0,
                maxOutputTokens: 16
            )
        case .openRouter:
            let payload = ChatCompletionRequest(
                model: resolvedModel,
                temperature: 0,
                maxTokens: 8,
                messages: [
                    .text(role: "user", text: "Reply with OK."),
                ]
            )
            responseText = try await sendOpenAICompat(payload: payload, provider: provider, apiKey: trimmedKey)
        }

        guard !responseText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TranscriptionError.emptyResponse
        }
    }

    private static func defaultReasoningEffort(
        for model: String,
        provider: TranscriptionProvider
    ) -> String? {
        let lower = model.lowercased()
        if lower.contains("gemini-3") || lower.contains("gemini-2.5") {
            return "none"
        }
        return nil
    }

    static func sanitizeOutput(_ text: String) -> String {
        var result = stripInlineThoughtTags(text)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        // Convert leading em/en-dash bullets to simple ASCII hyphens
        result = result.replacingOccurrences(of: #"(?m)^[ \t]*[—–][ \t]*"#, with: "- ", options: .regularExpression)
        // Strip AI-looking inline em/en-dashes (" — " / "—") into natural commas (avoiding double punctuation)
        result = result.replacingOccurrences(of: #"(?<=[:;,.\!\?\(])[ \t]*[—–][ \t]*"#, with: " ", options: .regularExpression)
        result = result.replacingOccurrences(of: #"[ \t]*[—–][ \t]*"#, with: ", ", options: .regularExpression)
        result = result.replacingOccurrences(of: #",[ \t]*([,\.;:\!\?\)])"#, with: "$1", options: .regularExpression)
        // Collapse accidental double/multiple spaces on the same line
        result = result.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
        // Strip trailing spaces before line breaks and leading spaces after line breaks
        result = result.replacingOccurrences(of: #"[ \t]+\n"#, with: "\n", options: .regularExpression)
        result = result.replacingOccurrences(of: #"\n[ \t]+"#, with: "\n", options: .regularExpression)
        // Preserve intentional paragraph breaks (\n\n) while preventing excessive blank gaps
        result = result.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func stripInlineThoughtTags(_ text: String) -> String {
        var result = text
        let patterns = [
            #"(?s)<thought>.*?</thought>"#,
            #"(?s)<think>.*?</think>"#,
            #"(?s)<reasoning>.*?</reasoning>"#,
        ]
        for pattern in patterns {
            result = result.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return result
    }

    private static func supportsThinkingConfig(model: String) -> Bool {
        let lower = model.lowercased()
        return lower.contains("gemini-3") || lower.contains("gemini-2.5")
    }

    private static func audioMimeType(for format: String) -> String {
        switch format.lowercased() {
        case "wav": "audio/wav"
        case "m4a", "mp4": "audio/mp4"
        case "mp3": "audio/mp3"
        case "ogg": "audio/ogg"
        case "flac": "audio/flac"
        default: "audio/wav"
        }
    }

    /// Native Google AI Studio `generateContent` endpoint — guarantees `thinkingBudget: 0`,
    /// `includeThoughts: false`, and strict `part.thought != true` filtering so internal reasoning
    /// can NEVER be concatenated into the dictation output (unlike the OpenAI-compat shim).
    private func sendNativeGeminiGenerateContent(
        model: String,
        apiKey: String,
        systemPrompt: String?,
        userText: String,
        audioData: Data?,
        audioFormat: String,
        temperature: Double,
        maxOutputTokens: Int?
    ) async throws -> String {
        let cleanModel = model.hasPrefix("models/") ? String(model.dropFirst("models/".count)) : model
        let encodedModel = cleanModel.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? cleanModel
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(encodedModel):generateContent") else {
            throw TranscriptionError.invalidResponse
        }

        var userParts: [GeminiRequestPart] = [.text(userText)]
        if let audioData {
            userParts.append(
                .inlineData(
                    mimeType: Self.audioMimeType(for: audioFormat),
                    data: audioData.base64EncodedString()
                )
            )
        }

        let thinkingConfig: GeminiThinkingConfig? = Self.supportsThinkingConfig(model: cleanModel)
            ? GeminiThinkingConfig(thinkingBudget: 0, includeThoughts: false)
            : nil

        let payload = GeminiGenerateContentRequest(
            systemInstruction: systemPrompt.map { GeminiContent(role: nil, parts: [.text($0)]) },
            contents: [GeminiContent(role: "user", parts: userParts)],
            generationConfig: GeminiGenerationConfig(
                temperature: temperature,
                maxOutputTokens: maxOutputTokens,
                thinkingConfig: thinkingConfig
            )
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONEncoder().encode(payload)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let urlError as URLError {
            throw mapURLError(urlError)
        } catch {
            throw TranscriptionError.networkUnavailable
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw TranscriptionError.invalidResponse
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            throw mapHTTPError(statusCode: httpResponse.statusCode, data: data, provider: .googleAIStudio)
        }

        let decoded: GeminiGenerateContentResponse
        do {
            decoded = try JSONDecoder().decode(GeminiGenerateContentResponse.self, from: data)
        } catch {
            throw TranscriptionError.invalidResponse
        }

        guard let parts = decoded.candidates?.first?.content?.parts else {
            throw TranscriptionError.emptyResponse
        }
        let nonThoughtText = parts
            .filter { $0.thought != true }
            .compactMap(\.text)
            .joined()

        guard !nonThoughtText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TranscriptionError.emptyResponse
        }
        return nonThoughtText
    }

    private func sendOpenAICompat(
        payload: ChatCompletionRequest,
        provider: TranscriptionProvider,
        apiKey: String
    ) async throws -> String {
        var request = URLRequest(url: provider.endpointURL)
        request.httpMethod = "POST"
        request.timeoutInterval = timeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        for (header, value) in provider.extraHeaders {
            request.setValue(value, forHTTPHeaderField: header)
        }

        request.httpBody = try JSONEncoder().encode(payload)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let urlError as URLError {
            throw mapURLError(urlError)
        } catch {
            throw TranscriptionError.networkUnavailable
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw TranscriptionError.invalidResponse
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            throw mapHTTPError(statusCode: httpResponse.statusCode, data: data, provider: provider)
        }

        let decoded: ChatCompletionResponse
        do {
            decoded = try JSONDecoder().decode(ChatCompletionResponse.self, from: data)
        } catch {
            throw TranscriptionError.invalidResponse
        }

        guard let firstChoice = decoded.choices.first,
              let content = firstChoice.message.content?.extractedText
        else {
            throw TranscriptionError.emptyResponse
        }

        return content
    }

    private func mapURLError(_ error: URLError) -> TranscriptionError {
        switch error.code {
        case .timedOut:
            return .timeout
        case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed:
            return .networkUnavailable
        default:
            return .serverError(statusCode: error.errorCode, message: error.localizedDescription)
        }
    }

    private func mapHTTPError(
        statusCode: Int,
        data: Data,
        provider: TranscriptionProvider
    ) -> TranscriptionError {
        let message = extractAPIErrorMessage(from: data)

        switch statusCode {
        case 401, 403:
            return .invalidAPIKey(provider)
        case 402, 429:
            return .quotaExceeded(provider)
        case 413:
            let maxMB = max(1, maxAudioBytes / (1024 * 1024))
            return .audioTooLarge(sizeMB: Double(maxMB), maxMB: maxMB)
        default:
            return .serverError(statusCode: statusCode, message: message)
        }
    }

    private func extractAPIErrorMessage(from data: Data) -> String {
        if let envelope = try? JSONDecoder().decode(APIErrorEnvelope.self, from: data),
           let message = envelope.error?.message,
           !message.isEmpty {
            return message
        }

        if let envelopes = try? JSONDecoder().decode([APIErrorEnvelope].self, from: data),
           let message = envelopes.first?.error?.message,
           !message.isEmpty {
            return message
        }

        if let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            return String(raw.prefix(200))
        }

        return ""
    }
}

// MARK: - OpenAI-compatible wire models

private struct ChatCompletionRequest: Encodable {
    let model: String
    let temperature: Double
    let maxTokens: Int?
    let reasoningEffort: String?
    let messages: [ChatMessage]

    init(
        model: String,
        temperature: Double,
        maxTokens: Int? = nil,
        reasoningEffort: String? = nil,
        messages: [ChatMessage]
    ) {
        self.model = model
        self.temperature = temperature
        self.maxTokens = maxTokens
        self.reasoningEffort = reasoningEffort
        self.messages = messages
    }

    enum CodingKeys: String, CodingKey {
        case model
        case temperature
        case maxTokens = "max_tokens"
        case reasoningEffort = "reasoning_effort"
        case messages
    }
}

private struct ChatMessage: Encodable {
    let role: String
    let content: MessageContent

    static func text(role: String, text: String) -> ChatMessage {
        ChatMessage(role: role, content: .string(text))
    }

    static func multimodal(role: String, parts: [ContentPart]) -> ChatMessage {
        ChatMessage(role: role, content: .parts(parts))
    }
}

private enum MessageContent: Encodable {
    case string(String)
    case parts([ContentPart])

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let text):
            try container.encode(text)
        case .parts(let parts):
            try container.encode(parts)
        }
    }
}

private enum ContentPart: Encodable {
    case text(String)
    case inputAudio(data: String, format: String)

    enum CodingKeys: String, CodingKey {
        case type
        case text
        case inputAudio = "input_audio"
    }

    struct InputAudioPayload: Encodable {
        let data: String
        let format: String
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let value):
            try container.encode("text", forKey: .type)
            try container.encode(value, forKey: .text)
        case .inputAudio(let data, let format):
            try container.encode("input_audio", forKey: .type)
            try container.encode(InputAudioPayload(data: data, format: format), forKey: .inputAudio)
        }
    }
}

private struct ChatCompletionResponse: Decodable {
    struct Choice: Decodable {
        struct Message: Decodable {
            let content: ResponseContent?
        }

        let message: Message
    }

    let choices: [Choice]
}

private enum ResponseContent: Decodable {
    case string(String)
    case parts([ResponsePart])

    struct ResponsePart: Decodable {
        let type: String?
        let text: String?
        let thought: Bool?

        var isThinkingPart: Bool {
            if thought == true { return true }
            if let t = type?.lowercased(),
               t == "thinking" || t == "reasoning" || t == "thought" || t == "analysis" {
                return true
            }
            return false
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            self = .string(text)
        } else if let parts = try? container.decode([ResponsePart].self) {
            self = .parts(parts)
        } else {
            self = .string("")
        }
    }

    var extractedText: String {
        switch self {
        case .string(let value):
            return value
        case .parts(let parts):
            let nonThought = parts.filter { !$0.isThinkingPart }
            return nonThought.compactMap(\.text).joined()
        }
    }
}

private struct APIErrorEnvelope: Decodable {
    struct APIErrorBody: Decodable {
        let message: String?
    }

    let error: APIErrorBody?
}

// MARK: - Native Google AI Studio (Gemini generateContent) wire models

private struct GeminiGenerateContentRequest: Encodable {
    let systemInstruction: GeminiContent?
    let contents: [GeminiContent]
    let generationConfig: GeminiGenerationConfig
}

private struct GeminiContent: Encodable {
    let role: String?
    let parts: [GeminiRequestPart]
}

private enum GeminiRequestPart: Encodable {
    case text(String)
    case inlineData(mimeType: String, data: String)

    enum CodingKeys: String, CodingKey {
        case text
        case inlineData
    }

    struct InlineDataPayload: Encodable {
        let mimeType: String
        let data: String
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let value):
            try container.encode(value, forKey: .text)
        case .inlineData(let mimeType, let data):
            try container.encode(InlineDataPayload(mimeType: mimeType, data: data), forKey: .inlineData)
        }
    }
}

private struct GeminiGenerationConfig: Encodable {
    let temperature: Double
    let maxOutputTokens: Int?
    let thinkingConfig: GeminiThinkingConfig?
}

private struct GeminiThinkingConfig: Encodable {
    let thinkingBudget: Int
    let includeThoughts: Bool
}

private struct GeminiGenerateContentResponse: Decodable {
    struct Candidate: Decodable {
        struct Content: Decodable {
            struct Part: Decodable {
                let text: String?
                let thought: Bool?
            }

            let parts: [Part]?
        }

        let content: Content?
    }

    let candidates: [Candidate]?
}
