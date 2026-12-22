import AudioToolbox
@preconcurrency import AVFoundation
import Foundation
import Observation
import TalkFlowCore

struct MacRecordedAudio: Sendable {
    let data: Data
    let audioFormat: String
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
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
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
                let power = computeNormalizedPower(int16Data: int16Ptr, frameCount: Int(outBuffer.frameLength))
                let byteCount = Int(outBuffer.frameLength) * MemoryLayout<Int16>.size
                box.append(
                    pcmBytes: UnsafeRawBufferPointer(start: int16Ptr, count: byteCount),
                    normalizedPower: power
                )
            }
        }
        return true
    }

    private static func computeNormalizedPower(int16Data: UnsafePointer<Int16>, frameCount: Int) -> Float {
        guard frameCount > 0 else { return 0 }
        var sumSq: Float = 0
        let step = max(1, frameCount / 256)
        var sampled = 0
        var idx = 0
        let scale = Float(Int16.max)
        while idx < frameCount {
            let s = Float(int16Data[idx]) / scale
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
    private(set) var recentPowers: [Float] = Array(repeating: 0.08, count: 9)

    private static let stopDrainMilliseconds = 100
    nonisolated private static let idleTeardownSeconds: TimeInterval = 150
    nonisolated private static let m4aCompressionThresholdSeconds: TimeInterval = 2.0

    private var engine: AVAudioEngine?
    private let captureBox = MacPCMCaptureBox()
    private var meteringTask: Task<Void, Never>?
    @ObservationIgnored private var idleTeardownTask: Task<Void, Never>?
    @ObservationIgnored private var configRecoveryTask: Task<Void, Never>?
    @ObservationIgnored private var activeAutoStopHandler: (@MainActor (AutoStopReason) -> Void)?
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

    /// Pre-warms `AVAudioEngine` (graph + tap + `prepare()`) without starting hardware capture
    /// so Push-to-Talk starts immediately without cutting the first syllable or showing the mic dot while idle.
    /// Automatically tears down the engine after 150s of inactivity.
    func prepareIfAuthorized() {
        guard Self.authorizationStatus == .authorized, !isRecording else { return }
        if engine != nil {
            scheduleIdleTeardown()
            return
        }
        if (try? buildPreparedEngine()) != nil {
            scheduleIdleTeardown()
        }
    }

    func teardownEngine() {
        idleTeardownTask?.cancel()
        idleTeardownTask = nil
        configRecoveryTask?.cancel()
        configRecoveryTask = nil
        activeAutoStopHandler = nil
        teardownEngineOnly()
    }

    private func scheduleIdleTeardown() {
        idleTeardownTask?.cancel()
        idleTeardownTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.idleTeardownSeconds))
            guard !Task.isCancelled, let self, !self.isRecording else { return }
            self.idleTeardownTask = nil
            self.teardownEngineOnly()
        }
    }

    private func teardownEngineOnly() {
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
        idleTeardownTask?.cancel()
        idleTeardownTask = nil
        configRecoveryTask?.cancel()
        configRecoveryTask = nil
        activeAutoStopHandler = onAutoStop

        captureBox.beginCapture()

        do {
            try startWarmOrFreshEngine()
        } catch {
            captureBox.cancelCapture()
            activeAutoStopHandler = nil
            throw error
        }

        startDate = Date()
        elapsedSeconds = 0
        recentPowers = Array(repeating: 0.08, count: 9)
        self.autoStopOnSilence = autoStopOnSilence
        speechMonitor = SpeechActivityMonitor(
            startedAt: Date().timeIntervalSinceReferenceDate,
            speechThreshold: 0.22,
            silenceTimeoutAfterSpeech: 5.0,
            initialSilenceTimeout: 5.5
        )
        isRecording = true

        startMeteringLoop(maxDurationSeconds: maxDurationSeconds, onAutoStop: onAutoStop)
    }

    func stopRecording() async throws -> MacRecordedAudio {
        guard isRecording else {
            throw MacAudioRecorderError.noActiveRecording
        }
        meteringTask?.cancel()
        meteringTask = nil
        speechMonitor = nil
        activeAutoStopHandler = nil

        // Drain ~100 ms so CoreAudio's tap delivers the trailing syllable before stopping
        try? await Task.sleep(for: .milliseconds(Self.stopDrainMilliseconds))
        guard isRecording else {
            throw MacAudioRecorderError.noActiveRecording
        }

        configRecoveryTask?.cancel()
        configRecoveryTask = nil

        let duration = max(elapsedSeconds, Date().timeIntervalSince(startDate ?? Date()))
        let pcmData = captureBox.finishCapture()
        stopAndWarmEngine()
        startDate = nil
        isRecording = false
        recentPowers = Array(repeating: 0.08, count: 9)

        return try await Self.processCapturedPCMOffMainActor(pcmData: pcmData, durationSeconds: duration)
    }

    func cancelRecording() {
        configRecoveryTask?.cancel()
        configRecoveryTask = nil
        meteringTask?.cancel()
        meteringTask = nil
        speechMonitor = nil
        activeAutoStopHandler = nil
        captureBox.cancelCapture()
        stopAndWarmEngine()
        startDate = nil
        isRecording = false
        elapsedSeconds = 0
        recentPowers = Array(repeating: 0.08, count: 9)
    }

    @discardableResult
    private func buildPreparedEngine() throws -> AVAudioEngine {
        teardownEngineOnly()

        let newEngine = AVAudioEngine()
        let inputNode = newEngine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw MacAudioRecorderError.failedToStart("Aucun micro d'entrée détecté")
        }

        guard NonIsolatedMacAudioTap.install(on: inputNode, box: captureBox) else {
            throw MacAudioRecorderError.failedToStart("Format audio non supporté")
        }

        newEngine.prepare()
        engine = newEngine
        observeConfigChanges(for: newEngine)
        return newEngine
    }

    private func startWarmOrFreshEngine() throws {
        // Fast path: reuse already prepared engine to eliminate cold-start latency
        if let warmEngine = engine {
            let inputFormat = warmEngine.inputNode.outputFormat(forBus: 0)
            if inputFormat.sampleRate > 0, inputFormat.channelCount > 0 {
                do {
                    if !warmEngine.isRunning {
                        try warmEngine.start()
                    }
                    return
                } catch {
                    // Fall through to rebuild a fresh engine if hardware changed underneath
                }
            }
        }

        let freshEngine = try buildPreparedEngine()
        do {
            try freshEngine.start()
        } catch {
            teardownEngineOnly()
            throw MacAudioRecorderError.failedToStart(error.localizedDescription)
        }
    }

    private func stopAndWarmEngine() {
        guard let engine else { return }
        engine.stop()
        // Keep the graph prepared for instant next start without keeping the mic active,
        // and automatically tear down after 150 s of inactivity.
        if engine.inputNode.outputFormat(forBus: 0).sampleRate > 0 {
            engine.prepare()
            scheduleIdleTeardown()
        } else {
            teardownEngineOnly()
        }
    }

    private func observeConfigChanges(for targetEngine: AVAudioEngine) {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
        }
        // Capture only the identity: AVAudioEngine is not Sendable and Xcode 26 (CI) rejects sending it.
        let targetID = ObjectIdentifier(targetEngine)
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: targetEngine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let engine = self.engine, ObjectIdentifier(engine) == targetID else { return }
                self.handleConfigurationChange()
            }
        }
    }

    private func handleConfigurationChange() {
        if !isRecording {
            // Hardware changed while idle (e.g. AirPods connected) — rebuild the warm engine cleanly
            teardownEngineOnly()
            prepareIfAuthorized()
            return
        }

        // Hardware changed mid-recording (e.g. Bluetooth switch) — restart engine while preserving captured PCM
        configRecoveryTask?.cancel()
        configRecoveryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if self.tryRestartEnginePreservingCapture() {
                return
            }
            // Route switches (Bluetooth HFP) can briefly report 0 Hz; retry once after settling
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, self.isRecording else { return }
            if self.tryRestartEnginePreservingCapture() {
                return
            }
            self.activeAutoStopHandler?(.hardwareConfigChanged)
        }
    }

    private func tryRestartEnginePreservingCapture() -> Bool {
        teardownEngineOnly()

        let newEngine = AVAudioEngine()
        let inputNode = newEngine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              NonIsolatedMacAudioTap.install(on: inputNode, box: captureBox)
        else {
            return false
        }

        do {
            newEngine.prepare()
            try newEngine.start()
            engine = newEngine
            observeConfigChanges(for: newEngine)
            return true
        } catch {
            inputNode.removeTap(onBus: 0)
            newEngine.stop()
            return false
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
                let exactElapsed = self.startDate.map { nowDate.timeIntervalSince($0) } ?? self.elapsedSeconds
                let wholeSeconds = floor(max(0, exactElapsed))
                if wholeSeconds != self.elapsedSeconds {
                    self.elapsedSeconds = wholeSeconds
                }
                let power = self.captureBox.currentPower()
                var bars = self.recentPowers
                bars.removeFirst()
                bars.append(max(0.08, min(1.0, power * 1.15)))
                self.recentPowers = bars

                if exactElapsed >= limit {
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

    nonisolated private static func processCapturedPCMOffMainActor(
        pcmData: Data,
        durationSeconds: TimeInterval
    ) async throws -> MacRecordedAudio {
        try await Task.detached(priority: .userInitiated) {
            guard pcmData.count >= 1600 else {
                throw MacAudioRecorderError.emptyAudio
            }
            guard SpeechActivityMonitor.containsSpeech(inPCM16: pcmData) else {
                throw MacAudioRecorderError.emptyAudio
            }
            if durationSeconds >= Self.m4aCompressionThresholdSeconds,
               let m4aData = encodeM4A(pcm16MonoData: pcmData)
            {
                return MacRecordedAudio(data: m4aData, audioFormat: "m4a", durationSeconds: durationSeconds)
            }
            let wavData = WAVEncoder.encodePCM16Mono(pcmData: pcmData, sampleRate: 16_000)
            return MacRecordedAudio(data: wavData, audioFormat: "wav", durationSeconds: durationSeconds)
        }.value
    }

    nonisolated private static func encodeM4A(pcm16MonoData: Data) -> Data? {
        let bytesPerFrame = MemoryLayout<Int16>.size
        let totalFrames = pcm16MonoData.count / bytesPerFrame
        guard totalFrames > 0 else { return nil }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("talkflow-dictation-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        var outputFormat = AudioStreamBasicDescription(
            mSampleRate: 16_000,
            mFormatID: kAudioFormatMPEG4AAC,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: 1024,
            mBytesPerFrame: 0,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 0,
            mReserved: 0
        )

        var extFile: ExtAudioFileRef?
        let createStatus = ExtAudioFileCreateWithURL(
            tempURL as CFURL,
            kAudioFileM4AType,
            &outputFormat,
            nil,
            AudioFileFlags.eraseFile.rawValue,
            &extFile
        )
        guard createStatus == noErr, let file = extFile else {
            return nil
        }

        var disposed = false
        defer {
            if !disposed {
                ExtAudioFileDispose(file)
            }
        }

        var clientFormat = AudioStreamBasicDescription(
            mSampleRate: 16_000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: UInt32(bytesPerFrame),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(bytesPerFrame),
            mChannelsPerFrame: 1,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        let clientStatus = ExtAudioFileSetProperty(
            file,
            kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
            &clientFormat
        )
        guard clientStatus == noErr else { return nil }

        var converter: AudioConverterRef?
        var converterSize = UInt32(MemoryLayout<AudioConverterRef?>.size)
        if ExtAudioFileGetProperty(file, kExtAudioFileProperty_AudioConverter, &converterSize, &converter) == noErr,
           let converter
        {
            var bitRate: UInt32 = 32_000
            let bitRateStatus = AudioConverterSetProperty(
                converter,
                kAudioConverterEncodeBitRate,
                UInt32(MemoryLayout<UInt32>.size),
                &bitRate
            )
            if bitRateStatus == noErr {
                // Tell ExtAudioFile the converter settings changed so they are applied.
                var nullConfig: UnsafeRawPointer?
                ExtAudioFileSetProperty(
                    file,
                    kExtAudioFileProperty_ConverterConfig,
                    UInt32(MemoryLayout<UnsafeRawPointer?>.size),
                    &nullConfig
                )
            }
        }

        let writeStatus: OSStatus = pcm16MonoData.withUnsafeBytes { rawBuffer in
            guard let basePtr = rawBuffer.baseAddress else { return -1 }
            let chunkFrames = 8192
            var frameOffset = 0
            while frameOffset < totalFrames {
                let framesToWrite = min(chunkFrames, totalFrames - frameOffset)
                let byteOffset = frameOffset * bytesPerFrame
                let byteCount = framesToWrite * bytesPerFrame
                var bufferList = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 1,
                        mDataByteSize: UInt32(byteCount),
                        mData: UnsafeMutableRawPointer(mutating: basePtr.advanced(by: byteOffset))
                    )
                )
                let status = ExtAudioFileWrite(file, UInt32(framesToWrite), &bufferList)
                if status != noErr {
                    return status
                }
                frameOffset += framesToWrite
            }
            return noErr
        }
        guard writeStatus == noErr else { return nil }

        let disposeStatus = ExtAudioFileDispose(file)
        disposed = true
        guard disposeStatus == noErr else { return nil }

        guard let encoded = try? Data(contentsOf: tempURL), encoded.count > 128 else {
            return nil
        }
        return encoded
    }
}
