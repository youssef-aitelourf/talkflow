import SwiftUI

@main
struct TalkFlowApp: App {
    @State private var viewModel = DictationViewModel()

    var body: some Scene {
        WindowGroup {
            DictationView(viewModel: viewModel)
                .onOpenURL { url in
                    viewModel.handleIncomingURL(url)
                }
                .onReceive(NotificationCenter.default.publisher(for: .talkFlowStartDictationFromIntent)) { _ in
                    viewModel.handleShortcutTrigger()
                }
        }
    }
}
