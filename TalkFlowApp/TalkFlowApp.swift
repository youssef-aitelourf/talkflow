import SwiftUI

@main
struct TalkFlowApp: App {
    @State private var viewModel = DictationViewModel()

    var body: some Scene {
        WindowGroup {
            if CommandLine.arguments.contains("--keyboard-preview") {
                KeyboardPreviewView()
            } else {
                DictationView(viewModel: viewModel)
                    .onOpenURL { url in
                        viewModel.handleIncomingURL(url)
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .talkFlowStartDictationFromIntent)) { _ in
                        viewModel.handleShortcutTrigger()
                    }
                    .task {
                        // Restores the account snapshot (and catches an expired session) at launch.
                        if viewModel.isServerLoggedIn {
                            await viewModel.refreshServerAccount()
                        }
                    }
            }
        }
    }
}
