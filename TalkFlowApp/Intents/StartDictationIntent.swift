import AppIntents
import Foundation

struct StartDictationIntent: AppIntent {
    static let title: LocalizedStringResource = "Dicter avec TalkFlow"
    static let description = IntentDescription(
        "Ouvre TalkFlow et démarre immédiatement une dictée vocale nettoyée."
    )
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .talkFlowStartDictationFromIntent, object: nil)
        return .result()
    }
}

struct TalkFlowShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartDictationIntent(),
            phrases: [
                "Dicter avec \(.applicationName)",
                "Démarrer une dictée \(.applicationName)",
                "Dictate with \(.applicationName)",
            ],
            shortTitle: "Dicter",
            systemImageName: "mic.fill"
        )
    }
}

extension Notification.Name {
    static let talkFlowStartDictationFromIntent = Notification.Name("talkflow.startDictationFromIntent")
}
