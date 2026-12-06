import SwiftUI

@main
struct WhisprFlowApp: App {
    @State private var viewModel = DictationViewModel()

    var body: some Scene {
        WindowGroup {
            DictationView(viewModel: viewModel)
                .onOpenURL { url in
                    viewModel.handleIncomingURL(url)
                }
                .onReceive(NotificationCenter.default.publisher(for: .whisprFlowStartDictationFromIntent)) { _ in
                    viewModel.handleShortcutTrigger()
                }
        }
    }
}
