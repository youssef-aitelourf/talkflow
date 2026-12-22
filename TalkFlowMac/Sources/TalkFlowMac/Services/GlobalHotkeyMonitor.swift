import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
import TalkFlowCore

/// Global macOS hotkey monitor implementing Wispr Flow's exact shortcuts across all apps:
/// - Default (`fnGlobe`): Hold `Fn` (Globe) for Push-to-Talk, `Fn + Space` for Hands-Free, `Esc` to cancel.
/// - Fallback (`controlOption`): Hold `Ctrl + Option` for Push-to-Talk, `Ctrl + Option + Space` for Hands-Free.
///
/// Uses a `CGEventTap` (so `Space` on `Fn+Space` and `Esc` on cancel can be cleanly consumed)
/// and falls back to `NSEvent.addGlobalMonitorForEvents` if Accessibility permission isn't granted yet.
@MainActor
final class GlobalHotkeyMonitor {
    var onArming: (() -> Void)?
    var onStartRecording: ((_ handsFree: Bool) -> Void)?
    var onPromoteToHandsFree: (() -> Void)?
    var onStopAndTranscribe: (() -> Void)?
    var onCancelRecording: (() -> Void)?
    /// Called when Escape is pressed while the hotkey state machine is idle (e.g. to cancel an in-flight transcription).
    /// Return `true` to consume the Escape key event.
    var onEscapeWhileIdle: (() -> Bool)?

    private(set) var isUsingEventTap = false
    var isTriggerDown: Bool { stateMachine.isTriggerDown }
    var preset: MacHotkeyPreset = .fnGlobe {
        didSet {
            if oldValue != preset {
                resetState()
            }
        }
    }

    private var stateMachine = HotkeyStateMachine(holdThresholdSeconds: 0.14)
    private var holdTimer: Timer?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private nonisolated(unsafe) var wakeObserver: NSObjectProtocol?

    deinit {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    func start() {
        stop()
        installWakeObserver()
        if installEventTap() {
            isUsingEventTap = true
            return
        }
        isUsingEventTap = false
        installFallbackMonitors()
    }

    func stop() {
        holdTimer?.invalidate()
        holdTimer = nil

        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }

        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        if let eventTap {
            CFMachPortInvalidate(eventTap)
        }
        eventTap = nil
        runLoopSource = nil
        isUsingEventTap = false

        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }

    func notifyExternalStop() {
        holdTimer?.invalidate()
        holdTimer = nil
        stateMachine.externalStop()
    }

    func resetState() {
        holdTimer?.invalidate()
        holdTimer = nil
        stateMachine = HotkeyStateMachine(holdThresholdSeconds: 0.14)
    }

    private func installWakeObserver() {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.resetState()
                if let tap = self.eventTap {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
            }
        }
    }

    // MARK: - CGEventTap (Primary — supports consuming Space & Esc cleanly)

    private func installEventTap() -> Bool {
        let mask = (CGEventMask(1) << CGEventType.flagsChanged.rawValue)
            | (CGEventMask(1) << CGEventType.keyDown.rawValue)

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<GlobalHotkeyMonitor>.fromOpaque(userInfo).takeUnretainedValue()
                return monitor.handleTapCallback(type: type, event: event)
            },
            userInfo: userInfo
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.eventTap = tap
        self.runLoopSource = source
        return true
    }

    private nonisolated func handleTapCallback(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            MainActor.assumeIsolated {
                self.resetState()
                if let tap = self.eventTap {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
            }
            return Unmanaged.passUnretained(event)
        }

        // Extract Sendable value fields before entering MainActor.assumeIsolated (runs on main CFRunLoop)
        let flags = event.flags
        let isAutoRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))

        let shouldConsume: Bool = MainActor.assumeIsolated {
            self.processCGEvent(type: type, flags: flags, isAutoRepeat: isAutoRepeat, keyCode: keyCode)
        }
        return shouldConsume ? nil : Unmanaged.passUnretained(event)
    }

    private func processCGEvent(type: CGEventType, flags: CGEventFlags, isAutoRepeat: Bool, keyCode: Int) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime

        switch type {
        case .flagsChanged:
            let triggerDown = isTriggerActive(cgFlags: flags)
            let action = stateMachine.triggerChanged(isDown: triggerDown, now: now)
            updateHoldTimerIfNeeded()
            dispatch(action)
            return false

        case .keyDown:
            // Ignore key auto-repeats, except Space while Fn+Space is stopping/locked in hands-free
            if isAutoRepeat {
                return keyCode == kVK_Space && stateMachine.shouldConsumeSpaceAutoRepeat
            }
            if keyCode == kVK_Space {
                let result = stateMachine.spacePressed()
                updateHoldTimerIfNeeded()
                dispatch(result.action)
                return result.consumeEvent
            } else if keyCode == kVK_Escape {
                let result = stateMachine.escapePressed()
                updateHoldTimerIfNeeded()
                if result.action != .none {
                    dispatch(result.action)
                    return result.consumeEvent
                }
                if onEscapeWhileIdle?() == true {
                    return true
                }
                return result.consumeEvent
            } else {
                let action = stateMachine.otherKeyPressed()
                updateHoldTimerIfNeeded()
                dispatch(action)
                return false
            }

        default:
            return false
        }
    }

    // MARK: - NSEvent Fallback (when Accessibility is not yet granted)

    private func installFallbackMonitors() {
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            Task { @MainActor [weak self] in
                _ = self?.processNSEvent(event)
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self else { return event }
            return self.processNSEvent(event) ? nil : event
        }
    }

    @discardableResult
    private func processNSEvent(_ event: NSEvent) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        switch event.type {
        case .flagsChanged:
            let triggerDown = isTriggerActive(nsFlags: event.modifierFlags)
            let action = stateMachine.triggerChanged(isDown: triggerDown, now: now)
            updateHoldTimerIfNeeded()
            dispatch(action)
            return false
        case .keyDown:
            let keyCode = Int(event.keyCode)
            if event.isARepeat {
                return keyCode == kVK_Space && stateMachine.shouldConsumeSpaceAutoRepeat
            }
            if keyCode == kVK_Space {
                let result = stateMachine.spacePressed()
                updateHoldTimerIfNeeded()
                dispatch(result.action)
                return result.consumeEvent
            } else if keyCode == kVK_Escape {
                let result = stateMachine.escapePressed()
                updateHoldTimerIfNeeded()
                if result.action != .none {
                    dispatch(result.action)
                    return result.consumeEvent
                }
                if onEscapeWhileIdle?() == true {
                    return true
                }
                return result.consumeEvent
            } else {
                let action = stateMachine.otherKeyPressed()
                updateHoldTimerIfNeeded()
                dispatch(action)
                return false
            }
        default:
            return false
        }
    }

    // MARK: - Trigger Flag Checks & Hold Timer

    private func isTriggerActive(cgFlags: CGEventFlags) -> Bool {
        switch preset {
        case .fnGlobe:
            // Pure Fn/Globe (ignore if Command/Control/Option/Shift are also held for system shortcuts)
            let hasFn = cgFlags.contains(.maskSecondaryFn)
            let hasOtherMods = !cgFlags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty
            return hasFn && !hasOtherMods
        case .controlOption:
            let hasCtrlOpt = cgFlags.contains(.maskControl) && cgFlags.contains(.maskAlternate)
            let hasOtherMods = !cgFlags.intersection([.maskCommand, .maskShift]).isEmpty
            return hasCtrlOpt && !hasOtherMods
        }
    }

    private func isTriggerActive(nsFlags: NSEvent.ModifierFlags) -> Bool {
        switch preset {
        case .fnGlobe:
            let hasFn = nsFlags.contains(.function)
            let hasOtherMods = !nsFlags.intersection([.command, .control, .option, .shift]).isEmpty
            return hasFn && !hasOtherMods
        case .controlOption:
            let hasCtrlOpt = nsFlags.contains(.control) && nsFlags.contains(.option)
            let hasOtherMods = !nsFlags.intersection([.command, .shift]).isEmpty
            return hasCtrlOpt && !hasOtherMods
        }
    }

    private func updateHoldTimerIfNeeded() {
        if case .arming = stateMachine.state {
            guard holdTimer == nil else { return }
            Task { @MainActor [weak self] in
                self?.onArming?()
            }
            let timer = Timer(timeInterval: stateMachine.holdThresholdSeconds, repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.holdTimer = nil
                    let action = self.stateMachine.evaluateHoldTimer(now: ProcessInfo.processInfo.systemUptime)
                    self.dispatch(action)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            holdTimer = timer
        } else {
            holdTimer?.invalidate()
            holdTimer = nil
        }
    }

    private func dispatch(_ action: HotkeyStateMachine.Action) {
        switch action {
        case .none:
            break
        case .startRecording(let handsFree):
            onStartRecording?(handsFree)
        case .promoteToHandsFree:
            onPromoteToHandsFree?()
        case .stopAndTranscribe:
            onStopAndTranscribe?()
        case .cancelRecording:
            onCancelRecording?()
        }
    }
}
