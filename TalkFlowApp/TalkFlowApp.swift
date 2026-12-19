import SwiftUI

@main
struct TalkFlowApp: App {
    @State private var viewModel: DictationViewModel
    @State private var meetingViewModel: IOSMeetingViewModel

    init() {
        let dictationVM = DictationViewModel()
        _viewModel = State(initialValue: dictationVM)
        _meetingViewModel = State(initialValue: IOSMeetingViewModel(dictationViewModel: dictationVM))
    }

    var body: some Scene {
        WindowGroup {
            if CommandLine.arguments.contains("--keyboard-preview") {
                KeyboardPreviewView()
            } else {
                RootTabView(viewModel: viewModel, meetingViewModel: meetingViewModel)
                    .onOpenURL { url in
                        if url.isFileURL {
                            viewModel.showOnboardingSheet = false
                            viewModel.showStatsSheet = false
                            viewModel.selectedTab = .meetings
                            Task {
                                await meetingViewModel.importIncomingFile(url: url)
                            }
                        } else {
                            viewModel.handleIncomingURL(url)
                        }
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
                    .task(priority: .background) {
                        await Self.cleanUpTemporaryFiles(viewModel: viewModel)
                    }
            }
        }
    }

    /// Launch housekeeping on a background-priority task (never blocks the first frame):
    /// meeting exports, stale Dictaphone inbox / chunk files and expired pending audio.
    private static func cleanUpTemporaryFiles(viewModel: DictationViewModel) async {
        await Task.detached(priority: .background) {
            IOSMeetingExporter.purgeStaleExports()
            IOSMeetingAudioPreparer.purgeStaleTempFiles()
        }.value
        await viewModel.purgeExpiredPendingAudios()
    }
}
