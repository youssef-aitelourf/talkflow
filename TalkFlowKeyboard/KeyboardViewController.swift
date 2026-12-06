import SwiftUI
import TalkFlowCore
import UIKit

final class KeyboardViewController: UIInputViewController {
    private var hostingController: UIHostingController<KeyboardView>?
    private let state = KeyboardState()
    private let bridge = SharedTranscriptionBridge()
    private var lastSpaceTapDate: Date = .distantPast
    private var lastShiftTapDate: Date = .distantPast
    private var backspaceRepeatTask: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()

        if let savedStyle = bridge.readPreferredStyle() {
            state.selectedStyle = savedStyle
        }
        if let savedLayout = bridge.readPreferredLayout() {
            state.layoutMode = savedLayout
        } else if let localRaw = UserDefaults.standard.string(forKey: "talkflow.keyboard.layout"),
                  let localLayout = KeyboardLayoutMode(rawValue: localRaw) {
            state.layoutMode = localLayout
        }

        state.hasFullAccess = hasFullAccess
        state.needsInputModeSwitchKey = needsInputModeSwitchKey
        syncAutoCapitalization()

        let rootView = KeyboardView(
            state: state,
            onCharacterTap: { [weak self] char in self?.handleCharacterTap(char) },
            onShiftTap: { [weak self] in self?.handleShiftTap() },
            onSpaceTap: { [weak self] in self?.handleSpaceTap() },
            onBackspaceTap: { [weak self] in self?.handleBackspace() },
            onBackspaceHoldStart: { [weak self] in self?.startBackspaceRepeat() },
            onBackspaceHoldEnd: { [weak self] in self?.stopBackspaceRepeat() },
            onReturnTap: { [weak self] in self?.handleReturnTap() },
            onNextKeyboard: { [weak self] in self?.advanceToNextInputMode() },
            onInsertDictatedText: { [weak self] text in self?.insertDictatedText(text) },
            onSelectStyle: { [weak self] style in
                self?.state.selectedStyle = style
                self?.bridge.savePreferredStyle(style)
            },
            onToggleLayout: { [weak self] in
                guard let self else { return }
                let next: KeyboardLayoutMode = self.state.layoutMode == .azerty ? .qwerty : .azerty
                self.state.layoutMode = next
                self.bridge.savePreferredLayout(next)
                UserDefaults.standard.set(next.rawValue, forKey: "talkflow.keyboard.layout")
                self.triggerLightHaptic()
            }
        )

        let hosting = UIHostingController(rootView: rootView)
        hosting.view.backgroundColor = .clear
        hosting.view.translatesAutoresizingMaskIntoConstraints = false

        addChild(hosting)
        view.addSubview(hosting.view)
        hosting.didMove(toParent: self)

        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            hosting.view.heightAnchor.constraint(equalToConstant: 292),
        ])

        hostingController = hosting
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        state.hasFullAccess = hasFullAccess
        state.needsInputModeSwitchKey = needsInputModeSwitchKey
        syncAutoCapitalization()
        refreshAvailableText(autoInsertIfFreshFromAppGroup: true)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopBackspaceRepeat()
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        state.hasFullAccess = hasFullAccess
        syncAutoCapitalization()
    }

    // MARK: - Typing & Editing

    private func handleCharacterTap(_ char: String) {
        state.activeAccents = []
        textDocumentProxy.insertText(char)
        triggerLightHaptic()

        if state.shift == .once {
            state.shift = .off
        }
        if char == "." || char == "!" || char == "?" {
            // Wait for space before auto-cap
        }
    }

    private func handleShiftTap() {
        let now = Date()
        let isDoubleTap = now.timeIntervalSince(lastShiftTapDate) < 0.32
        lastShiftTapDate = now

        if isDoubleTap {
            state.shift = (state.shift == .capsLock) ? .off : .capsLock
        } else {
            switch state.shift {
            case .off:
                state.shift = .once
            case .once, .capsLock:
                state.shift = .off
            }
        }
        triggerLightHaptic()
    }

    private func handleSpaceTap() {
        state.activeAccents = []
        let now = Date()
        let isDoubleTap = now.timeIntervalSince(lastSpaceTapDate) < 0.32
        lastSpaceTapDate = now

        if isDoubleTap && KeyboardLayoutEngine.shouldInsertPeriodOnDoubleSpace(contextBeforeInput: textDocumentProxy.documentContextBeforeInput) {
            textDocumentProxy.deleteBackward()
            textDocumentProxy.insertText(". ")
        } else {
            textDocumentProxy.insertText(" ")
        }

        if state.page != .letters {
            state.page = .letters
        }
        syncAutoCapitalization()
        triggerLightHaptic()
    }

    private func handleBackspace() {
        state.activeAccents = []
        textDocumentProxy.deleteBackward()
        syncAutoCapitalization()
        triggerLightHaptic()
    }

    private func startBackspaceRepeat() {
        stopBackspaceRepeat()
        backspaceRepeatTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            var steps = 0
            while !Task.isCancelled {
                guard let self else { break }
                if steps >= 8 {
                    let count = KeyboardLayoutEngine.deleteWordCharacterCount(
                        contextBeforeInput: self.textDocumentProxy.documentContextBeforeInput
                    )
                    for _ in 0..<count {
                        self.textDocumentProxy.deleteBackward()
                    }
                    try? await Task.sleep(for: .milliseconds(160))
                } else {
                    self.textDocumentProxy.deleteBackward()
                    try? await Task.sleep(for: .milliseconds(80))
                }
                steps += 1
                self.syncAutoCapitalization()
            }
        }
    }

    private func stopBackspaceRepeat() {
        backspaceRepeatTask?.cancel()
        backspaceRepeatTask = nil
    }

    private func handleReturnTap() {
        state.activeAccents = []
        textDocumentProxy.insertText("\n")
        state.page = .letters
        syncAutoCapitalization()
        triggerLightHaptic()
    }

    private func syncAutoCapitalization() {
        guard state.shift != .capsLock else { return }
        if KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: textDocumentProxy.documentContextBeforeInput) {
            state.shift = .once
        } else if state.shift == .once {
            // Only keep .once if user explicitly tapped shift; textDidChange handles sentence transitions
        }
    }

    // MARK: - Dictation Bridge

    private func refreshAvailableText(autoInsertIfFreshFromAppGroup: Bool) {
        if let pending = bridge.readPendingPayload() {
            state.availableText = pending.text
            if autoInsertIfFreshFromAppGroup {
                insertDictatedText(pending.text, markBridgeID: pending.id)
            }
            return
        }

        if let latest = bridge.readLatestPayload() {
            state.availableText = latest.text
            return
        }

        if hasFullAccess,
           let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
           !clip.isEmpty {
            state.availableText = clip
        } else {
            state.availableText = nil
        }
    }

    private func insertDictatedText(_ text: String, markBridgeID: UUID? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let before = textDocumentProxy.documentContextBeforeInput,
           let lastChar = before.last,
           !lastChar.isWhitespace && !lastChar.isNewline && lastChar != "(" && lastChar != "\"" {
            textDocumentProxy.insertText(" " + trimmed)
        } else {
            textDocumentProxy.insertText(trimmed)
        }

        if let markBridgeID {
            bridge.markInserted(id: markBridgeID)
        }

        syncAutoCapitalization()
        state.flashStatus("Inséré ✓")
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)
    }

    private func triggerLightHaptic() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred(intensity: 0.5)
    }
}
