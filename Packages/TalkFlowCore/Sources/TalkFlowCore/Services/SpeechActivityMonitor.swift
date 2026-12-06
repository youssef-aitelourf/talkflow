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
