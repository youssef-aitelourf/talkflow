import Foundation
import Testing
@testable import TalkFlowCore

@Suite("HotkeyStateMachineTests")
struct HotkeyStateMachineTests {
    @Test("Hold Fn past threshold starts push-to-talk and releasing stops & transcribes")
    func pushToTalkFlow() {
        var sm = HotkeyStateMachine(holdThresholdSeconds: 0.14)

        #expect(sm.triggerChanged(isDown: true, now: 10.0) == .none)
        #expect(sm.evaluateHoldTimer(now: 10.08) == .none)
        #expect(sm.evaluateHoldTimer(now: 10.15) == .startRecording(handsFree: false))
        #expect(sm.state == .pushToTalkRecording)
        #expect(sm.triggerChanged(isDown: false, now: 12.0) == .stopAndTranscribe)
        #expect(sm.state == .idle)
    }

    @Test("Quick Fn tap or Fn + other key never triggers dictation")
    func accidentalTapAndModifierComboSuppressed() {
        var sm = HotkeyStateMachine(holdThresholdSeconds: 0.14)

        // Quick tap < 140ms
        #expect(sm.triggerChanged(isDown: true, now: 1.0) == .none)
        #expect(sm.triggerChanged(isDown: false, now: 1.06) == .none)
        #expect(sm.state == .idle)

        // Fn + Backspace / Arrow suppresses hold even if Fn stays down past threshold
        #expect(sm.triggerChanged(isDown: true, now: 2.0) == .none)
        #expect(sm.otherKeyPressed() == .none)
        #expect(sm.evaluateHoldTimer(now: 2.5) == .none)
        #expect(sm.triggerChanged(isDown: false, now: 2.6) == .none)
        #expect(sm.state == .idle)
    }

    @Test("Fn + Space starts hands-free mode, releasing Fn keeps recording, tapping Fn stops")
    func handsFreeToggleAndLockFlow() {
        var sm = HotkeyStateMachine(holdThresholdSeconds: 0.14)

        // Fast Fn + Space combo
        #expect(sm.triggerChanged(isDown: true, now: 5.0) == .none)
        let spaceRes = sm.spacePressed()
        #expect(spaceRes.action == .startRecording(handsFree: true))
        #expect(spaceRes.consumeEvent == true)
        #expect(sm.triggerChanged(isDown: false, now: 5.1) == .none)
        #expect(sm.state == .handsFreeRecording)

        // Tap Fn again to stop hands-free
        #expect(sm.triggerChanged(isDown: true, now: 9.0) == .stopAndTranscribe)
        #expect(sm.triggerChanged(isDown: false, now: 9.1) == .none)
        #expect(sm.state == .idle)

        // Hold Fn -> PTT -> tap Space to lock hands-free -> Escape cancels
        #expect(sm.triggerChanged(isDown: true, now: 20.0) == .none)
        #expect(sm.evaluateHoldTimer(now: 20.2) == .startRecording(handsFree: false))
        let lockRes = sm.spacePressed()
        #expect(lockRes.action == .promoteToHandsFree)
        #expect(lockRes.consumeEvent == true)
        #expect(sm.triggerChanged(isDown: false, now: 20.3) == .none)
        let escRes = sm.escapePressed()
        #expect(escRes.action == .cancelRecording)
        #expect(escRes.consumeEvent == true)
        #expect(sm.state == .idle)
    }
}
