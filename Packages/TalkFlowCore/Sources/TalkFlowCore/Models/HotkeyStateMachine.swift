import Foundation

/// Supported global macOS dictation hotkey presets matching Wispr Flow defaults.
public enum MacHotkeyPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    /// Wispr Flow macOS default: hold `Fn` (Globe) to talk, `Fn + Space` for hands-free.
    case fnGlobe = "fn"
    /// Wispr Flow fallback for external keyboards without an Apple `Fn` key: `Ctrl + Option` / `Ctrl + Option + Space`.
    case controlOption = "ctrl_opt"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fnGlobe: "Fn (Globe) — Défaut Wispr Flow"
        case .controlOption: "Ctrl + Option (clavier externe)"
        }
    }

    public var pushToTalkLabel: String {
        switch self {
        case .fnGlobe: "Maintenir Fn (🌐)"
        case .controlOption: "Maintenir ⌃ + ⌥"
        }
    }

    public var handsFreeLabel: String {
        switch self {
        case .fnGlobe: "Fn + Espace"
        case .controlOption: "⌃ + ⌥ + Espace"
        }
    }
}

/// Pure state machine governing Wispr Flow's macOS Push-to-Talk (`Fn` hold),
/// Hands-Free (`Fn + Space` toggle / lock), `Esc` cancel, and `Fn + other key` suppression.
public struct HotkeyStateMachine: Sendable, Equatable {
    public enum State: Equatable, Sendable {
        case idle
        case arming(startedAt: TimeInterval)
        case pushToTalkRecording
        case handsFreeRecording
        case suppressedUntilRelease
    }

    public enum Action: Equatable, Sendable {
        case none
        case startRecording(handsFree: Bool)
        case promoteToHandsFree
        case stopAndTranscribe
        case cancelRecording
    }

    public let holdThresholdSeconds: TimeInterval
    public private(set) var state: State = .idle
    public private(set) var isTriggerDown: Bool = false
    private var consumeSpaceUntilTriggerRelease: Bool = false

    public var shouldConsumeSpaceAutoRepeat: Bool {
        guard isTriggerDown else { return false }
        switch state {
        case .handsFreeRecording:
            return true
        case .suppressedUntilRelease:
            return consumeSpaceUntilTriggerRelease
        case .idle, .arming, .pushToTalkRecording:
            return false
        }
    }

    public init(holdThresholdSeconds: TimeInterval = 0.14) {
        self.holdThresholdSeconds = holdThresholdSeconds
    }

    /// Call when the trigger modifier (`Fn` or `Ctrl+Option`) transitions down or up.
    public mutating func triggerChanged(isDown: Bool, now: TimeInterval) -> Action {
        guard isDown != isTriggerDown else { return .none }
        isTriggerDown = isDown

        if isDown {
            switch state {
            case .idle:
                state = .arming(startedAt: now)
                return .none
            case .handsFreeRecording:
                // Tapping Fn or pressing Fn+Space while hands-free stops and transcribes.
                // Consume Space until trigger release so Fn+Space never inserts a stray space.
                state = .suppressedUntilRelease
                consumeSpaceUntilTriggerRelease = true
                return .stopAndTranscribe
            case .arming, .pushToTalkRecording, .suppressedUntilRelease:
                return .none
            }
        } else {
            consumeSpaceUntilTriggerRelease = false
            switch state {
            case .idle:
                return .none
            case .arming:
                // Short accidental tap (< holdThreshold) does nothing
                state = .idle
                return .none
            case .pushToTalkRecording:
                state = .idle
                return .stopAndTranscribe
            case .handsFreeRecording:
                // Releasing Fn after Fn+Space keeps recording in hands-free mode
                return .none
            case .suppressedUntilRelease:
                state = .idle
                return .none
            }
        }
    }

    /// Call periodically (or from a one-shot timer) after `triggerChanged(isDown: true)` to promote arming -> PTT.
    public mutating func evaluateHoldTimer(now: TimeInterval) -> Action {
        guard case .arming(let startedAt) = state, isTriggerDown else { return .none }
        if now - startedAt >= holdThresholdSeconds {
            state = .pushToTalkRecording
            return .startRecording(handsFree: false)
        }
        return .none
    }

    /// Call when Space is pressed. Returns `(action, shouldConsumeKeyEvent)`.
    public mutating func spacePressed() -> (action: Action, consumeEvent: Bool) {
        guard isTriggerDown else { return (.none, false) }
        switch state {
        case .arming:
            state = .handsFreeRecording
            return (.startRecording(handsFree: true), true)
        case .pushToTalkRecording:
            state = .handsFreeRecording
            return (.promoteToHandsFree, true)
        case .handsFreeRecording:
            return (.none, true)
        case .suppressedUntilRelease:
            return (.none, consumeSpaceUntilTriggerRelease)
        case .idle:
            return (.none, false)
        }
    }

    /// Call when Escape is pressed. Returns `(action, shouldConsumeKeyEvent)`.
    public mutating func escapePressed() -> (action: Action, consumeEvent: Bool) {
        switch state {
        case .pushToTalkRecording:
            state = isTriggerDown ? .suppressedUntilRelease : .idle
            return (.cancelRecording, true)
        case .handsFreeRecording:
            state = isTriggerDown ? .suppressedUntilRelease : .idle
            return (.cancelRecording, true)
        case .arming:
            state = isTriggerDown ? .suppressedUntilRelease : .idle
            return (.none, false)
        case .idle, .suppressedUntilRelease:
            return (.none, false)
        }
    }

    /// Call when any non-Space, non-Escape key is pressed while the trigger modifier is held
    /// (e.g. `Fn + Delete`, `Fn + Arrows`, `Fn + F11`) so we never trigger dictation by mistake.
    public mutating func otherKeyPressed() -> Action {
        guard isTriggerDown else { return .none }
        if case .arming = state {
            state = .suppressedUntilRelease
        }
        return .none
    }

    /// Synchronizes the state machine if recording stops externally (e.g. UI Stop button or 5s silence auto-stop).
    public mutating func externalStop() {
        if isTriggerDown {
            state = .suppressedUntilRelease
        } else {
            state = .idle
            consumeSpaceUntilTriggerRelease = false
        }
    }
}
