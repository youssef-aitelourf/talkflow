import Foundation
import TalkFlowCore

/// Bridges loopback requests from TalkFlowKeyboard (127.0.0.1:48921) into DictationViewModel.
final class FlowSessionBridgeHandler: FlowSessionRequestHandling, @unchecked Sendable {
    private weak var viewModel: DictationViewModel?

    init(viewModel: DictationViewModel) {
        self.viewModel = viewModel
    }

    func handleHealth() async -> FlowHealthResponse {
        await MainActor.run {
            guard let vm = viewModel else {
                return FlowHealthResponse(active: false, status: .idle)
            }
            let status: FlowSessionStatus = switch vm.state {
            case .idle: .idle
            case .recording: .recording
            case .transcribing: .transcribing
            }
            let musicReady = vm.settings.keepMusicPlaying && vm.audioRecorder.isMusicStandbyActive
            return FlowHealthResponse(
                active: vm.isBackgroundSessionActive || musicReady,
                status: status,
                elapsedSeconds: Int(vm.audioRecorder.elapsedSeconds),
                recordsWithMusic: musicReady
            )
        }
    }

    func handleStart(style: DictationStyle?) async -> FlowActionResponse {
        await MainActor.run {
            guard let vm = viewModel else {
                return FlowActionResponse(ok: false, error: "App inactive", needsForeground: true)
            }
            return vm.handleRemoteStart(style: style)
        }
    }

    func handleStop() async -> FlowActionResponse {
        guard let vm = viewModel else {
            return FlowActionResponse(ok: false, error: "App inactive")
        }
        return await vm.handleRemoteStopAndTranscribe()
    }

    func handleCancel() async -> FlowActionResponse {
        await MainActor.run {
            viewModel?.handleRemoteCancel()
            return FlowActionResponse(ok: true)
        }
    }

    func handleConfig() async -> SharedKeyboardTranscriptionConfig? {
        await MainActor.run {
            viewModel?.currentKeyboardConfig()
        }
    }

    func handleAudioBackup(_ payload: FlowAudioBackupPayload) async -> FlowActionResponse {
        guard let vm = viewModel else {
            return FlowActionResponse(ok: false, error: "App inactive")
        }
        return await vm.handleIncomingKeyboardAudioBackup(payload)
    }
}
