import Foundation

/// Result of `POST /v1/transcribe`: the text and the id of the history row the server created.
public struct ServerTranscriptionResult: Equatable, Sendable {
    public let text: String
    /// Raw server id (lowercase UUID string) of the created history record, when the server returns it.
    public let id: String?

    public init(text: String, id: String?) {
        self.text = text
        self.id = id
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

    public func updateProfileModel(
        baseURL: String,
        token: String,
        model: String
    ) async throws -> ServerUserProfile {
        struct Body: Encodable {
            let model: String
        }
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TranscriptionError.serverError(statusCode: 0, message: "Modèle vide.")
        }
        let endpoint = try Self.endpointURL(baseURL: baseURL, path: "/v1/profile")
        let data = try await sendJSON(
            url: endpoint,
            method: "PUT",
            token: token.trimmingCharacters(in: .whitespacesAndNewlines),
            body: Body(model: trimmed)
        )
        do {
            return try JSONDecoder().decode(ServerUserProfile.self, from: data)
        } catch {
            throw TranscriptionError.invalidResponse
        }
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
        app: String? = nil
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
        body.append(Data("Content-Disposition: form-data; name=\"audio\"; filename=\"dictation.wav\"\r\n".utf8))
        body.append(Data("Content-Type: audio/wav\r\n\r\n".utf8))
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

        struct Response: Decodable {
            let text: String
            let id: String?
        }
        do {
            let decoded = try JSONDecoder().decode(Response.self, from: data)
            let id = decoded.id?.trimmingCharacters(in: .whitespacesAndNewlines)
            return ServerTranscriptionResult(text: decoded.text, id: (id?.isEmpty ?? true) ? nil : id)
        } catch {
            throw TranscriptionError.invalidResponse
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
        query: String? = nil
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
        body: T
    ) async throws -> Data {
        let encoded = try JSONEncoder().encode(body)
        return try await sendRequest(
            url: url,
            method: method,
            token: token,
            bodyData: encoded,
            contentType: "application/json"
        )
    }

    private func sendRequest(
        url: URL,
        method: String,
        token: String?,
        bodyData: Data?,
        contentType: String?
    ) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = min(timeoutSeconds, 30)
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let contentType {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        request.httpBody = bodyData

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
            throw Self.mapServerHTTPError(statusCode: httpResponse.statusCode, data: data, path: url.path)
        }
        return data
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