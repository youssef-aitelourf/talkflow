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

    // MARK: - Speech gate tuning (16 kHz mono Int16)

    /// Below this the clip is too short to hold a word (0.1 s).
    private static let minClipSamples = 1_600
    /// Analysis frame: 20 ms, long enough for a stable RMS, short enough to follow syllables.
    private static let frameSamples = 320
    /// A trailing partial frame shorter than this (10 ms) is too noisy to measure, so it is ignored.
    private static let minPartialFrameSamples = 160
    /// Sliding window of 15 frames (300 ms): the span in which energy must be sustained.
    private static let sustainWindowFrames = 15
    /// Loud frames required inside one window (120 ms): a key click or a bump is shorter, a syllable is not.
    private static let minLoudFramesInWindow = 6
    /// The steady-noise check only applies from 1 s: shorter clips cannot tell a fan from one word.
    private static let steadyNoiseMinSamples = 16_000
    /// Speech has pauses, so its loud frames sit well above its quiet ones. A fan does not.
    private static let steadyNoiseSpreadRatio: Float = 1.5
    private static let noiseFloorPercentile = 0.10

    /// Decides whether 16 kHz mono Int16 PCM audio holds real speech, to avoid LLM hallucinations
    /// on silent or accidental recordings (key click, fan noise) while still accepting a short word
    /// like "Oui" or "OK". Deliberately conservative: losing a dictation is worse than letting noise through.
    ///
    /// 1. RMS of consecutive 20 ms frames, in a single pass over the samples.
    /// 2. Sustained energy: some 300 ms window holds at least 120 ms of frames at or above the threshold.
    /// 3. For clips of 1 s or more, that threshold is at least 1.5 x the noise floor (p10), so a fan never counts.
    public static func containsSpeech(inPCM16 pcmData: Data, speechThreshold: Float = 0.014) -> Bool {
        let totalSamples = pcmData.count / MemoryLayout<Int16>.size
        guard totalSamples >= minClipSamples else { return false }

        let fullFrames = totalSamples / frameSamples
        let tail = totalSamples - fullFrames * frameSamples
        let frameCount = fullFrames + (tail >= minPartialFrameSamples ? 1 : 0)
        guard frameCount > 0 else { return false }

        var levels = [Float](repeating: 0, count: frameCount)
        pcmData.withUnsafeBytes { rawBuffer in
            let samples = rawBuffer.bindMemory(to: Int16.self)
            for frame in 0..<frameCount {
                let start = frame * frameSamples
                let end = min(totalSamples, start + frameSamples)
                var sumSq: Int64 = 0
                for i in start..<end {
                    let v = Int64(samples[i])
                    sumSq += v * v
                }
                levels[frame] = Float((Double(sumSq) / Double(end - start)).squareRoot() / 32768.0)
            }
        }

        // From 1 s, speech must also rise above the clip's own noise floor. Frames are compared one by one
        // (not a high percentile), so a single short word in a long recording still counts.
        var threshold = speechThreshold
        if totalSamples >= steadyNoiseMinSamples {
            let noiseFloor = levels.sorted()[Int(Double(frameCount - 1) * noiseFloorPercentile)]
            threshold = max(threshold, steadyNoiseSpreadRatio * noiseFloor)
        }

        // Sustained energy inside a sliding window (the whole clip if it is shorter than the window).
        let window = min(sustainWindowFrames, frameCount)
        var loudInWindow = 0
        var sustained = false
        for i in 0..<frameCount {
            if levels[i] >= threshold { loudInWindow += 1 }
            if i >= window, levels[i - window] >= threshold { loudInWindow -= 1 }
            if loudInWindow >= minLoudFramesInWindow {
                sustained = true
                break
            }
        }
        return sustained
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
