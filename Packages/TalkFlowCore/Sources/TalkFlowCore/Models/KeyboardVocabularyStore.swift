import Foundation

/// Lightweight local frequency-based personal vocabulary learner for the custom keyboard.
/// Tracks words the user types every day so frequently used slang, names, and technical terms:
/// 1. Are automatically protected from wrong auto-correction once used ≥ 2 times (or immediately if explicitly kept).
/// 2. Rank first in prefix completions ordered by real daily usage frequency.
public final class KeyboardVocabularyStore {
    public struct Entry: Codable, Equatable, Sendable {
        public var display: String
        public var count: Int
        public var lastUsed: TimeInterval

        public init(display: String, count: Int, lastUsed: TimeInterval) {
            self.display = display
            self.count = count
            self.lastUsed = lastUsed
        }
    }

    private static let storageKey = "talkflow.keyboard.dailyVocabulary.v1"
    private let defaults: UserDefaults
    private let maxEntries: Int
    private var entries: [String: Entry] = [:]
    private var unsavedMutations = 0

    public init(defaults: UserDefaults = .standard, maxEntries: Int = 1500) {
        self.defaults = defaults
        self.maxEntries = max(50, maxEntries)
        load()
    }

    public var count: Int {
        entries.count
    }

    /// Records a word the user finished typing (on Space / Return / punctuation).
    /// Returns `true` if the word is now promoted to known vocabulary (`count >= 2`).
    @discardableResult
    public func recordTypedWord(_ word: String, now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.count <= 32 else { return false }
        guard trimmed.contains(where: \.isLetter), !trimmed.contains(where: \.isNumber) else { return false }

        let key = trimmed.lowercased()
        if var existing = entries[key] {
            existing.count += 1
            existing.lastUsed = now
            // Keep lowercase if user types it lowercase at least once; preserve capitalized proper nouns otherwise
            if trimmed == key {
                existing.display = key
            }
            entries[key] = existing
            markDirty()
            return existing.count >= 2
        } else {
            entries[key] = Entry(display: trimmed, count: 1, lastUsed: now)
            trimIfNeeded()
            markDirty()
            return false
        }
    }

    /// Immediately protects a word the user explicitly kept (`"word"` tap or Backspace undo).
    public func protectExplicitWord(_ word: String, now: TimeInterval = Date().timeIntervalSince1970) {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.count <= 32 else { return }
        let key = trimmed.lowercased()
        let existingCount = entries[key]?.count ?? 0
        entries[key] = Entry(
            display: trimmed,
            count: max(existingCount + 1, 3),
            lastUsed: now
        )
        trimIfNeeded()
        flush()
    }

    /// Returns `true` when the word has been learned through repeated daily use (`>= 2` times) or explicit keep.
    public func isKnownWord(_ word: String) -> Bool {
        guard let entry = entries[word.lowercased()] else { return false }
        return entry.count >= 2
    }

    /// Returns top matching completions for a typed prefix, ranked by daily frequency then recency.
    public func topCompletions(for prefix: String, limit: Int = 2) -> [String] {
        let lower = prefix.lowercased()
        guard lower.count >= 2, limit > 0 else { return [] }

        let matches = entries.values.filter { entry in
            entry.count >= 2 && entry.display.lowercased().hasPrefix(lower) && entry.display.lowercased() != lower
        }
        guard !matches.isEmpty else { return [] }

        let sorted = matches.sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return lhs.lastUsed > rhs.lastUsed
        }
        return Array(sorted.prefix(limit).map(\.display))
    }

    public func flush() {
        unsavedMutations = 0
        if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }

    private func markDirty() {
        unsavedMutations += 1
        if unsavedMutations >= 5 {
            flush()
        }
    }

    private func load() {
        guard let data = defaults.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else {
            return
        }
        entries = decoded
    }

    private func trimIfNeeded() {
        guard entries.count > maxEntries else { return }
        let sortedKeys = entries.sorted { lhs, rhs in
            if lhs.value.count != rhs.value.count {
                return lhs.value.count > rhs.value.count
            }
            return lhs.value.lastUsed > rhs.value.lastUsed
        }
        entries = Dictionary(uniqueKeysWithValues: sortedKeys.prefix(maxEntries).map { ($0.key, $0.value) })
    }
}
