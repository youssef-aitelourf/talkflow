import AVFoundation
import Foundation
import TalkFlowCore

/// Keeps TalkFlow alive in the background using a silent `.playback` + `.mixWithOthers` session.
/// This keeps the microphone 100% OFF between dictations so AirPods stay in Hi-Fi A2DP stereo
/// (no HFP downgrade, no permanent orange mic indicator).
@MainActor
final class SilentAudioSessionKeeper {
    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private(set) var isRunning = false

    func startSilentPlaybackMode() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            return
        }

        if let engine, engine.isRunning {
            isRunning = true
            return
        }

        let newEngine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        newEngine.attach(node)

        guard let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000)
        else {
            return
        }
        buffer.frameLength = 16_000
        if let channelData = buffer.floatChannelData {
            memset(channelData[0], 0, Int(buffer.frameLength) * MemoryLayout<Float>.size)
        }

        newEngine.connect(node, to: newEngine.mainMixerNode, format: format)
        newEngine.mainMixerNode.outputVolume = 0

        do {
            try newEngine.start()
            node.scheduleBuffer(buffer, at: nil, options: .loops)
            node.play()
            engine = newEngine
            playerNode = node
            isRunning = true
        } catch {
            newEngine.stop()
            isRunning = false
        }
    }

    func pauseForRecording() {
        playerNode?.stop()
        engine?.stop()
        engine = nil
        playerNode = nil
        isRunning = false
    }

    func stopCompletely() {
        pauseForRecording()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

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
            return FlowHealthResponse(
                active: vm.isBackgroundSessionActive,
                status: status,
                elapsedSeconds: Int(vm.audioRecorder.elapsedSeconds)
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
}
