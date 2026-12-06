import SwiftUI
import TalkFlowCore
import UIKit

/// Pure-UIKit keyboard host controller:
/// - Mounts `NativeKeyboardGridView` DIRECTLY as a UIKit subview (zero SwiftUI in the typing touch path!)
///   for true Apple 120 Hz two-thumb responsiveness.
/// - Mounts `KeyboardTopBarView` (44 pt) and `VoiceOnlyPadView` as isolated SwiftUI subviews
///   so QuickType suggestion refreshes NEVER touch or invalidate the key grid.
final class KeyboardViewController: UIInputViewController {
    private var topBarHosting: UIHostingController<KeyboardTopBarView>?
    private var voicePadHosting: UIHostingController<VoiceOnlyPadView>?
    private let gridView = NativeKeyboardGridView()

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
    private var suggestionTask: Task<Void, Never>?
    private var hapticsEnabled: Bool = true
    private var lastAutoCorrection: (original: String, corrected: String, suffix: String)?
    /// Words explicitly kept literally by tapping the left `"word"` slot or undoing via Backspace.
    private var ignoredWords = Set<String>()

    private static let showKeysStorageKey = "talkflow.keyboard.showLetterKeys.v1"

    override func viewDidLoad() {
        super.viewDidLoad()

        view.isMultipleTouchEnabled = true
        reloadSharedPreferences()
        state.hasFullAccess = hasFullAccess
        state.needsInputModeSwitchKey = needsInputModeSwitchKey
        syncAutoCapitalization()

        // 1. Isolated 44 pt Top Bar (QuickType + mode toggle + white mic circle)
        let topBar = KeyboardTopBarView(
            state: state,
            onAccentReplaceTap: { [weak self] accent in self?.handleAccentReplaceTap(accent) },
            onSuggestionTap: { [weak self] suggestion in self?.applySuggestion(suggestion) },
            onInsertDictatedText: { [weak self] text in self?.insertDictatedText(text) },
            onStartInPlaceDictation: { [weak self] in self?.startInPlaceDictation() },
            onStopInPlaceDictation: { [weak self] in self?.stopInPlaceDictation() },
            onCancelInPlaceDictation: { [weak self] in self?.cancelInPlaceDictation() },
            onToggleTypingMode: { [weak self] in self?.toggleTypingMode() }
        )
        let topHost = UIHostingController(rootView: topBar)
        topHost.view.backgroundColor = .clear
        topHost.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(topHost)
        view.addSubview(topHost.view)
        topHost.didMove(toParent: self)
        topBarHosting = topHost

        // 2. Pure UIKit 120 Hz Multi-Touch Grid (NO SwiftUI wrapper!)
        gridView.translatesAutoresizingMaskIntoConstraints = false
        gridView.onCharacterTap = { [weak self] char in self?.handleCharacterTap(char) }
        gridView.onAccentLongPress = { [weak self] accents in self?.state.activeAccents = accents }
        gridView.onShiftTap = { [weak self] in self?.handleShiftTap() }
        gridView.onSpaceTap = { [weak self] in self?.handleSpaceTap() }
        gridView.onBackspaceTap = { [weak self] in self?.handleBackspace() }
        gridView.onBackspaceHoldStart = { [weak self] in self?.startBackspaceRepeat() }
        gridView.onBackspaceHoldEnd = { [weak self] in self?.stopBackspaceRepeat() }
        gridView.onReturnTap = { [weak self] in self?.handleReturnTap() }
        gridView.onNextKeyboard = { [weak self] in self?.advanceToNextInputMode() }
        gridView.onPageChange = { [weak self] page in self?.state.page = page }
        view.addSubview(gridView)

        // 3. Voice-Only Pad ("Ne pas écrire" mode)
        let voicePad = VoiceOnlyPadView(
            state: state,
            onSpaceTap: { [weak self] in self?.handleSpaceTap() },
            onBackspaceTap: { [weak self] in self?.handleBackspace() },
            onReturnTap: { [weak self] in self?.handleReturnTap() },
            onNextKeyboard: { [weak self] in self?.advanceToNextInputMode() },
            onStartInPlaceDictation: { [weak self] in self?.startInPlaceDictation() },
            onStopInPlaceDictation: { [weak self] in self?.stopInPlaceDictation() },
            onToggleTypingMode: { [weak self] in self?.toggleTypingMode() }
        )
        let voiceHost = UIHostingController(rootView: voicePad)
        voiceHost.view.backgroundColor = .clear
        voiceHost.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(voiceHost)
        view.addSubview(voiceHost.view)
        voiceHost.didMove(toParent: self)
        voicePadHosting = voiceHost

        let heightConstraint = view.heightAnchor.constraint(equalToConstant: KeyboardView.totalHeight)
        heightConstraint.priority = .required

        NSLayoutConstraint.activate([
            heightConstraint,

            topHost.view.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6.5),
            topHost.view.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6.5),
            topHost.view.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            topHost.view.heightAnchor.constraint(equalToConstant: 44),

            gridView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6.5),
            gridView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6.5),
            gridView.topAnchor.constraint(equalTo: topHost.view.bottomAnchor, constant: 10),
            gridView.heightAnchor.constraint(equalToConstant: NativeKeyboardGridView.gridHeight),

            voiceHost.view.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6.5),
            voiceHost.view.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6.5),
            voiceHost.view.topAnchor.constraint(equalTo: topHost.view.bottomAnchor, constant: 10),
            voiceHost.view.heightAnchor.constraint(equalToConstant: NativeKeyboardGridView.gridHeight),
        ])

        syncGridVisibilityAndConfig()
        updateSuggestions()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadSharedPreferences()
        state.hasFullAccess = hasFullAccess
        state.needsInputModeSwitchKey = needsInputModeSwitchKey
        impactGenerator.prepare()
        specialImpactGenerator.prepare()
        syncAutoCapitalization()
        syncGridVisibilityAndConfig()
        updateSuggestions()
        refreshAvailableText(autoInsertIfFreshFromAppGroup: true)
        probeBackgroundFlowSession()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopBackspaceRepeat()
        stopRecordingTimer()
        suggestionTask?.cancel()
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        state.hasFullAccess = hasFullAccess
        syncAutoCapitalization()
        updateSuggestions()
    }

    private func syncGridVisibilityAndConfig() {
        gridView.isHidden = !state.showLetterKeys
        voicePadHosting?.view.isHidden = state.showLetterKeys
        gridView.updateConfiguration(
            layoutMode: state.layoutMode,
            page: state.page,
            shift: state.shift,
            needsInputModeSwitchKey: state.needsInputModeSwitchKey
        )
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
        if UserDefaults.standard.object(forKey: Self.showKeysStorageKey) != nil {
            state.showLetterKeys = UserDefaults.standard.bool(forKey: Self.showKeysStorageKey)
        } else {
            state.showLetterKeys = true
        }
    }

    private func toggleTypingMode() {
        state.showLetterKeys.toggle()
        UserDefaults.standard.set(state.showLetterKeys, forKey: Self.showKeysStorageKey)
        syncGridVisibilityAndConfig()
        triggerKeyHaptic(special: true)
    }

    // MARK: - In-Place Background Dictation (127.0.0.1:48921)

    private func probeBackgroundFlowSession() {
        guard hasFullAccess else {
            state.isBackgroundSessionReachable = false
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let health = await self.flowClient.checkHealth(timeout: 0.65), health.active {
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
                self.state.flashStatus("Appuie encore pour réveiller TalkFlow")
                return
            }

            if resp.ok {
                self.state.dictationMode = .recording
                self.state.recordingSeconds = 0
                self.startRecordingTimer()
            } else if resp.needsForeground {
                self.state.isBackgroundSessionReachable = false
                self.state.flashStatus("Appuie encore pour ouvrir TalkFlow")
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

    // MARK: - Bilingual FR/EN Auto-Correction & Apple QuickType Bar (UITextChecker)

    private func updateSuggestions() {
        suggestionTask?.cancel()
        let context = textDocumentProxy.documentContextBeforeInput
        guard let currentWord = KeyboardLayoutEngine.currentWordBeforeCursor(
            contextBeforeInput: context
        ), currentWord.count >= 2 else {
            if !state.suggestions.isEmpty {
                state.suggestions = []
            }
            return
        }

        let languages = preferredCheckerLanguages()
        suggestionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(30))
            guard !Task.isCancelled, let self else { return }
            self.computeSuggestions(for: currentWord, languages: languages)
        }
    }

    private func computeSuggestions(for currentWord: String, languages: [String]) {
        let correction = findAutoCorrection(for: currentWord, languages: languages)
        var alternatives: [String] = []

        let (prefix, stem) = KeyboardLayoutEngine.splitFrenchElision(currentWord) ?? ("", currentWord)
        let nsRange = NSRange(location: 0, length: stem.utf16.count)

        for lang in languages {
            let misspelled = textChecker.rangeOfMisspelledWord(
                in: stem,
                range: nsRange,
                startingAt: 0,
                wrap: false,
                language: lang
            )
            if misspelled.location != NSNotFound,
               let guesses = textChecker.guesses(forWordRange: misspelled, in: stem, language: lang) {
                for guess in guesses.prefix(4) {
                    alternatives.append(prefix + matchCasing(of: guess, to: stem))
                }
            }
            if alternatives.count >= 4 { break }
        }

        if alternatives.count < 4 {
            for lang in languages {
                if let completions = textChecker.completions(forPartialWordRange: nsRange, in: stem, language: lang) {
                    for completion in completions.prefix(4) {
                        alternatives.append(prefix + matchCasing(of: completion, to: stem))
                    }
                }
                if alternatives.count >= 4 { break }
            }
        }

        let newBar = KeyboardLayoutEngine.buildSuggestionBar(
            typedWord: currentWord,
            autoCorrection: correction,
            alternatives: alternatives,
            ignoredWords: ignoredWords
        )
        if state.suggestions != newBar {
            state.suggestions = newBar
        }
    }

    private func findAutoCorrection(for word: String, languages: [String]) -> String? {
        guard word.count >= 2 else { return nil }
        if ignoredWords.contains(word.lowercased()) { return nil }
        if word == word.uppercased() && word.count >= 2 { return nil }
        if word.contains(where: \.isNumber) { return nil }

        if isWordValidInAnyLanguage(word, languages: languages) {
            return nil
        }

        if let (prefix, stem) = KeyboardLayoutEngine.splitFrenchElision(word) {
            if isWordValidInAnyLanguage(stem, languages: languages) {
                return nil
            }
            if let bestStem = bestGuess(for: stem, languages: languages) {
                let reassembled = prefix + matchCasing(of: bestStem, to: stem)
                if reassembled.caseInsensitiveCompare(word) != .orderedSame {
                    return reassembled
                }
            }
            return nil
        }

        guard let best = bestGuess(for: word, languages: languages),
              best.caseInsensitiveCompare(word) != .orderedSame else {
            return nil
        }
        return matchCasing(of: best, to: word)
    }

    private func isWordValidInAnyLanguage(_ word: String, languages: [String]) -> Bool {
        let nsRange = NSRange(location: 0, length: word.utf16.count)
        for lang in languages {
            let misspelled = textChecker.rangeOfMisspelledWord(
                in: word,
                range: nsRange,
                startingAt: 0,
                wrap: false,
                language: lang
            )
            if misspelled.location == NSNotFound {
                return true
            }
        }
        return false
    }

    private func bestGuess(for word: String, languages: [String]) -> String? {
        let nsRange = NSRange(location: 0, length: word.utf16.count)
        for lang in languages {
            let misspelled = textChecker.rangeOfMisspelledWord(
                in: word,
                range: nsRange,
                startingAt: 0,
                wrap: false,
                language: lang
            )
            if misspelled.location != NSNotFound,
               let guess = textChecker.guesses(forWordRange: misspelled, in: word, language: lang)?.first {
                return guess
            }
        }
        return nil
    }

    @discardableResult
    private func applyAutoCorrectionIfNeeded(suffix: String) -> Bool {
        guard let currentWord = KeyboardLayoutEngine.currentWordBeforeCursor(
            contextBeforeInput: textDocumentProxy.documentContextBeforeInput
        ) else {
            lastAutoCorrection = nil
            return false
        }

        let languages = preferredCheckerLanguages()
        guard let corrected = findAutoCorrection(for: currentWord, languages: languages) else {
            lastAutoCorrection = nil
            return false
        }

        for _ in 0..<currentWord.count {
            textDocumentProxy.deleteBackward()
        }
        textDocumentProxy.insertText(corrected)
        lastAutoCorrection = (original: currentWord, corrected: corrected, suffix: suffix)
        return true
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

    private func applySuggestion(_ suggestion: KeyboardSuggestion) {
        if suggestion.isKeepOriginal {
            ignoredWords.insert(suggestion.replacementText.lowercased())
            textDocumentProxy.insertText(" ")
        } else {
            if let currentWord = KeyboardLayoutEngine.currentWordBeforeCursor(
                contextBeforeInput: textDocumentProxy.documentContextBeforeInput
            ) {
                for _ in 0..<currentWord.count {
                    textDocumentProxy.deleteBackward()
                }
            }
            textDocumentProxy.insertText(suggestion.replacementText + " ")
        }

        lastAutoCorrection = nil
        state.suggestions = []
        syncAutoCapitalization()
        triggerKeyHaptic(special: false)
    }

    // MARK: - 120 Hz Zero-Overhead Typing Handlers

    private func handleCharacterTap(_ char: String) {
        if !state.activeAccents.isEmpty {
            state.activeAccents = []
        }
        lastAutoCorrection = nil

        if char == "." || char == "," || char == "!" || char == "?" || char == ";" || char == ":" {
            _ = applyAutoCorrectionIfNeeded(suffix: char)
        }

        textDocumentProxy.insertText(char)
        triggerKeyHaptic(special: false)

        if state.shift == .once {
            state.shift = .off
            gridView.setShift(.off)
        }
        updateSuggestions()
    }

    private func handleAccentReplaceTap(_ accent: String) {
        state.activeAccents = []
        lastAutoCorrection = nil
        textDocumentProxy.deleteBackward()
        textDocumentProxy.insertText(accent)
        triggerKeyHaptic(special: false)
        if state.shift == .once {
            state.shift = .off
            gridView.setShift(.off)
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
        gridView.setShift(state.shift)
        triggerKeyHaptic(special: true)
    }

    private func handleSpaceTap() {
        if !state.activeAccents.isEmpty {
            state.activeAccents = []
        }
        let now = Date()
        let isDoubleTap = now.timeIntervalSince(lastSpaceTapDate) < 0.32
        lastSpaceTapDate = now

        if isDoubleTap && KeyboardLayoutEngine.shouldInsertPeriodOnDoubleSpace(contextBeforeInput: textDocumentProxy.documentContextBeforeInput) {
            lastAutoCorrection = nil
            textDocumentProxy.deleteBackward()
            textDocumentProxy.insertText(". ")
        } else {
            _ = applyAutoCorrectionIfNeeded(suffix: " ")
            textDocumentProxy.insertText(" ")
        }

        if state.page != .letters {
            state.page = .letters
            gridView.setPage(.letters)
        }
        syncAutoCapitalization()
        updateSuggestions()
        triggerKeyHaptic(special: false)
    }

    private func handleBackspace() {
        if !state.activeAccents.isEmpty {
            state.activeAccents = []
        }

        if let pendingRevert = lastAutoCorrection,
           let before = textDocumentProxy.documentContextBeforeInput,
           before.hasSuffix(pendingRevert.corrected + pendingRevert.suffix) {
            let deleteCount = pendingRevert.corrected.count + pendingRevert.suffix.count
            for _ in 0..<deleteCount {
                textDocumentProxy.deleteBackward()
            }
            textDocumentProxy.insertText(pendingRevert.original)
            ignoredWords.insert(pendingRevert.original.lowercased())
            lastAutoCorrection = nil
            syncAutoCapitalization()
            updateSuggestions()
            triggerKeyHaptic(special: true)
            return
        }

        lastAutoCorrection = nil
        textDocumentProxy.deleteBackward()
        syncAutoCapitalization()
        updateSuggestions()
        triggerKeyHaptic(special: true)
    }

    private func startBackspaceRepeat() {
        stopBackspaceRepeat()
        lastAutoCorrection = nil
        backspaceRepeatTask = Task { @MainActor [weak self] in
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
                    try? await Task.sleep(for: .milliseconds(150))
                } else {
                    self.textDocumentProxy.deleteBackward()
                    self.triggerKeyHaptic(special: false)
                    try? await Task.sleep(for: .milliseconds(70))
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
        if !state.activeAccents.isEmpty {
            state.activeAccents = []
        }
        _ = applyAutoCorrectionIfNeeded(suffix: "\n")
        lastAutoCorrection = nil
        textDocumentProxy.insertText("\n")
        if state.page != .letters {
            state.page = .letters
            gridView.setPage(.letters)
        }
        syncAutoCapitalization()
        updateSuggestions()
        triggerKeyHaptic(special: true)
    }

    private func syncAutoCapitalization() {
        guard state.shift != .capsLock else { return }
        if KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: textDocumentProxy.documentContextBeforeInput) {
            if state.shift != .once {
                state.shift = .once
                gridView.setShift(.once)
            }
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

        lastAutoCorrection = nil
        syncAutoCapitalization()
        updateSuggestions()
        if hapticsEnabled {
            let generator = UINotificationFeedbackGenerator()
            generator.notificationOccurred(.success)
        }
    }

    /// Ultra-fast Taptic Engine haptic without synchronous audio IPC stutter.
    private func triggerKeyHaptic(special: Bool) {
        guard hapticsEnabled else { return }
        if special {
            specialImpactGenerator.impactOccurred(intensity: 0.65)
            specialImpactGenerator.prepare()
        } else {
            impactGenerator.impactOccurred(intensity: 0.70)
            impactGenerator.prepare()
        }
    }
}
