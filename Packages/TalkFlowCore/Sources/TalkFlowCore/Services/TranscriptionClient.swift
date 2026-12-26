import Foundation

public struct TranscriptionClient: Sendable {
    public static let defaultMaxAudioBytes = 50 * 1024 * 1024 // 50 MB (~26 min of 16 kHz mono WAV; auto-uses Gemini Files API > 10 MB)
    public static let defaultInlineAudioThresholdBytes = 10 * 1024 * 1024 // Stay safely under Gemini's 20 MB inline request cap
    public static let defaultTimeoutSeconds: TimeInterval = 90

    private let session: URLSession
    private let serverClient: TalkFlowServerClient
    private let maxAudioBytes: Int
    private let inlineAudioThresholdBytes: Int
    private let timeoutSeconds: TimeInterval

    public init(
        session: URLSession = .shared,
        serverClient: TalkFlowServerClient? = nil,
        maxAudioBytes: Int = TranscriptionClient.defaultMaxAudioBytes,
        inlineAudioThresholdBytes: Int = TranscriptionClient.defaultInlineAudioThresholdBytes,
        timeoutSeconds: TimeInterval = TranscriptionClient.defaultTimeoutSeconds
    ) {
        self.session = session
        self.serverClient = serverClient ?? TalkFlowServerClient(session: session, timeoutSeconds: timeoutSeconds)
        self.maxAudioBytes = maxAudioBytes
        self.inlineAudioThresholdBytes = inlineAudioThresholdBytes
        self.timeoutSeconds = timeoutSeconds
    }

    public var talkFlowServerAPI: TalkFlowServerClient { serverClient }

    /// Transcription output with the id of the server history row (TalkFlow server only).
    public struct Output: Equatable, Sendable {
        public let text: String
        public let serverRecordID: String?
        /// The server kept the original audio for this record (`has_audio` of `/v1/transcribe`).
        public let hasAudio: Bool

        public init(text: String, serverRecordID: String?, hasAudio: Bool = false) {
            self.text = text
            self.serverRecordID = serverRecordID
            self.hasAudio = hasAudio
        }
    }

    public func transcribe(
        audioData: Data,
        audioFormat: String = "wav",
        provider: TranscriptionProvider,
        model: String,
        apiKey: String,
        systemPrompt: String,
        baseURL: String = TranscriptionSettings.defaultTalkflowServerBaseURL,
        style: DictationStyle = .natural,
        device: String = "iphone",
        durationSeconds: TimeInterval = 0,
        app: String? = nil
    ) async throws -> String {
        try await transcribeDetailed(
            audioData: audioData,
            audioFormat: audioFormat,
            provider: provider,
            model: model,
            apiKey: apiKey,
            systemPrompt: systemPrompt,
            baseURL: baseURL,
            style: style,
            device: device,
            durationSeconds: durationSeconds,
            app: app
        ).text
    }

    public func transcribeDetailed(
        audioData: Data,
        audioFormat: String = "wav",
        provider: TranscriptionProvider,
        model: String,
        apiKey: String,
        systemPrompt: String,
        baseURL: String = TranscriptionSettings.defaultTalkflowServerBaseURL,
        style: DictationStyle = .natural,
        device: String = "iphone",
        durationSeconds: TimeInterval = 0,
        app: String? = nil
    ) async throws -> Output {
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

        let rawText: String
        switch provider {
        case .talkflowServer:
            let serverResult = try await serverClient.transcribe(
                baseURL: baseURL,
                token: trimmedKey,
                audioData: audioData,
                model: resolvedModel,
                style: style,
                systemPrompt: systemPrompt,
                device: device,
                durationSeconds: durationSeconds,
                app: app,
                audioFormat: audioFormat
            )
            let cleaned = Self.sanitizeOutput(serverResult.text)
            guard !cleaned.isEmpty else {
                throw TranscriptionError.emptyResponse
            }
            if Self.looksLikePromptLeak(cleaned) {
                throw TranscriptionError.serverError(
                    statusCode: 502,
                    message: "Réponse invalide du modèle — audio sauvegardé"
                )
            }
            return Output(text: cleaned, serverRecordID: serverResult.id, hasAudio: serverResult.hasAudio)
        case .googleAIStudio:
            rawText = try await sendNativeGeminiGenerateContent(
                model: resolvedModel,
                apiKey: trimmedKey,
                systemPrompt: systemPrompt,
                userText: "Transcribe and clean this audio dictation into the JSON transcript field.",
                audioData: audioData,
                audioFormat: audioFormat,
                temperature: 0.0,
                maxOutputTokens: nil,
                structuredJSON: true
            )
        case .openRouter:
            let reasoningEffort = Self.defaultReasoningEffort(for: resolvedModel, provider: provider)
            let responseFormat = Self.supportsOpenRouterJSONResponseFormat(for: resolvedModel)
                ? ChatResponseFormat(type: "json_object")
                : nil
            let payload = ChatCompletionRequest(
                model: resolvedModel,
                temperature: 0.0,
                reasoningEffort: reasoningEffort,
                responseFormat: responseFormat,
                messages: [
                    .text(role: "system", text: systemPrompt),
                    .multimodal(
                        role: "user",
                        parts: [
                            .text("Transcribe and clean this audio dictation into a JSON object with key 'transcript'."),
                            .inputAudio(
                                data: audioData.base64EncodedString(),
                                format: audioFormat
                            ),
                        ]
                    ),
                ]
            )
            rawText = try await sendOpenAICompat(payload: payload, provider: provider, apiKey: trimmedKey)
        }

        let (extracted, isValid) = Self.extractTranscriptStrict(rawText)
        guard isValid else {
            throw TranscriptionError.invalidResponse
        }
        let cleaned = Self.sanitizeOutput(extracted)
        guard !cleaned.isEmpty else {
            throw TranscriptionError.emptyResponse
        }
        if Self.looksLikePromptLeak(cleaned) {
            throw TranscriptionError.serverError(
                statusCode: 502,
                message: "Réponse invalide du modèle — audio sauvegardé"
            )
        }
        return Output(text: cleaned, serverRecordID: nil)
    }

    public func testConnection(
        provider: TranscriptionProvider,
        model: String,
        apiKey: String,
        baseURL: String = TranscriptionSettings.defaultTalkflowServerBaseURL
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
        case .talkflowServer:
            _ = try await serverClient.fetchMe(baseURL: baseURL, token: trimmedKey)
            return
        case .googleAIStudio:
            responseText = try await sendNativeGeminiGenerateContent(
                model: resolvedModel,
                apiKey: trimmedKey,
                systemPrompt: nil,
                userText: "Reply with OK.",
                audioData: nil,
                audioFormat: "wav",
                temperature: 0,
                maxOutputTokens: 16,
                structuredJSON: false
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
        if lower.contains("gemini-3.8") {
            return "minimal"
        }
        if lower.contains("gemini-3") || lower.contains("gemini-2.5") {
            return "none"
        }
        return nil
    }

    static func supportsOpenRouterJSONResponseFormat(for model: String) -> Bool {
        let lower = model.lowercased()
        if lower.contains("gpt-audio") || lower.contains("voxtral") {
            return false
        }
        return true
    }

    private static let transcriptPriorityKeys: [String] = [
        "transcript", "transcription", "text", "cleaned_text", "output", "result",
    ]

    private static let excludedSingleDictKeys: Set<String> = [
        "error", "errors", "status", "code", "language", "lang",
    ]

    private static func extractTextFromJSONValue(_ value: Any, depth: Int = 0) -> String? {
        guard depth < 6 else { return nil }
        if let str = value as? String {
            return str
        }
        if let list = value as? [Any] {
            if list.isEmpty {
                return depth > 0 ? "" : nil
            }
            var extractedItems: [String] = []
            var recognizedAny = false
            for item in list {
                if let itemStr = item as? String {
                    recognizedAny = true
                    if !itemStr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        extractedItems.append(itemStr)
                    }
                } else if let itemDict = item as? [String: Any],
                          let sub = extractTextFromJSONValue(itemDict, depth: depth + 1) {
                    recognizedAny = true
                    if !sub.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        extractedItems.append(sub)
                    }
                } else if let itemList = item as? [Any],
                          let sub = extractTextFromJSONValue(itemList, depth: depth + 1) {
                    recognizedAny = true
                    if !sub.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        extractedItems.append(sub)
                    }
                }
            }
            guard recognizedAny else { return nil }
            if extractedItems.count == 1 {
                return extractedItems[0]
            }
            return extractedItems.joined(separator: "\n")
        }
        if let dict = value as? [String: Any] {
            for key in transcriptPriorityKeys {
                guard let rawVal = dict[key] else { continue }
                if let str = rawVal as? String {
                    return str
                }
                if rawVal is NSNull {
                    return ""
                }
                if let arr = rawVal as? [Any],
                   let sub = extractTextFromJSONValue(arr, depth: depth + 1) {
                    return sub
                }
                if let nested = rawVal as? [String: Any],
                   let sub = extractTextFromJSONValue(nested, depth: depth + 1) {
                    return sub
                }
            }
            if dict.count == 1,
               let (onlyKey, onlyVal) = dict.first,
               !excludedSingleDictKeys.contains(onlyKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
                if let str = onlyVal as? String {
                    return str
                }
                if onlyVal is NSNull {
                    return ""
                }
            }
            return nil
        }
        return nil
    }

    /// Strictly parses structured JSON output (or clean plain text) and flags malformed/truncated JSON or keyless dicts/arrays.
    static func extractTranscriptStrict(_ rawText: String) -> (text: String, valid: Bool) {
        var cleaned = stripInlineThoughtTags(rawText).trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            cleaned = cleaned.replacingOccurrences(
                of: #"^```(?:json)?\s*"#,
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
            cleaned = cleaned.replacingOccurrences(
                of: #"\s*```$"#,
                with: "",
                options: .regularExpression
            )
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !cleaned.isEmpty else { return ("", true) }

        if let data = cleaned.data(using: .utf8) {
            if let obj = try? JSONSerialization.jsonObject(with: data) {
                if let extracted = extractTextFromJSONValue(obj) {
                    return (extracted, true)
                }
                return (cleaned, false)
            }
            if cleaned.hasPrefix("\""),
               let str = (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) as? String {
                return (str, true)
            }
        }

        if let start = cleaned.firstIndex(of: "{"),
           let end = cleaned.lastIndex(of: "}"),
           start < end {
            let candidate = String(cleaned[start...end])
            if candidate != cleaned,
               let data = candidate.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data),
               let extracted = extractTextFromJSONValue(obj) {
                return (extracted, true)
            }
        }

        if let start = cleaned.firstIndex(of: "["),
           let end = cleaned.lastIndex(of: "]"),
           start < end {
            let candidate = String(cleaned[start...end])
            if candidate != cleaned,
               let data = candidate.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data),
               let extracted = extractTextFromJSONValue(obj) {
                return (extracted, true)
            }
        }

        let looksLikeMalformedJSON = cleaned.hasPrefix("{")
            || cleaned.hasPrefix("[")
            || (cleaned.contains("\"transcript\"") && cleaned.contains(":"))
        if looksLikeMalformedJSON {
            return (cleaned, false)
        }

        return (cleaned, true)
    }

    /// Parses structured JSON output `{"transcript": "..."}`, handling optional markdown fences and safe plain-text fallback.
    static func extractTranscriptFromJSON(_ rawText: String) -> String {
        extractTranscriptStrict(rawText).text
    }

    private struct CompiledReplacement: Sendable {
        let regex: NSRegularExpression
        let template: String

        init(_ pattern: String, _ template: String) {
            // Patterns are compile-time literals: a failure here is a programming error.
            self.regex = try! NSRegularExpression(pattern: pattern)
            self.template = template
        }

        func apply(to text: String) -> String {
            regex.stringByReplacingMatches(
                in: text,
                range: NSRange(text.startIndex..., in: text),
                withTemplate: template
            )
        }
    }

    private static let sanitizeReplacements: [CompiledReplacement] = [
        // Numeric ranges with an en/em dash ("10–15") become ASCII ranges ("10-15")
        CompiledReplacement(#"(?<=\d)[ \t]*[–—][ \t]*(?=\d)"#, "-"),
        // Convert leading em/en-dash bullets to simple ASCII hyphens
        CompiledReplacement(#"(?m)^[ \t]*[—–][ \t]*"#, "- "),
        // Strip AI-looking inline em/en-dashes (" — " / "—") into natural commas (avoiding double punctuation)
        CompiledReplacement(#"(?<=[:;,.\!\?\(])[ \t]*[—–][ \t]*"#, " "),
        CompiledReplacement(#"[ \t]*[—–][ \t]*"#, ", "),
        CompiledReplacement(#",[ \t]*([,\.;:\!\?\)])"#, "$1"),
        // Collapse accidental double/multiple spaces on the same line
        CompiledReplacement(#"[ \t]{2,}"#, " "),
        // Strip trailing spaces before line breaks and leading spaces after line breaks
        CompiledReplacement(#"[ \t]+\n"#, "\n"),
        CompiledReplacement(#"\n[ \t]+"#, "\n"),
        // Preserve intentional paragraph breaks (\n\n) while preventing excessive blank gaps
        CompiledReplacement(#"\n{3,}"#, "\n\n"),
    ]

    private static let thoughtTagReplacements: [CompiledReplacement] = [
        CompiledReplacement(#"(?s)<thought>.*?</thought>"#, ""),
        CompiledReplacement(#"(?s)<think>.*?</think>"#, ""),
        CompiledReplacement(#"(?s)<reasoning>.*?</reasoning>"#, ""),
    ]

    static func sanitizeOutput(_ text: String) -> String {
        var result = stripInlineThoughtTags(text)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        for replacement in sanitizeReplacements {
            result = replacement.apply(to: result)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func stripInlineThoughtTags(_ text: String) -> String {
        guard text.contains("<") else { return text }
        var result = text
        for replacement in thoughtTagReplacements {
            result = replacement.apply(to: result)
        }
        return result
    }

    /// Lite / preview / 3.6 Gemini 3 models reject `thinkingBudget: 0` (HTTP 400) and need `thinkingLevel: "minimal"`.
    static func thinkingConfig(for model: String) -> GeminiThinkingConfig? {
        let lower = model.lowercased()
        if lower.contains("gemini-3") {
            if lower.contains("flash-lite")
                || lower.contains("gemini-3-flash-preview")
                || lower.contains("gemini-3.6-flash") {
                return GeminiThinkingConfig(thinkingLevel: "minimal", includeThoughts: false)
            }
            return GeminiThinkingConfig(thinkingBudget: 0, includeThoughts: false)
        }
        if lower.contains("gemini-2.5") {
            return GeminiThinkingConfig(thinkingBudget: 0, includeThoughts: false)
        }
        return nil
    }

    private static let promptLeakMarkers: [String] = [
        "voice dictation editor standard protocol",
        "processing audio input into structured json",
        "structured json format with refined transcript",
        "you are an elite voice dictation editor",
        "return a json object with a single string field",
        "voice dictation editor",
        "style: natural flow",
        "style: quick message",
        "style: professional",
        "style: verbatim",
        "self corrections (highest priority)",
        "fluid written sentences (critical)",
        "orthography & typography (strict)",
        "bilingual fr/en (strict)",
        "output (strict json)",
        "executive ready written prose",
        "additional user instructions:",
        "moroccan darija (strict)",
        "transcribe and clean this audio dictation",
        "turn the spoken audio into clean, ready to send written text",
        "custom dictionary (exact spelling/casing",
        "custom dictionary (use exact spelling/casing",
        "voice snippets (replace",
        "je viens de retester le téléchargement",
        "je viens de retester le telechargement",
        "mardi 19h plutôt lundi",
        "mardi 19h... plutôt lundi",
        "mardi 19h… plutôt lundi",
        "send it to john, actually sarah",
        "bghit nmchi 3lach",
    ]

    /// Detects a model echoing its own system prompt instead of transcribing (seen on near-silent audio).
    /// Matching is case-, hyphen- and whitespace-insensitive and only fires on prompt-specific phrases.
    public static func looksLikePromptLeak(_ text: String) -> Bool {
        let normalized = text.lowercased()
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !normalized.isEmpty else { return false }
        return promptLeakMarkers.contains { normalized.contains($0) }
    }

    static func audioMimeType(for format: String) -> String {
        switch format.lowercased() {
        case "wav": "audio/wav"
        case "m4a", "mp4": "audio/mp4"
        case "aac": "audio/aac"
        case "mp3": "audio/mp3"
        case "ogg": "audio/ogg"
        case "flac": "audio/flac"
        default: "audio/wav"
        }
    }

    // MARK: - Native Google AI Studio (Structured JSON Output + Gemini Files API > 10 MB)

    func sendNativeGeminiGenerateContent(
        model: String,
        apiKey: String,
        systemPrompt: String?,
        userText: String,
        audioData: Data?,
        audioFormat: String,
        temperature: Double,
        maxOutputTokens: Int?,
        structuredJSON: Bool
    ) async throws -> String {
        // Omit responseSchema for gemini-3.8 dictations (halves latency while responseMimeType enforces JSON).
        let useSchema = structuredJSON && !model.lowercased().contains("gemini-3.8")
        return try await sendNativeGeminiGenerateContentWithUsage(
            model: model,
            apiKey: apiKey,
            systemPrompt: systemPrompt,
            userText: userText,
            audioData: audioData,
            audioFormat: audioFormat,
            temperature: temperature,
            maxOutputTokens: maxOutputTokens,
            responseSchema: useSchema ? .transcriptObject : nil,
            responseMimeType: structuredJSON ? "application/json" : nil
        ).text
    }

    func sendNativeGeminiGenerateContentWithUsage(
        model: String,
        apiKey: String,
        systemPrompt: String?,
        userText: String,
        audioData: Data?,
        audioFormat: String,
        temperature: Double,
        maxOutputTokens: Int?,
        responseSchema: GeminiResponseSchema?,
        responseMimeType: String?
    ) async throws -> (text: String, usage: MeetingTokenUsage) {
        let cleanModel = model.hasPrefix("models/") ? String(model.dropFirst("models/".count)) : model
        let encodedModel = cleanModel.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? cleanModel
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(encodedModel):generateContent") else {
            throw TranscriptionError.invalidResponse
        }

        let mimeType = Self.audioMimeType(for: audioFormat)
        var userParts: [GeminiRequestPart] = [.text(userText)]
        var uploadedFileName: String?

        if let audioData {
            if audioData.count > inlineAudioThresholdBytes {
                let uploaded = try await uploadViaGeminiFilesAPI(
                    audioData: audioData,
                    mimeType: mimeType,
                    apiKey: apiKey
                )
                uploadedFileName = uploaded.name
                userParts.append(.fileData(mimeType: mimeType, fileUri: uploaded.uri))
            } else {
                userParts.append(
                    .inlineData(
                        mimeType: mimeType,
                        data: audioData.base64EncodedString()
                    )
                )
            }
        }

        func makeRequest(thinkingConfig: GeminiThinkingConfig?) throws -> URLRequest {
            let payload = GeminiGenerateContentRequest(
                systemInstruction: systemPrompt.map { GeminiContent(role: nil, parts: [.text($0)]) },
                contents: [GeminiContent(role: "user", parts: userParts)],
                generationConfig: GeminiGenerationConfig(
                    temperature: temperature,
                    maxOutputTokens: maxOutputTokens,
                    responseMimeType: responseMimeType,
                    responseSchema: responseSchema,
                    thinkingConfig: thinkingConfig
                )
            )
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = timeoutSeconds
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            request.httpBody = try JSONEncoder().encode(payload)
            return request
        }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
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
            return (data, httpResponse)
        }

        let thinkingConfig = Self.thinkingConfig(for: cleanModel)
        let data: Data
        let httpResponse: HTTPURLResponse
        do {
            var (firstData, firstResponse) = try await send(makeRequest(thinkingConfig: thinkingConfig))
            // Some models reject a given thinkingConfig shape with 400: retry once without it, like the backend.
            if firstResponse.statusCode == 400, thinkingConfig != nil {
                (firstData, firstResponse) = try await send(makeRequest(thinkingConfig: nil))
            }
            data = firstData
            httpResponse = firstResponse
        } catch {
            if let uploadedFileName {
                await deleteGeminiUploadedFile(name: uploadedFileName, apiKey: apiKey)
            }
            throw error
        }

        if let uploadedFileName {
            await deleteGeminiUploadedFile(name: uploadedFileName, apiKey: apiKey)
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

        guard let candidate = decoded.candidates?.first else {
            throw TranscriptionError.emptyResponse
        }
        if let reason = candidate.finishReason?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
           !reason.isEmpty,
           reason != "STOP" {
            throw TranscriptionError.serverError(
                statusCode: 502,
                message: "Réponse incomplète du modèle (\(reason))"
            )
        }
        guard let parts = candidate.content?.parts else {
            throw TranscriptionError.emptyResponse
        }
        let nonThoughtText = parts
            .filter { $0.thought != true }
            .compactMap(\.text)
            .joined()

        guard !nonThoughtText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TranscriptionError.emptyResponse
        }
        let inputTokens = decoded.usageMetadata?.promptTokenCount ?? 0
        let outputTokens = decoded.usageMetadata?.candidatesTokenCount ?? 0
        let totalTokens = decoded.usageMetadata?.totalTokenCount ?? (inputTokens + outputTokens)
        let estimatedCostUSD = (Double(inputTokens) * 0.30 + Double(outputTokens) * 2.50) / 1_000_000.0
        let usage = MeetingTokenUsage(
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            totalTokens: totalTokens,
            estimatedCostUSD: estimatedCostUSD
        )
        return (nonThoughtText, usage)
    }

    private func uploadViaGeminiFilesAPI(
        audioData: Data,
        mimeType: String,
        apiKey: String
    ) async throws -> (uri: String, name: String) {
        guard let initURL = URL(string: "https://generativelanguage.googleapis.com/upload/v1beta/files") else {
            throw TranscriptionError.invalidResponse
        }

        var initReq = URLRequest(url: initURL)
        initReq.httpMethod = "POST"
        initReq.timeoutInterval = timeoutSeconds
        initReq.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        initReq.setValue("resumable", forHTTPHeaderField: "X-Goog-Upload-Protocol")
        initReq.setValue("start", forHTTPHeaderField: "X-Goog-Upload-Command")
        initReq.setValue(String(audioData.count), forHTTPHeaderField: "X-Goog-Upload-Header-Content-Length")
        initReq.setValue(mimeType, forHTTPHeaderField: "X-Goog-Upload-Header-Content-Type")
        initReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        initReq.httpBody = Data(#"{"file":{"display_name":"talkflow-dictation"}}"#.utf8)

        let initData: Data
        let initResp: URLResponse
        do {
            (initData, initResp) = try await session.data(for: initReq)
        } catch let urlError as URLError {
            throw mapURLError(urlError)
        } catch {
            throw TranscriptionError.networkUnavailable
        }

        guard let initHTTP = initResp as? HTTPURLResponse else {
            throw TranscriptionError.invalidResponse
        }
        guard (200...299).contains(initHTTP.statusCode) else {
            throw mapHTTPError(statusCode: initHTTP.statusCode, data: initData, provider: .googleAIStudio)
        }

        guard let uploadURLStr = initHTTP.value(forHTTPHeaderField: "X-Goog-Upload-URL"),
              let uploadURL = URL(string: uploadURLStr) else {
            throw TranscriptionError.invalidResponse
        }

        var uploadReq = URLRequest(url: uploadURL)
        uploadReq.httpMethod = "POST"
        uploadReq.timeoutInterval = max(timeoutSeconds, 120)
        uploadReq.setValue("0", forHTTPHeaderField: "X-Goog-Upload-Offset")
        uploadReq.setValue("upload, finalize", forHTTPHeaderField: "X-Goog-Upload-Command")
        uploadReq.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        uploadReq.httpBody = audioData

        let uploadData: Data
        let uploadResp: URLResponse
        do {
            (uploadData, uploadResp) = try await session.data(for: uploadReq)
        } catch let urlError as URLError {
            throw mapURLError(urlError)
        } catch {
            throw TranscriptionError.networkUnavailable
        }

        guard let uploadHTTP = uploadResp as? HTTPURLResponse else {
            throw TranscriptionError.invalidResponse
        }
        guard (200...299).contains(uploadHTTP.statusCode) else {
            throw mapHTTPError(statusCode: uploadHTTP.statusCode, data: uploadData, provider: .googleAIStudio)
        }

        guard let decoded = try? JSONDecoder().decode(GeminiFileUploadResponse.self, from: uploadData),
              let uri = decoded.file?.uri ?? decoded.uri,
              !uri.isEmpty else {
            throw TranscriptionError.invalidResponse
        }
        let name = decoded.file?.name ?? decoded.name ?? ""
        return (uri: uri, name: name)
    }

    private func deleteGeminiUploadedFile(name: String, apiKey: String) async {
        let trimmed = name.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return }
        let path = trimmed.hasPrefix("files/") ? trimmed : "files/\(trimmed)"
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/\(path)") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "DELETE"
        req.timeoutInterval = 10
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        _ = try? await session.data(for: req)
    }

    // MARK: - OpenRouter (OpenAI-compatible)

    func sendOpenRouterMeetingJSON(
        model: String,
        apiKey: String,
        systemPrompt: String,
        userText: String,
        audioData: Data?,
        audioFormat: String,
        temperature: Double = 0.15,
        maxTokens: Int? = nil
    ) async throws -> (text: String, usage: MeetingTokenUsage) {
        let reasoningEffort = Self.defaultReasoningEffort(for: model, provider: .openRouter)
        let userMessage: ChatMessage
        if let audioData {
            userMessage = .multimodal(
                role: "user",
                parts: [
                    .text(userText),
                    .inputAudio(data: audioData.base64EncodedString(), format: audioFormat),
                ]
            )
        } else {
            userMessage = .text(role: "user", text: userText)
        }
        let responseFormat = Self.supportsOpenRouterJSONResponseFormat(for: model)
            ? ChatResponseFormat(type: "json_object")
            : nil
        let payload = ChatCompletionRequest(
            model: model,
            temperature: temperature,
            maxTokens: maxTokens,
            reasoningEffort: reasoningEffort,
            responseFormat: responseFormat,
            messages: [
                .text(role: "system", text: systemPrompt),
                userMessage,
            ]
        )
        return try await sendOpenAICompatWithUsage(payload: payload, provider: .openRouter, apiKey: apiKey)
    }

    private func sendOpenAICompat(
        payload: ChatCompletionRequest,
        provider: TranscriptionProvider,
        apiKey: String
    ) async throws -> String {
        try await sendOpenAICompatWithUsage(payload: payload, provider: provider, apiKey: apiKey).text
    }

    private func sendOpenAICompatWithUsage(
        payload: ChatCompletionRequest,
        provider: TranscriptionProvider,
        apiKey: String
    ) async throws -> (text: String, usage: MeetingTokenUsage) {
        func send(_ currentPayload: ChatCompletionRequest) async throws -> (Data, HTTPURLResponse) {
            var request = URLRequest(url: provider.endpointURL)
            request.httpMethod = "POST"
            request.timeoutInterval = timeoutSeconds
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

            for (header, value) in provider.extraHeaders {
                request.setValue(value, forHTTPHeaderField: header)
            }

            request.httpBody = try JSONEncoder().encode(currentPayload)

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
            return (data, httpResponse)
        }

        var currentPayload = payload
        var (data, httpResponse) = try await send(currentPayload)

        for _ in 0..<3 where httpResponse.statusCode == 400 {
            let errText = (extractAPIErrorMessage(from: data) + " " + (String(data: data, encoding: .utf8) ?? ""))
                .lowercased()
            let mentionsResponseFormat = errText.contains("response_format") || errText.contains("response format")
            let mentionsReasoning = errText.contains("reasoning")

            if mentionsResponseFormat, currentPayload.responseFormat != nil {
                currentPayload = ChatCompletionRequest(
                    model: currentPayload.model,
                    temperature: currentPayload.temperature,
                    maxTokens: currentPayload.maxTokens,
                    reasoningEffort: currentPayload.reasoningEffort,
                    responseFormat: nil,
                    messages: currentPayload.messages
                )
            } else if mentionsReasoning, let effort = currentPayload.reasoningEffort {
                let nextEffort: String? = (effort == "none") ? "minimal" : nil
                currentPayload = ChatCompletionRequest(
                    model: currentPayload.model,
                    temperature: currentPayload.temperature,
                    maxTokens: currentPayload.maxTokens,
                    reasoningEffort: nextEffort,
                    responseFormat: currentPayload.responseFormat,
                    messages: currentPayload.messages
                )
            } else {
                break
            }
            (data, httpResponse) = try await send(currentPayload)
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

        let inputTokens = decoded.usage?.promptTokens ?? 0
        let outputTokens = decoded.usage?.completionTokens ?? 0
        let totalTokens = decoded.usage?.totalTokens ?? (inputTokens + outputTokens)
        let cost = decoded.usage?.cost ?? 0
        return (
            content,
            MeetingTokenUsage(
                inputTokens: inputTokens,
                outputTokens: outputTokens,
                totalTokens: totalTokens,
                estimatedCostUSD: cost
            )
        )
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

private struct ChatResponseFormat: Encodable {
    let type: String
}

private struct ChatCompletionRequest: Encodable {
    let model: String
    let temperature: Double
    let maxTokens: Int?
    let reasoningEffort: String?
    let responseFormat: ChatResponseFormat?
    let messages: [ChatMessage]

    init(
        model: String,
        temperature: Double,
        maxTokens: Int? = nil,
        reasoningEffort: String? = nil,
        responseFormat: ChatResponseFormat? = nil,
        messages: [ChatMessage]
    ) {
        self.model = model
        self.temperature = temperature
        self.maxTokens = maxTokens
        self.reasoningEffort = reasoningEffort
        self.responseFormat = responseFormat
        self.messages = messages
    }

    enum CodingKeys: String, CodingKey {
        case model
        case temperature
        case maxTokens = "max_tokens"
        case reasoningEffort = "reasoning_effort"
        case responseFormat = "response_format"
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

    struct Usage: Decodable {
        let promptTokens: Int?
        let completionTokens: Int?
        let totalTokens: Int?
        let cost: Double?

        enum CodingKeys: String, CodingKey {
            case promptTokens = "prompt_tokens"
            case completionTokens = "completion_tokens"
            case totalTokens = "total_tokens"
            case cost
        }
    }

    let choices: [Choice]
    let usage: Usage?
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

// MARK: - Native Google AI Studio (Gemini generateContent + Structured JSON + Files API) wire models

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
    case fileData(mimeType: String, fileUri: String)

    enum CodingKeys: String, CodingKey {
        case text
        case inlineData
        case fileData
    }

    struct InlineDataPayload: Encodable {
        let mimeType: String
        let data: String
    }

    struct FileDataPayload: Encodable {
        let mimeType: String
        let fileUri: String
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let value):
            try container.encode(value, forKey: .text)
        case .inlineData(let mimeType, let data):
            try container.encode(InlineDataPayload(mimeType: mimeType, data: data), forKey: .inlineData)
        case .fileData(let mimeType, let fileUri):
            try container.encode(FileDataPayload(mimeType: mimeType, fileUri: fileUri), forKey: .fileData)
        }
    }
}

final class GeminiResponseSchema: Encodable, Sendable {
    let type: String
    let properties: [String: GeminiResponseSchema]?
    let items: GeminiResponseSchema?
    let required: [String]?

    init(
        type: String,
        properties: [String: GeminiResponseSchema]? = nil,
        items: GeminiResponseSchema? = nil,
        required: [String]? = nil
    ) {
        self.type = type
        self.properties = properties
        self.items = items
        self.required = required
    }

    static let transcriptObject = GeminiResponseSchema(
        type: "OBJECT",
        properties: ["transcript": GeminiResponseSchema(type: "STRING")],
        required: ["transcript"]
    )

    static let meetingSegmentsObject = GeminiResponseSchema(
        type: "OBJECT",
        properties: [
            "segments": GeminiResponseSchema(
                type: "ARRAY",
                items: GeminiResponseSchema(
                    type: "OBJECT",
                    properties: [
                        "start_seconds": GeminiResponseSchema(type: "NUMBER"),
                        "end_seconds": GeminiResponseSchema(type: "NUMBER"),
                        "speaker": GeminiResponseSchema(type: "STRING"),
                        "text": GeminiResponseSchema(type: "STRING"),
                    ],
                    required: ["start_seconds", "end_seconds", "speaker", "text"]
                )
            ),
        ],
        required: ["segments"]
    )

    static let meetingSummaryObject = GeminiResponseSchema(
        type: "OBJECT",
        properties: [
            "title": GeminiResponseSchema(type: "STRING"),
            "executive_summary": GeminiResponseSchema(type: "STRING"),
            "key_points": GeminiResponseSchema(
                type: "ARRAY",
                items: GeminiResponseSchema(type: "STRING")
            ),
            "decisions": GeminiResponseSchema(
                type: "ARRAY",
                items: GeminiResponseSchema(type: "STRING")
            ),
            "action_items": GeminiResponseSchema(
                type: "ARRAY",
                items: GeminiResponseSchema(
                    type: "OBJECT",
                    properties: [
                        "owner": GeminiResponseSchema(type: "STRING"),
                        "task": GeminiResponseSchema(type: "STRING"),
                        "due": GeminiResponseSchema(type: "STRING"),
                    ],
                    required: ["owner", "task"]
                )
            ),
        ],
        required: ["title", "executive_summary", "key_points", "decisions", "action_items"]
    )

    static let meetingSpeakerReconciliationObject = GeminiResponseSchema(
        type: "OBJECT",
        properties: [
            "speaker_map": GeminiResponseSchema(
                type: "ARRAY",
                items: GeminiResponseSchema(
                    type: "OBJECT",
                    properties: [
                        "from_label": GeminiResponseSchema(type: "STRING"),
                        "to_speaker": GeminiResponseSchema(type: "STRING"),
                    ],
                    required: ["from_label", "to_speaker"]
                )
            ),
            "segment_overrides": GeminiResponseSchema(
                type: "ARRAY",
                items: GeminiResponseSchema(
                    type: "OBJECT",
                    properties: [
                        "index": GeminiResponseSchema(type: "INTEGER"),
                        "speaker": GeminiResponseSchema(type: "STRING"),
                    ],
                    required: ["index", "speaker"]
                )
            ),
            "notes": GeminiResponseSchema(type: "STRING"),
        ],
        required: ["speaker_map", "segment_overrides", "notes"]
    )
}

private struct GeminiGenerationConfig: Encodable {
    let temperature: Double
    let maxOutputTokens: Int?
    let responseMimeType: String?
    let responseSchema: GeminiResponseSchema?
    let thinkingConfig: GeminiThinkingConfig?
}

struct GeminiThinkingConfig: Encodable, Equatable, Sendable {
    let thinkingBudget: Int?
    let thinkingLevel: String?
    let includeThoughts: Bool

    init(thinkingBudget: Int? = nil, thinkingLevel: String? = nil, includeThoughts: Bool) {
        self.thinkingBudget = thinkingBudget
        self.thinkingLevel = thinkingLevel
        self.includeThoughts = includeThoughts
    }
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
        let finishReason: String?
    }

    struct UsageMetadata: Decodable {
        let promptTokenCount: Int?
        let candidatesTokenCount: Int?
        let totalTokenCount: Int?
    }

    let candidates: [Candidate]?
    let usageMetadata: UsageMetadata?
}

private struct GeminiFileUploadResponse: Decodable {
    struct FileMeta: Decodable {
        let name: String?
        let uri: String?
    }

    let file: FileMeta?
    let name: String?
    let uri: String?
}
