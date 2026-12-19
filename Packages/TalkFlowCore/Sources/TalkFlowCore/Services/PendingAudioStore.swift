import Foundation

public struct PendingAudioRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public let durationSeconds: TimeInterval
    public let style: DictationStyle
    public let audioFormat: String
    public var lastError: String
    public let fileName: String
    public let sourceWasKeyboard: Bool

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        durationSeconds: TimeInterval,
        style: DictationStyle,
        audioFormat: String = "wav",
        lastError: String,
        fileName: String,
        sourceWasKeyboard: Bool = false
    ) {
        self.id = id
        self.createdAt = createdAt
        self.durationSeconds = durationSeconds
        self.style = style
        self.audioFormat = audioFormat
        self.lastError = lastError
        self.fileName = fileName
        self.sourceWasKeyboard = sourceWasKeyboard
    }
}

/// Persists failed voice recordings (`.wav`) on disk so a network drop or API error NEVER loses a dictation.
/// Shared via App Group container on iOS when available (so failed keyboard dictations can be retried in-app)
/// and stored locally in Application Support on macOS / fallback.
public final class PendingAudioStore {
    private let directoryURL: URL
    private let indexURL: URL
    private let maxEntries: Int
    private let fileManager: FileManager
    private let lock = NSRecursiveLock()

    public init(
        directoryURL: URL? = nil,
        maxEntries: Int = 15,
        fileManager: FileManager = .default
    ) {
        self.fileManager = fileManager
        self.maxEntries = max(1, maxEntries)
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
        while records.count > maxEntries {
            let evicted = records.removeLast()
            try? fileManager.removeItem(at: audioURL(for: evicted))
        }
        writeIndex(records)
        return record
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
    public func purgeExpired(maxAgeSeconds: TimeInterval = 86_400, now: Date = Date()) -> [PendingAudioRecord] {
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
