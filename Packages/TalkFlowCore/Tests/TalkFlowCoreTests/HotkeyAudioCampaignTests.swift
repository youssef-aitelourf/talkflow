import Foundation
import Testing
@testable import TalkFlowCore

// Test campaign additions — HotkeyStateMachine sequences/invariants and WAV encoding headers/sizes.

@Suite("Campaign — Hotkey state machine & WAV encoder")
struct HotkeyAudioCampaignTests {
    @Test("Hold timer starts push-to-talk only at or after the exact threshold")
    func holdTimerThresholdBoundary() {
        var sm = HotkeyStateMachine(holdThresholdSeconds: 0.14)
        #expect(sm.evaluateHoldTimer(now: 0.0) == .none)
        #expect(sm.triggerChanged(isDown: true, now: 10.0) == .none)
        #expect(sm.evaluateHoldTimer(now: 10.139) == .none)
        #expect(sm.state == .arming(startedAt: 10.0))
        #expect(sm.evaluateHoldTimer(now: 10.14) == .startRecording(handsFree: false))
        #expect(sm.state == .pushToTalkRecording)
        #expect(sm.triggerChanged(isDown: false, now: 10.5) == .stopAndTranscribe)
        #expect(sm.state == .idle)
        #expect(sm.evaluateHoldTimer(now: 12.0) == .none)
    }

    @Test("Duplicate trigger transitions and idle inputs are no-ops")
    func duplicateTransitionsAndIdleInputs() {
        var sm = HotkeyStateMachine(holdThresholdSeconds: 0.14)
        #expect(sm.triggerChanged(isDown: false, now: 1.0) == .none)
        #expect(sm.spacePressed().action == .none)
        #expect(sm.spacePressed().consumeEvent == false)
        #expect(sm.escapePressed().action == .none)
        #expect(sm.escapePressed().consumeEvent == false)
        #expect(sm.otherKeyPressed() == .none)
        sm.externalStop()
        #expect(sm.state == .idle)

        #expect(sm.triggerChanged(isDown: true, now: 2.0) == .none)
        #expect(sm.triggerChanged(isDown: true, now: 2.1) == .none)
        #expect(sm.state == .arming(startedAt: 2.0))
        #expect(sm.triggerChanged(isDown: false, now: 2.2) == .none)
        #expect(sm.triggerChanged(isDown: false, now: 2.3) == .none)
        #expect(sm.state == .idle)
    }

    @Test("Escape during arming suppresses until release without cancelling or consuming space")
    func escapeDuringArming() {
        var sm = HotkeyStateMachine(holdThresholdSeconds: 0.14)
        #expect(sm.triggerChanged(isDown: true, now: 1.0) == .none)
        let escape = sm.escapePressed()
        #expect(escape.action == .none)
        #expect(escape.consumeEvent == false)
        #expect(sm.state == .suppressedUntilRelease)
        #expect(sm.evaluateHoldTimer(now: 2.0) == .none)
        let space = sm.spacePressed()
        #expect(space.action == .none)
        #expect(space.consumeEvent == false)
        #expect(sm.shouldConsumeSpaceAutoRepeat == false)
        #expect(sm.triggerChanged(isDown: false, now: 2.1) == .none)
        #expect(sm.state == .idle)
    }

    @Test("Hands-free cancellation with trigger released returns to idle and ignores later hold timers")
    func handsFreeCancelReleasedTrigger() {
        var sm = HotkeyStateMachine(holdThresholdSeconds: 0.14)
        #expect(sm.triggerChanged(isDown: true, now: 1.0) == .none)
        let started = sm.spacePressed()
        #expect(started.action == .startRecording(handsFree: true))
        #expect(started.consumeEvent == true)
        #expect(sm.triggerChanged(isDown: false, now: 1.1) == .none)
        #expect(sm.state == .handsFreeRecording)
        #expect(sm.spacePressed().action == .none)
        #expect(sm.spacePressed().consumeEvent == false)
        #expect(sm.evaluateHoldTimer(now: 5.0) == .none)
        let escape = sm.escapePressed()
        #expect(escape.action == .cancelRecording)
        #expect(escape.consumeEvent == true)
        #expect(sm.state == .idle)
        #expect(sm.triggerChanged(isDown: true, now: 6.0) == .none)
        #expect(sm.state == .arming(startedAt: 6.0))
    }

    @Test("Seeded 5000-event fuzz keeps HotkeyStateMachine invariants and transition contracts")
    func seededFuzzInvariants() {
        let threshold = 0.14
        var sm = HotkeyStateMachine(holdThresholdSeconds: threshold)
        var now = 0.0
        var rng: UInt64 = 0xC0FF_EE12_3456_789A

        func nextRandom() -> UInt64 {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return rng
        }

        for step in 0..<5000 {
            let choice = Int((nextRandom() >> 33) % 7)
            now += Double((nextRandom() >> 17) % 5) * 0.05

            let beforeState = sm.state
            let beforeTrigger = sm.isTriggerDown

            switch choice {
            case 0:
                let action = sm.triggerChanged(isDown: true, now: now)
                #expect(sm.isTriggerDown, "step \(step)")
                if beforeTrigger {
                    #expect(action == .none, "step \(step) duplicate trigger down")
                    #expect(sm.state == beforeState, "step \(step) duplicate trigger down mutated state")
                } else {
                    switch beforeState {
                    case .idle:
                        #expect(action == .none, "step \(step)")
                        #expect(sm.state == .arming(startedAt: now), "step \(step)")
                    case .handsFreeRecording:
                        #expect(action == .stopAndTranscribe, "step \(step)")
                        #expect(sm.state == .suppressedUntilRelease, "step \(step)")
                    default:
                        Issue.record("step \(step) unexpected state \(beforeState) with trigger up")
                    }
                }

            case 1:
                let action = sm.triggerChanged(isDown: false, now: now)
                #expect(!sm.isTriggerDown, "step \(step)")
                if !beforeTrigger {
                    #expect(action == .none, "step \(step)")
                    #expect(sm.state == beforeState, "step \(step)")
                } else {
                    switch beforeState {
                    case .pushToTalkRecording:
                        #expect(action == .stopAndTranscribe, "step \(step)")
                        #expect(sm.state == .idle, "step \(step)")
                    case .arming, .suppressedUntilRelease:
                        #expect(action == .none, "step \(step)")
                        #expect(sm.state == .idle, "step \(step)")
                    case .handsFreeRecording:
                        #expect(action == .none, "step \(step)")
                        #expect(sm.state == .handsFreeRecording, "step \(step)")
                    case .idle:
                        #expect(action == .none, "step \(step)")
                        #expect(sm.state == .idle, "step \(step)")
                    }
                }

            case 2:
                let action = sm.evaluateHoldTimer(now: now)
                if case .arming(let startedAt) = beforeState, beforeTrigger, now - startedAt >= threshold {
                    #expect(action == .startRecording(handsFree: false), "step \(step)")
                    #expect(sm.state == .pushToTalkRecording, "step \(step)")
                } else {
                    #expect(action == .none, "step \(step)")
                    #expect(sm.state == beforeState, "step \(step)")
                }

            case 3:
                let result = sm.spacePressed()
                if beforeTrigger {
                    switch beforeState {
                    case .arming:
                        #expect(result.action == .startRecording(handsFree: true), "step \(step)")
                        #expect(result.consumeEvent, "step \(step)")
                        #expect(sm.state == .handsFreeRecording, "step \(step)")
                    case .pushToTalkRecording:
                        #expect(result.action == .promoteToHandsFree, "step \(step)")
                        #expect(result.consumeEvent, "step \(step)")
                        #expect(sm.state == .handsFreeRecording, "step \(step)")
                    case .handsFreeRecording:
                        #expect(result.action == .none, "step \(step)")
                        #expect(result.consumeEvent, "step \(step)")
                    case .suppressedUntilRelease, .idle:
                        #expect(result.action == .none, "step \(step)")
                    }
                } else {
                    #expect(result.action == .none, "step \(step)")
                    #expect(!result.consumeEvent, "step \(step)")
                }

            case 4:
                let result = sm.escapePressed()
                if beforeState == .pushToTalkRecording || beforeState == .handsFreeRecording {
                    #expect(result.action == .cancelRecording, "step \(step)")
                    #expect(result.consumeEvent, "step \(step)")
                    #expect(!sm.isTriggerDown || sm.state == .suppressedUntilRelease, "step \(step)")
                } else if case .arming = beforeState {
                    #expect(result.action == .none, "step \(step)")
                    #expect(!result.consumeEvent, "step \(step)")
                } else {
                    #expect(result.action == .none, "step \(step)")
                    #expect(!result.consumeEvent, "step \(step)")
                    #expect(sm.state == beforeState, "step \(step)")
                }

            case 5:
                let action = sm.otherKeyPressed()
                #expect(action == .none, "step \(step)")
                if beforeTrigger, case .arming = beforeState {
                    #expect(sm.state == .suppressedUntilRelease, "step \(step)")
                } else {
                    #expect(sm.state == beforeState, "step \(step)")
                }

            default:
                sm.externalStop()
                if sm.isTriggerDown {
                    #expect(sm.state == .suppressedUntilRelease, "step \(step)")
                } else {
                    #expect(sm.state == .idle, "step \(step)")
                }
            }

            switch sm.state {
            case .arming, .pushToTalkRecording, .suppressedUntilRelease:
                #expect(sm.isTriggerDown, "step \(step) state \(sm.state) requires trigger down")
            case .idle:
                #expect(!sm.isTriggerDown, "step \(step) idle cannot keep trigger down")
            case .handsFreeRecording:
                break
            }
            if !sm.isTriggerDown {
                #expect(!sm.shouldConsumeSpaceAutoRepeat, "step \(step)")
            }
        }
    }

    @Test("WAVEncoder emits exact RIFF/WAVE headers and sizes for edge payloads and sample rates")
    func wavEncoderHeadersAndSizes() {
        let pcmSamples: [(pcmCount: Int, sampleRate: UInt32)] = [
            (0, 16_000),
            (2, 16_000),
            (3_200, 16_000),
            (32_000, 16_000), // 1 second of 16 kHz mono PCM16
            (4_096, 8_000),
            (8_192, 44_100),
        ]

        for sample in pcmSamples {
            let pcm = Data((0..<sample.pcmCount).map { UInt8(truncatingIfNeeded: $0) })
            let wav = WAVEncoder.encodePCM16Mono(pcmData: pcm, sampleRate: sample.sampleRate)

            #expect(wav.count == 44 + pcm.count)
            #expect(String(decoding: wav[0..<4], as: UTF8.self) == "RIFF")
            #expect(le32(wav, 4) == UInt32(36 + pcm.count))
            #expect(String(decoding: wav[8..<12], as: UTF8.self) == "WAVE")
            #expect(String(decoding: wav[12..<16], as: UTF8.self) == "fmt ")
            #expect(le32(wav, 16) == 16)
            #expect(le16(wav, 20) == 1) // PCM
            #expect(le16(wav, 22) == 1) // mono
            #expect(le32(wav, 24) == sample.sampleRate)
            #expect(le32(wav, 28) == sample.sampleRate * 2) // byte rate
            #expect(le16(wav, 32) == 2) // block align
            #expect(le16(wav, 34) == 16) // bits per sample
            #expect(String(decoding: wav[36..<40], as: UTF8.self) == "data")
            #expect(le32(wav, 40) == UInt32(pcm.count))
            #expect(wav.subdata(in: 44..<wav.count) == pcm)
        }

        let oneSecond = WAVEncoder.encodePCM16Mono(pcmData: Data(repeating: 0, count: 32_000), sampleRate: 16_000)
        #expect(oneSecond.count == 32_044)
        #expect(Double(le32(oneSecond, 40)) / Double(le32(oneSecond, 28)) == 1.0)
        #expect(WAVEncoder.encodePCM16Mono(pcmData: Data([1, 2]), sampleRate: 16_000) == WAVEncoder.encodePCM16Mono(pcmData: Data([1, 2]), sampleRate: 16_000))
    }
}

private func le16(_ data: Data, _ offset: Int) -> UInt16 {
    UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
}

private func le32(_ data: Data, _ offset: Int) -> UInt32 {
    UInt32(data[offset])
        | (UInt32(data[offset + 1]) << 8)
        | (UInt32(data[offset + 2]) << 16)
        | (UInt32(data[offset + 3]) << 24)
}
