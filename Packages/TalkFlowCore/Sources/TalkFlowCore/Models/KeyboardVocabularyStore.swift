import Foundation

/// Lightweight local personal vocabulary & bigram learner for the custom keyboard (P6 + P7).
///
/// Safeguards against learning typos (P6):
/// - Passive typing only promotes a word to learned/protected after `>= 3` uses AND only when
///   it is NOT within 1 edit of a frequent dictionary word.
/// - Explicit strong signals (tapping `"original"` slot or Backspace auto-correct undo) promote immediately.
/// - Stores the inferred language (`"fr"` / `"en"`) at learning time so P1 can use learned words as lexical evidence.
/// - Tracks compact user word bigrams (`prev -> next`) for next-word prediction after space (P7).
public final class KeyboardVocabularyStore {
    public struct Entry: Codable, Equatable, Sendable {
        public var display: String
        public var count: Int
        public var lastUsed: TimeInterval
        public var language: String?
        public var isExplicitlyConfirmed: Bool
        public var isNearFrequentWord: Bool

        public init(
            display: String,
            count: Int,
            lastUsed: TimeInterval,
            language: String? = nil,
            isExplicitlyConfirmed: Bool = false,
            isNearFrequentWord: Bool = false
        ) {
            self.display = display
            self.count = count
            self.lastUsed = lastUsed
            self.language = language
            self.isExplicitlyConfirmed = isExplicitlyConfirmed
            self.isNearFrequentWord = isNearFrequentWord
        }

        private enum CodingKeys: String, CodingKey {
            case display, count, lastUsed, language, isExplicitlyConfirmed, isNearFrequentWord
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.display = try c.decode(String.self, forKey: .display)
            self.count = try c.decode(Int.self, forKey: .count)
            self.lastUsed = try c.decode(TimeInterval.self, forKey: .lastUsed)
            self.language = try c.decodeIfPresent(String.self, forKey: .language)
            self.isExplicitlyConfirmed = try c.decodeIfPresent(Bool.self, forKey: .isExplicitlyConfirmed) ?? false
            self.isNearFrequentWord = try c.decodeIfPresent(Bool.self, forKey: .isNearFrequentWord) ?? false
        }

        /// True when promoted either by explicit user confirmation or >= 3 safe passive uses.
        public var isPromoted: Bool {
            if isExplicitlyConfirmed { return true }
            return !isNearFrequentWord && count >= 3
        }
    }

    private static let storageKey = "talkflow.keyboard.dailyVocabulary.v1"
    private static let bigramsStorageKey = "talkflow.keyboard.userBigrams.v1"
    private static let pendingUnlearnStorageKey = "talkflow.keyboard.pendingUnlearn.v1"
    private static let resetTimestampStorageKey = "talkflow.keyboard.resetTimestamp.v1"

    private let defaults: UserDefaults
    private let maxEntries: Int
    private let maxBigramPrevWords: Int
    private var entries: [String: Entry] = [:]
    private var bigrams: [String: [String: Int]] = [:]
    private var unsavedMutations = 0

    public init(
        defaults: UserDefaults = KeyboardVocabularyStore.defaultSharedDefaults(),
        maxEntries: Int = 1500,
        maxBigramPrevWords: Int = 400
    ) {
        self.defaults = defaults
        self.maxEntries = max(50, maxEntries)
        self.maxBigramPrevWords = max(50, maxBigramPrevWords)
        load()
    }

    /// Uses App Group `UserDefaults` when available so `TalkFlowApp` and `TalkFlowKeyboard` share learned words
    /// (enabling deletion + `UITextChecker.unlearnWord` from SettingsView), falling back to `.standard`.
    public static func defaultSharedDefaults() -> UserDefaults {
        if let groupID = SharedTranscriptionBridge.discoverAppGroupID(),
           let shared = UserDefaults(suiteName: groupID) {
            // One-time migration from legacy standard UserDefaults if shared store is empty
            if shared.data(forKey: storageKey) == nil,
               let legacy = UserDefaults.standard.data(forKey: storageKey) {
                shared.set(legacy, forKey: storageKey)
            }
            return shared
        }
        return .standard
    }

    public var count: Int {
        entries.count
    }

    /// Reloads latest persisted vocabulary from `UserDefaults` (useful when host app deletes a learned word).
    public func reload() {
        load()
    }

    /// Records a word the user finished typing (on Space / Return / punctuation).
    /// Returns `true` ONLY when this call promotes the word to learned/known vocabulary
    /// (`count >= 3` and NOT within edit distance <= 1 of a frequent dictionary word).
    @discardableResult
    public func recordTypedWord(
        _ word: String,
        language: BilingualLanguage? = nil,
        isNearFrequentWord: Bool = false,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> Bool {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard VocabularyLearningFilter.isEligibleForLearning(trimmed, explicit: false) else { return false }

        let key = trimmed.lowercased()
        let wasPromoted = entries[key]?.isPromoted ?? false

        if var existing = entries[key] {
            existing.count += 1
            existing.lastUsed = now
            if let language {
                existing.language = language.rawValue
            }
            if isNearFrequentWord {
                existing.isNearFrequentWord = true
            }
            // Keep lowercase if user types it lowercase at least once; preserve capitalized proper nouns otherwise
            if trimmed == key {
                existing.display = key
            }
            entries[key] = existing
            markDirty()
            return !wasPromoted && existing.isPromoted
        } else {
            let entry = Entry(
                display: trimmed,
                count: 1,
                lastUsed: now,
                language: language?.rawValue,
                isExplicitlyConfirmed: false,
                isNearFrequentWord: isNearFrequentWord
            )
            entries[key] = entry
            trimIfNeeded()
            markDirty()
            return false
        }
    }

    /// Immediately protects a word validated by a strong user signal (`"word"` tap or Backspace undo).
    /// Returns `true` if the word passed `VocabularyLearningFilter` and was persisted.
    @discardableResult
    public func protectExplicitWord(
        _ word: String,
        language: BilingualLanguage? = nil,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> Bool {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard VocabularyLearningFilter.isEligibleForLearning(trimmed, explicit: true) else { return false }
        let key = trimmed.lowercased()
        let existing = entries[key]
        entries[key] = Entry(
            display: trimmed,
            count: max((existing?.count ?? 0) + 1, 3),
            lastUsed: now,
            language: language?.rawValue ?? existing?.language,
            isExplicitlyConfirmed: true,
            isNearFrequentWord: false
        )
        trimIfNeeded()
        flush()
        return true
    }

    /// Returns `true` when the word has been promoted through explicit confirmation or >= 3 safe uses.
    public func isKnownWord(_ word: String) -> Bool {
        guard let entry = entries[word.lowercased()] else { return false }
        return entry.isPromoted
    }

    /// Returns the learned language associated with a promoted word, if known (used by P1 `LanguageContextModel`).
    public func learnedLanguage(for word: String) -> BilingualLanguage? {
        guard let entry = entries[word.lowercased()], entry.isPromoted, let raw = entry.language else {
            return nil
        }
        return BilingualLanguage(rawValue: raw)
    }

    /// Returns all promoted learned words sorted by most recently used / count descending (for Settings UI).
    public func allLearnedEntries() -> [Entry] {
        entries.values
            .filter(\.isPromoted)
            .sorted { lhs, rhs in
                if lhs.lastUsed != rhs.lastUsed { return lhs.lastUsed > rhs.lastUsed }
                return lhs.count > rhs.count
            }
    }

    /// Deletes a learned word and queues it for `UITextChecker.unlearnWord` across processes.
    public func removeLearnedWord(_ word: String) {
        let key = word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return }
        let displayToUnlearn = entries[key]?.display ?? word
        entries.removeValue(forKey: key)
        flush()

        var pending = defaults.stringArray(forKey: Self.pendingUnlearnStorageKey) ?? []
        if !pending.contains(where: { $0.caseInsensitiveCompare(displayToUnlearn) == .orderedSame }) {
            pending.append(displayToUnlearn)
            if pending.count > 200 {
                pending.removeFirst(pending.count - 200)
            }
            defaults.set(pending, forKey: Self.pendingUnlearnStorageKey)
        }
    }

    /// Wipes ALL learned words and user bigrams (like Apple's "Reset Keyboard Dictionary"),
    /// queues all previously learned words for `UITextChecker.unlearnWord`, and records a reset timestamp
    /// so the keyboard extension clears its in-memory caches on next activation.
    @discardableResult
    public func resetAllLearnedData(now: TimeInterval = Date().timeIntervalSince1970) -> [String] {
        let wordsToUnlearn = Array(Set(entries.values.map(\.display)))
        entries.removeAll()
        bigrams.removeAll()
        unsavedMutations = 0
        defaults.removeObject(forKey: Self.storageKey)
        defaults.removeObject(forKey: Self.bigramsStorageKey)
        defaults.set(now, forKey: Self.resetTimestampStorageKey)

        if !wordsToUnlearn.isEmpty {
            var pending = defaults.stringArray(forKey: Self.pendingUnlearnStorageKey) ?? []
            for word in wordsToUnlearn {
                if !pending.contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) {
                    pending.append(word)
                }
            }
            if pending.count > 1000 {
                pending.removeFirst(pending.count - 1000)
            }
            defaults.set(pending, forKey: Self.pendingUnlearnStorageKey)
        }
        return wordsToUnlearn
    }

    /// Timestamp of the last full dictionary reset initiated from Settings (0 if never reset).
    public var lastResetTimestamp: TimeInterval {
        defaults.double(forKey: Self.resetTimestampStorageKey)
    }

    /// Drains words deleted from the host app so the keyboard extension can call `UITextChecker.unlearnWord`.
    public func drainPendingUnlearnWords() -> [String] {
        guard let pending = defaults.stringArray(forKey: Self.pendingUnlearnStorageKey), !pending.isEmpty else {
            return []
        }
        defaults.removeObject(forKey: Self.pendingUnlearnStorageKey)
        return pending
    }

    /// Returns top matching completions for a typed prefix, ranked by daily frequency then recency.
    public func topCompletions(for prefix: String, limit: Int = 2) -> [String] {
        let lower = prefix.lowercased()
        guard lower.count >= 2, limit > 0 else { return [] }

        let matches = entries.values.filter { entry in
            entry.isPromoted
                && !VocabularyLearningFilter.isBlockedSensitiveTerm(entry.display)
                && entry.display.lowercased().hasPrefix(lower)
                && entry.display.lowercased() != lower
        }
        guard !matches.isEmpty else { return [] }

        let sorted = matches.sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return lhs.lastUsed > rhs.lastUsed
        }
        return Array(sorted.prefix(limit).map(\.display))
    }

    // MARK: - User Bigrams (Next-Word Prediction, P7)

    public func recordBigram(previousWord: String, nextWord: String) {
        let prev = previousWord.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let next = nextWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard prev.count >= 1, prev.count <= 24, next.count >= 1, next.count <= 24 else { return }
        guard prev.contains(where: \.isLetter), next.contains(where: \.isLetter) else { return }
        guard !next.contains(where: \.isNumber) else { return }
        guard !VocabularyLearningFilter.isBlockedSensitiveTerm(prev),
              !VocabularyLearningFilter.isBlockedSensitiveTerm(next) else { return }
        if next.count >= 2 && !VocabularyLearningFilter.isEligibleForLearning(next, explicit: true) {
            return
        }

        var followers = bigrams[prev] ?? [:]
        let nextLower = next.lowercased()
        followers[nextLower, default: 0] += 1
        // Keep top 8 followers per prev word to stay tiny in memory
        if followers.count > 8 {
            let trimmed = followers.sorted { $0.value > $1.value }.prefix(6)
            followers = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.key, $0.value) })
        }
        bigrams[prev] = followers
        if bigrams.count > maxBigramPrevWords {
            let trimmedKeys = bigrams.sorted {
                ($0.value.values.reduce(0, +)) > ($1.value.values.reduce(0, +))
            }.prefix(maxBigramPrevWords)
            bigrams = Dictionary(uniqueKeysWithValues: trimmedKeys.map { ($0.key, $0.value) })
        }
        markDirty()
    }

    public func nextWordPredictions(after previousWord: String, limit: Int = 3) -> [String] {
        let key = previousWord.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty, limit > 0, let followers = bigrams[key], !followers.isEmpty else {
            return []
        }
        return followers
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key < rhs.key
            }
            .prefix(limit)
            .map(\.key)
    }

    public func flush() {
        unsavedMutations = 0
        if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: Self.storageKey)
        }
        if let bigramData = try? JSONEncoder().encode(bigrams) {
            defaults.set(bigramData, forKey: Self.bigramsStorageKey)
        }
    }

    private func markDirty() {
        unsavedMutations += 1
        if unsavedMutations >= 5 {
            flush()
        }
    }

    private func load() {
        if let data = defaults.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = decoded
        } else {
            entries = [:]
        }
        if let bigramData = defaults.data(forKey: Self.bigramsStorageKey),
           let decodedBigrams = try? JSONDecoder().decode([String: [String: Int]].self, from: bigramData) {
            bigrams = decodedBigrams
        } else {
            bigrams = [:]
        }
    }

    private func trimIfNeeded() {
        guard entries.count > maxEntries else { return }
        let sortedKeys = entries.sorted { lhs, rhs in
            if lhs.value.isExplicitlyConfirmed != rhs.value.isExplicitlyConfirmed {
                return lhs.value.isExplicitlyConfirmed
            }
            if lhs.value.count != rhs.value.count {
                return lhs.value.count > rhs.value.count
            }
            return lhs.value.lastUsed > rhs.value.lastUsed
        }
        entries = Dictionary(uniqueKeysWithValues: sortedKeys.prefix(maxEntries).map { ($0.key, $0.value) })
    }
}
