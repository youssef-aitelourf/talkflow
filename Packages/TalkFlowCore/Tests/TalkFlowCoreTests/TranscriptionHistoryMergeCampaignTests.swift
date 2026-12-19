import Foundation
import Testing
@testable import TalkFlowCore

// Test campaign additions — history <-> server merge with server ids, pending audio persistence edges & concurrency.

@Suite("Campaign — History merge & pending audio")
struct TranscriptionHistoryMergeCampaignTests {
    private func isolatedDefaults() -> (UserDefaults, String) {
        let suite = "talkflow.campaign.history.\(UUID().uuidString)"
        return (UserDefaults(suiteName: suite)!, suite)
    }

    private func makeRecord(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        text: String,
        serverID: String? = nil,
        isKept: Bool = false,
        style: DictationStyle? = nil
    ) -> TranscriptionRecord {
        TranscriptionRecord(
            id: id,
            createdAt: createdAt,
            text: text,
            durationSeconds: 1,
            provider: .talkflowServer,
            model: "gemini-3.8-flash",
            style: style,
            isKept: isKept,
            serverID: serverID
        )
    }

    @Test("mergeWithServer carries kept flags by server id and pending text, dedupes and drops confirmed rows")
    func mergeServerIdsAndKeptFlags() {
        let (defaults, suite) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TranscriptionHistoryStore(defaults: defaults)

        let now = Date()
        let confirmedID = UUID()
        let legacyKeptID = UUID()
        let pendingOnlyID = UUID()
        let orphanServerID = UUID()
        let keptLegacyID = UUID()

        _ = store.append(makeRecord(id: confirmedID, createdAt: now.addingTimeInterval(-30), text: "Ancien texte", serverID: confirmedID.uuidString.lowercased(), isKept: true))
        _ = store.append(makeRecord(id: legacyKeptID, createdAt: now.addingTimeInterval(-20), text: "Bonjour le monde", isKept: true))
        _ = store.append(makeRecord(id: pendingOnlyID, createdAt: now.addingTimeInterval(-10), text: "En attente"))
        _ = store.append(makeRecord(id: keptLegacyID, createdAt: now.addingTimeInterval(-5), text: "   Texte espacé   ", isKept: true))
        _ = store.append(makeRecord(id: UUID(), createdAt: now.addingTimeInterval(-15), text: "Supprimé sur le serveur", serverID: "dead-0000-4000-8000-000000000000"))
        _ = store.append(makeRecord(id: UUID(), createdAt: now.addingTimeInterval(-1), text: "Texte espacé"))

        let serverConfirmed = makeRecord(
            id: confirmedID,
            createdAt: now.addingTimeInterval(-30),
            text: "Texte serveur",
            serverID: confirmedID.uuidString.lowercased(),
            isKept: false
        )
        let serverLegacy = makeRecord(
            id: UUID(),
            createdAt: now.addingTimeInterval(-25),
            text: "Bonjour le monde",
            serverID: "legacy-1"
        )
        let serverSpaced = makeRecord(
            id: UUID(),
            createdAt: now.addingTimeInterval(-5),
            text: "Texte espacé",
            serverID: "spaced-1"
        )
        let serverOrphan = makeRecord(
            id: orphanServerID,
            createdAt: now.addingTimeInterval(-40),
            text: "Nouveau serveur",
            serverID: orphanServerID.uuidString.lowercased()
        )

        let merged = store.mergeWithServer([serverLegacy, serverOrphan, serverSpaced, serverConfirmed])

        // Ordering by createdAt descending (server rows + surviving pending row).
        #expect(merged.map(\.text) == ["Texte espacé", "En attente", "Bonjour le monde", "Texte serveur", "Nouveau serveur"])
        // Confirmed local row was replaced by server content and stayed kept through its id.
        let confirmed = merged.first { $0.id == confirmedID }
        #expect(confirmed?.text == "Texte serveur")
        #expect(confirmed?.isKept == true)
        #expect(confirmed?.serverID == confirmedID.uuidString.lowercased())
        // Legacy pending kept row matched the server row by trimmed text and was dropped, keeping flag on server row.
        #expect(merged.first { $0.text == "Bonjour le monde" }?.isKept == true)
        #expect(!merged.contains { $0.id == legacyKeptID })
        // Pending row with trimmed-text match also deduped and server row stays kept.
        #expect(merged.first { $0.text == "Texte espacé" }?.isKept == true)
        #expect(!merged.contains { $0.id == keptLegacyID })
        // Server-ids present locally but deleted on server are dropped.
        #expect(!merged.contains { $0.text == "Supprimé sur le serveur" })
        // Pending local-only row untouched.
        #expect(merged.first { $0.id == pendingOnlyID }?.serverID == nil)
        #expect(merged.first { $0.id == pendingOnlyID }?.isKept == false)

        // Idempotent when re-applied with the same server list.
        let before = store.load()
        let again = store.mergeWithServer(merged.filter { $0.serverID != nil })
        #expect(again == merged)
        #expect(before == merged)
    }

    @Test("mergeWithServer respects maxEntries cap and empty server list")
    func mergeCapAndEmptyServer() {
        let (defaults, suite) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TranscriptionHistoryStore(defaults: defaults, maxEntries: 2)

        let now = Date()
        let pending = makeRecord(createdAt: now.addingTimeInterval(-100), text: "Local pending")
        _ = store.append(pending)

        let server = (0..<4).map { index in
            makeRecord(
                id: UUID(),
                createdAt: now.addingTimeInterval(Double(index)),
                text: "Serveur \(index)",
                serverID: "s\(index)"
            )
        }
        let capped = store.mergeWithServer(server)
        #expect(capped.count == 2)
        #expect(capped.map(\.text) == ["Serveur 3", "Serveur 2"])

        let withEmpty = store.mergeWithServer([])
        #expect(withEmpty.isEmpty)
        #expect(store.load().isEmpty)
    }

    @Test("PendingAudioStore handles unknown ids, format casing, missing files and purge boundaries")
    func pendingAudioStoreEdges() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("talkflow.campaign.pending.\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PendingAudioStore(directoryURL: dir, maxEntries: 0)
        #expect(store.load().isEmpty)
        #expect(store.save(audioData: Data(), durationSeconds: 1, style: .natural, lastError: "err") == nil)

        let first = try #require(store.save(
            audioData: Data([1, 2, 3, 4]),
            durationSeconds: 1.5,
            style: .message,
            audioFormat: "M4A",
            lastError: "Offline",
            sourceWasKeyboard: true
        ))
        #expect(first.audioFormat == "m4a")
        #expect(first.fileName.hasSuffix(".m4a"))
        #expect(first.sourceWasKeyboard)
        #expect(store.readAudioData(for: first.id) == Data([1, 2, 3, 4]))
        #expect(store.readAudioData(for: UUID()) == nil)
        #expect(store.updateError(id: UUID(), message: "nope").count == 1)
        #expect(store.delete(id: UUID()).count == 1)

        // maxEntries: 0 is clamped to 1, so saving a second record evicts the first and its file.
        let second = try #require(store.save(
            audioData: Data([5, 6]),
            durationSeconds: 2,
            style: .natural,
            audioFormat: "WAV",
            lastError: "Timeout"
        ))
        #expect(second.audioFormat == "wav")
        let loaded = store.load()
        #expect(loaded.count == 1)
        #expect(loaded.first?.id == second.id)
        #expect(store.readAudioData(for: first.id) == nil)

        // Missing backing file is filtered out of load().
        let secondPath = dir.appendingPathComponent(second.fileName)
        try FileManager.default.removeItem(at: secondPath)
        #expect(store.load().isEmpty)

        // Recreate a fresh entry and verify purge deletes both row and file.
        let third = try #require(store.save(
            audioData: Data([9]),
            durationSeconds: 0.5,
            style: .professional,
            lastError: "Retry"
        ))
        let thirdPath = dir.appendingPathComponent(third.fileName)
        #expect(FileManager.default.fileExists(atPath: thirdPath.path))
        let purged = store.purgeExpired(maxAgeSeconds: 60, now: Date().addingTimeInterval(-120))
        #expect(purged.count == 1)
        let removed = store.purgeExpired(maxAgeSeconds: 0, now: Date().addingTimeInterval(5))
        #expect(removed.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: thirdPath.path))
        #expect(store.load().isEmpty)

        let fourth = try #require(store.save(
            audioData: Data([7]),
            durationSeconds: 1,
            style: .natural,
            lastError: "Err"
        ))
        store.clear()
        #expect(store.load().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(fourth.fileName).path))
    }

    // KNOWN BUG (moyen) — PendingAudioStore has no serialization/locking: concurrent save() calls each
    // read the index, insert their own record and atomically overwrite the file, silently losing recordings.
    @Test("KNOWN BUG (moyen): PendingAudioStore concurrent saves keep every pending recording")
    func pendingAudioStoreKnownBugConcurrentSaves() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("talkflow.campaign.pending.concurrent.\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PendingAudioStore(directoryURL: dir, maxEntries: 100)
        let box = PendingStoreBox(store: store)
        let count = 32

        let saved = await withTaskGroup(of: Bool.self) { group in
            for index in 0..<count {
                group.addTask {
                    let record = box.store.save(
                        audioData: Data(repeating: UInt8(truncatingIfNeeded: index + 1), count: 64),
                        durationSeconds: Double(index),
                        style: .natural,
                        lastError: "error \(index)"
                    )
                    return record != nil
                }
            }
            var results: [Bool] = []
            for await ok in group { results.append(ok) }
            return results
        }

        #expect(saved.allSatisfy { $0 })
        let loaded = store.load()
        #expect(loaded.count == count, "Expected \(count) recordings, got \(loaded.count) — concurrent saves lost entries")
        #expect(Set(loaded.map(\.fileName)).count == loaded.count)
    }

    @Test("PendingAudioStore load ignores corrupted index and keeps valid files")
    func pendingAudioStoreCorruptedIndex() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("talkflow.campaign.pending.corrupt.\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PendingAudioStore(directoryURL: dir, maxEntries: 5)
        _ = try #require(store.save(audioData: Data([1]), durationSeconds: 1, style: .natural, lastError: "a"))
        try Data("corrupted".utf8).write(to: dir.appendingPathComponent("pending_audio_index.json"))
        #expect(store.load().isEmpty)
        let recovered = try #require(store.save(audioData: Data([2]), durationSeconds: 2, style: .natural, lastError: "b"))
        #expect(store.load().map(\.id) == [recovered.id])
    }
}

private final class PendingStoreBox: @unchecked Sendable {
    let store: PendingAudioStore
    init(store: PendingAudioStore) { self.store = store }
}
