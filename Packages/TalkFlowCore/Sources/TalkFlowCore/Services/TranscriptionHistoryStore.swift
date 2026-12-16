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

    /// Removes every entry the user did not keep. Kept rows become local-only (their server copy is
    /// deleted by "Vider"), so the next server sync does not drop them.
    @discardableResult
    public func clear() -> [TranscriptionRecord] {
        let kept = load().filter(\.isKept).map { record -> TranscriptionRecord in
            var copy = record
            copy.serverID = nil
            return copy
        }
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

    /// Makes the server the source of truth: the cache becomes the server list. Local rows survive only while
    /// still pending (no `serverID` and no server row with the same text). `isKept` flags carry over by id
    /// (and by text for legacy pending rows that the server has since confirmed).
    @discardableResult
    public func mergeWithServer(_ serverRecords: [TranscriptionRecord]) -> [TranscriptionRecord] {
        let local = load()
        var keptByID: [UUID: Bool] = [:]
        for record in local where record.isKept {
            keptByID[record.id] = true
        }
        let serverIDs = Set(serverRecords.map(\.id))
        let serverTexts = Set(serverRecords.map { Self.normalizedText($0.text) })
        var keptTexts: Set<String> = []
        for record in local where record.isKept && record.serverID == nil {
            keptTexts.insert(Self.normalizedText(record.text))
        }

        var merged: [TranscriptionRecord] = serverRecords.map { server in
            var record = server
            if keptByID[server.id] == true || keptTexts.contains(Self.normalizedText(server.text)) {
                record.isKept = true
            }
            return record
        }

        for record in local where record.serverID == nil
            && !serverIDs.contains(record.id)
            && !serverTexts.contains(Self.normalizedText(record.text)) {
            merged.append(record)
        }

        merged.sort { $0.createdAt > $1.createdAt }
        if merged.count > maxEntries {
            merged = Array(merged.prefix(maxEntries))
        }
        save(merged)
        return merged
    }

    /// Empties the whole cache, kept rows included (logout / session expiry).
    public func removeAll() {
        defaults.removeObject(forKey: storageKey)
    }

    private static func normalizedText(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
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
