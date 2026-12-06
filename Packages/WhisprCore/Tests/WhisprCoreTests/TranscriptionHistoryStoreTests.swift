import Foundation
import Testing
@testable import WhisprCore

@Suite
struct TranscriptionHistoryStoreTests {
    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suiteName = "whisprflow.tests.\(UUID().uuidString)"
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
                    model: "gemini-2.5-flash"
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

    @Test("Settings persist per-provider models and bilingual FR/EN default prompt")
    func settingsPersistence() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = TranscriptionSettingsStore(defaults: defaults)
        var settings = store.load()

        #expect(settings.systemPrompt.contains("français"))
        #expect(settings.systemPrompt.contains("anglais"))
        #expect(settings.systemPrompt.contains("code-switching"))
        #expect(settings.model(for: .googleAIStudio) == "gemini-3.5-flash")
        #expect(settings.model(for: .openRouter) == "google/gemini-3.5-flash")

        settings.provider = .openRouter
        settings.setModel("google/gemini-3.5-flash-lite", for: .openRouter)
        settings.autoCopyToClipboard = false
        store.save(settings)

        let reloaded = store.load()
        #expect(reloaded.provider == .openRouter)
        #expect(reloaded.activeModel == "google/gemini-3.5-flash-lite")
        #expect(reloaded.model(for: .googleAIStudio) == "gemini-3.5-flash")
        #expect(reloaded.autoCopyToClipboard == false)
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
}
