import Foundation
import Testing
@testable import TalkFlowCore

@Suite
struct TranscriptionHistoryStoreTests {
    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suiteName = "talkflow.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (defaults, suiteName)
    }

    @Test("History appends newest first, respects cap, deletes and clears")
    func historyLifecycle() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = TranscriptionHistoryStore(defaults: defaults, maxEntries: 3)

        for index in 1...5 {
            store.append(
                TranscriptionRecord(
                    text: "Note \(index)",
                    durationSeconds: Double(index),
                    provider: .googleAIStudio,
                    model: "gemini-3.8-flash"
                )
            )
        }

        let loaded = store.load()
        #expect(loaded.map(\.text) == ["Note 5", "Note 4", "Note 3"])

        let deleted = store.delete(id: loaded[1].id)
        #expect(deleted.map(\.text) == ["Note 5", "Note 3"])

        store.clear()
        #expect(store.load().isEmpty)
    }

    @Test("mergeWithServer keeps local-only rows and isKept flags")
    func mergeWithServerPreservesLocalMetadata() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = TranscriptionHistoryStore(defaults: defaults)
        let localOnly = TranscriptionRecord(
            text: "Local",
            durationSeconds: 1,
            provider: .talkflowServer,
            model: "gemini-3.8-flash",
            isKept: true
        )
        _ = store.append(localOnly)

        let serverID = UUID()
        let serverRow = TranscriptionRecord(
            id: serverID,
            text: "Serveur",
            durationSeconds: 2,
            provider: .talkflowServer,
            model: "gemini-3.8-flash",
            style: .natural
        )
        let merged = store.mergeWithServer([serverRow])
        #expect(merged.contains(where: { $0.id == localOnly.id && $0.isKept }))
        #expect(merged.contains(where: { $0.id == serverID }))
    }

    @Test("mergeWithServer drops confirmed rows the server no longer has and dedupes pending rows")
    func mergeWithServerServerIsSourceOfTruth() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = TranscriptionHistoryStore(defaults: defaults)
        let deletedOnServer = TranscriptionRecord(
            text: "Supprimé ailleurs",
            durationSeconds: 1,
            provider: .talkflowServer,
            model: "m",
            serverID: "aaaaaaaa-0000-4000-8000-000000000001"
        )
        let legacyDuplicate = TranscriptionRecord(
            text: "Bonjour tout le monde",
            durationSeconds: 1,
            provider: .talkflowServer,
            model: "m",
            isKept: true
        )
        let serverUUID = "bbbbbbbb-0000-4000-8000-000000000002"
        let confirmed = TranscriptionRecord(
            id: UUID(uuidString: serverUUID)!,
            text: "Confirmé",
            durationSeconds: 1,
            provider: .talkflowServer,
            model: "m",
            isKept: true,
            serverID: serverUUID
        )
        _ = store.append(deletedOnServer)
        _ = store.append(legacyDuplicate)
        _ = store.append(confirmed)

        let item = ServerHistoryItem.fixture(id: serverUUID, text: "Confirmé")
        let other = ServerHistoryItem.fixture(id: "cccccccc-0000-4000-8000-000000000003", text: "Bonjour tout le monde")
        let serverRows = [item, other].compactMap(ServerHistoryMapper.transcriptionRecord(from:))
        let merged = store.mergeWithServer(serverRows)

        #expect(merged.count == 2)
        #expect(!merged.contains(where: { $0.text == "Supprimé ailleurs" }))
        #expect(merged.first(where: { $0.serverID == serverUUID })?.isKept == true)
        let dedup = merged.filter { $0.text == "Bonjour tout le monde" }
        #expect(dedup.count == 1)
        #expect(dedup.first?.isKept == true)
        #expect(dedup.first?.serverID == "cccccccc-0000-4000-8000-000000000003")
    }

    @Test("clear keeps pinned rows as local-only and removeAll empties everything")
    func clearDetachesKeptRows() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = TranscriptionHistoryStore(defaults: defaults)
        _ = store.append(TranscriptionRecord(text: "a", durationSeconds: 1, provider: .talkflowServer, model: "m", serverID: "s1"))
        _ = store.append(TranscriptionRecord(text: "b", durationSeconds: 1, provider: .talkflowServer, model: "m", isKept: true, serverID: "s2"))
        let remaining = store.clear()
        #expect(remaining.count == 1)
        #expect(remaining.first?.serverID == nil)
        #expect(store.mergeWithServer([]).count == 1)
        store.removeAll()
        #expect(store.load().isEmpty)
    }

    @Test("TranscriptionRecord decodes legacy JSON without serverID")
    func legacyRecordDecoding() throws {
        let record = TranscriptionRecord(text: "x", durationSeconds: 1, provider: .talkflowServer, model: "m", serverID: "abc")
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as! [String: Any]
        #expect(object["serverID"] as? String == "abc")
        object.removeValue(forKey: "serverID")
        let legacy = try JSONDecoder().decode(TranscriptionRecord.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(legacy.serverID == nil)
        #expect(legacy.id == record.id)
    }

    @Test("Settings persist per-provider models, Wispr Flow styles, and custom dictionary")
    func settingsPersistence() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = TranscriptionSettingsStore(defaults: defaults)
        var settings = store.load()

        #expect(settings.style == .natural)
        #expect(settings.effectiveSystemPrompt.contains("SELF-CORRECTIONS"))
        #expect(settings.effectiveSystemPrompt.contains("Franglais"))
        #expect(settings.model(for: .googleAIStudio) == "gemini-3.8-flash")
        #expect(settings.model(for: .openRouter) == "google/gemini-3.8-flash")

        settings.provider = .openRouter
        settings.setModel("google/gemini-3.5-flash-lite", for: .openRouter)
        settings.style = .professional
        settings.customDictionary = ["SideStore", "iPhone 17 Pro", "OpenRouter"]
        settings.customInstructions = "Toujours tutoyer."
        settings.autoCopyToClipboard = false
        store.save(settings)

        let reloaded = store.load()
        #expect(reloaded.provider == .openRouter)
        #expect(reloaded.activeModel == "google/gemini-3.5-flash-lite")
        #expect(reloaded.model(for: .googleAIStudio) == "gemini-3.8-flash")
        #expect(reloaded.style == .professional)
        #expect(reloaded.customDictionary == ["SideStore", "iPhone 17 Pro", "OpenRouter"])
        #expect(reloaded.effectiveSystemPrompt.contains("SideStore, iPhone 17 Pro, OpenRouter"))
        #expect(reloaded.effectiveSystemPrompt.contains("Toujours tutoyer."))
        #expect(reloaded.autoCopyToClipboard == false)
        #expect(reloaded.keyboardHapticsIntensity == TranscriptionSettings.defaultKeyboardHapticsIntensity)

        settings.keyboardHapticsIntensity = 1.4
        store.save(settings)
        #expect(store.load().keyboardHapticsIntensity == 1)
    }

    @Test("SharedTranscriptionBridge publishes, reads pending once, and syncs preferred style")
    func sharedBridgeLifecycle() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let bridge = SharedTranscriptionBridge(defaults: defaults)
        #expect(bridge.isAppGroupAvailable)
        #expect(bridge.readPendingPayload() == nil)

        let payload = SharedDictationPayload(
            text: "Rendez-vous lundi prochain vers 19h.",
            style: .message,
            sourceWasKeyboard: true
        )
        bridge.publish(payload)

        let pending = bridge.readPendingPayload()
        #expect(pending?.id == payload.id)
        #expect(pending?.text == "Rendez-vous lundi prochain vers 19h.")

        bridge.markInserted(id: payload.id)
        #expect(bridge.readPendingPayload() == nil)
        #expect(bridge.readLatestPayload()?.id == payload.id)

        bridge.savePreferredStyle(.professional)
        #expect(bridge.readPreferredStyle() == .professional)

        bridge.saveKeyboardHapticsIntensity(0.2)
        #expect(bridge.readKeyboardHapticsIntensity() == TranscriptionSettings.keyboardHapticsIntensityRange.lowerBound)
        bridge.saveKeyboardHapticsIntensity(0.84)
        #expect(bridge.readKeyboardHapticsIntensity() == 0.84)
    }

    @Test("InMemorySecretStore saves, trims, reads, and deletes secrets")
    func secretStoreLifecycle() throws {
        let secrets = InMemorySecretStore()
        #expect(try secrets.readSecret(for: "apiKey.openRouter") == nil)

        try secrets.saveSecret("  sk-or-123  ", for: "apiKey.openRouter")
        #expect(try secrets.readSecret(for: "apiKey.openRouter") == "sk-or-123")

        try secrets.saveSecret("   ", for: "apiKey.openRouter")
        #expect(try secrets.readSecret(for: "apiKey.openRouter") == nil)
    }

    @Test("PendingAudioStore persists failed WAV audio on disk, enforces cap, and deletes cleanly")
    func pendingAudioStoreLifecycle() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("talkflow.pending.\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = PendingAudioStore(directoryURL: dir, maxEntries: 2)
        let wav1 = WAVEncoder.encodePCM16Mono(pcmData: Data(repeating: 0x11, count: 640), sampleRate: 16_000)
        let wav2 = WAVEncoder.encodePCM16Mono(pcmData: Data(repeating: 0x22, count: 640), sampleRate: 16_000)
        let wav3 = WAVEncoder.encodePCM16Mono(pcmData: Data(repeating: 0x33, count: 640), sampleRate: 16_000)

        let r1 = try #require(store.save(audioData: wav1, durationSeconds: 2.0, style: .natural, lastError: "Offline"))
        let r2 = try #require(store.save(audioData: wav2, durationSeconds: 3.0, style: .professional, lastError: "Timeout"))
        let r3 = try #require(store.save(audioData: wav3, durationSeconds: 4.0, style: .message, lastError: "HTTP 500"))

        let loaded = store.load()
        #expect(loaded.count == 2)
        #expect(loaded.map(\.id) == [r3.id, r2.id])
        #expect(store.readAudioData(for: r1.id) == nil)
        #expect(store.readAudioData(for: r3.id) == wav3)

        let updated = store.updateError(id: r3.id, message: "Still offline")
        #expect(updated.first?.lastError == "Still offline")

        let afterDelete = store.delete(id: r3.id)
        #expect(afterDelete.count == 1)
        #expect(store.readAudioData(for: r3.id) == nil)
    }

    @Test("TranscriptionHistoryExporter outputs structured ISO-8601 JSON with totals and style")
    func historyJSONExport() throws {
        let records = [
            TranscriptionRecord(
                text: "Premier test export JSON",
                durationSeconds: 3.5,
                provider: .googleAIStudio,
                model: "gemini-3.8-flash",
                style: .professional
            ),
            TranscriptionRecord(
                text: "Deuxième message",
                durationSeconds: 2.0,
                provider: .googleAIStudio,
                model: "gemini-3.8-flash",
                style: .message
            ),
        ]

        let jsonString = try TranscriptionHistoryExporter.exportJSONString(records: records)
        let data = try #require(jsonString.data(using: .utf8))
        let obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(obj["totalRecords"] as? Int == 2)
        #expect(obj["totalWords"] as? Int == 6)
        let items = try #require(obj["records"] as? [[String: Any]])
        #expect(items.first?["style"] as? String == "professional")
        #expect(items.first?["text"] as? String == "Premier test export JSON")
    }
}

@Suite("History weekly retention")
struct HistoryRetentionTests {
    @Test("Entries older than 7 days are purged unless kept; Vider keeps kept entries")
    func purgeKeepsPinnedEntries() {
        let suite = "talkflow.test.retention.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TranscriptionHistoryStore(defaults: defaults)
        let now = Date()
        let day: TimeInterval = 24 * 60 * 60

        let old = TranscriptionRecord(createdAt: now.addingTimeInterval(-8 * day), text: "vieille", durationSeconds: 3, provider: .googleAIStudio, model: "m")
        let oldKept = TranscriptionRecord(createdAt: now.addingTimeInterval(-30 * day), text: "gardée", durationSeconds: 3, provider: .googleAIStudio, model: "m")
        let recent = TranscriptionRecord(createdAt: now.addingTimeInterval(-6 * day), text: "récente", durationSeconds: 3, provider: .googleAIStudio, model: "m")
        store.append(old)
        store.append(oldKept)
        store.append(recent)
        store.setKept(id: oldKept.id, true)

        let remaining = store.purgeExpired(now: now)
        #expect(Set(remaining.map(\.text)) == ["gardée", "récente"])
        #expect(store.load().first { $0.id == oldKept.id }?.isKept == true)

        let afterClear = store.clear()
        #expect(afterClear.map(\.text) == ["gardée"])
        #expect(store.load().map(\.text) == ["gardée"])
    }

    @Test("Older history JSON without isKept still decodes, and the setting defaults to auto-delete")
    func legacyDecoding() throws {
        let json = #"[{"id":"\#(UUID().uuidString)","createdAt":0,"text":"t","durationSeconds":1,"provider":"googleAIStudio","model":"m"}]"#
        let records = try JSONDecoder().decode([TranscriptionRecord].self, from: Data(json.utf8))
        #expect(records.first?.isKept == false)
        let settings = try JSONDecoder().decode(TranscriptionSettings.self, from: Data("{}".utf8))
        #expect(settings.historyAutoDeleteAfterWeek == true)
    }
}

extension ServerHistoryItem {
    static func fixture(id: String, text: String) -> ServerHistoryItem {
        let json = """
        {"id":"\(id)","text":"\(text)","model":"m","duration_seconds":1.0,"created_at":"2026-12-16T10:00:00Z"}
        """
        return try! JSONDecoder().decode(ServerHistoryItem.self, from: Data(json.utf8))
    }
}
