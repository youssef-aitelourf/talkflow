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
        records.removeAll { $0.id == record.id }
        records.insert(record, at: 0)
        if records.count > maxEntries {
            records = Array(records.prefix(maxEntries))
        }
        save(records)
        return records
    }

    @discardableResult
    public func replaceAll(_ records: [TranscriptionRecord]) -> [TranscriptionRecord] {
        let trimmed = Array(records.prefix(maxEntries))
        save(trimmed)
        return trimmed
    }

    @discardableResult
    public func delete(id: UUID) -> [TranscriptionRecord] {
        var records = load()
        records.removeAll { $0.id == id }
        save(records)
        return records
    }

    public func clear() {
        defaults.removeObject(forKey: storageKey)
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
