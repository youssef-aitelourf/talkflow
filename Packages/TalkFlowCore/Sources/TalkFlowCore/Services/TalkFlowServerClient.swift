import Foundation

/// Result of `POST /v1/transcribe`: the text and the id of the history row the server created.
public struct ServerTranscriptionResult: Equatable, Sendable {
    public let text: String
    /// Raw server id (lowercase UUID string) of the created history record, when the server returns it.
    public let id: String?
    /// The server stored the original audio with this history row (`has_audio`).
    public let hasAudio: Bool

    public init(text: String, id: String?, hasAudio: Bool = false) {
        self.text = text
        self.id = id
        self.hasAudio = hasAudio
    }
}

public struct MeetingCloudListPage: Equatable, Sendable {
    public let items: [MeetingRecord]
    public let deletedIDs: [UUID]

    public init(items: [MeetingRecord], deletedIDs: [UUID] = []) {
        self.items = items
        self.deletedIDs = deletedIDs
    }
}

public struct MeetingChunkTranscriptionResponse: Equatable, Sendable {
    public let segments: [MeetingSegment]
    public let provider: String?
    public let model: String?
    public let usage: MeetingTokenUsage

    public init(
        segments: [MeetingSegment],
        provider: String?,
        model: String?,
        usage: MeetingTokenUsage
    ) {
        self.segments = segments
        self.provider = provider
        self.model = model
        self.usage = usage
    }
}

public struct MeetingSummaryResponse: Equatable, Sendable {
    public let summary: MeetingSummary
    public let provider: String?
    public let model: String?
    public let usage: MeetingTokenUsage

    public init(
        summary: MeetingSummary,
        provider: String?,
        model: String?,
        usage: MeetingTokenUsage
    ) {
        self.summary = summary
        self.provider = provider
        self.model = model
        self.usage = usage
    }
}

public struct MeetingSpeakerReconciliationResponse: Equatable, Sendable {
    public let reconciliation: MeetingSpeakerReconciliation
    public let provider: String?
    public let model: String?
    public let usage: MeetingTokenUsage

    public init(
        reconciliation: MeetingSpeakerReconciliation,
        provider: String?,
        model: String?,
        usage: MeetingTokenUsage
    ) {
        self.reconciliation = reconciliation
        self.provider = provider
        self.model = model
        self.usage = usage
    }
}

public struct TalkFlowServerClient: Sendable {
    public static let defaultTimeoutSeconds: TimeInterval = 90

    private let session: URLSession
    private let timeoutSeconds: TimeInterval

    public init(
        session: URLSession = .shared,
        timeoutSeconds: TimeInterval = TalkFlowServerClient.defaultTimeoutSeconds
    ) {
        self.session = session
        self.timeoutSeconds = timeoutSeconds
    }

    public func login(
        baseURL: String,
        email: String,
        password: String,
        deviceName: String
    ) async throws -> ServerSession {
        struct Body: Encodable {
            let email: String
            let password: String
            let device_name: String
        }
        let endpoint = try Self.endpointURL(baseURL: baseURL, path: "/v1/auth/login")
        let data = try await sendJSON(
            url: endpoint,
            method: "POST",
            token: nil,
            body: Body(
                email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password,
                device_name: deviceName
            )
        )
        do {
            return try JSONDecoder().decode(ServerSession.self, from: data)
        } catch {
            throw TranscriptionError.invalidResponse
        }
    }

    public func logout(baseURL: String, token: String) async throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let endpoint = try Self.endpointURL(baseURL: baseURL, path: "/v1/auth/logout")
        _ = try await sendRequest(
            url: endpoint,
            method: "POST",
            token: trimmed,
            bodyData: nil,
            contentType: nil
        )
    }

    public func listModels(baseURL: String, token: String) async throws -> ServerModelsListResponse {
        let endpoint = try Self.endpointURL(baseURL: baseURL, path: "/v1/models")
        let data = try await authorizedJSONRequest(url: endpoint, method: "GET", token: token)
        do {
            return try JSONDecoder().decode(ServerModelsListResponse.self, from: data)
        } catch {
            throw TranscriptionError.invalidResponse
        }
    }

    public func updateProfile(
        baseURL: String,
        token: String,
        style: DictationStyle? = nil,
        model: String? = nil,
        customDictionary: [String]? = nil,
        snippets: [VoiceSnippet]? = nil,
        customInstructions: String? = nil
    ) async throws -> ServerUserProfile {
        struct SnippetWire: Encodable {
            let trigger: String
            let expansion: String
        }
        struct Body: Encodable {
            let style: String?
            let model: String?
            let custom_dictionary: [String]?
            let snippets: [SnippetWire]?
            let custom_instructions: String?
        }
        let trimmedToken = try requireToken(token)
        let trimmedModel: String?
        if let model {
            let clean = model.trimmingCharacters(in: .whitespacesAndNewlines)
            trimmedModel = clean.isEmpty ? nil : clean
        } else {
            trimmedModel = nil
        }
        let wireSnippets = snippets?.map { SnippetWire(trigger: $0.trigger, expansion: $0.expansion) }
        let endpoint = try Self.endpointURL(baseURL: baseURL, path: "/v1/profile")
        let data = try await sendJSON(
            url: endpoint,
            method: "PUT",
            token: trimmedToken,
            body: Body(
                style: style?.rawValue,
                model: trimmedModel,
                custom_dictionary: customDictionary,
                snippets: wireSnippets,
                custom_instructions: customInstructions
            )
        )
        do {
            return try JSONDecoder().decode(ServerUserProfile.self, from: data)
        } catch {
            throw TranscriptionError.invalidResponse
        }
    }

    public func updateProfileModel(
        baseURL: String,
        token: String,
        model: String
    ) async throws -> ServerUserProfile {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TranscriptionError.serverError(statusCode: 0, message: "Modèle vide.")
        }
        return try await updateProfile(
            baseURL: baseURL,
            token: token,
            model: trimmed
        )
    }

    public func fetchMe(baseURL: String, token: String) async throws -> ServerMeResponse {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TranscriptionError.missingAPIKey(.talkflowServer)
        }
        let endpoint = try Self.endpointURL(baseURL: baseURL, path: "/v1/auth/me")
        let data = try await sendRequest(
            url: endpoint,
            method: "GET",
            token: trimmed,
            bodyData: nil,
            contentType: nil
        )
        do {
            return try JSONDecoder().decode(ServerMeResponse.self, from: data)
        } catch {
            throw TranscriptionError.invalidResponse
        }
    }

    public func changePassword(
        baseURL: String,
        token: String,
        currentPassword: String,
        newPassword: String
    ) async throws {
        struct Body: Encodable {
            let current_password: String
            let new_password: String
        }
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TranscriptionError.missingAPIKey(.talkflowServer)
        }
        let endpoint = try Self.endpointURL(baseURL: baseURL, path: "/v1/auth/change-password")
        _ = try await sendJSON(
            url: endpoint,
            method: "POST",
            token: trimmed,
            body: Body(current_password: currentPassword, new_password: newPassword)
        )
    }

    public func transcribe(
        baseURL: String,
        token: String,
        audioData: Data,
        model: String,
        style: DictationStyle,
        systemPrompt: String,
        device: String,
        durationSeconds: TimeInterval,
        app: String? = nil,
        audioFormat: String = "wav"
    ) async throws -> ServerTranscriptionResult {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TranscriptionError.missingAPIKey(.talkflowServer)
        }

        let endpoint = try Self.endpointURL(baseURL: baseURL, path: "/v1/transcribe")
        let boundary = "Boundary-\(UUID().uuidString)"

        var body = Data()
        func appendField(name: String, value: String) {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }

        let resolvedModel = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? TranscriptionProvider.talkflowServer.defaultModel
            : model.trimmingCharacters(in: .whitespacesAndNewlines)

        appendField(name: "style", value: style.rawValue)
        appendField(name: "model", value: resolvedModel)
        appendField(name: "system_prompt", value: systemPrompt)
        appendField(name: "device", value: device)
        appendField(name: "duration_seconds", value: String(format: "%.2f", max(0, durationSeconds)))
        if let app = Self.normalizedAppName(app) {
            appendField(name: "app", value: app)
        }

        body.append(Data("--\(boundary)\r\n".utf8))
        let ext = audioFormat.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let fileExt = ext.isEmpty ? "wav" : ext
        let mimeType = TranscriptionClient.audioMimeType(for: fileExt)
        body.append(Data("Content-Disposition: form-data; name=\"audio\"; filename=\"dictation.\(fileExt)\"\r\n".utf8))
        body.append(Data("Content-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(audioData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = timeoutSeconds
        request.setValue("Bearer \(trimmed)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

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
            if httpResponse.statusCode == 413 {
                throw TranscriptionError.audioTooLarge(
                    sizeMB: Double(audioData.count) / (1024.0 * 1024.0),
                    maxMB: TranscriptionClient.defaultMaxAudioBytes / (1024 * 1024)
                )
            }
            throw Self.mapServerHTTPError(statusCode: httpResponse.statusCode, data: data, path: endpoint.path)
        }

        return try Self.decodeTranscriptionResult(data)
    }

    private static func decodeTranscriptionResult(_ data: Data) throws -> ServerTranscriptionResult {
        struct Response: Decodable {
            let text: String
            let id: String?
            let hasAudio: Bool

            private enum CodingKeys: String, CodingKey {
                case text, id
                case hasAudio = "has_audio"
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                self.text = try c.decode(String.self, forKey: .text)
                self.id = try c.decodeIfPresent(String.self, forKey: .id)
                self.hasAudio = try c.decodeIfPresent(Bool.self, forKey: .hasAudio) ?? false
            }
        }
        do {
            let decoded = try JSONDecoder().decode(Response.self, from: data)
            let id = decoded.id?.trimmingCharacters(in: .whitespacesAndNewlines)
            return ServerTranscriptionResult(
                text: decoded.text,
                id: (id?.isEmpty ?? true) ? nil : id,
                hasAudio: decoded.hasAudio
            )
        } catch {
            throw TranscriptionError.invalidResponse
        }
    }

    public func transcribeMeetingChunk(
        baseURL: String,
        token: String,
        chunk: MeetingAudioChunk,
        participants: [MeetingParticipant],
        meetingContext: String,
        previousContext: String,
        model: String
    ) async throws -> MeetingChunkTranscriptionResponse {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TranscriptionError.missingAPIKey(.talkflowServer)
        }
        guard !chunk.data.isEmpty else {
            throw TranscriptionError.emptyRecording
        }

        let endpoint = try Self.endpointURL(baseURL: baseURL, path: "/v1/meetings/transcribe-chunk")
        let boundary = "Boundary-\(UUID().uuidString)"

        let resolvedModel = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? TranscriptionProvider.talkflowServer.defaultModel
            : model.trimmingCharacters(in: .whitespacesAndNewlines)

        let participantPayload = participants.map {
            MeetingParticipantWire(name: $0.name, role: $0.role)
        }
        let participantsJSONData = try JSONEncoder().encode(participantPayload)
        let participantsJSON = String(data: participantsJSONData, encoding: .utf8) ?? "[]"

        var body = Data()
        func appendField(name: String, value: String) {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }

        let sanitizedMeetingContext = MeetingTranscriptionService.truncatedMeetingContext(meetingContext)
        let sanitizedPreviousContext = MeetingTranscriptionService.truncatedPreviousContext(previousContext)

        appendField(name: "duration_seconds", value: String(format: "%.2f", max(0, chunk.durationSeconds)))
        appendField(name: "offset_seconds", value: String(format: "%.2f", max(0, chunk.offsetSeconds)))
        appendField(name: "chunk_index", value: String(chunk.chunkIndex))
        appendField(name: "total_chunks", value: String(chunk.totalChunks))
        appendField(name: "participants", value: participantsJSON)
        appendField(name: "meeting_context", value: sanitizedMeetingContext)
        appendField(name: "previous_context", value: sanitizedPreviousContext)
        appendField(name: "model", value: resolvedModel)

        let ext = chunk.audioFormat.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let fileExt = ext.isEmpty ? "m4a" : ext
        let mimeType = TranscriptionClient.audioMimeType(for: fileExt)

        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"audio\"; filename=\"chunk_\(chunk.chunkIndex).\(fileExt)\"\r\n".utf8))
        body.append(Data("Content-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(chunk.data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = min(max(timeoutSeconds, 180), 205)
        request.setValue("Bearer \(trimmed)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let data = try await executeRawRequest(request, endpointPath: endpoint.path, payloadSizeBytes: chunk.data.count)

        do {
            let decoded = try JSONDecoder().decode(ServerMeetingChunkResponseWire.self, from: data)
            let segments = decoded.segments.map { seg in
                MeetingSegment(
                    startSeconds: seg.start_seconds,
                    endSeconds: seg.end_seconds,
                    speaker: seg.speaker,
                    text: seg.text
                )
            }
            return MeetingChunkTranscriptionResponse(
                segments: segments,
                provider: decoded.provider,
                model: decoded.model,
                usage: decoded.usage?.toDomain() ?? .zero
            )
        } catch {
            throw TranscriptionError.invalidResponse
        }
    }

    public func summarizeMeeting(
        baseURL: String,
        token: String,
        transcript: String,
        participants: [MeetingParticipant],
        meetingContext: String,
        model: String
    ) async throws -> MeetingSummaryResponse {
        struct Body: Encodable {
            let transcript: String
            let participants: [MeetingParticipantWire]
            let meeting_context: String
            let model: String
        }

        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TranscriptionError.missingAPIKey(.talkflowServer)
        }

        let resolvedModel = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? TranscriptionProvider.talkflowServer.defaultModel
            : model.trimmingCharacters(in: .whitespacesAndNewlines)

        let endpoint = try Self.endpointURL(baseURL: baseURL, path: "/v1/meetings/summarize")
        let body = Body(
            transcript: transcript,
            participants: participants.map { MeetingParticipantWire(name: $0.name, role: $0.role) },
            meeting_context: MeetingTranscriptionService.truncatedMeetingContext(meetingContext),
            model: resolvedModel
        )

        let data = try await sendJSON(
            url: endpoint,
            method: "POST",
            token: trimmed,
            body: body,
            timeoutInterval: max(timeoutSeconds, 180)
        )

        do {
            let decoded = try JSONDecoder().decode(ServerMeetingSummaryResponseWire.self, from: data)
            let actions = (decoded.action_items ?? []).map {
                MeetingActionItem(owner: $0.owner, task: $0.task, due: $0.due)
            }
            let summary = MeetingSummary(
                title: decoded.title,
                executiveSummary: decoded.executive_summary,
                keyPoints: decoded.key_points ?? [],
                decisions: decoded.decisions ?? [],
                actionItems: actions
            )
            return MeetingSummaryResponse(
                summary: summary,
                provider: decoded.provider,
                model: decoded.model,
                usage: decoded.usage?.toDomain() ?? .zero
            )
        } catch {
            throw TranscriptionError.invalidResponse
        }
    }

    public func reconcileMeetingSpeakers(
        baseURL: String,
        token: String,
        segments: [MeetingSegment],
        participants: [MeetingParticipant],
        meetingContext: String,
        model: String
    ) async throws -> MeetingSpeakerReconciliationResponse {
        struct SegmentWire: Encodable {
            let index: Int
            let start_seconds: Double
            let end_seconds: Double
            let speaker: String
            let text: String
        }
        struct Body: Encodable {
            let segments: [SegmentWire]
            let participants: [MeetingParticipantWire]
            let meeting_context: String
            let model: String
        }

        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TranscriptionError.missingAPIKey(.talkflowServer)
        }

        let resolvedModel = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? TranscriptionProvider.talkflowServer.defaultModel
            : model.trimmingCharacters(in: .whitespacesAndNewlines)

        let endpoint = try Self.endpointURL(baseURL: baseURL, path: "/v1/meetings/reconcile-speakers")
        let body = Body(
            segments: segments.enumerated().map { idx, seg in
                SegmentWire(
                    index: idx,
                    start_seconds: seg.startSeconds,
                    end_seconds: seg.endSeconds,
                    speaker: seg.speaker,
                    text: seg.text
                )
            },
            participants: participants.map { MeetingParticipantWire(name: $0.name, role: $0.role) },
            meeting_context: MeetingTranscriptionService.truncatedMeetingContext(meetingContext),
            model: resolvedModel
        )

        let data = try await sendJSON(
            url: endpoint,
            method: "POST",
            token: trimmed,
            body: body,
            timeoutInterval: max(timeoutSeconds, 120)
        )

        do {
            let decoded = try JSONDecoder().decode(ServerMeetingReconcileResponseWire.self, from: data)
            let speakerMap = (decoded.speaker_map ?? []).map {
                MeetingSpeakerMapping(fromLabel: $0.from_label, toSpeaker: $0.to_speaker)
            }
            let overrides = (decoded.segment_overrides ?? []).map {
                MeetingSpeakerOverride(index: $0.index, speaker: $0.speaker)
            }
            let reconciliation = MeetingSpeakerReconciliation(
                speakerMap: speakerMap,
                segmentOverrides: overrides,
                notes: decoded.notes ?? ""
            )
            return MeetingSpeakerReconciliationResponse(
                reconciliation: reconciliation,
                provider: decoded.provider,
                model: decoded.model,
                usage: decoded.usage?.toDomain() ?? .zero
            )
        } catch {
            throw TranscriptionError.invalidResponse
        }
    }

    public func listMeetings(
        baseURL: String,
        token: String,
        limit: Int = 50,
        offset: Int = 0,
        updatedSince: Date? = nil
    ) async throws -> MeetingCloudListPage {
        let endpoint = try Self.endpointURL(baseURL: baseURL, path: "/v1/meetings")
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        var queryItems = [
            URLQueryItem(name: "limit", value: String(max(1, limit))),
            URLQueryItem(name: "offset", value: String(max(0, offset))),
        ]
        if let updatedSince {
            queryItems.append(URLQueryItem(name: "updated_since", value: Self.iso8601String(from: updatedSince)))
        }
        components?.queryItems = queryItems
        guard let url = components?.url else {
            throw TranscriptionError.invalidResponse
        }
        let data = try await authorizedJSONRequest(url: url, method: "GET", token: token)
        do {
            let decoded = try JSONDecoder().decode(ServerMeetingsListResponseWire.self, from: data)
            let items = decoded.items.compactMap { $0.toDomain() }
            let deletedIDs: [UUID] = (decoded.deleted_ids ?? []).compactMap { raw in
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                return UUID(uuidString: trimmed) ?? ServerHistoryMapper.uuid(from: trimmed)
            }
            return MeetingCloudListPage(items: items, deletedIDs: deletedIDs)
        } catch {
            throw TranscriptionError.invalidResponse
        }
    }

    public func upsertMeeting(
        baseURL: String,
        token: String,
        record: MeetingRecord
    ) async throws -> MeetingRecord {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TranscriptionError.missingAPIKey(.talkflowServer)
        }

        let endpoint = try Self.endpointURL(
            baseURL: baseURL,
            path: "/v1/meetings/\(record.id.uuidString.lowercased())"
        )

        let payload = ServerMeetingUpsertRequestWire(
            created_at: Self.iso8601String(from: record.createdAt),
            source_file_name: record.sourceFileName,
            duration_seconds: record.durationSeconds,
            participants: record.participants.map { MeetingParticipantWire(name: $0.name, role: $0.role) },
            meeting_context: record.meetingContext,
            model: record.model,
            segments: record.segments.map {
                ServerMeetingSegmentWire(
                    start_seconds: $0.startSeconds,
                    end_seconds: $0.endSeconds,
                    speaker: $0.speaker,
                    text: $0.text
                )
            },
            summary: ServerMeetingSummaryWire(
                title: record.summary.title,
                executive_summary: record.summary.executiveSummary,
                key_points: record.summary.keyPoints,
                decisions: record.summary.decisions,
                action_items: record.summary.actionItems.map {
                    ServerMeetingActionItemWire(owner: $0.owner, task: $0.task, due: $0.due)
                }
            ),
            actual_usage: record.actualUsage.map {
                ServerMeetingUsageWire(
                    input_tokens: $0.inputTokens,
                    output_tokens: $0.outputTokens,
                    total_tokens: $0.totalTokens,
                    estimated_cost_usd: $0.estimatedCostUSD
                )
            },
            reconciliation_notes: record.reconciliationNotes,
            expected_revision: record.revision
        )

        let data = try await sendJSON(
            url: endpoint,
            method: "PUT",
            token: trimmed,
            body: payload,
            timeoutInterval: max(timeoutSeconds, 60)
        )

        do {
            let decoded = try JSONDecoder().decode(ServerMeetingRecordWire.self, from: data)
            guard let mapped = decoded.toDomain() else {
                throw TranscriptionError.invalidResponse
            }
            return mapped
        } catch let error as TranscriptionError {
            throw error
        } catch {
            throw TranscriptionError.invalidResponse
        }
    }

    public func deleteMeeting(
        baseURL: String,
        token: String,
        id: UUID
    ) async throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TranscriptionError.missingAPIKey(.talkflowServer)
        }
        let endpoint = try Self.endpointURL(
            baseURL: baseURL,
            path: "/v1/meetings/\(id.uuidString.lowercased())"
        )
        do {
            _ = try await sendRequest(
                url: endpoint,
                method: "DELETE",
                token: trimmed,
                bodyData: nil,
                contentType: nil
            )
        } catch TranscriptionError.serverError(statusCode: 404, _) {
            return
        }
    }

    public func fetchStats(
        baseURL: String,
        token: String,
        timeZone: TimeZone = .current,
        days: Int = 30
    ) async throws -> ServerStats {
        let endpoint = try Self.endpointURL(baseURL: baseURL, path: "/v1/stats")
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "tz", value: timeZone.identifier),
            URLQueryItem(name: "days", value: String(max(1, days))),
        ]
        guard let url = components?.url else {
            throw TranscriptionError.invalidResponse
        }
        let data = try await authorizedJSONRequest(url: url, method: "GET", token: token)
        do {
            return try JSONDecoder().decode(ServerStats.self, from: data)
        } catch {
            throw TranscriptionError.invalidResponse
        }
    }

    /// Frontmost-app label sent with Mac dictations: trimmed, capped at 128 characters, nil when empty.
    static func normalizedAppName(_ raw: String?) -> String? {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(128))
    }

    public func listAdminUsers(baseURL: String, token: String) async throws -> [AdminUserSummary] {
        let endpoint = try Self.endpointURL(baseURL: baseURL, path: "/v1/admin/users")
        let data = try await authorizedJSONRequest(url: endpoint, method: "GET", token: token)
        do {
            return try JSONDecoder().decode(AdminUsersListResponse.self, from: data).users
        } catch {
            throw TranscriptionError.invalidResponse
        }
    }

    public func createAdminUser(
        baseURL: String,
        token: String,
        email: String,
        displayName: String
    ) async throws -> AdminCreateUserResponse {
        struct Body: Encodable {
            let email: String
            let display_name: String
        }
        let endpoint = try Self.endpointURL(baseURL: baseURL, path: "/v1/admin/users")
        let data = try await sendJSON(
            url: endpoint,
            method: "POST",
            token: token.trimmingCharacters(in: .whitespacesAndNewlines),
            body: Body(
                email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                display_name: displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        )
        do {
            return try JSONDecoder().decode(AdminCreateUserResponse.self, from: data)
        } catch {
            throw TranscriptionError.invalidResponse
        }
    }

    public func listHistory(
        baseURL: String,
        token: String,
        limit: Int = 200,
        offset: Int = 0,
        query: String? = nil,
        since: String? = nil
    ) async throws -> ServerHistoryListResponse {
        let endpoint = try Self.endpointURL(baseURL: baseURL, path: "/v1/history")
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        var queryItems = [
            URLQueryItem(name: "limit", value: String(max(1, limit))),
            URLQueryItem(name: "offset", value: String(max(0, offset))),
        ]
        let trimmedQuery = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedQuery.isEmpty {
            queryItems.append(URLQueryItem(name: "q", value: trimmedQuery))
        }
        let trimmedSince = since?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedSince.isEmpty {
            queryItems.append(URLQueryItem(name: "since", value: trimmedSince))
        }
        components?.queryItems = queryItems
        guard let url = components?.url else {
            throw TranscriptionError.invalidResponse
        }
        let data = try await authorizedJSONRequest(url: url, method: "GET", token: token)
        do {
            return try JSONDecoder().decode(ServerHistoryListResponse.self, from: data)
        } catch {
            throw TranscriptionError.invalidResponse
        }
    }

    public func deleteHistoryItem(baseURL: String, token: String, id: String) async throws {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else { return }
        let encoded = trimmedID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? trimmedID
        let endpoint = try Self.endpointURL(baseURL: baseURL, path: "/v1/history/\(encoded)")
        _ = try await sendRequest(
            url: endpoint,
            method: "DELETE",
            token: token.trimmingCharacters(in: .whitespacesAndNewlines),
            bodyData: nil,
            contentType: nil
        )
    }

    public func clearHistory(baseURL: String, token: String) async throws {
        let endpoint = try Self.endpointURL(baseURL: baseURL, path: "/v1/history")
        _ = try await sendRequest(
            url: endpoint,
            method: "DELETE",
            token: token.trimmingCharacters(in: .whitespacesAndNewlines),
            bodyData: nil,
            contentType: nil
        )
    }

    // MARK: - Audio vault (server side)

    private static func pathSegment(_ id: String) -> String {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
            .map { $0.replacingOccurrences(of: "/", with: "%2F") } ?? trimmed
    }

    private func requireToken(_ token: String) throws -> String {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TranscriptionError.missingAPIKey(.talkflowServer) }
        return trimmed
    }

    private func requireID(_ id: String) throws -> String {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TranscriptionError.serverError(statusCode: 0, message: "Identifiant d'enregistrement manquant.")
        }
        return trimmed
    }

    /// File extension for a downloaded audio response: `X-Audio-Format`, then `Content-Type`, then `wav`.
    static func audioFormat(from response: HTTPURLResponse) -> String {
        if let explicit = response.value(forHTTPHeaderField: "X-Audio-Format")?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !explicit.isEmpty {
            return explicit
        }
        let contentType = (response.value(forHTTPHeaderField: "Content-Type") ?? "")
            .split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        switch contentType {
        case "audio/wav", "audio/x-wav", "audio/wave", "audio/vnd.wave": return "wav"
        case "audio/mp4", "audio/m4a", "audio/x-m4a": return "m4a"
        case "audio/aac": return "aac"
        case "audio/mpeg", "audio/mp3": return "mp3"
        case "audio/ogg": return "ogg"
        case "audio/flac", "audio/x-flac": return "flac"
        default: return "wav"
        }
    }

    private func fetchAudio(url: URL, token: String) async throws -> (data: Data, audioFormat: String) {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeoutSeconds
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await executeRawRequestWithResponse(request, endpointPath: url.path, payloadSizeBytes: nil)
        guard !data.isEmpty else { throw TranscriptionError.invalidResponse }
        return (data, Self.audioFormat(from: response))
    }

    private struct RetranscribeBody: Encodable {
        let model: String?
        let style: String?
    }

    /// `GET /v1/history/{id}/audio`: the original audio kept with a history row (`has_audio`).
    public func fetchHistoryAudio(
        baseURL: String,
        token: String,
        recordID: String
    ) async throws -> (data: Data, audioFormat: String) {
        let trimmedToken = try requireToken(token)
        let id = Self.pathSegment(try requireID(recordID))
        let url = try Self.endpointURL(baseURL: baseURL, path: "/v1/history/\(id)/audio")
        return try await fetchAudio(url: url, token: trimmedToken)
    }

    /// `POST /v1/history/{id}/retranscribe`: re-runs transcription on the stored audio and returns the updated row.
    public func retranscribeHistoryRecord(
        baseURL: String,
        token: String,
        recordID: String,
        model: String? = nil,
        style: DictationStyle? = nil
    ) async throws -> ServerHistoryItem {
        let trimmedToken = try requireToken(token)
        let id = Self.pathSegment(try requireID(recordID))
        let url = try Self.endpointURL(baseURL: baseURL, path: "/v1/history/\(id)/retranscribe")
        let trimmedModel = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let data = try await sendJSON(
            url: url,
            method: "POST",
            token: trimmedToken,
            body: RetranscribeBody(
                model: (trimmedModel?.isEmpty ?? true) ? nil : trimmedModel,
                style: style?.rawValue
            ),
            timeoutInterval: timeoutSeconds
        )
        do {
            return try JSONDecoder().decode(ServerHistoryItem.self, from: data)
        } catch {
            throw TranscriptionError.invalidResponse
        }
    }

    /// `GET /v1/audio-backups`: recordings the server holds without a successful transcription.
    public func listAudioBackups(baseURL: String, token: String) async throws -> [ServerAudioBackup] {
        let trimmedToken = try requireToken(token)
        let url = try Self.endpointURL(baseURL: baseURL, path: "/v1/audio-backups")
        let data = try await authorizedJSONRequest(url: url, method: "GET", token: trimmedToken)
        struct Envelope: Decodable { let items: [ServerAudioBackup] }
        if let envelope = try? JSONDecoder().decode(Envelope.self, from: data) {
            return envelope.items
        }
        if let array = try? JSONDecoder().decode([ServerAudioBackup].self, from: data) {
            return array
        }
        throw TranscriptionError.invalidResponse
    }

    /// `POST /v1/audio-backups` (multipart): stores a recording server-side so it survives a local wipe.
    public func uploadAudioBackup(
        baseURL: String,
        token: String,
        audioData: Data,
        audioFormat: String,
        durationSeconds: TimeInterval,
        style: DictationStyle,
        device: String,
        lastError: String
    ) async throws -> ServerAudioBackup {
        let trimmedToken = try requireToken(token)
        let url = try Self.endpointURL(baseURL: baseURL, path: "/v1/audio-backups")
        let boundary = "Boundary-\(UUID().uuidString)"

        var body = Data()
        func appendField(name: String, value: String) {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }
        appendField(name: "style", value: style.rawValue)
        appendField(name: "device", value: device)
        appendField(name: "duration_seconds", value: String(format: "%.2f", max(0, durationSeconds)))
        appendField(name: "last_error", value: String(lastError.prefix(1_000)))

        let ext = audioFormat.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let fileExt = ext.isEmpty ? "wav" : ext
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"audio\"; filename=\"backup.\(fileExt)\"\r\n".utf8))
        body.append(Data("Content-Type: \(TranscriptionClient.audioMimeType(for: fileExt))\r\n\r\n".utf8))
        body.append(audioData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeoutSeconds
        request.setValue("Bearer \(trimmedToken)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let data = try await executeRawRequest(request, endpointPath: url.path, payloadSizeBytes: audioData.count)
        do {
            return try JSONDecoder().decode(ServerAudioBackup.self, from: data)
        } catch {
            throw TranscriptionError.invalidResponse
        }
    }

    /// `GET /v1/audio-backups/{id}/audio`
    public func fetchAudioBackupAudio(
        baseURL: String,
        token: String,
        backupID: String
    ) async throws -> (data: Data, audioFormat: String) {
        let trimmedToken = try requireToken(token)
        let id = Self.pathSegment(try requireID(backupID))
        let url = try Self.endpointURL(baseURL: baseURL, path: "/v1/audio-backups/\(id)/audio")
        return try await fetchAudio(url: url, token: trimmedToken)
    }

    /// `POST /v1/audio-backups/{id}/transcribe`: transcribes a stored backup (the server creates the history row).
    public func transcribeAudioBackup(
        baseURL: String,
        token: String,
        backupID: String,
        model: String? = nil,
        style: DictationStyle? = nil
    ) async throws -> ServerTranscriptionResult {
        let trimmedToken = try requireToken(token)
        let id = Self.pathSegment(try requireID(backupID))
        let url = try Self.endpointURL(baseURL: baseURL, path: "/v1/audio-backups/\(id)/transcribe")
        let trimmedModel = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let data = try await sendJSON(
            url: url,
            method: "POST",
            token: trimmedToken,
            body: RetranscribeBody(
                model: (trimmedModel?.isEmpty ?? true) ? nil : trimmedModel,
                style: style?.rawValue
            ),
            timeoutInterval: timeoutSeconds
        )
        return try Self.decodeTranscriptionResult(data)
    }

    /// `DELETE /v1/audio-backups/{id}`
    public func deleteAudioBackup(baseURL: String, token: String, backupID: String) async throws {
        let trimmedToken = try requireToken(token)
        let id = Self.pathSegment(try requireID(backupID))
        let url = try Self.endpointURL(baseURL: baseURL, path: "/v1/audio-backups/\(id)")
        _ = try await sendRequest(url: url, method: "DELETE", token: trimmedToken, bodyData: nil, contentType: nil)
    }

    public func patchAdminUser(
        baseURL: String,
        token: String,
        userID: String,
        disabled: Bool? = nil,
        resetPassword: Bool? = nil
    ) async throws -> AdminPatchUserResponse {
        struct Body: Encodable {
            let disabled: Bool?
            let reset_password: Bool?
        }
        let trimmedUserID = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        let encodedUserID = trimmedUserID.addingPercentEncoding(withAllowedCharacters: allowed) ?? trimmedUserID
        let endpoint = try Self.endpointURL(baseURL: baseURL, path: "/v1/admin/users/\(encodedUserID)")
        let data = try await sendJSON(
            url: endpoint,
            method: "PATCH",
            token: token.trimmingCharacters(in: .whitespacesAndNewlines),
            body: Body(disabled: disabled, reset_password: resetPassword)
        )
        do {
            return try JSONDecoder().decode(AdminPatchUserResponse.self, from: data)
        } catch {
            throw TranscriptionError.invalidResponse
        }
    }

    /// Best-effort `GET /health` that opens the TLS/HTTP2 connection while the user is still speaking.
    public func warmUpConnection(baseURL: String) async {
        guard let endpoint = try? Self.endpointURL(baseURL: baseURL, path: "/health") else { return }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.timeoutInterval = 5
        _ = try? await session.data(for: request)
    }

    private static let iso8601Style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    static func iso8601String(from date: Date) -> String {
        date.formatted(iso8601Style)
    }

    // MARK: - HTTP

    static func endpointURL(baseURL: String, path: String) throws -> URL {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty,
              let url = URL(string: "\(trimmed)\(path)"),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              !host.isEmpty
        else {
            throw TranscriptionError.serverError(statusCode: 0, message: "URL du serveur TalkFlow invalide.")
        }
        let isLocalLoopback = (host == "127.0.0.1" || host == "localhost")
        guard scheme == "https" || (scheme == "http" && isLocalLoopback) else {
            throw TranscriptionError.serverError(statusCode: 0, message: "Connexion HTTPS obligatoire pour le serveur TalkFlow.")
        }
        return url
    }

    private func authorizedJSONRequest(url: URL, method: String, token: String) async throws -> Data {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TranscriptionError.missingAPIKey(.talkflowServer)
        }
        return try await sendRequest(url: url, method: method, token: trimmed, bodyData: nil, contentType: nil)
    }

    private func sendJSON<T: Encodable>(
        url: URL,
        method: String,
        token: String?,
        body: T,
        timeoutInterval: TimeInterval? = nil
    ) async throws -> Data {
        let encoded = try JSONEncoder().encode(body)
        return try await sendRequest(
            url: url,
            method: method,
            token: token,
            bodyData: encoded,
            contentType: "application/json",
            timeoutInterval: timeoutInterval
        )
    }

    private func sendRequest(
        url: URL,
        method: String,
        token: String?,
        bodyData: Data?,
        contentType: String?,
        timeoutInterval: TimeInterval? = nil
    ) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeoutInterval ?? min(timeoutSeconds, 30)
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let contentType {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        request.httpBody = bodyData

        return try await executeRawRequest(request, endpointPath: url.path, payloadSizeBytes: nil)
    }

    private func executeRawRequest(
        _ request: URLRequest,
        endpointPath: String,
        payloadSizeBytes: Int?
    ) async throws -> Data {
        try await executeRawRequestWithResponse(request, endpointPath: endpointPath, payloadSizeBytes: payloadSizeBytes).data
    }

    private func executeRawRequestWithResponse(
        _ request: URLRequest,
        endpointPath: String,
        payloadSizeBytes: Int?
    ) async throws -> (data: Data, response: HTTPURLResponse) {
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
            if httpResponse.statusCode == 413, let payloadSizeBytes {
                throw TranscriptionError.audioTooLarge(
                    sizeMB: Double(payloadSizeBytes) / (1024.0 * 1024.0),
                    maxMB: TranscriptionClient.defaultMaxAudioBytes / (1024 * 1024)
                )
            }
            throw Self.mapServerHTTPError(statusCode: httpResponse.statusCode, data: data, path: endpointPath)
        }
        return (data, httpResponse)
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

    static func mapServerHTTPError(statusCode: Int, data: Data, path: String) -> TranscriptionError {
        let message = Self.extractAPIErrorMessage(from: data)
        switch statusCode {
        case 401:
            if path.hasSuffix("/v1/auth/login") {
                return .invalidCredentials
            }
            return .sessionExpired(.talkflowServer)
        case 413:
            return .audioTooLarge(sizeMB: 0, maxMB: TranscriptionClient.defaultMaxAudioBytes / (1024 * 1024))
        case 429:
            if !message.isEmpty {
                return .serverError(statusCode: statusCode, message: message)
            }
            return .quotaExceeded(.talkflowServer)
        case 403:
            if !message.isEmpty {
                return .serverError(statusCode: statusCode, message: message)
            }
            return .serverError(statusCode: statusCode, message: "Accès refusé.")
        case 409:
            return .serverError(
                statusCode: statusCode,
                message: message.isEmpty ? "Conflit de version avec le serveur." : message
            )
        case 410:
            return .serverError(
                statusCode: statusCode,
                message: message.isEmpty ? "Cette réunion a été supprimée sur le serveur." : message
            )
        default:
            return .serverError(statusCode: statusCode, message: message)
        }
    }

    static func extractAPIErrorMessage(from data: Data) -> String {
        if let fastAPI = try? JSONDecoder().decode(FastAPIErrorEnvelope.self, from: data),
           let detail = fastAPI.detail,
           !detail.isEmpty {
            return detail
        }
        if let validation = try? JSONDecoder().decode(FastAPIValidationEnvelope.self, from: data) {
            let messages = validation.detail.compactMap { item -> String? in
                let msg = item.msg?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !msg.isEmpty else { return nil }
                let field = (item.loc ?? []).compactMap(\.label).filter { $0 != "body" && $0 != "query" && $0 != "path" }.last
                if let field, !field.isEmpty {
                    return "\(field) : \(msg)"
                }
                return msg
            }
            if !messages.isEmpty {
                return messages.joined(separator: " ; ")
            }
        }
        if let envelope = try? JSONDecoder().decode(OpenAIErrorEnvelope.self, from: data),
           let message = envelope.error?.message,
           !message.isEmpty {
            return message
        }
        if let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            return String(raw.prefix(400))
        }
        return ""
    }
}

private struct FastAPIErrorEnvelope: Decodable {
    let detail: String?
}

/// FastAPI 422 body: `{"detail": [{"loc": ["body", "email"], "msg": "...", "type": "..."}]}`.
private struct FastAPIValidationEnvelope: Decodable {
    struct Item: Decodable {
        let loc: [LocElement]?
        let msg: String?
    }

    enum LocElement: Decodable {
        case string(String)
        case int(Int)

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let s = try? c.decode(String.self) {
                self = .string(s)
            } else {
                self = .int(try c.decode(Int.self))
            }
        }

        var label: String? {
            if case .string(let s) = self { return s }
            return nil
        }
    }

    let detail: [Item]
}

private struct OpenAIErrorEnvelope: Decodable {
    let error: OpenAIErrorBody?
}

private struct OpenAIErrorBody: Decodable {
    let message: String?
}

private struct MeetingParticipantWire: Codable {
    let name: String
    let role: String?
}

private struct ServerMeetingUsageWire: Codable {
    let input_tokens: Int?
    let output_tokens: Int?
    let total_tokens: Int?
    let estimated_cost_usd: Double?

    func toDomain() -> MeetingTokenUsage {
        let input = input_tokens ?? 0
        let output = output_tokens ?? 0
        let total = total_tokens ?? (input + output)
        return MeetingTokenUsage(
            inputTokens: input,
            outputTokens: output,
            totalTokens: total,
            estimatedCostUSD: estimated_cost_usd ?? 0
        )
    }
}

private struct ServerMeetingSegmentWire: Codable {
    let start_seconds: Double
    let end_seconds: Double
    let speaker: String
    let text: String
}

private struct ServerMeetingChunkResponseWire: Decodable {
    let segments: [ServerMeetingSegmentWire]
    let provider: String?
    let model: String?
    let usage: ServerMeetingUsageWire?
}

private struct ServerMeetingActionItemWire: Codable {
    let owner: String
    let task: String
    let due: String?
}

private struct ServerMeetingSummaryResponseWire: Decodable {
    let title: String
    let executive_summary: String
    let key_points: [String]?
    let decisions: [String]?
    let action_items: [ServerMeetingActionItemWire]?
    let provider: String?
    let model: String?
    let usage: ServerMeetingUsageWire?
}

private struct ServerMeetingSpeakerMappingWire: Decodable {
    let from_label: String
    let to_speaker: String
}

private struct ServerMeetingSpeakerOverrideWire: Decodable {
    let index: Int
    let speaker: String
}

private struct ServerMeetingReconcileResponseWire: Decodable {
    let speaker_map: [ServerMeetingSpeakerMappingWire]?
    let segment_overrides: [ServerMeetingSpeakerOverrideWire]?
    let notes: String?
    let provider: String?
    let model: String?
    let usage: ServerMeetingUsageWire?
}

private struct ServerMeetingSummaryWire: Codable {
    let title: String
    let executive_summary: String
    let key_points: [String]?
    let decisions: [String]?
    let action_items: [ServerMeetingActionItemWire]?
}

private struct ServerMeetingUpsertRequestWire: Encodable {
    let created_at: String
    let source_file_name: String
    let duration_seconds: Double
    let participants: [MeetingParticipantWire]
    let meeting_context: String
    let model: String
    let segments: [ServerMeetingSegmentWire]
    let summary: ServerMeetingSummaryWire
    let actual_usage: ServerMeetingUsageWire?
    let reconciliation_notes: String?
    let expected_revision: Int?
}

private struct ServerMeetingRecordWire: Decodable {
    let id: String
    let created_at: String
    let updated_at: String?
    let source_file_name: String
    let duration_seconds: Double
    let participants: [MeetingParticipantWire]?
    let meeting_context: String?
    let model: String
    let segments: [ServerMeetingSegmentWire]?
    let summary: ServerMeetingSummaryWire
    let actual_usage: ServerMeetingUsageWire?
    let reconciliation_notes: String?
    let revision: Int?

    func toDomain() -> MeetingRecord? {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty,
              let createdAt = ServerHistoryMapper.parseCreatedAt(created_at)
        else {
            return nil
        }
        let resolvedID = UUID(uuidString: trimmedID) ?? ServerHistoryMapper.uuid(from: trimmedID)
        let updatedAt = updated_at.flatMap(ServerHistoryMapper.parseCreatedAt)

        let domainParticipants = (participants ?? []).map {
            MeetingParticipant(name: $0.name, role: $0.role)
        }
        let domainSegments = (segments ?? []).map {
            MeetingSegment(
                startSeconds: $0.start_seconds,
                endSeconds: $0.end_seconds,
                speaker: $0.speaker,
                text: $0.text
            )
        }
        let domainActions = (summary.action_items ?? []).map {
            MeetingActionItem(owner: $0.owner, task: $0.task, due: $0.due)
        }
        let domainSummary = MeetingSummary(
            title: summary.title,
            executiveSummary: summary.executive_summary,
            keyPoints: summary.key_points ?? [],
            decisions: summary.decisions ?? [],
            actionItems: domainActions
        )

        return MeetingRecord(
            id: resolvedID,
            createdAt: createdAt,
            updatedAt: updatedAt,
            sourceFileName: source_file_name,
            durationSeconds: duration_seconds,
            participants: domainParticipants,
            meetingContext: meeting_context ?? "",
            model: model,
            segments: domainSegments,
            summary: domainSummary,
            actualUsage: actual_usage?.toDomain(),
            reconciliationNotes: reconciliation_notes,
            revision: revision ?? 1
        )
    }
}

private struct ServerMeetingsListResponseWire: Decodable {
    let items: [ServerMeetingRecordWire]
    let total: Int
    let deleted_ids: [String]?
}