import Foundation

public enum MeetingTranscriptionProgress: Equatable, Sendable {
    case preparingAudio
    case transcribingChunk(current: Int, total: Int)
    case summarizing
    case completed
}

public struct MeetingTranscriptionRequest: Sendable {
    public let sourceFileName: String
    public let totalDurationSeconds: Double
    public let chunks: [MeetingAudioChunk]
    public let participants: [MeetingParticipant]
    public let meetingContext: String
    public let provider: TranscriptionProvider
    public let model: String
    public let apiKeyOrToken: String
    public let serverBaseURL: String

    public init(
        sourceFileName: String,
        totalDurationSeconds: Double,
        chunks: [MeetingAudioChunk],
        participants: [MeetingParticipant] = [],
        meetingContext: String = "",
        provider: TranscriptionProvider,
        model: String,
        apiKeyOrToken: String,
        serverBaseURL: String = TranscriptionSettings.defaultTalkflowServerBaseURL
    ) {
        self.sourceFileName = sourceFileName
        self.totalDurationSeconds = totalDurationSeconds
        self.chunks = chunks
        self.participants = participants
        self.meetingContext = meetingContext
        self.provider = provider
        self.model = model
        self.apiKeyOrToken = apiKeyOrToken
        self.serverBaseURL = serverBaseURL
    }
}

public struct MeetingTranscriptionService: Sendable {
    public static let defaultTimeoutSeconds: TimeInterval = 240

    private let serverClient: TalkFlowServerClient
    private let transcriptionClient: TranscriptionClient

    public init(
        session: URLSession = .shared,
        serverClient: TalkFlowServerClient? = nil,
        inlineAudioThresholdBytes: Int = TranscriptionClient.defaultInlineAudioThresholdBytes,
        timeoutSeconds: TimeInterval = MeetingTranscriptionService.defaultTimeoutSeconds
    ) {
        let resolvedServerClient = serverClient ?? TalkFlowServerClient(session: session, timeoutSeconds: timeoutSeconds)
        self.serverClient = resolvedServerClient
        self.transcriptionClient = TranscriptionClient(
            session: session,
            serverClient: resolvedServerClient,
            maxAudioBytes: TranscriptionClient.defaultMaxAudioBytes,
            inlineAudioThresholdBytes: inlineAudioThresholdBytes,
            timeoutSeconds: timeoutSeconds
        )
    }

    public func transcribeAndSummarize(
        _ request: MeetingTranscriptionRequest,
        onProgress: @Sendable (MeetingTranscriptionProgress) -> Void = { _ in }
    ) async throws -> MeetingRecord {
        let trimmedCredential = request.apiKeyOrToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCredential.isEmpty else {
            throw TranscriptionError.missingAPIKey(request.provider)
        }
        guard !request.chunks.isEmpty else {
            throw TranscriptionError.emptyRecording
        }

        let resolvedModel = request.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? request.provider.defaultModel
            : request.model.trimmingCharacters(in: .whitespacesAndNewlines)

        var allSegments: [MeetingSegment] = []
        var totalUsage = MeetingTokenUsage.zero

        for (index, chunk) in request.chunks.enumerated() {
            try Task.checkCancellation()
            let totalChunks = max(chunk.totalChunks, request.chunks.count)
            let displayIndex = min(totalChunks, max(1, index + 1))
            onProgress(.transcribingChunk(current: displayIndex, total: totalChunks))

            let previousContext = Self.buildPreviousContext(from: allSegments)

            let chunkResult: (segments: [MeetingSegment], usage: MeetingTokenUsage)
            switch request.provider {
            case .talkflowServer:
                let response = try await serverClient.transcribeMeetingChunk(
                    baseURL: request.serverBaseURL,
                    token: trimmedCredential,
                    chunk: chunk,
                    participants: request.participants,
                    meetingContext: request.meetingContext,
                    previousContext: previousContext,
                    model: resolvedModel
                )
                let cleanedSegments = response.segments.compactMap { seg -> MeetingSegment? in
                    let text = TranscriptionClient.sanitizeOutput(seg.text)
                    guard !text.isEmpty else { return nil }
                    let speaker = Self.normalizedSpeaker(seg.speaker)
                    return MeetingSegment(
                        startSeconds: seg.startSeconds,
                        endSeconds: seg.endSeconds,
                        speaker: speaker,
                        text: text
                    )
                }
                chunkResult = (cleanedSegments, response.usage)

            case .googleAIStudio:
                chunkResult = try await transcribeChunkWithGoogleAIStudio(
                    chunk: chunk,
                    participants: request.participants,
                    meetingContext: request.meetingContext,
                    previousContext: previousContext,
                    model: resolvedModel,
                    apiKey: trimmedCredential
                )

            case .openRouter:
                chunkResult = try await transcribeChunkWithOpenRouter(
                    chunk: chunk,
                    participants: request.participants,
                    meetingContext: request.meetingContext,
                    previousContext: previousContext,
                    model: resolvedModel,
                    apiKey: trimmedCredential
                )
            }

            allSegments.append(contentsOf: chunkResult.segments)
            totalUsage = totalUsage + chunkResult.usage
        }

        try Task.checkCancellation()
        guard !allSegments.isEmpty else {
            throw TranscriptionError.emptyResponse
        }

        onProgress(.summarizing)
        let fullTranscript = allSegments
            .map { seg in
                "[\(MeetingSegment.formatLongTimestamp(seg.startSeconds))] \(seg.speaker): \(seg.text)"
            }
            .joined(separator: "\n")

        let summaryResult: (summary: MeetingSummary, usage: MeetingTokenUsage)
        switch request.provider {
        case .talkflowServer:
            let response = try await serverClient.summarizeMeeting(
                baseURL: request.serverBaseURL,
                token: trimmedCredential,
                transcript: fullTranscript,
                participants: request.participants,
                meetingContext: request.meetingContext,
                model: resolvedModel
            )
            summaryResult = (Self.sanitizeSummary(response.summary), response.usage)

        case .googleAIStudio:
            summaryResult = try await summarizeWithGoogleAIStudio(
                transcript: fullTranscript,
                participants: request.participants,
                meetingContext: request.meetingContext,
                model: resolvedModel,
                apiKey: trimmedCredential
            )

        case .openRouter:
            summaryResult = try await summarizeWithOpenRouter(
                transcript: fullTranscript,
                participants: request.participants,
                meetingContext: request.meetingContext,
                model: resolvedModel,
                apiKey: trimmedCredential
            )
        }

        try Task.checkCancellation()
        totalUsage = totalUsage + summaryResult.usage

        onProgress(.completed)

        return MeetingRecord(
            sourceFileName: request.sourceFileName,
            durationSeconds: request.totalDurationSeconds,
            participants: request.participants,
            meetingContext: request.meetingContext,
            model: resolvedModel,
            segments: allSegments,
            summary: summaryResult.summary,
            actualUsage: totalUsage
        )
    }

    // MARK: - Direct Provider Implementations

    private func transcribeChunkWithGoogleAIStudio(
        chunk: MeetingAudioChunk,
        participants: [MeetingParticipant],
        meetingContext: String,
        previousContext: String,
        model: String,
        apiKey: String
    ) async throws -> (segments: [MeetingSegment], usage: MeetingTokenUsage) {
        let systemPrompt = Self.chunkTranscriptionSystemPrompt(
            participants: participants,
            meetingContext: meetingContext,
            previousContext: previousContext
        )
        let userText = "Transcris cet extrait audio (segment \(chunk.chunkIndex + 1)/\(max(1, chunk.totalChunks))) avec diarisation et horodatages relatifs au début de cet extrait."

        let result = try await transcriptionClient.sendNativeGeminiGenerateContentWithUsage(
            model: model,
            apiKey: apiKey,
            systemPrompt: systemPrompt,
            userText: userText,
            audioData: chunk.data,
            audioFormat: chunk.audioFormat,
            temperature: 0.1,
            maxOutputTokens: 16_384,
            responseSchema: .meetingSegmentsObject,
            responseMimeType: "application/json"
        )

        let segments = try Self.parseSegmentsJSON(result.text, offsetSeconds: chunk.offsetSeconds)
        return (segments, result.usage)
    }

    private func transcribeChunkWithOpenRouter(
        chunk: MeetingAudioChunk,
        participants: [MeetingParticipant],
        meetingContext: String,
        previousContext: String,
        model: String,
        apiKey: String
    ) async throws -> (segments: [MeetingSegment], usage: MeetingTokenUsage) {
        let systemPrompt = Self.chunkTranscriptionSystemPrompt(
            participants: participants,
            meetingContext: meetingContext,
            previousContext: previousContext
        )
        let userText = """
        Transcris cet extrait audio (segment \(chunk.chunkIndex + 1)/\(max(1, chunk.totalChunks))) en JSON strict :
        {"segments":[{"start_seconds":0.0,"end_seconds":4.2,"speaker":"Nom ou Intervenant 1","text":"..."}]}
        """

        let result = try await transcriptionClient.sendOpenRouterMeetingJSON(
            model: model,
            apiKey: apiKey,
            systemPrompt: systemPrompt,
            userText: userText,
            audioData: chunk.data,
            audioFormat: chunk.audioFormat,
            temperature: 0.1,
            maxTokens: 16_384
        )

        let segments = try Self.parseSegmentsJSON(result.text, offsetSeconds: chunk.offsetSeconds)
        return (segments, result.usage)
    }

    private func summarizeWithGoogleAIStudio(
        transcript: String,
        participants: [MeetingParticipant],
        meetingContext: String,
        model: String,
        apiKey: String
    ) async throws -> (summary: MeetingSummary, usage: MeetingTokenUsage) {
        let systemPrompt = Self.summarySystemPrompt(participants: participants, meetingContext: meetingContext)
        let userText = "Voici la transcription complète de la réunion :\n\n\(transcript)"

        let result = try await transcriptionClient.sendNativeGeminiGenerateContentWithUsage(
            model: model,
            apiKey: apiKey,
            systemPrompt: systemPrompt,
            userText: userText,
            audioData: nil,
            audioFormat: "m4a",
            temperature: 0.2,
            maxOutputTokens: 8_192,
            responseSchema: .meetingSummaryObject,
            responseMimeType: "application/json"
        )

        let summary = try Self.parseSummaryJSON(result.text)
        return (Self.sanitizeSummary(summary), result.usage)
    }

    private func summarizeWithOpenRouter(
        transcript: String,
        participants: [MeetingParticipant],
        meetingContext: String,
        model: String,
        apiKey: String
    ) async throws -> (summary: MeetingSummary, usage: MeetingTokenUsage) {
        let systemPrompt = Self.summarySystemPrompt(participants: participants, meetingContext: meetingContext)
        let userText = """
        Génère le récapitulatif en JSON strict :
        {"title":"...","executive_summary":"...","key_points":["..."],"decisions":["..."],"action_items":[{"owner":"...","task":"...","due":"..."}]}

        Transcription :
        \(transcript)
        """

        let result = try await transcriptionClient.sendOpenRouterMeetingJSON(
            model: model,
            apiKey: apiKey,
            systemPrompt: systemPrompt,
            userText: userText,
            audioData: nil,
            audioFormat: "m4a",
            temperature: 0.2,
            maxTokens: 8_192
        )

        let summary = try Self.parseSummaryJSON(result.text)
        return (Self.sanitizeSummary(summary), result.usage)
    }

    // MARK: - Context, Prompts & JSON Parsing

    static func buildPreviousContext(from segments: [MeetingSegment]) -> String {
        guard !segments.isEmpty else { return "" }

        var seen: Set<String> = []
        var speakers: [String] = []
        for segment in segments {
            let label = segment.speaker.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty, seen.insert(label).inserted else { continue }
            speakers.append(label)
        }

        let tail = segments.suffix(6).map { segment in
            "[\(MeetingSegment.formatLongTimestamp(segment.startSeconds))] \(segment.speaker): \(segment.text)"
        }.joined(separator: "\n")

        var parts: [String] = []
        if !speakers.isEmpty {
            parts.append("Intervenants déjà identifiés : \(speakers.joined(separator: ", "))")
        }
        if !tail.isEmpty {
            parts.append("Derniers échanges :\n\(tail)")
        }
        return parts.joined(separator: "\n")
    }

    private static func chunkTranscriptionSystemPrompt(
        participants: [MeetingParticipant],
        meetingContext: String,
        previousContext: String
    ) -> String {
        var lines: [String] = [
            "Tu es un assistant expert en transcription et diarisation de réunions en français, anglais ou franglais.",
            "Règles strictes :",
            "- Transcris fidèlement chaque prise de parole sans jamais résumer, avec start_seconds et end_seconds (en secondes depuis le début de cet extrait).\n            - Si un passage est incompréhensible ou recouvert par plusieurs voix simultanées, écris [inaudible] plutôt que d'inventer.\n            - Identifie les intervenants de manière cohérente à partir de leurs rôles, du contexte et du segment précédent (utilise leurs noms si connus, sinon 'Intervenant 1', 'Intervenant 2', etc.).\n            - Conserve exactement les mêmes noms ou numéros d'intervenants que dans le segment précédent.",
            "- N'utilise jamais de tiret cadratin (—) ni de doubles espaces.",
            "- Réponds uniquement en JSON valide.",
        ]

        if !participants.isEmpty {
            let list = participants.map { p in
                if let role = p.role, !role.isEmpty {
                    return "\(p.name) (\(role))"
                }
                return p.name
            }.joined(separator: ", ")
            lines.append("Participants attendus : \(list)")
        }

        let trimmedContext = meetingContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedContext.isEmpty {
            lines.append("Contexte de la réunion : \(trimmedContext)")
        }

        let trimmedPrevious = previousContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPrevious.isEmpty {
            lines.append("Continuité avec le segment précédent (conserve exactement les mêmes noms d'intervenants) :\n\(trimmedPrevious)")
        }

        return lines.joined(separator: "\n")
    }

    private static func summarySystemPrompt(
        participants: [MeetingParticipant],
        meetingContext: String
    ) -> String {
        var lines: [String] = [
            "Tu es un assistant expert chargé de rédiger le compte rendu structuré d'une réunion en français.",
            "Produis un JSON strict avec : title, executive_summary, key_points (liste), decisions (décisions réellement actées uniquement, pas les simples pistes discutées), action_items ([{owner, task, due}]).",
            "Utilise le contexte fourni comme ancrage prioritaire. Pour action_items, mets 'À assigner' dans owner si aucun responsable n'est identifiable et null dans due si aucune échéance n'est mentionnée.",
            "N'invente jamais de chiffres, décisions ou actions absents de la transcription. N'utilise jamais de tiret cadratin (—) ni de doubles espaces.",
        ]

        if !participants.isEmpty {
            let list = participants.map { p in
                if let role = p.role, !role.isEmpty {
                    return "\(p.name) (\(role))"
                }
                return p.name
            }.joined(separator: ", ")
            lines.append("Participants : \(list)")
        }

        let trimmedContext = meetingContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedContext.isEmpty {
            lines.append("Contexte : \(trimmedContext)")
        }

        return lines.joined(separator: "\n")
    }

    private static func extractJSONObjectData(from rawText: String) -> Data? {
        var cleaned = TranscriptionClient.stripInlineThoughtTags(rawText)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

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

        if let data = cleaned.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: data)) != nil {
            return data
        }

        if let start = cleaned.firstIndex(of: "{"),
           let end = cleaned.lastIndex(of: "}"),
           start < end {
            let slice = String(cleaned[start...end])
            if let data = slice.data(using: .utf8) {
                return data
            }
        }
        return nil
    }

    static func parseSegmentsJSON(_ rawText: String, offsetSeconds: Double) throws -> [MeetingSegment] {
        struct WireSegment: Decodable {
            let start_seconds: Double
            let end_seconds: Double
            let speaker: String
            let text: String
        }
        struct WireEnvelope: Decodable {
            let segments: [WireSegment]
        }

        guard let data = extractJSONObjectData(from: rawText),
              let decoded = try? JSONDecoder().decode(WireEnvelope.self, from: data)
        else {
            throw TranscriptionError.invalidResponse
        }

        let offset = max(0, offsetSeconds)
        return decoded.segments.compactMap { seg in
            let cleanedText = TranscriptionClient.sanitizeOutput(seg.text)
            guard !cleanedText.isEmpty else { return nil }
            let start = max(0, seg.start_seconds) + offset
            let end = max(start, max(0, seg.end_seconds) + offset)
            return MeetingSegment(
                startSeconds: start,
                endSeconds: end,
                speaker: normalizedSpeaker(seg.speaker),
                text: cleanedText
            )
        }
    }

    static func parseSummaryJSON(_ rawText: String) throws -> MeetingSummary {
        struct WireActionItem: Decodable {
            let owner: String
            let task: String
            let due: String?
        }
        struct WireSummary: Decodable {
            let title: String
            let executive_summary: String
            let key_points: [String]?
            let decisions: [String]?
            let action_items: [WireActionItem]?
        }

        guard let data = extractJSONObjectData(from: rawText),
              let decoded = try? JSONDecoder().decode(WireSummary.self, from: data)
        else {
            throw TranscriptionError.invalidResponse
        }

        let actions = (decoded.action_items ?? []).map {
            MeetingActionItem(owner: $0.owner, task: $0.task, due: $0.due)
        }
        return MeetingSummary(
            title: decoded.title,
            executiveSummary: decoded.executive_summary,
            keyPoints: decoded.key_points ?? [],
            decisions: decoded.decisions ?? [],
            actionItems: actions
        )
    }

    private static func normalizedSpeaker(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Intervenant" : trimmed
    }

    private static func sanitizeSummary(_ summary: MeetingSummary) -> MeetingSummary {
        MeetingSummary(
            title: TranscriptionClient.sanitizeOutput(summary.title),
            executiveSummary: TranscriptionClient.sanitizeOutput(summary.executiveSummary),
            keyPoints: summary.keyPoints
                .map { TranscriptionClient.sanitizeOutput($0) }
                .filter { !$0.isEmpty },
            decisions: summary.decisions
                .map { TranscriptionClient.sanitizeOutput($0) }
                .filter { !$0.isEmpty },
            actionItems: summary.actionItems.map { item in
                MeetingActionItem(
                    id: item.id,
                    owner: normalizedSpeaker(item.owner),
                    task: TranscriptionClient.sanitizeOutput(item.task),
                    due: item.due.map { TranscriptionClient.sanitizeOutput($0) }
                )
            }
        )
    }
}
