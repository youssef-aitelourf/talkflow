import Foundation
import Network

public enum FlowSessionStatus: String, Codable, Equatable, Sendable {
    case idle
    case recording
    case transcribing
}

public struct FlowHealthResponse: Codable, Equatable, Sendable {
    public let active: Bool
    public let status: FlowSessionStatus
    public let elapsedSeconds: Int
    /// Music standby is ready: the keyboard should prefer the host for recording.
    public let recordsWithMusic: Bool

    public init(active: Bool, status: FlowSessionStatus, elapsedSeconds: Int = 0, recordsWithMusic: Bool = false) {
        self.active = active
        self.status = status
        self.elapsedSeconds = elapsedSeconds
        self.recordsWithMusic = recordsWithMusic
    }

    private enum CodingKeys: String, CodingKey {
        case active, status, elapsedSeconds, recordsWithMusic
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.active = try container.decode(Bool.self, forKey: .active)
        self.status = try container.decode(FlowSessionStatus.self, forKey: .status)
        self.elapsedSeconds = try container.decode(Int.self, forKey: .elapsedSeconds)
        self.recordsWithMusic = try container.decodeIfPresent(Bool.self, forKey: .recordsWithMusic) ?? false
    }
}

public struct FlowActionResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let text: String?
    public let error: String?
    public let needsForeground: Bool
    public let payloadID: String?

    public init(
        ok: Bool,
        text: String? = nil,
        error: String? = nil,
        needsForeground: Bool = false,
        payloadID: String? = nil
    ) {
        self.ok = ok
        self.text = text
        self.error = error
        self.needsForeground = needsForeground
        self.payloadID = payloadID
    }

    private enum CodingKeys: String, CodingKey {
        case ok, text, error, needsForeground, payloadID
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try container.decode(Bool.self, forKey: .ok)
        self.text = try container.decodeIfPresent(String.self, forKey: .text)
        self.error = try container.decodeIfPresent(String.self, forKey: .error)
        self.needsForeground = try container.decodeIfPresent(Bool.self, forKey: .needsForeground) ?? false
        self.payloadID = try container.decodeIfPresent(String.self, forKey: .payloadID)
    }
}

public enum FlowConfigFetchResult: Equatable, Sendable {
    case config(SharedKeyboardTranscriptionConfig)
    case noSession
    case unauthorized
    case unreachable
}

/// User-facing guidance for the keyboard when it has no usable session yet.
/// Distinguishes an unpaired keyboard (the app is running and logged in, but rejects this keyboard's token)
/// from a logged-out account (HTTP 404) or a host app that isn't reachable.
public enum KeyboardConnectionPrompt: Equatable, Sendable {
    case connected
    case pairKeyboard
    case signIn
    case openApp

    public var message: String? {
        switch self {
        case .connected:
            return nil
        case .pairKeyboard:
            return "Appaire ce clavier dans TalkFlow"
        case .signIn:
            return "Connecte-toi dans l'app TalkFlow"
        case .openApp:
            return "Ouvre TalkFlow pour te connecter"
        }
    }

    public static func resolve(
        configResult: FlowConfigFetchResult?,
        hasUsableConfig: Bool,
        hasRemoteSession: Bool
    ) -> KeyboardConnectionPrompt {
        if hasUsableConfig || hasRemoteSession {
            return .connected
        }
        switch configResult {
        case .config?:
            return .connected
        case .unauthorized?:
            return .pairKeyboard
        case .noSession?:
            return .signIn
        case .unreachable?, .none:
            return .openApp
        }
    }
}

/// Audio recorded by the keyboard (or kept by the host) pushed through the loopback bridge so the host app
/// can store it in its audio vault without an App Group.
public struct FlowAudioBackupPayload: Sendable, Equatable {
    public let id: UUID
    public let audioData: Data
    public let audioFormat: String
    public let durationSeconds: TimeInterval
    public let style: DictationStyle
    public let status: SavedAudioStatus
    public let lastError: String
    public let transcriptionText: String?
    public let serverRecordID: String?

    public init(
        id: UUID,
        audioData: Data,
        audioFormat: String = "wav",
        durationSeconds: TimeInterval,
        style: DictationStyle,
        status: SavedAudioStatus = .pending,
        lastError: String = "",
        transcriptionText: String? = nil,
        serverRecordID: String? = nil
    ) {
        self.id = id
        self.audioData = audioData
        self.audioFormat = audioFormat
        self.durationSeconds = durationSeconds
        self.style = style
        self.status = status
        self.lastError = lastError
        self.transcriptionText = transcriptionText
        self.serverRecordID = serverRecordID
    }
}

public protocol FlowSessionRequestHandling: Sendable {
    func handleHealth() async -> FlowHealthResponse
    func handleStart(style: DictationStyle?) async -> FlowActionResponse
    func handleStop() async -> FlowActionResponse
    func handleCancel() async -> FlowActionResponse
    func handleConfig() async -> SharedKeyboardTranscriptionConfig?
    func handleAudioBackup(_ payload: FlowAudioBackupPayload) async -> FlowActionResponse
}

public extension FlowSessionRequestHandling {
    func handleConfig() async -> SharedKeyboardTranscriptionConfig? { nil }
    func handleAudioBackup(_ payload: FlowAudioBackupPayload) async -> FlowActionResponse {
        FlowActionResponse(ok: false, error: "Unsupported")
    }
}

/// Lightweight loopback-only HTTP server (127.0.0.1) allowing TalkFlowKeyboard
/// to trigger in-place recording and receive cleaned text without leaving the host app.
public final class FlowSessionServer: @unchecked Sendable {
    public static let defaultPort: UInt16 = 48921
    public static let authHeaderName = "X-TalkFlow-Bridge-Token"

    private let port: UInt16
    private let authToken: String
    private let additionalAuthTokens: [String]
    private let handler: any FlowSessionRequestHandling
    private let queue = DispatchQueue(label: "com.youssef.talkflow.flowserver")
    private let lock = NSLock()
    private var listener: NWListener?
    private var boundPort: UInt16?

    public init(
        port: UInt16 = FlowSessionServer.defaultPort,
        authToken: String,
        additionalAuthTokens: [String] = [],
        handler: any FlowSessionRequestHandling
    ) {
        self.port = port
        self.authToken = authToken
        self.additionalAuthTokens = additionalAuthTokens
        self.handler = handler
    }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return listener != nil
    }

    public var activePort: UInt16? {
        lock.lock()
        defer { lock.unlock() }
        return boundPort
    }

    public func start() throws {
        stop()

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: .ipv4(.loopback),
            port: port == 0 ? .any : NWEndpoint.Port(rawValue: port)!
        )

        let newListener = try NWListener(using: params)
        newListener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.lock.lock()
                if self.listener === newListener {
                    self.boundPort = newListener.port?.rawValue
                }
                self.lock.unlock()
            case .failed, .cancelled:
                self.lock.lock()
                if self.listener === newListener {
                    self.listener = nil
                    self.boundPort = nil
                }
                self.lock.unlock()
            default:
                break
            }
        }
        newListener.newConnectionHandler = { [weak self] connection in
            self?.handleConnection(connection)
        }

        lock.lock()
        self.listener = newListener
        lock.unlock()

        newListener.start(queue: queue)
    }

    public func stop() {
        lock.lock()
        let current = listener
        listener = nil
        boundPort = nil
        lock.unlock()
        current?.cancel()
    }

    /// Maximum size of the request line + headers.
    static let maxHeaderBytes = 16 * 1024
    /// Maximum accepted `Content-Length` (audio backups).
    static let maxBodyBytes = 25 * 1024 * 1024

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequest(on: connection, buffer: Data())
    }

    private func respond(_ connection: NWConnection, statusCode: Int, error: String) {
        let body = (try? JSONEncoder().encode(FlowActionResponse(ok: false, error: error))) ?? Data("{}".utf8)
        let response = Self.buildHTTPResponse(statusCode: statusCode, jsonBody: body)
        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    /// Accumulates chunks on `queue` until the headers (`\r\n\r\n`) and `Content-Length` body bytes are complete.
    private func receiveRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var buffer = buffer
            if let data { buffer.append(data) }

            let terminator = Data("\r\n\r\n".utf8)
            guard let headerRange = buffer.range(of: terminator) else {
                if buffer.count > Self.maxHeaderBytes {
                    self.respond(connection, statusCode: 431, error: "Headers too large")
                } else if error != nil || isComplete {
                    connection.cancel()
                } else {
                    self.receiveRequest(on: connection, buffer: buffer)
                }
                return
            }
            guard headerRange.lowerBound <= Self.maxHeaderBytes,
                  let head = String(data: buffer.subdata(in: 0..<headerRange.lowerBound), encoding: .utf8)
            else {
                self.respond(connection, statusCode: 400, error: "Bad request")
                return
            }

            let lines = head.components(separatedBy: "\r\n")
            let parts = (lines.first ?? "").split(separator: " ")
            let method = parts.first.map(String.init) ?? "GET"
            let target = parts.count > 1 ? String(parts[1]) : "/"

            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                if line.isEmpty { break }
                if let sep = line.firstIndex(of: ":") {
                    let name = String(line[..<sep]).trimmingCharacters(in: .whitespaces).lowercased()
                    let val = String(line[line.index(after: sep)...]).trimmingCharacters(in: .whitespaces)
                    headers[name] = val
                }
            }

            var contentLength = 0
            if let rawLength = headers["content-length"] {
                guard let parsed = Int(rawLength), parsed >= 0 else {
                    self.respond(connection, statusCode: 400, error: "Bad Content-Length")
                    return
                }
                contentLength = parsed
            }
            if contentLength > Self.maxBodyBytes {
                self.respond(connection, statusCode: 413, error: "Payload too large")
                return
            }

            let bodyStart = headerRange.upperBound
            let needed = bodyStart + contentLength
            if buffer.count < needed {
                if error != nil || isComplete {
                    connection.cancel()
                } else {
                    self.receiveRequest(on: connection, buffer: buffer)
                }
                return
            }
            let body = buffer.subdata(in: bodyStart..<needed)

            Task {
                let (statusCode, bodyData) = await self.route(method: method, target: target, headers: headers, body: body)
                let response = Self.buildHTTPResponse(statusCode: statusCode, jsonBody: bodyData)
                connection.send(content: response, completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
        }
    }

    private func route(method: String, target: String, headers: [String: String], body bodyData: Data = Data()) async -> (Int, Data) {
        let encoder = JSONEncoder()

        // Block any cross-origin browser / WebView CSRF attempts against 127.0.0.1
        if headers["origin"] != nil {
            let err = FlowActionResponse(ok: false, error: "Forbidden origin")
            return (403, (try? encoder.encode(err)) ?? Data("{}".utf8))
        }

        // Require per-install shared bridge token on every loopback request
        let provided = headers[Self.authHeaderName.lowercased()] ?? ""
        let matchesPrimary = !authToken.isEmpty && Self.constantTimeEqual(provided, authToken)
        let matchesAdditional = additionalAuthTokens.contains { !$0.isEmpty && Self.constantTimeEqual(provided, $0) }
        guard matchesPrimary || matchesAdditional else {
            let err = FlowActionResponse(ok: false, error: "Unauthorized")
            return (401, (try? encoder.encode(err)) ?? Data("{}".utf8))
        }

        let components = URLComponents(string: "http://127.0.0.1\(target)")
        let path = components?.path ?? "/"

        switch (method.uppercased(), path) {
        case ("GET", "/health"):
            let resp = await handler.handleHealth()
            return (200, (try? encoder.encode(resp)) ?? Data("{}".utf8))

        case ("GET", "/config"):
            if let cfg = await handler.handleConfig(), let data = try? encoder.encode(cfg) {
                return (200, data)
            }
            let err = FlowActionResponse(ok: false, error: "Config unavailable")
            return (404, (try? encoder.encode(err)) ?? Data("{}".utf8))

        case ("POST", "/start"):
            let styleParam = components?.queryItems?.first(where: { $0.name == "style" })?.value
            let style = styleParam.flatMap(DictationStyle.init(rawValue:))
            let resp = await handler.handleStart(style: style)
            return (resp.ok ? 200 : 400, (try? encoder.encode(resp)) ?? Data("{}".utf8))

        case ("POST", "/stop"):
            let resp = await handler.handleStop()
            return (resp.ok ? 200 : 500, (try? encoder.encode(resp)) ?? Data("{}".utf8))

        case ("POST", "/cancel"):
            let resp = await handler.handleCancel()
            return (200, (try? encoder.encode(resp)) ?? Data("{}".utf8))

        case ("POST", "/audio-backup"):
            func query(_ name: String) -> String? {
                components?.queryItems?.first(where: { $0.name == name })?.value
            }
            guard !bodyData.isEmpty else {
                let err = FlowActionResponse(ok: false, error: "Empty audio")
                return (400, (try? encoder.encode(err)) ?? Data("{}".utf8))
            }
            guard let idString = query("id"), let id = UUID(uuidString: idString) else {
                let err = FlowActionResponse(ok: false, error: "Missing id")
                return (400, (try? encoder.encode(err)) ?? Data("{}".utf8))
            }
            let payload = FlowAudioBackupPayload(
                id: id,
                audioData: bodyData,
                audioFormat: query("format").flatMap { $0.isEmpty ? nil : $0 } ?? "wav",
                durationSeconds: query("duration").flatMap(Double.init) ?? 0,
                style: query("style").flatMap(DictationStyle.init(rawValue:)) ?? .natural,
                status: query("status").flatMap(SavedAudioStatus.init(rawValue:)) ?? .pending,
                lastError: String((query("error") ?? "").prefix(1_000)),
                transcriptionText: query("text").map { String($0.prefix(4_000)) },
                serverRecordID: query("server_id").flatMap { $0.isEmpty ? nil : $0 }
            )
            let resp = await handler.handleAudioBackup(payload)
            return (resp.ok ? 200 : 400, (try? encoder.encode(resp)) ?? Data("{}".utf8))

        default:
            let err = FlowActionResponse(ok: false, error: "Not found")
            return (404, (try? encoder.encode(err)) ?? Data("{}".utf8))
        }
    }

    private static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[i] ^ b[i]
        }
        return diff == 0
    }

    private static func buildHTTPResponse(statusCode: Int, jsonBody: Data) -> Data {
        let reason: String
        switch statusCode {
        case 200: reason = "OK"
        case 400: reason = "Bad Request"
        case 401: reason = "Unauthorized"
        case 403: reason = "Forbidden"
        case 404: reason = "Not Found"
        case 413: reason = "Payload Too Large"
        case 431: reason = "Request Header Fields Too Large"
        default: reason = "Internal Server Error"
        }

        let header = "HTTP/1.1 \(statusCode) \(reason)\r\n"
            + "Content-Type: application/json\r\n"
            + "Content-Length: \(jsonBody.count)\r\n"
            + "Connection: close\r\n\r\n"

        var output = Data(header.utf8)
        output.append(jsonBody)
        return output
    }
}

public struct FlowSessionClient: Sendable {
    private let port: UInt16
    private let authToken: String
    private let session: URLSession

    public init(
        port: UInt16 = FlowSessionServer.defaultPort,
        authToken: String,
        session: URLSession = .shared
    ) {
        self.port = port
        self.authToken = authToken
        self.session = session
    }

    private func authorizedRequest(url: URL, method: String, timeout: TimeInterval) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue(authToken, forHTTPHeaderField: FlowSessionServer.authHeaderName)
        return req
    }

    public func checkHealth(timeout: TimeInterval = 0.35) async -> FlowHealthResponse? {
        guard let url = URL(string: "http://127.0.0.1:\(port)/health") else { return nil }
        let req = authorizedRequest(url: url, method: "GET", timeout: timeout)
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse,
              http.statusCode == 200,
              let decoded = try? JSONDecoder().decode(FlowHealthResponse.self, from: data)
        else {
            return nil
        }
        return decoded
    }

    public func fetchConfigResult(timeout: TimeInterval = 0.5) async -> FlowConfigFetchResult {
        guard let url = URL(string: "http://127.0.0.1:\(port)/config") else { return .unreachable }
        let req = authorizedRequest(url: url, method: "GET", timeout: timeout)
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse
        else {
            return .unreachable
        }
        switch http.statusCode {
        case 200:
            if let decoded = try? JSONDecoder().decode(SharedKeyboardTranscriptionConfig.self, from: data) {
                return .config(decoded)
            }
            return .unreachable
        case 401, 403:
            return .unauthorized
        case 404:
            return .noSession
        default:
            return .unreachable
        }
    }

    public func fetchConfig(timeout: TimeInterval = 0.5) async -> SharedKeyboardTranscriptionConfig? {
        if case .config(let config) = await fetchConfigResult(timeout: timeout) {
            return config
        }
        return nil
    }

    public func startRecording(style: DictationStyle, timeout: TimeInterval = 2.0) async -> FlowActionResponse? {
        guard let url = URL(string: "http://127.0.0.1:\(port)/start?style=\(style.rawValue)") else { return nil }
        let req = authorizedRequest(url: url, method: "POST", timeout: timeout)
        guard let (data, _) = try? await session.data(for: req),
              let decoded = try? JSONDecoder().decode(FlowActionResponse.self, from: data)
        else {
            return nil
        }
        return decoded
    }

    public func stopAndTranscribe(timeout: TimeInterval = 100.0) async -> FlowActionResponse? {
        guard let url = URL(string: "http://127.0.0.1:\(port)/stop") else { return nil }
        let req = authorizedRequest(url: url, method: "POST", timeout: timeout)
        guard let (data, _) = try? await session.data(for: req),
              let decoded = try? JSONDecoder().decode(FlowActionResponse.self, from: data)
        else {
            return nil
        }
        return decoded
    }

    public func cancelRecording(timeout: TimeInterval = 2.0) async -> FlowActionResponse? {
        guard let url = URL(string: "http://127.0.0.1:\(port)/cancel") else { return nil }
        let req = authorizedRequest(url: url, method: "POST", timeout: timeout)
        guard let (data, _) = try? await session.data(for: req),
              let decoded = try? JSONDecoder().decode(FlowActionResponse.self, from: data)
        else {
            return nil
        }
        return decoded
    }

    /// Pushes a recording to the host app's audio vault (`POST /audio-backup`, raw audio bytes as body).
    public func uploadAudioBackup(_ payload: FlowAudioBackupPayload, timeout: TimeInterval = 15.0) async -> Bool {
        guard var components = URLComponents(string: "http://127.0.0.1:\(port)/audio-backup") else { return false }
        var items = [
            URLQueryItem(name: "id", value: payload.id.uuidString),
            URLQueryItem(name: "format", value: payload.audioFormat),
            URLQueryItem(name: "duration", value: String(payload.durationSeconds)),
            URLQueryItem(name: "style", value: payload.style.rawValue),
            URLQueryItem(name: "status", value: payload.status.rawValue)
        ]
        if !payload.lastError.isEmpty {
            items.append(URLQueryItem(name: "error", value: String(payload.lastError.prefix(1_000))))
        }
        if let serverID = payload.serverRecordID, !serverID.isEmpty {
            items.append(URLQueryItem(name: "server_id", value: serverID))
        }
        if let text = payload.transcriptionText, !text.isEmpty {
            // Keep the request line well under the server's 16 KB header cap.
            var trimmed = String(text.prefix(4_000))
            while !trimmed.isEmpty {
                var candidate = components
                candidate.queryItems = items + [URLQueryItem(name: "text", value: trimmed)]
                if (candidate.url?.absoluteString.utf8.count ?? .max) <= 12_000 { break }
                trimmed = String(trimmed.prefix(trimmed.count / 2))
            }
            if !trimmed.isEmpty { items.append(URLQueryItem(name: "text", value: trimmed)) }
        }
        components.queryItems = items
        guard let url = components.url else { return false }

        var req = authorizedRequest(url: url, method: "POST", timeout: timeout)
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.httpBody = payload.audioData
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse,
              http.statusCode == 200,
              let decoded = try? JSONDecoder().decode(FlowActionResponse.self, from: data)
        else {
            return false
        }
        return decoded.ok
    }
}
