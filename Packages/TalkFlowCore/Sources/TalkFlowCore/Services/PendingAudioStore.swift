import Foundation

/// Lifecycle of an audio file kept in the vault.
public enum SavedAudioStatus: String, Codable, Equatable, Sendable {
    /// Transcription failed or has not happened yet: the audio is the only copy of the dictation.
    case pending
    /// Transcription succeeded: the audio is kept as a recoverable backup (never deleted automatically on success).
    case transcribed
}

public struct PendingAudioRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public let durationSeconds: TimeInterval
    public let style: DictationStyle
    public let audioFormat: String
    public var lastError: String
    public let fileName: String
    public let sourceWasKeyboard: Bool
    public var status: SavedAudioStatus
    public var transcriptionText: String?
    public var serverRecordID: String?
    public var syncedToHostApp: Bool

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        durationSeconds: TimeInterval,
        style: DictationStyle,
        audioFormat: String = "wav",
        lastError: String,
        fileName: String,
        sourceWasKeyboard: Bool = false,
        status: SavedAudioStatus = .pending,
        transcriptionText: String? = nil,
        serverRecordID: String? = nil,
        syncedToHostApp: Bool = false
    ) {
        self.id = id
        self.createdAt = createdAt
        self.durationSeconds = durationSeconds
        self.style = style
        self.audioFormat = audioFormat
        self.lastError = lastError
        self.fileName = fileName
        self.sourceWasKeyboard = sourceWasKeyboard
        self.status = status
        self.transcriptionText = transcriptionText
        self.serverRecordID = serverRecordID
        self.syncedToHostApp = syncedToHostApp
    }

    private enum CodingKeys: String, CodingKey {
        case id, createdAt, durationSeconds, style, audioFormat, lastError, fileName, sourceWasKeyboard
        case status, transcriptionText, serverRecordID, syncedToHostApp
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.createdAt = try c.decode(Date.self, forKey: .createdAt)
        self.durationSeconds = try c.decode(TimeInterval.self, forKey: .durationSeconds)
        self.style = try c.decode(DictationStyle.self, forKey: .style)
        self.audioFormat = try c.decodeIfPresent(String.self, forKey: .audioFormat) ?? "wav"
        self.lastError = try c.decodeIfPresent(String.self, forKey: .lastError) ?? ""
        self.fileName = try c.decode(String.self, forKey: .fileName)
        self.sourceWasKeyboard = try c.decodeIfPresent(Bool.self, forKey: .sourceWasKeyboard) ?? false
        self.status = try c.decodeIfPresent(SavedAudioStatus.self, forKey: .status) ?? .pending
        self.transcriptionText = try c.decodeIfPresent(String.self, forKey: .transcriptionText)
        self.serverRecordID = try c.decodeIfPresent(String.self, forKey: .serverRecordID)
        self.syncedToHostApp = try c.decodeIfPresent(Bool.self, forKey: .syncedToHostApp) ?? false
    }
}

/// Audio vault: persists voice recordings (`.wav`) on disk so a network drop or API error NEVER loses a dictation.
/// Successful transcriptions are kept too (status `.transcribed`) until the size / count / age caps evict them,
/// oldest transcribed first, pending recordings last.
/// Shared via App Group container on iOS when available (so failed keyboard dictations can be retried in-app)
/// and stored locally in Application Support on macOS / fallback.
public final class PendingAudioStore {
    private let directoryURL: URL
    private let indexURL: URL
    private let maxEntries: Int
    private let maxTotalBytes: Int
    private let fileManager: FileManager
    private let lock = NSRecursiveLock()

    public init(
        directoryURL: URL? = nil,
        maxEntries: Int = 30,
        maxTotalBytes: Int = 50 * 1024 * 1024,
        fileManager: FileManager = .default
    ) {
        self.fileManager = fileManager
        self.maxEntries = max(1, maxEntries)
        self.maxTotalBytes = max(1, maxTotalBytes)
        let resolvedDir = directoryURL ?? Self.defaultDirectoryURL(fileManager: fileManager)
        self.directoryURL = resolvedDir
        self.indexURL = resolvedDir.appendingPathComponent("pending_audio_index.json")
        try? fileManager.createDirectory(at: resolvedDir, withIntermediateDirectories: true)
        Self.excludeFromBackup(resolvedDir)
    }

    private static func excludeFromBackup(_ url: URL) {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
    }

    private static var secureWriteOptions: Data.WritingOptions {
        #if os(iOS)
        return [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        return [.atomic]
        #endif
    }

    public static func defaultDirectoryURL(fileManager: FileManager = .default) -> URL {
        if let groupID = SharedTranscriptionBridge.discoverAppGroupID(),
           let container = fileManager.containerURL(forSecurityApplicationGroupIdentifier: groupID) {
            return container.appendingPathComponent("PendingAudio", isDirectory: true)
        }
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return appSupport
            .appendingPathComponent("TalkFlow", isDirectory: true)
            .appendingPathComponent("PendingAudio", isDirectory: true)
    }

    public func load() -> [PendingAudioRecord] {
        lock.lock()
        defer { lock.unlock() }
        return loadUnlocked()
    }

    private func loadUnlocked() -> [PendingAudioRecord] {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([PendingAudioRecord].self, from: data)
        else {
            return []
        }
        // Only surface entries whose backing audio file still exists
        return decoded.filter { record in
            fileManager.fileExists(atPath: audioURL(for: record).path)
        }
    }

    @discardableResult
    public func save(
        audioData: Data,
        durationSeconds: TimeInterval,
        style: DictationStyle,
        audioFormat: String = "wav",
        lastError: String,
        sourceWasKeyboard: Bool = false
    ) -> PendingAudioRecord? {
        guard !audioData.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        try? fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        let id = UUID()
        let ext = audioFormat.isEmpty ? "wav" : audioFormat.lowercased()
        let fileName = "\(id.uuidString).\(ext)"
        let fileURL = directoryURL.appendingPathComponent(fileName)

        do {
            try audioData.write(to: fileURL, options: Self.secureWriteOptions)
            Self.excludeFromBackup(fileURL)
        } catch {
            return nil
        }

        let record = PendingAudioRecord(
            id: id,
            durationSeconds: durationSeconds,
            style: style,
            audioFormat: ext,
            lastError: lastError,
            fileName: fileName,
            sourceWasKeyboard: sourceWasKeyboard
        )

        var records = loadUnlocked()
        records.insert(record, at: 0)
        enforceLimits(&records, protecting: id)
        writeIndex(records)
        return record
    }

    // MARK: - Vault queries

    /// URL of the stored audio file, only when it still exists on disk.
    public func audioFileURL(for id: UUID) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        guard let record = loadUnlocked().first(where: { $0.id == id }) else { return nil }
        let url = audioURL(for: record)
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    public func pendingRecords() -> [PendingAudioRecord] {
        load().filter { $0.status == .pending }
    }

    public func savedTranscribedRecords() -> [PendingAudioRecord] {
        load().filter { $0.status == .transcribed }
    }

    public func record(forServerRecordID serverID: String) -> PendingAudioRecord? {
        guard !serverID.isEmpty else { return nil }
        return load().first { $0.serverRecordID == serverID }
    }

    // MARK: - Vault mutations

    /// Marks a recording as transcribed. The audio file is KEPT.
    @discardableResult
    public func markTranscribed(id: UUID, text: String, serverRecordID: String?) -> [PendingAudioRecord] {
        lock.lock()
        defer { lock.unlock() }
        var records = loadUnlocked()
        if let idx = records.firstIndex(where: { $0.id == id }) {
            records[idx].status = .transcribed
            records[idx].transcriptionText = text
            records[idx].serverRecordID = serverRecordID
            records[idx].lastError = ""
            writeIndex(records)
        }
        return records
    }

    @discardableResult
    public func markSyncedToHostApp(id: UUID) -> [PendingAudioRecord] {
        lock.lock()
        defer { lock.unlock() }
        var records = loadUnlocked()
        if let idx = records.firstIndex(where: { $0.id == id }) {
            records[idx].syncedToHostApp = true
            writeIndex(records)
        }
        return records
    }

    /// Inserts or updates a backup under a caller-chosen `id` (deduplicated: the audio file is written once).
    /// Used by the keyboard bridge, which re-sends the same recording when the first attempt is unacknowledged.
    @discardableResult
    public func upsertBackup(
        id: UUID,
        createdAt: Date = Date(),
        audioData: Data,
        durationSeconds: TimeInterval,
        style: DictationStyle,
        audioFormat: String = "wav",
        status: SavedAudioStatus = .pending,
        lastError: String = "",
        transcriptionText: String? = nil,
        serverRecordID: String? = nil,
        sourceWasKeyboard: Bool = true,
        syncedToHostApp: Bool = true
    ) -> PendingAudioRecord? {
        lock.lock()
        defer { lock.unlock() }
        var records = loadUnlocked()

        if let idx = records.firstIndex(where: { $0.id == id }) {
            // Never downgrade a transcribed recording back to pending.
            if status == .transcribed || records[idx].status == .transcribed {
                records[idx].status = .transcribed
                records[idx].lastError = ""
            } else {
                records[idx].lastError = lastError
            }
            if let transcriptionText { records[idx].transcriptionText = transcriptionText }
            if let serverRecordID { records[idx].serverRecordID = serverRecordID }
            records[idx].syncedToHostApp = records[idx].syncedToHostApp || syncedToHostApp
            writeIndex(records)
            return records[idx]
        }

        guard !audioData.isEmpty else { return nil }
        try? fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let ext = audioFormat.isEmpty ? "wav" : audioFormat.lowercased()
        let fileName = "\(id.uuidString).\(ext)"
        let fileURL = directoryURL.appendingPathComponent(fileName)
        do {
            try audioData.write(to: fileURL, options: Self.secureWriteOptions)
            Self.excludeFromBackup(fileURL)
        } catch {
            return nil
        }

        let record = PendingAudioRecord(
            id: id,
            createdAt: createdAt,
            durationSeconds: durationSeconds,
            style: style,
            audioFormat: ext,
            lastError: status == .transcribed ? "" : lastError,
            fileName: fileName,
            sourceWasKeyboard: sourceWasKeyboard,
            status: status,
            transcriptionText: transcriptionText,
            serverRecordID: serverRecordID,
            syncedToHostApp: syncedToHostApp
        )
        records.insert(record, at: 0)
        enforceLimits(&records, protecting: id)
        writeIndex(records)
        return records.contains(where: { $0.id == id }) ? record : nil
    }

    public func readAudioData(for id: UUID) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard let record = loadUnlocked().first(where: { $0.id == id }) else { return nil }
        return try? Data(contentsOf: audioURL(for: record))
    }

    @discardableResult
    public func updateError(id: UUID, message: String) -> [PendingAudioRecord] {
        lock.lock()
        defer { lock.unlock() }
        var records = loadUnlocked()
        if let idx = records.firstIndex(where: { $0.id == id }) {
            records[idx].lastError = message
            writeIndex(records)
        }
        return records
    }

    @discardableResult
    public func delete(id: UUID) -> [PendingAudioRecord] {
        lock.lock()
        defer { lock.unlock() }
        var records = loadUnlocked()
        if let idx = records.firstIndex(where: { $0.id == id }) {
            let removed = records.remove(at: idx)
            try? fileManager.removeItem(at: audioURL(for: removed))
            writeIndex(records)
        }
        return records
    }

    @discardableResult
    public func purgeExpired(maxAgeSeconds: TimeInterval = 7 * 86_400, now: Date = Date()) -> [PendingAudioRecord] {
        lock.lock()
        defer { lock.unlock() }
        let records = loadUnlocked()
        let kept = records.filter { now.timeIntervalSince($0.createdAt) <= maxAgeSeconds }
        if kept.count != records.count {
            let keptIDs = Set(kept.map(\.id))
            for removed in records where !keptIDs.contains(removed.id) {
                try? fileManager.removeItem(at: audioURL(for: removed))
            }
            writeIndex(kept)
        }
        return kept
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        let records = loadUnlocked()
        for record in records {
            try? fileManager.removeItem(at: audioURL(for: record))
        }
        try? fileManager.removeItem(at: indexURL)
    }

    private func fileSize(of record: PendingAudioRecord) -> Int {
        let attrs = try? fileManager.attributesOfItem(atPath: audioURL(for: record).path)
        return (attrs?[.size] as? NSNumber)?.intValue ?? 0
    }

    /// Evicts until both caps hold: oldest `.transcribed` first, `.pending` only as a last resort.
    /// `protecting` is the record being inserted, which is never evicted.
    private func enforceLimits(_ records: inout [PendingAudioRecord], protecting protectedID: UUID?) {
        var sizes: [UUID: Int] = [:]
        for record in records { sizes[record.id] = fileSize(of: record) }
        var totalBytes = sizes.values.reduce(0, +)

        func victimIndex() -> Int? {
            let candidates = records.indices.filter { records[$0].id != protectedID }
            let transcribed = candidates.filter { records[$0].status == .transcribed }
            let pool = transcribed.isEmpty ? candidates : transcribed
            return pool.min { records[$0].createdAt < records[$1].createdAt }
        }

        while records.count > maxEntries || totalBytes > maxTotalBytes {
            guard let idx = victimIndex() else { break }
            let evicted = records.remove(at: idx)
            totalBytes -= sizes[evicted.id] ?? 0
            try? fileManager.removeItem(at: audioURL(for: evicted))
        }
    }

    private func audioURL(for record: PendingAudioRecord) -> URL {
        directoryURL.appendingPathComponent(record.fileName)
    }

    private func writeIndex(_ records: [PendingAudioRecord]) {
        if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: indexURL, options: Self.secureWriteOptions)
            Self.excludeFromBackup(indexURL)
        }
    }
}
