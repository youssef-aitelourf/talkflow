import CryptoKit
import Foundation

public enum MeetingTranscriptionProgress: Equatable, Sendable {
    case preparingAudio
    case transcribingChunk(current: Int, total: Int)
    case reconcilingSpeakers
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
    public static let defaultRetryDelays: [TimeInterval] = [2, 5, 10]
    public static let maxPreviousContextCharacters = 3_800
    public static let maxMeetingContextCharacters = 2_000
    private static let checkpointMaxAgeSeconds: TimeInterval = 7 * 86_400

    private let serverClient: TalkFlowServerClient
    private let transcriptionClient: TranscriptionClient
    private let retryDelays: [TimeInterval]
    private let checkpointDirectoryURL: URL

    public init(
        session: URLSession = .shared,
        serverClient: TalkFlowServerClient? = nil,
        inlineAudioThresholdBytes: Int = TranscriptionClient.defaultInlineAudioThresholdBytes,
        timeoutSeconds: TimeInterval = MeetingTranscriptionService.defaultTimeoutSeconds,
        retryDelays: [TimeInterval] = MeetingTranscriptionService.defaultRetryDelays,
        checkpointDirectoryURL: URL? = nil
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
        self.retryDelays = retryDelays
        self.checkpointDirectoryURL = checkpointDirectoryURL ?? Self.defaultCheckpointDirectoryURL()
    }

    public static func defaultCheckpointDirectoryURL(fileManager: FileManager = .default) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return appSupport
            .appendingPathComponent("TalkFlow", isDirectory: true)
            .appendingPathComponent("MeetingCheckpoints", isDirectory: true)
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
        let safeMeetingContext = Self.truncatedMeetingContext(request.meetingContext)

        let checkpointURL = checkpointFileURL(
            sourceFileName: request.sourceFileName,
            totalDurationSeconds: request.totalDurationSeconds
        )
        var checkpoint = loadValidCheckpoint(
            at: checkpointURL,
            sourceFileName: request.sourceFileName,
            totalDurationSeconds: request.totalDurationSeconds,
            totalChunks: request.chunks.count
        ) ?? MeetingCheckpoint(
            sourceFileName: request.sourceFileName,
            totalDurationSeconds: request.totalDurationSeconds,
            totalChunks: request.chunks.count,
            completedChunkIndices: [],
            segments: [],
            usage: .zero,
            updatedAt: Date()
        )
        var completedIndices = Set(checkpoint.completedChunkIndices)
        var allSegments: [MeetingSegment] = checkpoint.segments
        var totalUsage = checkpoint.usage

        for (index, chunk) in request.chunks.enumerated() {
            try Task.checkCancellation()
            let totalChunks = max(chunk.totalChunks, request.chunks.count)
            let displayIndex = min(totalChunks, max(1, index + 1))
            onProgress(.transcribingChunk(current: displayIndex, total: totalChunks))

            if completedIndices.contains(chunk.chunkIndex) {
                continue
            }

            let previousContext = Self.buildPreviousContext(from: allSegments)

            let chunkResult: (segments: [MeetingSegment], usage: MeetingTokenUsage) = try await withRetry {
                switch request.provider {
                case .talkflowServer:
                    let response = try await serverClient.transcribeMeetingChunk(
                        baseURL: request.serverBaseURL,
                        token: trimmedCredential,
                        chunk: chunk,
                        participants: request.participants,
                        meetingContext: safeMeetingContext,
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
                    return (cleanedSegments, response.usage)

                case .googleAIStudio:
                    return try await transcribeChunkWithGoogleAIStudio(
                        chunk: chunk,
                        participants: request.participants,
                        meetingContext: safeMeetingContext,
                        previousContext: previousContext,
                        model: resolvedModel,
                        apiKey: trimmedCredential
                    )

                case .openRouter:
                    return try await transcribeChunkWithOpenRouter(
                        chunk: chunk,
                        participants: request.participants,
                        meetingContext: safeMeetingContext,
                        previousContext: previousContext,
                        model: resolvedModel,
                        apiKey: trimmedCredential
                    )
                }
            }

            allSegments.append(contentsOf: chunkResult.segments)
            totalUsage = totalUsage + chunkResult.usage
            completedIndices.insert(chunk.chunkIndex)
            checkpoint.completedChunkIndices = Array(completedIndices).sorted()
            checkpoint.segments = allSegments
            checkpoint.usage = totalUsage
            checkpoint.updatedAt = Date()
            saveCheckpoint(checkpoint, to: checkpointURL)
        }

        try Task.checkCancellation()
        guard !allSegments.isEmpty else {
            throw TranscriptionError.emptyResponse
        }

        onProgress(.reconcilingSpeakers)
        var reconciliationNotes: String?
        do {
            try Task.checkCancellation()
            let reconcileResult = try await reconcileSpeakers(
                segments: allSegments,
                participants: request.participants,
                meetingContext: safeMeetingContext,
                provider: request.provider,
                model: resolvedModel,
                credential: trimmedCredential,
                serverBaseURL: request.serverBaseURL
            )
            try Task.checkCancellation()
            allSegments = reconcileResult.reconciliation.applying(to: allSegments)
            totalUsage = totalUsage + reconcileResult.usage
            let cleanedNotes = TranscriptionClient.sanitizeOutput(reconcileResult.reconciliation.notes)
            if !cleanedNotes.isEmpty {
                reconciliationNotes = cleanedNotes
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            // Graceful degradation: preserve existing segments if speaker reconciliation fails (e.g., 404 on older servers).
        }

        try Task.checkCancellation()
        onProgress(.summarizing)
        let summaryResult = try await summarize(
            segments: allSegments,
            participants: request.participants,
            meetingContext: safeMeetingContext,
            provider: request.provider,
            model: resolvedModel,
            credential: trimmedCredential,
            serverBaseURL: request.serverBaseURL
        )

        try Task.checkCancellation()
        totalUsage = totalUsage + summaryResult.usage
        removeCheckpoint(at: checkpointURL)

        onProgress(.completed)

        return MeetingRecord(
            sourceFileName: request.sourceFileName,
            durationSeconds: request.totalDurationSeconds,
            participants: request.participants,
            meetingContext: safeMeetingContext,
            model: resolvedModel,
            segments: allSegments,
            summary: summaryResult.summary,
            actualUsage: totalUsage,
            reconciliationNotes: reconciliationNotes
        )
    }

    public func reconcileAndResummarize(
        record: MeetingRecord,
        participants: [MeetingParticipant],
        meetingContext: String,
        provider: TranscriptionProvider,
        model: String,
        apiKeyOrToken: String,
        serverBaseURL: String = TranscriptionSettings.defaultTalkflowServerBaseURL,
        regenerateSummary: Bool = true,
        onProgress: @Sendable (MeetingTranscriptionProgress) -> Void = { _ in }
    ) async throws -> MeetingRecord {
        let trimmedCredential = apiKeyOrToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCredential.isEmpty else {
            throw TranscriptionError.missingAPIKey(provider)
        }
        guard !record.segments.isEmpty else {
            throw TranscriptionError.emptyResponse
        }

        let resolvedModel = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? provider.defaultModel
            : model.trimmingCharacters(in: .whitespacesAndNewlines)

        try Task.checkCancellation()
        onProgress(.reconcilingSpeakers)
        let reconcileResult = try await reconcileSpeakers(
            segments: record.segments,
            participants: participants,
            meetingContext: meetingContext,
            provider: provider,
            model: resolvedModel,
            credential: trimmedCredential,
            serverBaseURL: serverBaseURL
        )

        try Task.checkCancellation()
        let reconciledSegments = reconcileResult.reconciliation.applying(to: record.segments)
        var addedUsage = reconcileResult.usage
        let cleanedNotes = TranscriptionClient.sanitizeOutput(reconcileResult.reconciliation.notes)

        var updatedSummary = record.summary
        if regenerateSummary {
            try Task.checkCancellation()
            onProgress(.summarizing)
            let summaryResult = try await summarize(
                segments: reconciledSegments,
                participants: participants,
                meetingContext: meetingContext,
                provider: provider,
                model: resolvedModel,
                credential: trimmedCredential,
                serverBaseURL: serverBaseURL
            )
            try Task.checkCancellation()
            updatedSummary = summaryResult.summary
            addedUsage = addedUsage + summaryResult.usage
        } else if !reconcileResult.reconciliation.speakerMap.isEmpty {
            updatedSummary.actionItems = updatedSummary.actionItems.map { item in
                var copy = item
                copy.owner = reconcileResult.reconciliation.applyingSpeakerMap(to: item.owner)
                return copy
            }
        }

        onProgress(.completed)

        var updated = record
        updated.updatedAt = Date()
        updated.participants = participants
        updated.meetingContext = meetingContext
        updated.segments = reconciledSegments
        updated.summary = updatedSummary
        if let existingUsage = record.actualUsage {
            updated.actualUsage = existingUsage + addedUsage
        } else if addedUsage.totalTokens > 0 || addedUsage.estimatedCostUSD > 0 {
            updated.actualUsage = addedUsage
        }
        updated.reconciliationNotes = cleanedNotes.isEmpty ? nil : cleanedNotes
        return updated
    }

    // MARK: - Shared Orchestration Helpers

    private func reconcileSpeakers(
        segments: [MeetingSegment],
        participants: [MeetingParticipant],
        meetingContext: String,
        provider: TranscriptionProvider,
        model: String,
        credential: String,
        serverBaseURL: String
    ) async throws -> (reconciliation: MeetingSpeakerReconciliation, usage: MeetingTokenUsage) {
        let safeContext = Self.truncatedMeetingContext(meetingContext)
        return try await withRetry {
            switch provider {
            case .talkflowServer:
                let response = try await serverClient.reconcileMeetingSpeakers(
                    baseURL: serverBaseURL,
                    token: credential,
                    segments: segments,
                    participants: participants,
                    meetingContext: safeContext,
                    model: model
                )
                return (response.reconciliation, response.usage)

            case .googleAIStudio:
                return try await reconcileWithGoogleAIStudio(
                    segments: segments,
                    participants: participants,
                    meetingContext: safeContext,
                    model: model,
                    apiKey: credential
                )

            case .openRouter:
                return try await reconcileWithOpenRouter(
                    segments: segments,
                    participants: participants,
                    meetingContext: safeContext,
                    model: model,
                    apiKey: credential
                )
            }
        }
    }

    private func summarize(
        segments: [MeetingSegment],
        participants: [MeetingParticipant],
        meetingContext: String,
        provider: TranscriptionProvider,
        model: String,
        credential: String,
        serverBaseURL: String
    ) async throws -> (summary: MeetingSummary, usage: MeetingTokenUsage) {
        let safeContext = Self.truncatedMeetingContext(meetingContext)
        let fullTranscript = segments
            .map { seg in
                "[\(MeetingSegment.formatLongTimestamp(seg.startSeconds))] \(seg.speaker): \(seg.text)"
            }
            .joined(separator: "\n")

        return try await withRetry {
            switch provider {
            case .talkflowServer:
                let response = try await serverClient.summarizeMeeting(
                    baseURL: serverBaseURL,
                    token: credential,
                    transcript: fullTranscript,
                    participants: participants,
                    meetingContext: safeContext,
                    model: model
                )
                return (Self.sanitizeSummary(response.summary), response.usage)

            case .googleAIStudio:
                return try await summarizeWithGoogleAIStudio(
                    transcript: fullTranscript,
                    participants: participants,
                    meetingContext: safeContext,
                    model: model,
                    apiKey: credential
                )

            case .openRouter:
                return try await summarizeWithOpenRouter(
                    transcript: fullTranscript,
                    participants: participants,
                    meetingContext: safeContext,
                    model: model,
                    apiKey: credential
                )
            }
        }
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

    private func reconcileWithGoogleAIStudio(
        segments: [MeetingSegment],
        participants: [MeetingParticipant],
        meetingContext: String,
        model: String,
        apiKey: String
    ) async throws -> (reconciliation: MeetingSpeakerReconciliation, usage: MeetingTokenUsage) {
        let systemPrompt = Self.reconciliationSystemPrompt(
            participants: participants,
            meetingContext: meetingContext
        )
        let userText = Self.reconciliationUserText(segments: segments, includeJSONExample: false)

        let result = try await transcriptionClient.sendNativeGeminiGenerateContentWithUsage(
            model: model,
            apiKey: apiKey,
            systemPrompt: systemPrompt,
            userText: userText,
            audioData: nil,
            audioFormat: "m4a",
            temperature: 0.1,
            maxOutputTokens: 8_192,
            responseSchema: .meetingSpeakerReconciliationObject,
            responseMimeType: "application/json"
        )

        let reconciliation = try Self.parseReconciliationJSON(result.text)
        return (reconciliation, result.usage)
    }

    private func reconcileWithOpenRouter(
        segments: [MeetingSegment],
        participants: [MeetingParticipant],
        meetingContext: String,
        model: String,
        apiKey: String
    ) async throws -> (reconciliation: MeetingSpeakerReconciliation, usage: MeetingTokenUsage) {
        let systemPrompt = Self.reconciliationSystemPrompt(
            participants: participants,
            meetingContext: meetingContext
        )
        let userText = Self.reconciliationUserText(segments: segments, includeJSONExample: true)

        let result = try await transcriptionClient.sendOpenRouterMeetingJSON(
            model: model,
            apiKey: apiKey,
            systemPrompt: systemPrompt,
            userText: userText,
            audioData: nil,
            audioFormat: "m4a",
            temperature: 0.1,
            maxTokens: 8_192
        )

        let reconciliation = try Self.parseReconciliationJSON(result.text)
        return (reconciliation, result.usage)
    }

    // MARK: - Context, Prompts & JSON Parsing

    public static func truncatedPreviousContext(
        _ raw: String,
        maxLength: Int = maxPreviousContextCharacters
    ) -> String {
        guard maxLength > 0 else { return "" }
        guard raw.count > maxLength else { return raw }
        return String(raw.suffix(maxLength))
    }

    public static func truncatedMeetingContext(
        _ raw: String,
        maxLength: Int = maxMeetingContextCharacters
    ) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard maxLength > 0 else { return "" }
        guard trimmed.count > maxLength else { return trimmed }
        return String(trimmed.prefix(maxLength))
    }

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
            let speakersLine = "Intervenants déjà identifiés : \(speakers.joined(separator: ", "))"
            parts.append(speakersLine)
        }
        if !tail.isEmpty {
            parts.append("Derniers échanges :\n\(tail)")
        }
        let joined = parts.joined(separator: "\n")
        if joined.count <= maxPreviousContextCharacters {
            return joined
        }
        if let firstPart = parts.first, parts.count == 2,
           firstPart.count + 300 < maxPreviousContextCharacters {
            let prefix = "\(firstPart)\nDerniers échanges :\n"
            let remaining = maxPreviousContextCharacters - prefix.count
            if remaining > 0 {
                return prefix + String(tail.suffix(remaining))
            }
        }
        return truncatedPreviousContext(joined)
    }

    // MARK: - Retry & Checkpoints

    private func withRetry<T>(_ operation: () async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                return try await operation()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard attempt < retryDelays.count, Self.isRetryableError(error) else {
                    throw error
                }
                let delay = max(0, retryDelays[attempt])
                attempt += 1
                if delay > 0 {
                    try await Task.sleep(for: .seconds(delay))
                }
            }
        }
    }

    static func isRetryableError(_ error: Error) -> Bool {
        if let transcriptionError = error as? TranscriptionError {
            switch transcriptionError {
            case .networkUnavailable, .timeout, .quotaExceeded, .invalidResponse:
                return true
            case .serverError(let statusCode, _):
                return statusCode == 429 || (500...599).contains(statusCode)
            default:
                return false
            }
        }
        if let urlError = error as? URLError {
            return urlError.code != .cancelled
        }
        return false
    }

    private struct MeetingCheckpoint: Codable {
        let sourceFileName: String
        let totalDurationSeconds: Double
        let totalChunks: Int
        var completedChunkIndices: [Int]
        var segments: [MeetingSegment]
        var usage: MeetingTokenUsage
        var updatedAt: Date
    }

    private func checkpointFileURL(sourceFileName: String, totalDurationSeconds: Double) -> URL {
        let key = "\(sourceFileName)|\(String(format: "%.2f", totalDurationSeconds))"
        let digest = SHA256.hash(data: Data(key.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return checkpointDirectoryURL.appendingPathComponent("checkpoint_\(hex).json")
    }

    private func loadValidCheckpoint(
        at url: URL,
        sourceFileName: String,
        totalDurationSeconds: Double,
        totalChunks: Int
    ) -> MeetingCheckpoint? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode(MeetingCheckpoint.self, from: data),
              decoded.sourceFileName == sourceFileName,
              abs(decoded.totalDurationSeconds - totalDurationSeconds) < 1.0,
              decoded.totalChunks == totalChunks,
              Date().timeIntervalSince(decoded.updatedAt) <= Self.checkpointMaxAgeSeconds
        else {
            return nil
        }
        return decoded
    }

    private func saveCheckpoint(_ checkpoint: MeetingCheckpoint, to url: URL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Self.excludeFromBackup(dir)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(checkpoint) else { return }
        #if os(iOS)
        let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        let writeOptions: Data.WritingOptions = [.atomic]
        #endif
        try? data.write(to: url, options: writeOptions)
        Self.excludeFromBackup(url)
    }

    private func removeCheckpoint(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    private static func excludeFromBackup(_ url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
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

        if let list = formattedParticipantsList(participants) {
            lines.append("Participants attendus : \(list)")
        }

        let trimmedContext = truncatedMeetingContext(meetingContext)
        if !trimmedContext.isEmpty {
            lines.append("Contexte de la réunion : \(trimmedContext)")
        }

        let trimmedPrevious = truncatedPreviousContext(
            previousContext.trimmingCharacters(in: .whitespacesAndNewlines)
        )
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

        if let list = formattedParticipantsList(participants) {
            lines.append("Participants : \(list)")
        }

        let trimmedContext = truncatedMeetingContext(meetingContext)
        if !trimmedContext.isEmpty {
            lines.append("Contexte : \(trimmedContext)")
        }

        return lines.joined(separator: "\n")
    }

    private static func reconciliationSystemPrompt(
        participants: [MeetingParticipant],
        meetingContext: String
    ) -> String {
        var lines: [String] = [
            "Tu es un assistant expert en analyse de transcriptions diarisées de réunions.",
            "Ta mission est d'effectuer une passe globale de recoupement des intervenants sur l'ensemble des segments, sans jamais modifier ni inventer le texte ou les horodatages.",
            "Règles strictes :",
            "- Analyse les indices dans les dialogues (interpellations par prénom, présentations, sujets abordés, arrivée en cours de réunion), la liste des participants et le contexte.",
            "- Remplis `speaker_map` pour remplacer globalement un libellé générique ou incohérent (ex. 'Intervenant 1' -> 'Aymen').",
            "- Remplis `segment_overrides` uniquement pour des corrections ciblées sur un index de segment précis (index base 0).",
            "- Remplis `notes` avec une courte phrase en français résumant les corrections effectuées (ou chaîne vide si aucune correction n'est nécessaire).",
            "- N'utilise jamais de tiret cadratin (—) ni de doubles espaces. Réponds uniquement en JSON valide.",
        ]

        if let list = formattedParticipantsList(participants) {
            lines.append("Participants et indices : \(list)")
        }

        let trimmedContext = truncatedMeetingContext(meetingContext)
        if !trimmedContext.isEmpty {
            lines.append("Contexte de la réunion : \(trimmedContext)")
        }

        return lines.joined(separator: "\n")
    }

    private static func formattedParticipantsList(_ participants: [MeetingParticipant]) -> String? {
        guard !participants.isEmpty else { return nil }
        return participants.map { p in
            if let role = p.role, !role.isEmpty {
                return "\(p.name) (\(role))"
            }
            return p.name
        }.joined(separator: ", ")
    }

    private static func reconciliationUserText(
        segments: [MeetingSegment],
        includeJSONExample: Bool
    ) -> String {
        let formattedSegments = segments.enumerated().map { index, segment in
            "[\(index)] [\(segment.formattedLongTimestamp)] \(segment.speaker): \(segment.text)"
        }.joined(separator: "\n")

        if includeJSONExample {
            return """
            Analyse ces segments et retourne le recoupement en JSON strict :
            {"speaker_map":[{"from_label":"Intervenant 1","to_speaker":"Aymen"}],"segment_overrides":[{"index":2,"speaker":"Yanis"}],"notes":"..."}

            Segments :
            \(formattedSegments)
            """
        }

        return "Voici les segments diarisés numérotés (index base 0) à recouper :\n\n\(formattedSegments)"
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

            enum CodingKeys: String, CodingKey {
                case start_seconds
                case end_seconds
                case speaker
                case text
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                self.start_seconds = try Self.decodeFiniteSeconds(from: container, forKey: .start_seconds)
                self.end_seconds = try Self.decodeFiniteSeconds(from: container, forKey: .end_seconds)
                self.speaker = (try? container.decodeIfPresent(String.self, forKey: .speaker)) ?? ""
                self.text = (try? container.decodeIfPresent(String.self, forKey: .text)) ?? ""
            }

            private static func decodeFiniteSeconds(
                from container: KeyedDecodingContainer<CodingKeys>,
                forKey key: CodingKeys
            ) throws -> Double {
                if let number = try? container.decode(Double.self, forKey: key), number.isFinite {
                    return number
                }
                if let rawString = try? container.decode(String.self, forKey: key) {
                    let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
                    let parsed = Double(trimmed) ?? Double(trimmed.replacingOccurrences(of: ",", with: "."))
                    if let parsed, parsed.isFinite {
                        return parsed
                    }
                }
                throw DecodingError.dataCorruptedError(
                    forKey: key,
                    in: container,
                    debugDescription: "Expected finite numeric seconds"
                )
            }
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

    static func parseReconciliationJSON(_ rawText: String) throws -> MeetingSpeakerReconciliation {
        struct WireMapping: Decodable {
            let from_label: String
            let to_speaker: String
        }
        struct WireOverride: Decodable {
            let index: Int
            let speaker: String
        }
        struct WireReconciliation: Decodable {
            let speaker_map: [WireMapping]?
            let segment_overrides: [WireOverride]?
            let notes: String?
        }

        guard let data = extractJSONObjectData(from: rawText),
              let decoded = try? JSONDecoder().decode(WireReconciliation.self, from: data)
        else {
            throw TranscriptionError.invalidResponse
        }

        let mappings = (decoded.speaker_map ?? []).compactMap { item -> MeetingSpeakerMapping? in
            let from = item.from_label.trimmingCharacters(in: .whitespacesAndNewlines)
            let to = item.to_speaker.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !from.isEmpty, !to.isEmpty else { return nil }
            return MeetingSpeakerMapping(fromLabel: from, toSpeaker: to)
        }
        let overrides = (decoded.segment_overrides ?? []).compactMap { item -> MeetingSpeakerOverride? in
            let speaker = item.speaker.trimmingCharacters(in: .whitespacesAndNewlines)
            guard item.index >= 0, !speaker.isEmpty else { return nil }
            return MeetingSpeakerOverride(index: item.index, speaker: speaker)
        }
        let notes = TranscriptionClient.sanitizeOutput(decoded.notes ?? "")
        return MeetingSpeakerReconciliation(
            speakerMap: mappings,
            segmentOverrides: overrides,
            notes: notes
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
