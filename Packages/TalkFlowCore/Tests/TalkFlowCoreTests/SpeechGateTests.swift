import Foundation
import Testing
@testable import TalkFlowCore

/// Deterministic checks for `SpeechActivityMonitor.containsSpeech`: noise must be rejected,
/// real (even short or quiet) speech must pass.
@Suite("Speech gate")
struct SpeechGateTests {
    private static let sampleRate = 16_000
    private static let frame = 320 // 20 ms

    // MARK: - Deterministic signal helpers

    /// SplitMix64: small seeded generator so every run builds the exact same audio.
    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private static func seconds(_ s: Double) -> Int { Int(s * Double(sampleRate)) }

    /// White-ish noise with the requested RMS (out of 32768).
    private static func noise(samples: Int, rms: Double, seed: UInt64) -> [Double] {
        var rng = SeededGenerator(state: seed)
        let peak = rms * 3.0.squareRoot() // uniform in [-peak, peak] has RMS peak / sqrt(3)
        return (0..<samples).map { _ in Double.random(in: -peak...peak, using: &rng) }
    }

    /// Voiced signal: 140 Hz fundamental plus harmonics, unit amplitude.
    private static func voiced(at index: Int) -> Double {
        let t = Double(index) / Double(sampleRate)
        var v = 0.0
        for k in 1...5 { v += sin(2 * .pi * 140 * Double(k) * t) / Double(k) }
        return v
    }

    private static func rms(_ x: [Double]) -> Double {
        guard !x.isEmpty else { return 0 }
        return (x.reduce(0) { $0 + $1 * $1 } / Double(x.count)).squareRoot()
    }

    /// Syllables at 4 Hz: each 250 ms period is 70 % voiced (sine-shaped) then a pause.
    /// Scaled so the whole signal (pauses included) has the requested RMS.
    private static func syllables(samples: Int, rms target: Double) -> [Double] {
        var x = (0..<samples).map { i -> Double in
            let phase = (Double(i) / Double(sampleRate) * 4).truncatingRemainder(dividingBy: 1)
            guard phase < 0.7 else { return 0 }
            return sin(.pi * phase / 0.7) * voiced(at: i)
        }
        let scale = target / rms(x)
        for i in x.indices { x[i] *= scale }
        return x
    }

    private static func pcm(_ x: [Double]) -> Data {
        var ints = x.map { Int16(max(-32768, min(32767, $0.rounded()))) }
        return Data(bytes: &ints, count: ints.count * MemoryLayout<Int16>.size)
    }

    /// Quiet room (RMS ~100/32768) with a loud burst of `burstSamples` starting at a frame boundary.
    private static func clipWithBurst(
        totalSeconds: Double, burstStarts: [Int], burstSamples: Int, amplitude: Double, seed: UInt64 = 1
    ) -> Data {
        var x = noise(samples: seconds(totalSeconds), rms: 100, seed: seed)
        for start in burstStarts {
            for i in start..<min(x.count, start + burstSamples) {
                x[i] += amplitude * voiced(at: i)
            }
        }
        return pcm(x)
    }

    // MARK: - Rejections

    @Test("Digital silence is not speech")
    func silence() {
        #expect(SpeechActivityMonitor.containsSpeech(inPCM16: Data(repeating: 0, count: 2 * Self.seconds(2))) == false)
    }

    @Test("Clip under 0.1 s is never speech", arguments: [0, 400, 1_599])
    func tooShort(samples: Int) {
        let loud = Self.pcm(Self.noise(samples: samples, rms: 8000, seed: 7))
        #expect(SpeechActivityMonitor.containsSpeech(inPCM16: loud) == false)
    }

    @Test("A single key click over a quiet room is not speech", arguments: [10, 30, 60, 100])
    func singleClick(milliseconds: Int) {
        let samples = milliseconds * Self.sampleRate / 1000
        let data = Self.clipWithBurst(
            totalSeconds: 2, burstStarts: [Self.frame * 25], burstSamples: samples, amplitude: 9000
        )
        #expect(SpeechActivityMonitor.containsSpeech(inPCM16: data) == false)
    }

    @Test("Start and stop key clicks 1 s apart are not speech")
    func twoClicks() {
        let first = Self.frame * 10
        let second = first + Self.sampleRate
        let data = Self.clipWithBurst(
            totalSeconds: 2.5, burstStarts: [first, second], burstSamples: 30 * Self.sampleRate / 1000, amplitude: 9000
        )
        #expect(SpeechActivityMonitor.containsSpeech(inPCM16: data) == false)
    }

    @Test("Steady fan noise is not speech at any level", arguments: [460.0, 1000.0, 3000.0])
    func steadyNoise(rms: Double) {
        let data = Self.pcm(Self.noise(samples: Self.seconds(3), rms: rms, seed: 42))
        #expect(SpeechActivityMonitor.containsSpeech(inPCM16: data) == false)
    }

    // MARK: - Acceptances

    @Test("A 200 ms voiced word in a quiet room is speech")
    func shortWord() {
        let data = Self.clipWithBurst(
            totalSeconds: 1.5, burstStarts: [Self.frame * 20], burstSamples: Self.seconds(0.2), amplitude: 3000
        )
        #expect(SpeechActivityMonitor.containsSpeech(inPCM16: data) == true)
    }

    @Test("A short word after 8 s of room noise is still speech")
    func lateShortWord() {
        let clip = Self.clipWithBurst(
            totalSeconds: 9, burstStarts: [Self.seconds(8)], burstSamples: Self.seconds(0.2), amplitude: 3000
        )
        #expect(SpeechActivityMonitor.containsSpeech(inPCM16: clip))
    }

    @Test("A 0.4 s clip that is fully voiced is speech")
    func shortFullyVoiced() {
        let x = (0..<Self.seconds(0.4)).map { 2500 * Self.voiced(at: $0) }
        #expect(SpeechActivityMonitor.containsSpeech(inPCM16: Self.pcm(x)) == true)
    }

    @Test("Syllabic speech with pauses is speech")
    func syllabicSpeech() {
        let x = Self.syllables(samples: Self.seconds(3), rms: 3000)
        #expect(SpeechActivityMonitor.containsSpeech(inPCM16: Self.pcm(x)) == true)
    }

    @Test("Quiet syllabic speech (RMS about 0.02) is speech")
    func quietSpeech() {
        let x = Self.syllables(samples: Self.seconds(3), rms: 0.02 * 32768)
        #expect(SpeechActivityMonitor.containsSpeech(inPCM16: Self.pcm(x)) == true)
    }

    @Test("Syllabic speech over a fan at half its level is speech")
    func speechOverFan() {
        let speech = Self.syllables(samples: Self.seconds(3), rms: 0.02 * 32768)
        let fan = Self.noise(samples: speech.count, rms: Self.rms(speech) / 2, seed: 99)
        let mixed = zip(speech, fan).map { $0 + $1 }
        #expect(SpeechActivityMonitor.containsSpeech(inPCM16: Self.pcm(mixed)) == true)
    }
}
