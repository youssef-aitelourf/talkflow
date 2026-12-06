import Foundation

/// Voice-activity & silence monitor shared by the keyboard extension and host app.
/// Automatically stops dictation after 5 seconds of trailing silence once speech is heard,
/// or cancels cleanly after 5.5 seconds if no valid speech was detected at all (Wispr Flow style).
public struct SpeechActivityMonitor: Sendable, Equatable {
    public enum Decision: Equatable, Sendable {
        case continueRecording
        case autoStopWithSpeech
        case autoCancelNoSpeech
    }

    public let speechThreshold: Float
    public let silenceTimeoutAfterSpeech: TimeInterval
    public let initialSilenceTimeout: TimeInterval

    public private(set) var startedAt: TimeInterval
    public private(set) var lastSpeechAt: TimeInterval?
    public private(set) var hasDetectedSpeech: Bool = false

    public init(
        startedAt: TimeInterval,
        speechThreshold: Float = 0.012,
        silenceTimeoutAfterSpeech: TimeInterval = 5.0,
        initialSilenceTimeout: TimeInterval = 5.5
    ) {
        self.startedAt = startedAt
        self.speechThreshold = speechThreshold
        self.silenceTimeoutAfterSpeech = silenceTimeoutAfterSpeech
        self.initialSilenceTimeout = initialSilenceTimeout
    }

    /// Computes normalized RMS energy (`0.0...1.0`) for little-endian 16-bit mono PCM audio.
    public static func computePCM16RMS(_ pcmData: Data) -> Float {
        let sampleCount = pcmData.count / MemoryLayout<Int16>.size
        guard sampleCount > 0 else { return 0 }
        let strideStep = max(1, sampleCount / 256)
        var sumSq: Double = 0
        var sampled = 0
        pcmData.withUnsafeBytes { rawBuffer in
            let samples = rawBuffer.bindMemory(to: Int16.self)
            var idx = 0
            while idx < sampleCount {
                let normalized = Double(samples[idx]) / 32768.0
                sumSq += normalized * normalized
                sampled += 1
                idx += strideStep
            }
        }
        guard sampled > 0 else { return 0 }
        return Float(sqrt(sumSq / Double(sampled)))
    }

    /// Scans 16 kHz mono Int16 PCM audio in 160 ms windows to verify at least one window
    /// contains actual voice energy (prevents LLM hallucinations on silent/accidental recordings
    /// while still accepting very short single words like "Oui" or "OK").
    public static func containsSpeech(inPCM16 pcmData: Data, speechThreshold: Float = 0.014) -> Bool {
        let bytesPerSample = MemoryLayout<Int16>.size
        let totalSamples = pcmData.count / bytesPerSample
        guard totalSamples >= 1600 else { return false } // < 0.1 s

        // 160 ms window at 16 kHz = 2560 samples
        let windowSamples = 2560
        let stepSamples = 1280 // 50% overlap so short words aren't split across boundaries
        var activeWindows = 0

        return pcmData.withUnsafeBytes { rawBuffer in
            let samples = rawBuffer.bindMemory(to: Int16.self)
            var offset = 0
            while offset < totalSamples {
                let end = min(totalSamples, offset + windowSamples)
                let count = end - offset
                if count >= 400 {
                    var sumSq: Double = 0
                    var i = offset
                    let strideStep = max(1, count / 128)
                    var sampled = 0
                    while i < end {
                        let v = Double(samples[i]) / 32768.0
                        sumSq += v * v
                        sampled += 1
                        i += strideStep
                    }
                    let rms = Float(sqrt(sumSq / Double(max(1, sampled))))
                    if rms >= speechThreshold {
                        activeWindows += 1
                        if activeWindows >= 1 {
                            return true
                        }
                    }
                }
                if end == totalSamples { break }
                offset += stepSamples
            }
            return false
        }
    }

    /// Feeds a fresh audio energy sample and returns whether recording should continue or auto-stop.
    @discardableResult
    public mutating func ingest(level: Float, now: TimeInterval) -> Decision {
        if level >= speechThreshold {
            hasDetectedSpeech = true
            lastSpeechAt = now
            return .continueRecording
        }
        return evaluate(now: now)
    }

    /// Evaluates elapsed silence at timestamp `now` (e.g. from a periodic timer tick).
    public func evaluate(now: TimeInterval) -> Decision {
        if hasDetectedSpeech {
            let reference = lastSpeechAt ?? startedAt
            if now - reference >= silenceTimeoutAfterSpeech {
                return .autoStopWithSpeech
            }
            return .continueRecording
        } else {
            if now - startedAt >= initialSilenceTimeout {
                return .autoCancelNoSpeech
            }
            return .continueRecording
        }
    }
}
