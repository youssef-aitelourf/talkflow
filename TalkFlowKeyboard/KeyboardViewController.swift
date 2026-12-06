import SwiftUI
import TalkFlowCore
import UIKit

final class KeyboardViewController: UIInputViewController {
    private var hostingController: UIHostingController<KeyboardView>?
    private let state = KeyboardState()
    private let bridge = SharedTranscriptionBridge()
    private let flowClient = FlowSessionClient()
    private let textChecker = UITextChecker()
    private let impactGenerator = UIImpactFeedbackGenerator(style: .light)
    private let specialImpactGenerator = UIImpactFeedbackGenerator(style: .medium)

    private var lastSpaceTapDate: Date = .distantPast
    private var lastShiftTapDate: Date = .distantPast
    private var backspaceRepeatTask: Task<Void, Never>?
    private var recordingTimerTask: Task<Void, Never>?
    private var hapticsEnabled: Bool = true

    override func viewDidLoad() {
        super.viewDidLoad()

        reloadSharedPreferences()
        state.hasFullAccess = hasFullAccess
        state.needsInputModeSwitchKey = needsInputModeSwitchKey
        syncAutoCapitalization()
        updateSuggestions()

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
            onSuggestionTap: { [weak self] suggestion in self?.applySuggestion(suggestion) },
            onInsertDictatedText: { [weak self] text in self?.insertDictatedText(text) },
            onStartInPlaceDictation: { [weak self] in self?.startInPlaceDictation() },
            onStopInPlaceDictation: { [weak self] in self?.stopInPlaceDictation() },
            onCancelInPlaceDictation: { [weak self] in self?.cancelInPlaceDictation() }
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
            hosting.view.heightAnchor.constraint(equalToConstant: 264),
        ])

        hostingController = hosting
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadSharedPreferences()
        state.hasFullAccess = hasFullAccess
        state.needsInputModeSwitchKey = needsInputModeSwitchKey
        impactGenerator.prepare()
        specialImpactGenerator.prepare()
        syncAutoCapitalization()
        updateSuggestions()
        refreshAvailableText(autoInsertIfFreshFromAppGroup: true)
        probeBackgroundFlowSession()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopBackspaceRepeat()
        stopRecordingTimer()
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        state.hasFullAccess = hasFullAccess
        syncAutoCapitalization()
        updateSuggestions()
    }

    private func reloadSharedPreferences() {
        if let savedStyle = bridge.readPreferredStyle() {
            state.selectedStyle = savedStyle
        }
        if let savedLayout = bridge.readPreferredLayout() {
            state.layoutMode = savedLayout
        } else if let localRaw = UserDefaults.standard.string(forKey: "talkflow.keyboard.layout"),
                  let localLayout = KeyboardLayoutMode(rawValue: localRaw) {
            state.layoutMode = localLayout
        }
        if let savedHaptics = bridge.readKeyboardHapticsEnabled() {
            hapticsEnabled = savedHaptics
        } else {
            hapticsEnabled = true
        }
    }

    // MARK: - In-Place Background Dictation (127.0.0.1:48921)

    private func probeBackgroundFlowSession() {
        guard hasFullAccess else {
            state.isBackgroundSessionReachable = false
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let health = await self.flowClient.checkHealth(timeout: 0.35), health.active {
                self.state.isBackgroundSessionReachable = true
                self.state.dictationMode = switch health.status {
                case .idle: .idle
                case .recording: .recording
                case .transcribing: .transcribing
                }
                if health.status == .recording {
                    self.state.recordingSeconds = health.elapsedSeconds
                    self.startRecordingTimer()
                }
            } else {
                self.state.isBackgroundSessionReachable = false
                if self.state.dictationMode != .idle {
                    self.state.dictationMode = .idle
                    self.stopRecordingTimer()
                }
            }
        }
    }

    private func startInPlaceDictation() {
        guard hasFullAccess, state.dictationMode == .idle else { return }
        triggerKeyHaptic(special: true)

        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let resp = await self.flowClient.startRecording(style: self.state.selectedStyle) else {
                self.state.isBackgroundSessionReachable = false
                self.state.flashStatus("Ouvre TalkFlow une fois")
                return
            }

            if resp.ok {
                self.state.dictationMode = .recording
                self.state.recordingSeconds = 0
                self.startRecordingTimer()
            } else if resp.needsForeground {
                self.state.isBackgroundSessionReachable = false
                self.state.flashStatus("Appuie à nouveau pour ouvrir TalkFlow")
            } else {
                self.state.flashStatus(resp.error ?? "Erreur micro")
            }
        }
    }

    private func stopInPlaceDictation() {
        guard state.dictationMode == .recording else { return }
        stopRecordingTimer()
        state.dictationMode = .transcribing
        triggerKeyHaptic(special: true)

        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let resp = await self.flowClient.stopAndTranscribe() else {
                self.state.dictationMode = .idle
                self.state.isBackgroundSessionReachable = false
                self.state.flashStatus("Session expirée")
                return
            }

            self.state.dictationMode = .idle
            if resp.ok, let text = resp.text, !text.isEmpty {
                self.insertDictatedText(text)
            } else {
                self.state.flashStatus(resp.error ?? "Erreur transcription")
            }
        }
    }

    private func cancelInPlaceDictation() {
        stopRecordingTimer()
        state.dictationMode = .idle
        triggerKeyHaptic(special: false)
        Task { [flowClient] in
            _ = await flowClient.cancelRecording()
        }
    }

    private func startRecordingTimer() {
        stopRecordingTimer()
        recordingTimerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.state.dictationMode == .recording else { break }
                self.state.recordingSeconds += 1
            }
        }
    }

    private func stopRecordingTimer() {
        recordingTimerTask?.cancel()
        recordingTimerTask = nil
    }

    // MARK: - Native iOS QuickType Suggestions (UITextChecker FR + EN)

    private func updateSuggestions() {
        guard let currentWord = KeyboardLayoutEngine.currentWordBeforeCursor(
            contextBeforeInput: textDocumentProxy.documentContextBeforeInput
        ), currentWord.count >= 2 else {
            state.suggestions = []
            return
        }

        let nsRange = NSRange(location: 0, length: currentWord.utf16.count)
        let languages = preferredCheckerLanguages()
        var results: [String] = []
        var seen = Set<String>()

        func appendCandidate(_ candidate: String) {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let key = trimmed.lowercased()
            guard !seen.contains(key) else { return }
            seen.insert(key)
            results.append(matchCasing(of: trimmed, to: currentWord))
        }

        for lang in languages {
            let misspelled = textChecker.rangeOfMisspelledWord(
                in: currentWord,
                range: nsRange,
                startingAt: 0,
                wrap: false,
                language: lang
            )
            if misspelled.location != NSNotFound,
               let guesses = textChecker.guesses(forWordRange: misspelled, in: currentWord, language: lang) {
                for guess in guesses.prefix(3) {
                    appendCandidate(guess)
                    if results.count >= 3 { break }
                }
            }
            if results.count >= 3 { break }
        }

        if results.count < 3 {
            for lang in languages {
                if let completions = textChecker.completions(forPartialWordRange: nsRange, in: currentWord, language: lang) {
                    for completion in completions.prefix(4) {
                        appendCandidate(completion)
                        if results.count >= 3 { break }
                    }
                }
                if results.count >= 3 { break }
            }
        }

        state.suggestions = Array(results.prefix(3))
    }

    private func preferredCheckerLanguages() -> [String] {
        let available = Set(UITextChecker.availableLanguages)
        let candidates = state.layoutMode == .azerty
            ? ["fr_FR", "fr", "en_US", "en_GB", "en"]
            : ["en_US", "en_GB", "en", "fr_FR", "fr"]
        let matched = candidates.filter { available.contains($0) }
        return matched.isEmpty ? (UITextChecker.availableLanguages.first.map { [$0] } ?? ["fr_FR"]) : matched
    }

    private func matchCasing(of suggestion: String, to typed: String) -> String {
        guard let first = typed.first else { return suggestion }
        if typed == typed.uppercased() && typed.count > 1 {
            return suggestion.uppercased()
        }
        if first.isUppercase {
            return suggestion.prefix(1).uppercased() + suggestion.dropFirst()
        }
        return suggestion
    }

    private func applySuggestion(_ suggestion: String) {
        if let currentWord = KeyboardLayoutEngine.currentWordBeforeCursor(
            contextBeforeInput: textDocumentProxy.documentContextBeforeInput
        ) {
            for _ in 0..<currentWord.count {
                textDocumentProxy.deleteBackward()
            }
        }
        textDocumentProxy.insertText(suggestion + " ")
        state.suggestions = []
        syncAutoCapitalization()
        triggerKeyHaptic(special: false)
    }

    // MARK: - Typing & Editing

    private func handleCharacterTap(_ char: String) {
        state.activeAccents = []
        textDocumentProxy.insertText(char)
        triggerKeyHaptic(special: false)

        if state.shift == .once {
            state.shift = .off
        }
        updateSuggestions()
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
        triggerKeyHaptic(special: true)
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
        updateSuggestions()
        triggerKeyHaptic(special: false)
    }

    private func handleBackspace() {
        state.activeAccents = []
        textDocumentProxy.deleteBackward()
        syncAutoCapitalization()
        updateSuggestions()
        triggerKeyHaptic(special: true)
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
                    self.triggerKeyHaptic(special: false)
                    try? await Task.sleep(for: .milliseconds(160))
                } else {
                    self.textDocumentProxy.deleteBackward()
                    self.triggerKeyHaptic(special: false)
                    try? await Task.sleep(for: .milliseconds(80))
                }
                steps += 1
                self.syncAutoCapitalization()
                self.updateSuggestions()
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
        updateSuggestions()
        triggerKeyHaptic(special: true)
    }

    private func syncAutoCapitalization() {
        guard state.shift != .capsLock else { return }
        if KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: textDocumentProxy.documentContextBeforeInput) {
            state.shift = .once
        }
    }

    // MARK: - App Group Bridge (never reads UIPasteboard automatically)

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

        state.availableText = nil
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
        updateSuggestions()
        if hapticsEnabled {
            let generator = UINotificationFeedbackGenerator()
            generator.notificationOccurred(.success)
        }
    }

    private func triggerKeyHaptic(special: Bool) {
        UIDevice.current.playInputClick()
        guard hapticsEnabled else { return }
        if special {
            specialImpactGenerator.impactOccurred(intensity: 0.65)
            specialImpactGenerator.prepare()
        } else {
            impactGenerator.impactOccurred(intensity: 0.72)
            impactGenerator.prepare()
        }
    }
}
