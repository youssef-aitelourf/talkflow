import Foundation

public final class MeetingRecordStore {
    private let fileURL: URL
    private let fileManager: FileManager

    public init(
        fileURL: URL? = nil,
        fileManager: FileManager = .default
    ) {
        self.fileManager = fileManager
        self.fileURL = fileURL ?? Self.defaultFileURL(fileManager: fileManager)
    }

    public static func defaultFileURL(fileManager: FileManager = .default) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return appSupport
            .appendingPathComponent("TalkFlow", isDirectory: true)
            .appendingPathComponent("meetings.json")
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
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        guard let data = try? encoder.encode(records) else { return }
        try? data.write(to: fileURL, options: Self.secureWriteOptions)
        Self.excludeFromBackup(fileURL)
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
    public func delete(id: UUID) -> [MeetingRecord] {
        var records = load()
        records.removeAll { $0.id == id }
        save(records)
        return records
    }

    /// Merges local and remote meeting records by `id` using `updatedAt ?? createdAt` (last write wins).
    /// Local-only records and locally newer records are returned in `toUpload` so they sync to the cloud.
    public static func merge(
        local: [MeetingRecord],
        remote: [MeetingRecord]
    ) -> (merged: [MeetingRecord], toUpload: [MeetingRecord]) {
        var localByID: [UUID: MeetingRecord] = [:]
        for record in local {
            if let existing = localByID[record.id] {
                if (record.updatedAt ?? record.createdAt) > (existing.updatedAt ?? existing.createdAt) {
                    localByID[record.id] = record
                }
            } else {
                localByID[record.id] = record
            }
        }

        var remoteByID: [UUID: MeetingRecord] = [:]
        for record in remote {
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
