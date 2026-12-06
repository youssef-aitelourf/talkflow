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
