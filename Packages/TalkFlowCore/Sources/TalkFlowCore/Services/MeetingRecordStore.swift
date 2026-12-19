import Foundation

// Immutable after init (file URLs + a thread-safe FileManager), so it can be shared with background tasks.
public final class MeetingRecordStore: @unchecked Sendable {
    private let fileURL: URL
    private let deletedFileURL: URL
    private let fileManager: FileManager

    public init(
        fileURL: URL? = nil,
        fileManager: FileManager = .default
    ) {
        self.fileManager = fileManager
        let resolvedURL = fileURL ?? Self.defaultFileURL(fileManager: fileManager)
        self.fileURL = resolvedURL
        self.deletedFileURL = Self.deletedCompanionURL(for: resolvedURL)
    }

    public static func defaultFileURL(fileManager: FileManager = .default) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return appSupport
            .appendingPathComponent("TalkFlow", isDirectory: true)
            .appendingPathComponent("meetings.json")
    }

    private static func deletedCompanionURL(for recordsURL: URL) -> URL {
        let baseName = recordsURL.deletingPathExtension().lastPathComponent
        let fileName = baseName == "meetings" ? "meetings_deleted.json" : "\(baseName)_deleted.json"
        return recordsURL.deletingLastPathComponent().appendingPathComponent(fileName)
    }

    private static var secureWriteOptions: Data.WritingOptions {
        #if os(iOS)
        return [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        return [.atomic]
        #endif
    }

    private static func excludeFromBackup(_ url: URL) {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
    }

    public func load() -> [MeetingRecord] {
        guard let data = try? Data(contentsOf: fileURL) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([MeetingRecord].self, from: data) {
            return decoded.sorted { $0.createdAt > $1.createdAt }
        }
        // Fallback for non-ISO8601 date formatting if any legacy file exists
        if let decoded = try? JSONDecoder().decode([MeetingRecord].self, from: data) {
            return decoded.sorted { $0.createdAt > $1.createdAt }
        }
        return []
    }

    public func save(_ records: [MeetingRecord]) {
        let parentDir = fileURL.deletingLastPathComponent()
        try? fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)
        Self.excludeFromBackup(parentDir)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        guard let data = try? encoder.encode(records) else { return }
        try? data.write(to: fileURL, options: Self.secureWriteOptions)
        Self.excludeFromBackup(fileURL)
    }

    /// Same as `load()`, decoded off the caller's actor (large meetings can take a while to parse).
    public func loadAsync() async -> [MeetingRecord] {
        await Task.detached(priority: .utility) { [self] in
            load()
        }.value
    }

    /// Same as `save(_:)`, encoded and written off the caller's actor.
    public func saveAsync(_ records: [MeetingRecord]) async {
        await Task.detached(priority: .utility) { [self] in
            save(records)
        }.value
    }

    @discardableResult
    public func upsertAsync(_ record: MeetingRecord) async -> [MeetingRecord] {
        await Task.detached(priority: .utility) { [self] in
            upsert(record)
        }.value
    }

    @discardableResult
    public func upsert(_ record: MeetingRecord) -> [MeetingRecord] {
        var records = load()
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index] = record
        } else {
            records.insert(record, at: 0)
        }
        records.sort { $0.createdAt > $1.createdAt }
        save(records)
        return records
    }

    @discardableResult
    public func delete(id: UUID, recordTombstone: Bool = true) -> [MeetingRecord] {
        var records = load()
        records.removeAll { $0.id == id }
        save(records)
        if recordTombstone {
            markPendingDeleted(id: id)
        }
        return records
    }

    public func loadPendingDeletedIDs() -> Set<UUID> {
        guard let data = try? Data(contentsOf: deletedFileURL),
              let raw = try? JSONDecoder().decode([String].self, from: data)
        else {
            return []
        }
        return Set(raw.compactMap { UUID(uuidString: $0) })
    }

    public func savePendingDeletedIDs(_ ids: Set<UUID>) {
        if ids.isEmpty {
            try? fileManager.removeItem(at: deletedFileURL)
            return
        }
        let parentDir = deletedFileURL.deletingLastPathComponent()
        try? fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)
        Self.excludeFromBackup(parentDir)
        let sorted = ids.map { $0.uuidString.lowercased() }.sorted()
        guard let data = try? JSONEncoder().encode(sorted) else { return }
        try? data.write(to: deletedFileURL, options: Self.secureWriteOptions)
        Self.excludeFromBackup(deletedFileURL)
    }

    public func markPendingDeleted(id: UUID) {
        var ids = loadPendingDeletedIDs()
        if ids.insert(id).inserted {
            savePendingDeletedIDs(ids)
        }
    }

    public func clearPendingDeleted(id: UUID) {
        var ids = loadPendingDeletedIDs()
        if ids.remove(id) != nil {
            savePendingDeletedIDs(ids)
        }
    }

    public func clearAll() {
        try? fileManager.removeItem(at: fileURL)
        try? fileManager.removeItem(at: deletedFileURL)
    }

    /// Merges local and remote meeting records by `id` using `updatedAt ?? createdAt` (last write wins),
    /// while respecting both remote tombstones (`remoteDeletedIDs`) and local pending deletes (`pendingDeletedIDs`)
    /// so a deleted meeting is never resurrected.
    public static func merge(
        local: [MeetingRecord],
        remote: [MeetingRecord],
        remoteDeletedIDs: Set<UUID> = [],
        pendingDeletedIDs: Set<UUID> = []
    ) -> (merged: [MeetingRecord], toUpload: [MeetingRecord]) {
        let tombstones = remoteDeletedIDs.union(pendingDeletedIDs)

        var localByID: [UUID: MeetingRecord] = [:]
        for record in local where !tombstones.contains(record.id) {
            if let existing = localByID[record.id] {
                if (record.updatedAt ?? record.createdAt) > (existing.updatedAt ?? existing.createdAt) {
                    localByID[record.id] = record
                }
            } else {
                localByID[record.id] = record
            }
        }

        var remoteByID: [UUID: MeetingRecord] = [:]
        for record in remote where !tombstones.contains(record.id) {
            if let existing = remoteByID[record.id] {
                if (record.updatedAt ?? record.createdAt) > (existing.updatedAt ?? existing.createdAt) {
                    remoteByID[record.id] = record
                }
            } else {
                remoteByID[record.id] = record
            }
        }

        var merged: [MeetingRecord] = []
        var toUpload: [MeetingRecord] = []

        for (id, localRecord) in localByID {
            if let remoteRecord = remoteByID[id] {
                let localTimestamp = localRecord.updatedAt ?? localRecord.createdAt
                let remoteTimestamp = remoteRecord.updatedAt ?? remoteRecord.createdAt
                if localTimestamp > remoteTimestamp {
                    merged.append(localRecord)
                    toUpload.append(localRecord)
                } else {
                    merged.append(remoteRecord)
                }
            } else {
                merged.append(localRecord)
                toUpload.append(localRecord)
            }
        }

        for (id, remoteRecord) in remoteByID where localByID[id] == nil {
            merged.append(remoteRecord)
        }

        merged.sort { $0.createdAt > $1.createdAt }
        toUpload.sort { $0.createdAt > $1.createdAt }
        return (merged: merged, toUpload: toUpload)
    }
}
