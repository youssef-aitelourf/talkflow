import Foundation

public final class TranscriptionHistoryStore {
    private let defaults: UserDefaults
    private let storageKey: String
    private let maxEntries: Int

    public init(
        defaults: UserDefaults = .standard,
        storageKey: String = "talkflow.transcriptionHistory.v1",
        maxEntries: Int = 500
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        self.maxEntries = max(1, maxEntries)
    }

    public func load() -> [TranscriptionRecord] {
        guard let data = defaults.data(forKey: storageKey),
              let records = try? JSONDecoder().decode([TranscriptionRecord].self, from: data)
        else {
            return []
        }
        return records
    }

    @discardableResult
    public func append(_ record: TranscriptionRecord) -> [TranscriptionRecord] {
        var records = load()
        records.insert(record, at: 0)
        if records.count > maxEntries {
            records = Array(records.prefix(maxEntries))
        }
        save(records)
        return records
    }

    @discardableResult
    public func delete(id: UUID) -> [TranscriptionRecord] {
        var records = load()
        records.removeAll { $0.id == id }
        save(records)
        return records
    }

    /// Removes every entry the user did not keep.
    @discardableResult
    public func clear() -> [TranscriptionRecord] {
        let kept = load().filter(\.isKept)
        if kept.isEmpty {
            defaults.removeObject(forKey: storageKey)
        } else {
            save(kept)
        }
        return kept
    }

    @discardableResult
    public func setKept(id: UUID, _ kept: Bool) -> [TranscriptionRecord] {
        var records = load()
        guard let index = records.firstIndex(where: { $0.id == id }) else { return records }
        records[index].isKept = kept
        save(records)
        return records
    }

    /// Merges server records with the local cache, preserving local `isKept` flags and keeping local-only rows.
    @discardableResult
    public func mergeWithServer(_ serverRecords: [TranscriptionRecord]) -> [TranscriptionRecord] {
        let local = load()
        let keptByID = Dictionary(uniqueKeysWithValues: local.map { ($0.id, $0.isKept) })
        let serverIDs = Set(serverRecords.map(\.id))

        var merged: [TranscriptionRecord] = serverRecords.map { server in
            var record = server
            if let kept = keptByID[server.id] {
                record.isKept = kept
            }
            return record
        }

        for record in local where !serverIDs.contains(record.id) {
            merged.append(record)
        }

        merged.sort { $0.createdAt > $1.createdAt }
        if merged.count > maxEntries {
            merged = Array(merged.prefix(maxEntries))
        }
        save(merged)
        return merged
    }

    public static let retentionInterval: TimeInterval = 7 * 24 * 60 * 60

    /// Drops entries older than 7 days, except the ones the user kept.
    @discardableResult
    public func purgeExpired(now: Date = Date()) -> [TranscriptionRecord] {
        let records = load()
        let cutoff = now.addingTimeInterval(-Self.retentionInterval)
        let remaining = records.filter { $0.isKept || $0.createdAt >= cutoff }
        if remaining.count != records.count {
            save(remaining)
        }
        return remaining
    }

    private func save(_ records: [TranscriptionRecord]) {
        if let data = try? JSONEncoder().encode(records) {
            defaults.set(data, forKey: storageKey)
        }
    }
}

public final class TranscriptionSettingsStore {
    private let defaults: UserDefaults
    private let storageKey: String

    public init(
        defaults: UserDefaults = .standard,
        storageKey: String = "talkflow.settings.v1"
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
    }

    public func load() -> TranscriptionSettings {
        guard let data = defaults.data(forKey: storageKey),
              let settings = try? JSONDecoder().decode(TranscriptionSettings.self, from: data)
        else {
            return TranscriptionSettings()
        }
        return settings
    }

    public func save(_ settings: TranscriptionSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: storageKey)
        }
    }
}
