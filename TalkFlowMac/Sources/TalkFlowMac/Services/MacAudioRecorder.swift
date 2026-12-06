@preconcurrency import AVFoundation
import Foundation
import Observation
import TalkFlowCore

struct MacRecordedAudio: Sendable {
    let data: Data
    let durationSeconds: TimeInterval
}

enum MacAudioRecorderError: Error, LocalizedError {
    case microphonePermissionDenied
    case failedToStart(String)
    case noActiveRecording
    case emptyAudio

    var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied:
            return "Accès au micro refusé. Active-le dans Réglages Système → Confidentialité et sécurité → Micro."
        case .failedToStart(let detail):
            return "Impossible de démarrer l'enregistrement (\(detail))."
        case .noActiveRecording:
            return "Aucun enregistrement actif."
        case .emptyAudio:
            return "Audio trop court ou silencieux."
        }
    }
}

private final class MacPCMCaptureBox: @unchecked Sendable {
    private let lock = NSLock()
    private var capturing = false
    private var pcmBuffer = Data()
    private var latestPower: Float = 0

    var isCapturing: Bool {
        lock.lock()
        defer { lock.unlock() }
        return capturing
    }

    func beginCapture() {
        lock.lock()
        pcmBuffer.removeAll(keepingCapacity: true)
        latestPower = 0
        capturing = true
        lock.unlock()
    }

    func append(pcmBytes: UnsafeRawBufferPointer, normalizedPower: Float) {
        lock.lock()
        if capturing {
            if let base = pcmBytes.baseAddress, pcmBytes.count > 0 {
                pcmBuffer.append(base.assumingMemoryBound(to: UInt8.self), count: pcmBytes.count)
            }
            latestPower = normalizedPower
        }
        lock.unlock()
    }

    func currentPower() -> Float {
        lock.lock()
        defer { lock.unlock() }
        return capturing ? latestPower : 0
    }

    func finishCapture() -> Data {
        lock.lock()
        capturing = false
        let data = pcmBuffer
        pcmBuffer.removeAll(keepingCapacity: false)
        latestPower = 0
        lock.unlock()
        return data
    }

    func cancelCapture() {
        lock.lock()
        capturing = false
        pcmBuffer.removeAll(keepingCapacity: false)
        latestPower = 0
        lock.unlock()
    }
}

/// Strictly `nonisolated` CoreAudio tap installer (Swift 6 safe: never asserts MainActor on CoreAudio thread).
private enum NonIsolatedMacAudioTap {
    nonisolated static func install(on inputNode: AVAudioInputNode, box: MacPCMCaptureBox) -> Bool {
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: true
        ) else {
            return false
        }

        final class ConverterHolder: @unchecked Sendable {
            var sourceFormat: AVAudioFormat?
            var converter: AVAudioConverter?
        }
        let holder = ConverterHolder()

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 4096, format: nil) { buffer, _ in
            guard box.isCapturing else { return }
            let bufFormat = buffer.format
            guard bufFormat.sampleRate > 0, bufFormat.channelCount > 0, buffer.frameLength > 0 else {
                return
            }

            if holder.sourceFormat != bufFormat || holder.converter == nil {
                holder.sourceFormat = bufFormat
                holder.converter = AVAudioConverter(from: bufFormat, to: targetFormat)
            }
            guard let converter = holder.converter else { return }

            let power = computeNormalizedPower(buffer: buffer)
            let ratio = 16_000.0 / bufFormat.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
            guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
                return
            }

            var provided = false
            var convError: NSError?
            let status = converter.convert(to: outBuffer, error: &convError) { _, outStatus in
                if provided {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                provided = true
                outStatus.pointee = .haveData
                return buffer
            }

            if status != .error, outBuffer.frameLength > 0, let int16Ptr = outBuffer.int16ChannelData?[0] {
                let byteCount = Int(outBuffer.frameLength) * MemoryLayout<Int16>.size
                box.append(
                    pcmBytes: UnsafeRawBufferPointer(start: int16Ptr, count: byteCount),
                    normalizedPower: power
                )
            }
        }
        return true
    }

    private static func computeNormalizedPower(buffer: AVAudioPCMBuffer) -> Float {
        guard let floatData = buffer.floatChannelData?[0], buffer.frameLength > 0 else {
            return 0
        }
        let count = Int(buffer.frameLength)
        var sumSq: Float = 0
        let step = max(1, count / 256)
        var sampled = 0
        var idx = 0
        while idx < count {
            let s = floatData[idx]
            sumSq += s * s
            sampled += 1
            idx += step
        }
        let rms = sqrt(sumSq / Float(max(1, sampled)))
        let db = 20 * log10(max(rms, 1e-6))
        let clamped = max(-55.0, min(0.0, db))
        return (clamped + 55.0) / 55.0
    }
}

/// Native macOS `AVAudioEngine` recorder: captures 16 kHz mono Int16 PCM WAV without interrupting music playback,
/// exposes real-time audio level metering for the floating HUD waveform, and supports 5s silence auto-stop in hands-free mode.
@MainActor
@Observable
final class MacAudioRecorder {
    enum AutoStopReason: Equatable, Sendable {
        case maxDurationReached
        case silenceAfterSpeech
        case initialSilence
        case hardwareConfigChanged
    }

    private(set) var isRecording = false
    private(set) var elapsedSeconds: TimeInterval = 0
    private(set) var normalizedPower: Float = 0
    private(set) var recentPowers: [Float] = Array(repeating: 0.08, count: 9)

    private var engine: AVAudioEngine?
    private let captureBox = MacPCMCaptureBox()
    private var meteringTask: Task<Void, Never>?
    private var startDate: Date?
    private var speechMonitor: SpeechActivityMonitor?
    private var autoStopOnSilence = false
    @ObservationIgnored nonisolated(unsafe) private var configObserver: NSObjectProtocol?

    deinit {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
        }
    }

    static var authorizationStatus: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    func requestPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .denied, .restricted:
            return false
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        @unknown default:
            return false
        }
    }

    func enableSilenceAutoStop() {
        autoStopOnSilence = true
        if speechMonitor == nil {
            speechMonitor = SpeechActivityMonitor(
                startedAt: Date().timeIntervalSinceReferenceDate,
                speechThreshold: 0.22,
                silenceTimeoutAfterSpeech: 5.0,
                initialSilenceTimeout: 5.5
            )
        }
    }

    func startRecording(
        maxDurationSeconds: Int,
        autoStopOnSilence: Bool,
        onAutoStop: @escaping @MainActor (AutoStopReason) -> Void
    ) throws {
        stopEngineIfNeeded()

        let newEngine = AVAudioEngine()
        let inputNode = newEngine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw MacAudioRecorderError.failedToStart("Aucun micro d'entrée détecté")
        }

        guard NonIsolatedMacAudioTap.install(on: inputNode, box: captureBox) else {
            throw MacAudioRecorderError.failedToStart("Format audio non supporté")
        }

        captureBox.beginCapture()
        do {
            newEngine.prepare()
            try newEngine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            newEngine.stop()
            captureBox.cancelCapture()
            throw MacAudioRecorderError.failedToStart(error.localizedDescription)
        }

        engine = newEngine
        startDate = Date()
        elapsedSeconds = 0
        normalizedPower = 0
        recentPowers = Array(repeating: 0.08, count: 9)
        self.autoStopOnSilence = autoStopOnSilence
        speechMonitor = SpeechActivityMonitor(
            startedAt: Date().timeIntervalSinceReferenceDate,
            speechThreshold: 0.22,
            silenceTimeoutAfterSpeech: 5.0,
            initialSilenceTimeout: 5.5
        )
        isRecording = true

        observeConfigChanges(for: newEngine, onAutoStop: onAutoStop)
        startMeteringLoop(maxDurationSeconds: maxDurationSeconds, onAutoStop: onAutoStop)
    }

    func stopRecording() throws -> MacRecordedAudio {
        guard isRecording else {
            throw MacAudioRecorderError.noActiveRecording
        }
        let duration = max(elapsedSeconds, Date().timeIntervalSince(startDate ?? Date()))
        meteringTask?.cancel()
        meteringTask = nil
        speechMonitor = nil

        let pcmData = captureBox.finishCapture()
        stopEngineIfNeeded()
        startDate = nil
        isRecording = false
        normalizedPower = 0
        recentPowers = Array(repeating: 0.08, count: 9)

        guard pcmData.count >= 1600 else {
            throw MacAudioRecorderError.emptyAudio
        }
        guard SpeechActivityMonitor.containsSpeech(inPCM16: pcmData) else {
            throw MacAudioRecorderError.emptyAudio
        }
        let wavData = WAVEncoder.encodePCM16Mono(pcmData: pcmData, sampleRate: 16_000)
        return MacRecordedAudio(data: wavData, durationSeconds: duration)
    }

    func cancelRecording() {
        meteringTask?.cancel()
        meteringTask = nil
        speechMonitor = nil
        captureBox.cancelCapture()
        stopEngineIfNeeded()
        startDate = nil
        isRecording = false
        elapsedSeconds = 0
        normalizedPower = 0
        recentPowers = Array(repeating: 0.08, count: 9)
    }

    private func stopEngineIfNeeded() {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
            self.configObserver = nil
        }
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
    }

    private func observeConfigChanges(
        for targetEngine: AVAudioEngine,
        onAutoStop: @escaping @MainActor (AutoStopReason) -> Void
    ) {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
        }
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: targetEngine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording, self.engine?.isRunning != true else { return }
                onAutoStop(.hardwareConfigChanged)
            }
        }
    }

    private func startMeteringLoop(
        maxDurationSeconds: Int,
        onAutoStop: @escaping @MainActor (AutoStopReason) -> Void
    ) {
        meteringTask?.cancel()
        let limit = TimeInterval(max(10, maxDurationSeconds))
        meteringTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.isRecording else { break }
                let nowDate = Date()
                if let start = self.startDate {
                    self.elapsedSeconds = nowDate.timeIntervalSince(start)
                }
                let power = self.captureBox.currentPower()
                self.normalizedPower = power
                var bars = self.recentPowers
                bars.removeFirst()
                bars.append(max(0.08, min(1.0, power * 1.15)))
                self.recentPowers = bars

                if self.elapsedSeconds >= limit {
                    onAutoStop(.maxDurationReached)
                    return
                }

                let decision = self.speechMonitor?.ingest(
                    level: power,
                    now: nowDate.timeIntervalSinceReferenceDate
                )
                if self.autoStopOnSilence, let decision {
                    switch decision {
                    case .continueRecording:
                        break
                    case .autoStopWithSpeech:
                        onAutoStop(.silenceAfterSpeech)
                        return
                    case .autoCancelNoSpeech:
                        onAutoStop(.initialSilence)
                        return
                    }
                }

                try? await Task.sleep(for: .milliseconds(65))
            }
        }
    }
}
