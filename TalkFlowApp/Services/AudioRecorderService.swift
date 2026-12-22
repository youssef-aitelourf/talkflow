import AVFoundation
import Foundation
import Observation
import TalkFlowCore

/// Raw 16 kHz mono PCM16 captured from the microphone, before encoding (cheap to hand off).
struct CapturedAudio: Sendable {
    let pcm: Data
    let durationSeconds: TimeInterval
}

/// Upload-ready dictation audio: `format` is `"m4a"` (AAC 32 kbps mono) or `"wav"` (16 kHz mono PCM16).
struct RecordedAudio: Sendable {
    let data: Data
    let format: String
    let durationSeconds: TimeInterval
}

/// Encodes captured PCM off the MainActor: speech check, WAV, and M4A/AAC 32 kbps for dictations of 2 s or more.
/// Falls back to WAV when the dictation is shorter than `minimumM4ADuration` or when the AAC encoder fails.
enum DictationAudioEncoder {
    static let minimumM4ADuration: TimeInterval = 2
    private static let sampleRate = 16_000
    private static let queue = DispatchQueue(label: "com.talkflow.dictation-encoder", qos: .userInitiated)

    static func encode(_ captured: CapturedAudio) async throws -> RecordedAudio {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    continuation.resume(returning: try encodeSync(captured))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func encodeSync(_ captured: CapturedAudio) throws -> RecordedAudio {
        guard !captured.pcm.isEmpty else {
            throw AudioRecorderError.failedToReadRecording
        }
        guard SpeechActivityMonitor.containsSpeech(inPCM16: captured.pcm) else {
            throw AudioRecorderError.noSpeechDetected
        }

        if captured.durationSeconds >= minimumM4ADuration,
           let m4a = try? encodeM4A(pcm: captured.pcm),
           !m4a.isEmpty {
            return RecordedAudio(data: m4a, format: "m4a", durationSeconds: captured.durationSeconds)
        }

        let wav = WAVEncoder.encodePCM16Mono(pcmData: captured.pcm, sampleRate: UInt32(sampleRate))
        return RecordedAudio(data: wav, format: "wav", durationSeconds: captured.durationSeconds)
    }

    private static func encodeM4A(pcm: Data) throws -> Data {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("talkflow-dictation-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeM4A(pcm: pcm, to: url)
        return try Data(contentsOf: url)
    }

    /// Streams the PCM through `AVAudioFile` (AAC-LC, 16 kHz, mono, 32 kbps) in 1 s slices.
    /// The file is finalised when it leaves this function's scope.
    private static func writeM4A(pcm: Data, to url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000,
        ]
        let file = try AVAudioFile(
            forWriting: url,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        let format = file.processingFormat
        let totalFrames = pcm.count / MemoryLayout<Int16>.size
        let sliceFrames = sampleRate
        var offset = 0

        try pcm.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            while offset < totalFrames {
                let count = min(sliceFrames, totalFrames - offset)
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
                      let channel = buffer.floatChannelData?[0]
                else {
                    throw AudioRecorderError.failedToReadRecording
                }
                buffer.frameLength = AVAudioFrameCount(count)
                for index in 0..<count {
                    let sample = raw.loadUnaligned(
                        fromByteOffset: (offset + index) * MemoryLayout<Int16>.size,
                        as: Int16.self
                    )
                    channel[index] = Float(sample) / 32_768.0
                }
                try file.write(from: buffer)
                offset += count
            }
        }
    }
}

enum AudioRecorderError: Error, LocalizedError {
    case microphonePermissionDenied
    case failedToStartRecording(String)
    case noActiveRecording
    case failedToReadRecording
    case noSpeechDetected

    var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied:
            return "Accès au microphone refusé. Active-le dans Réglages > TalkFlow > Micro."
        case .failedToStartRecording(let details):
            return "Impossible de démarrer l'enregistrement audio (\(details))."
        case .noActiveRecording:
            return "Aucun enregistrement en cours."
        case .failedToReadRecording:
            return "Impossible de lire le fichier audio enregistré."
        case .noSpeechDetected:
            return "Aucune voix détectée."
        }
    }
}

/// Thread-safe lock-protected capture buffer written from CoreAudio's real-time tap thread
/// and drained on the MainActor when the user stops dictating.
private final class PCMCaptureBox: @unchecked Sendable {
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
        let captured = pcmBuffer
        pcmBuffer.removeAll(keepingCapacity: false)
        latestPower = 0
        lock.unlock()
        return captured
    }

    func cancelCapture() {
        lock.lock()
        capturing = false
        pcmBuffer.removeAll(keepingCapacity: false)
        latestPower = 0
        lock.unlock()
    }
}

/// Strictly `nonisolated` CoreAudio tap installer.
///
/// CRITICAL (Swift 6): `AVAudioInputNode.installTap` invokes its block on CoreAudio's real-time
/// audio thread (`AURemoteIO`), NOT the MainActor. Creating the tap closure inside a `@MainActor`
/// method causes Swift 6 to inject `_dispatch_assert_queue_main` into the Obj-C block and crash
/// immediately with `SIGTRAP` on real iOS devices. Keeping tap installation in this `nonisolated`
/// type guarantees zero MainActor executor assertions on the audio thread.
private enum NonIsolatedAudioTap {
    nonisolated static func install(on inputNode: AVAudioInputNode, box: PCMCaptureBox) -> Bool {
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: true
        ) else {
            return false
        }

        // Cache converter per-input-format on the audio thread so hardware route changes never mismatch.
        final class ConverterHolder: @unchecked Sendable {
            var sourceFormat: AVAudioFormat?
            var converter: AVAudioConverter?
        }
        let holder = ConverterHolder()

        inputNode.removeTap(onBus: 0)
        // `format: nil` safely matches the node's actual hardware bus format (including iPhone 17 Pro multi-mic).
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
        let stride = max(1, count / 256)
        var samples = 0
        var i = 0
        while i < count {
            let s = floatData[i]
            sumSq += s * s
            samples += 1
            i += stride
        }
        let rms = sqrt(sumSq / Float(max(1, samples)))
        let db = 20 * log10(max(rms, 1e-6))
        let clamped = max(-55.0, min(0.0, db))
        return (clamped + 55.0) / 55.0
    }
}

/// Single unified `AVAudioEngine` capture service used for BOTH foreground in-app dictation
/// and **in-place background keyboard dictation** (zero app switch after the 1st launch, just like Wispr Flow).
@MainActor
@Observable
final class AudioRecorderService: NSObject {
    enum AutoStopReason: Equatable, Sendable {
        case maxDurationReached
        case silenceAfterSpeech
        case initialSilence
        /// Phone call / Siri interruption, or the input device went away (AirPods removed).
        case audioInterrupted
    }

    static let warmSessionOptions: AVAudioSession.CategoryOptions = [
        .mixWithOthers,
        .defaultToSpeaker,
        .allowBluetoothA2DP,
    ]

    /// One-shot recording options (without `.mixWithOthers`) so iOS formally pauses AirPods/Spotify/Apple Music
    /// and resumes playback cleanly via `.notifyOthersOnDeactivation` as soon as dictation stops.
    /// `.allowBluetoothHFP` lets AirPods / Bluetooth headsets act as the microphone. It is not in the warm
    /// options: a permanently running HFP input would drop music to call quality while the session stays warm.
    static let oneShotSessionOptions: AVAudioSession.CategoryOptions = [
        .defaultToSpeaker,
        .allowBluetoothA2DP,
        .allowBluetoothHFP,
    ]

    private(set) var isRecording = false
    private(set) var isEngineWarm = false
    private(set) var elapsedSeconds: TimeInterval = 0
    private(set) var normalizedPower: Float = 0

    /// `true` while the music standby (mixable session + silent output-only engine) is running.
    private(set) var isMusicStandbyActive = false

    private var engine: AVAudioEngine?
    /// Music standby: output-only engine playing silence. It never touches `inputNode`, so the mic stays off.
    private var standbyEngine: AVAudioEngine?
    private var standbyPlayer: AVAudioPlayerNode?
    /// Short-lived input engine used only while recording in music-standby mode.
    private var captureEngine: AVAudioEngine?
    private var recordingUsesStandby = false
    private var captureRestartCount = 0
    private var shouldKeepStandby = false
    private var standbyFailureCount = 0
    private var standbyRestartTask: Task<Void, Never>?
    /// Last reason the standby could not start (NSError domain/code), reported by `startRecording`.
    private var lastStandbyError: String?
    private let captureBox = PCMCaptureBox()
    private var meteringTask: Task<Void, Never>?
    private var startDate: Date?
    private var speechMonitor: SpeechActivityMonitor?
    nonisolated(unsafe) private var configObserver: NSObjectProtocol?
    nonisolated(unsafe) private var standbyConfigObserver: NSObjectProtocol?
    nonisolated(unsafe) private var captureConfigObserver: NSObjectProtocol?
    nonisolated(unsafe) private var sessionObservers: [NSObjectProtocol] = []
    private var activeAutoStopHandler: (@MainActor (AutoStopReason) -> Void)?

    /// Serial queue for `AVAudioSession` activation/deactivation: never runs on the main thread
    /// (avoids `AVAudioSession Hang Risk` on launch/scene transitions).
    private static let audioSessionQueue = DispatchQueue(label: "com.talkflow.audio-session", qos: .userInitiated)
    /// `true` only when this service successfully called `setActive(true)` and has not deactivated yet.
    private var ownsAudioSession = false

    private func activateAudioSessionIfNeeded(options: AVAudioSession.CategoryOptions) -> Bool {
        Self.audioSessionQueue.sync {
            let session = AVAudioSession.sharedInstance()
            do {
                if session.category != .playAndRecord || session.categoryOptions != options {
                    try session.setCategory(.playAndRecord, mode: .default, options: options)
                }
                try session.setActive(true)
                return true
            } catch {
                return false
            }
        }
    }

    /// Deactivates the session only if we activated it, off the main thread.
    private func deactivateAudioSessionIfNeeded() {
        guard ownsAudioSession else { return }
        ownsAudioSession = false
        Self.audioSessionQueue.async {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    deinit {
        if let standbyConfigObserver {
            NotificationCenter.default.removeObserver(standbyConfigObserver)
        }
        if let captureConfigObserver {
            NotificationCenter.default.removeObserver(captureConfigObserver)
        }
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
        }
        for observer in sessionObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Stops the current recording cleanly when a call / Siri interrupts the session or when the input route
    /// disappears (headset unplugged, AirPods removed). The captured audio goes through the normal stop path.
    private func installSessionObserversIfNeeded() {
        guard sessionObservers.isEmpty else { return }
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        sessionObservers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: .main
        ) { [weak self] note in
            let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if rawType == AVAudioSession.InterruptionType.ended.rawValue {
                Task { @MainActor [weak self] in
                    self?.scheduleStandbyRestart()
                }
                return
            }
            guard rawType == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor [weak self] in
                self?.isEngineWarm = false
                if self?.standbyEngine != nil { self?.isMusicStandbyActive = false }
                self?.fireInterruption()
            }
        })
        sessionObservers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: .main
        ) { [weak self] note in
            let rawReason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            guard rawReason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            Task { @MainActor [weak self] in
                self?.fireInterruption()
            }
        })
    }

    private func fireInterruption() {
        guard isRecording, let handler = activeAutoStopHandler else { return }
        activeAutoStopHandler = nil
        handler(.audioInterrupted)
    }

    func requestPermission() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return true
        case .denied:
            return false
        case .undetermined:
            return await AVAudioApplication.requestRecordPermission()
        @unknown default:
            return false
        }
    }

    @discardableResult
    func ensureBackgroundEngineWarm(mixWithOthers: Bool = true) -> Bool {
        guard AVAudioApplication.shared.recordPermission == .granted else {
            isEngineWarm = false
            return false
        }
        if let engine, engine.isRunning {
            isEngineWarm = true
            return true
        }

        let targetOptions = mixWithOthers ? Self.warmSessionOptions : Self.oneShotSessionOptions
        guard activateAudioSessionIfNeeded(options: targetOptions) else {
            isEngineWarm = false
            return false
        }
        ownsAudioSession = true

        let newEngine = AVAudioEngine()
        let inputNode = newEngine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            isEngineWarm = false
            return false
        }

        guard NonIsolatedAudioTap.install(on: inputNode, box: captureBox) else {
            isEngineWarm = false
            return false
        }

        do {
            newEngine.prepare()
            try newEngine.start()
            engine = newEngine
            isEngineWarm = true
            observeEngineConfigChanges(for: newEngine)
            return true
        } catch {
            inputNode.removeTap(onBus: 0)
            newEngine.stop()
            engine = nil
            isEngineWarm = false
            return false
        }
    }

    func shutdownBackgroundEngine() {
        cancelRecording(keepEngineWarm: false)
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
            self.configObserver = nil
        }
        engine = nil
        isEngineWarm = false
        if shouldKeepStandby || standbyEngine != nil {
            stopMusicStandby()
        }
        deactivateAudioSessionIfNeeded()
    }

    // MARK: - Music standby

    /// Starts (or confirms) the music standby: a mixable `.playAndRecord` session kept active by an engine playing
    /// silence on the output only. The input is never touched, so the mic stays off between dictations.
    @discardableResult
    func ensureMusicStandby() -> Bool {
        guard AVAudioApplication.shared.recordPermission == .granted else {
            lastStandbyError = "Permission micro requise"
            isMusicStandbyActive = false
            return false
        }
        shouldKeepStandby = true
        standbyFailureCount = 0
        // Needed before the first dictation too: a phone call must not end the standby for good.
        installSessionObserversIfNeeded()
        if standbyEngine?.isRunning == true {
            isMusicStandbyActive = true
            return true
        }
        standbyRestartTask?.cancel()
        standbyRestartTask = nil
        return startStandbyEngine()
    }

    /// Stops the standby and any capture, then deactivates the session.
    func stopMusicStandby() {
        if isRecording { cancelRecording() }
        shouldKeepStandby = false
        standbyRestartTask?.cancel()
        standbyRestartTask = nil
        teardownStandbyEngine()
        isMusicStandbyActive = false
        deactivateAudioSessionIfNeeded()
    }

    private static func describe(_ error: Error) -> String {
        let nsError = error as NSError
        return "\(nsError.domain) \(nsError.code)"
    }

    private func activateStandbySession() throws {
        let options = Self.warmSessionOptions
        try Self.audioSessionQueue.sync {
            let session = AVAudioSession.sharedInstance()
            if session.category != .playAndRecord || session.categoryOptions != options {
                try session.setCategory(.playAndRecord, mode: .default, options: options)
            }
            try session.setActive(true)
            if let builtInMic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                try? session.setPreferredInput(builtInMic)
            }
        }
    }

    private func teardownStandbyEngine() {
        if let standbyConfigObserver {
            NotificationCenter.default.removeObserver(standbyConfigObserver)
            self.standbyConfigObserver = nil
        }
        standbyPlayer?.stop()
        standbyEngine?.stop()
        standbyPlayer = nil
        standbyEngine = nil
    }

    /// Set while the standby starts. Still set at the next launch means iOS killed the app during that start
    /// (CoreAudio aborts the process when it deadlocks), so the caller must not retry on every launch.
    private static let standbyStartingKey = "talkflow.keepMusic.standbyStarting"

    static func consumeInterruptedStandbyStart() -> Bool {
        guard UserDefaults.standard.bool(forKey: standbyStartingKey) else { return false }
        UserDefaults.standard.removeObject(forKey: standbyStartingKey)
        return true
    }

    private func startStandbyEngine() -> Bool {
        UserDefaults.standard.set(true, forKey: Self.standbyStartingKey)
        defer { UserDefaults.standard.removeObject(forKey: Self.standbyStartingKey) }
        teardownStandbyEngine()
        do {
            try activateStandbySession()
        } catch {
            lastStandbyError = Self.describe(error)
            isMusicStandbyActive = false
            return false
        }
        ownsAudioSession = true

        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1),
              let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100),
              let channel = silence.floatChannelData?[0]
        else {
            lastStandbyError = "Format audio indisponible"
            isMusicStandbyActive = false
            return false
        }
        silence.frameLength = silence.frameCapacity
        channel.update(repeating: 0, count: Int(silence.frameLength))

        let newEngine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        newEngine.attach(player)
        newEngine.connect(player, to: newEngine.mainMixerNode, format: format)
        do {
            newEngine.prepare()
            try newEngine.start()
            player.scheduleBuffer(silence, at: nil, options: .loops)
            player.play()
        } catch {
            newEngine.stop()
            lastStandbyError = Self.describe(error)
            isMusicStandbyActive = false
            return false
        }
        standbyEngine = newEngine
        standbyPlayer = player
        lastStandbyError = nil
        isMusicStandbyActive = true
        standbyConfigObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: newEngine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.standbyEngine?.isRunning != true else { return }
                self.isMusicStandbyActive = false
                self.scheduleStandbyRestart()
            }
        }
        return true
    }

    /// Restarts the standby after a configuration change or an interruption. Coalesced (one pending restart at a
    /// time) and abandoned after 3 consecutive failures until the next `ensureMusicStandby()`.
    private func scheduleStandbyRestart() {
        guard shouldKeepStandby, standbyRestartTask == nil, standbyFailureCount < 3 else { return }
        standbyRestartTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            self.standbyRestartTask = nil
            guard self.shouldKeepStandby else { return }
            if self.standbyEngine?.isRunning == true {
                self.isMusicStandbyActive = true
                return
            }
            if self.startStandbyEngine() {
                self.standbyFailureCount = 0
            } else {
                self.standbyFailureCount += 1
                self.scheduleStandbyRestart()
            }
        }
    }

    /// Creates a separate engine whose only job is to capture the mic. Throws with the NSError domain/code.
    private func startCaptureEngine() throws {
        let capture = AVAudioEngine()
        let inputNode = capture.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw AudioRecorderError.failedToStartRecording("Entrée audio indisponible")
        }
        guard NonIsolatedAudioTap.install(on: inputNode, box: captureBox) else {
            throw AudioRecorderError.failedToStartRecording("Format de capture indisponible")
        }
        do {
            capture.prepare()
            try capture.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            capture.stop()
            throw AudioRecorderError.failedToStartRecording(Self.describe(error))
        }
        captureEngine = capture
        captureRestartCount = 0
        captureConfigObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: capture,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.captureEngine?.isRunning != true else { return }
                self.resumeCaptureAfterConfigurationChange()
            }
        }
    }

    /// Opening the mic or restarting the standby can reconfigure the audio hardware, which stops the capture
    /// engine. Resume into the same buffer; if that fails, transcribe what was captured so far.
    private func resumeCaptureAfterConfigurationChange() {
        guard isRecording, let capture = captureEngine else { return }
        captureRestartCount += 1
        guard captureRestartCount <= 3, NonIsolatedAudioTap.install(on: capture.inputNode, box: captureBox) else {
            fireInterruption()
            return
        }
        do {
            capture.prepare()
            try capture.start()
        } catch {
            fireInterruption()
        }
    }

    /// Stops and releases the capture engine at once (mic indicator off). The standby and the session stay up.
    private func releaseCaptureEngine() {
        if let captureConfigObserver {
            NotificationCenter.default.removeObserver(captureConfigObserver)
            self.captureConfigObserver = nil
        }
        captureEngine?.inputNode.removeTap(onBus: 0)
        captureEngine?.stop()
        captureEngine = nil
        recordingUsesStandby = false
    }

    func startRecording(
        maxDurationSeconds: Int,
        allowBackgroundWithoutWarmStart: Bool = false,
        mixWithOthers: Bool = false,
        musicStandby: Bool = false,
        onAutoStop: @escaping @MainActor (AutoStopReason) -> Void
    ) throws {
        if musicStandby {
            guard ensureMusicStandby() else {
                throw AudioRecorderError.failedToStartRecording(lastStandbyError ?? "Veille musique indisponible")
            }
            captureBox.cancelCapture()
            try startCaptureEngine()
            recordingUsesStandby = true
        } else if !(engine?.isRunning == true) {
            guard !allowBackgroundWithoutWarmStart else {
                throw AudioRecorderError.failedToStartRecording("Session audio en veille — ouvre TalkFlow une fois.")
            }
            guard ensureBackgroundEngineWarm(mixWithOthers: mixWithOthers) else {
                throw AudioRecorderError.failedToStartRecording("Impossible d'activer le moteur audio.")
            }
        }

        captureBox.beginCapture()
        startDate = Date()
        elapsedSeconds = 0
        normalizedPower = 0
        // normalizedPower is mapped from [-55 dB ... 0 dB] to [0 ... 1]; 0.24 ≈ -42 dBFS
        speechMonitor = SpeechActivityMonitor(
            startedAt: Date().timeIntervalSinceReferenceDate,
            speechThreshold: 0.24,
            silenceTimeoutAfterSpeech: 5.0,
            initialSilenceTimeout: 5.5
        )
        isRecording = true
        activeAutoStopHandler = onAutoStop
        installSessionObserversIfNeeded()

        startMeteringLoop(maxDurationSeconds: maxDurationSeconds, onAutoStop: onAutoStop)
    }

    /// Stops capturing and returns the raw PCM. Encoding (WAV / M4A) and the speech check run off the
    /// MainActor in `DictationAudioEncoder`.
    func stopRecording(keepEngineWarm: Bool = true) throws -> CapturedAudio {
        guard isRecording else {
            throw AudioRecorderError.noActiveRecording
        }

        let duration = max(elapsedSeconds, Date().timeIntervalSince(startDate ?? Date()))
        meteringTask?.cancel()
        meteringTask = nil

        let pcmData = captureBox.finishCapture()
        startDate = nil
        isRecording = false
        normalizedPower = 0
        activeAutoStopHandler = nil

        if recordingUsesStandby {
            releaseCaptureEngine()
        } else if !keepEngineWarm {
            shutdownBackgroundEngine()
        }

        guard !pcmData.isEmpty else {
            throw AudioRecorderError.failedToReadRecording
        }
        return CapturedAudio(pcm: pcmData, durationSeconds: duration)
    }

    func cancelRecording(keepEngineWarm: Bool = true) {
        meteringTask?.cancel()
        meteringTask = nil
        speechMonitor = nil
        captureBox.cancelCapture()
        startDate = nil
        isRecording = false
        activeAutoStopHandler = nil
        elapsedSeconds = 0
        normalizedPower = 0

        if recordingUsesStandby {
            releaseCaptureEngine()
        } else if !keepEngineWarm {
            if let engine {
                engine.inputNode.removeTap(onBus: 0)
                engine.stop()
            }
            engine = nil
            isEngineWarm = false
            deactivateAudioSessionIfNeeded()
        }
    }

    private func observeEngineConfigChanges(for targetEngine: AVAudioEngine) {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
        }
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: targetEngine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.engine?.isRunning != true {
                    self.isEngineWarm = false
                    // The engine stops itself on a route change (e.g. AirPods connected): without this the timer
                    // keeps running while nothing is captured. Transcribe what was recorded so far instead.
                    self.fireInterruption()
                }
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
                var elapsed = self.elapsedSeconds
                if let start = self.startDate {
                    elapsed = nowDate.timeIntervalSince(start)
                    // The timer label only shows whole seconds: publish once per second, not at 12.5 Hz.
                    if Int(elapsed) != Int(self.elapsedSeconds) {
                        self.elapsedSeconds = elapsed
                    }
                }
                let power = self.captureBox.currentPower()
                if abs(power - self.normalizedPower) > 0.01 {
                    self.normalizedPower = power
                }

                if elapsed >= limit {
                    onAutoStop(.maxDurationReached)
                    break
                }
                if let decision = self.speechMonitor?.ingest(
                    level: power,
                    now: nowDate.timeIntervalSinceReferenceDate
                ) {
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
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }
}
