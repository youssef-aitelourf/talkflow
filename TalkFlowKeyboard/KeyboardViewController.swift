import SwiftUI
import TalkFlowCore
import UIKit

/// Runs all `UITextChecker` FR/EN spellcheck & completion queries strictly off the MainActor
/// on a dedicated high-priority serial queue so rapid 120 Hz typing never stutters.
private final class BackgroundSpellChecker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.youssef.talkflow.spellcheck", qos: .userInitiated)
    private var checker: UITextChecker?

    private func getChecker() -> UITextChecker {
        if let checker { return checker }
        let created = UITextChecker()
        checker = created
        return created
    }

    func computeSuggestionBar(
        for word: String,
        languages: [String],
        ignoredWords: Set<String>
    ) async -> (bar: [KeyboardSuggestion], autoCorrection: String?) {
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: ([], nil))
                    return
                }
                let result = self.computeSync(for: word, languages: languages, ignoredWords: ignoredWords)
                continuation.resume(returning: result)
            }
        }
    }

    func computeSync(
        for word: String,
        languages: [String],
        ignoredWords: Set<String>
    ) -> (bar: [KeyboardSuggestion], autoCorrection: String?) {
        let tc = getChecker()
        let correction = findAutoCorrection(for: word, languages: languages, ignoredWords: ignoredWords, tc: tc)
        var alternatives: [String] = []

        let (prefix, stem) = KeyboardLayoutEngine.splitFrenchElision(word) ?? ("", word)
        let nsRange = NSRange(location: 0, length: stem.utf16.count)

        for lang in languages {
            let misspelled = tc.rangeOfMisspelledWord(
                in: stem,
                range: nsRange,
                startingAt: 0,
                wrap: false,
                language: lang
            )
            if misspelled.location != NSNotFound,
               let guesses = tc.guesses(forWordRange: misspelled, in: stem, language: lang) {
                for guess in guesses.prefix(4) {
                    alternatives.append(prefix + Self.matchCasing(of: guess, to: stem))
                }
            }
            if alternatives.count >= 4 { break }
        }

        if alternatives.count < 4 {
            for lang in languages {
                if let completions = tc.completions(forPartialWordRange: nsRange, in: stem, language: lang) {
                    for completion in completions.prefix(4) {
                        alternatives.append(prefix + Self.matchCasing(of: completion, to: stem))
                    }
                }
                if alternatives.count >= 4 { break }
            }
        }

        let bar = KeyboardLayoutEngine.buildSuggestionBar(
            typedWord: word,
            autoCorrection: correction,
            alternatives: alternatives,
            ignoredWords: ignoredWords
        )
        return (bar, correction)
    }

    func findAutoCorrectionSync(
        for word: String,
        languages: [String],
        ignoredWords: Set<String>
    ) -> String? {
        queue.sync {
            findAutoCorrection(for: word, languages: languages, ignoredWords: ignoredWords, tc: getChecker())
        }
    }

    private func findAutoCorrection(
        for word: String,
        languages: [String],
        ignoredWords: Set<String>,
        tc: UITextChecker
    ) -> String? {
        guard word.count >= 2 else { return nil }
        if ignoredWords.contains(word.lowercased()) { return nil }
        if word == word.uppercased() && word.count >= 2 { return nil }
        if word.contains(where: \.isNumber) { return nil }

        if isWordValidInAnyLanguage(word, languages: languages, tc: tc) {
            return nil
        }

        if let (prefix, stem) = KeyboardLayoutEngine.splitFrenchElision(word) {
            if isWordValidInAnyLanguage(stem, languages: languages, tc: tc) {
                return nil
            }
            if let bestStem = bestGuess(for: stem, languages: languages, tc: tc) {
                let reassembled = prefix + Self.matchCasing(of: bestStem, to: stem)
                if reassembled.caseInsensitiveCompare(word) != .orderedSame {
                    return reassembled
                }
            }
            return nil
        }

        guard let best = bestGuess(for: word, languages: languages, tc: tc),
              best.caseInsensitiveCompare(word) != .orderedSame else {
            return nil
        }
        return Self.matchCasing(of: best, to: word)
    }

    private func isWordValidInAnyLanguage(_ word: String, languages: [String], tc: UITextChecker) -> Bool {
        let nsRange = NSRange(location: 0, length: word.utf16.count)
        for lang in languages {
            let misspelled = tc.rangeOfMisspelledWord(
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

    private func bestGuess(for word: String, languages: [String], tc: UITextChecker) -> String? {
        let nsRange = NSRange(location: 0, length: word.utf16.count)
        for lang in languages {
            let misspelled = tc.rangeOfMisspelledWord(
                in: word,
                range: nsRange,
                startingAt: 0,
                wrap: false,
                language: lang
            )
            if misspelled.location != NSNotFound,
               let guess = tc.guesses(forWordRange: misspelled, in: word, language: lang)?.first {
                return guess
            }
        }
        return nil
    }

    private static func matchCasing(of suggestion: String, to typed: String) -> String {
        guard let first = typed.first else { return suggestion }
        if typed == typed.uppercased() && typed.count > 1 {
            return suggestion.uppercased()
        }
        if first.isUppercase {
            return suggestion.prefix(1).uppercased() + suggestion.dropFirst()
        }
        return suggestion
    }
}

/// Pure-UIKit 120 Hz keyboard controller with:
/// - **Zero-switch in-keyboard dictation** via hidden `WKWebView` + `getUserMedia` (`WebAudioCapture`),
///   which cuts the mic and Dynamic Island orange dot IMMEDIATELY when dictation stops.
/// - **Zero SwiftUI in the typing touch path** (`NativeKeyboardGridView` mounted directly in UIKit).
/// - **Off-main-thread FR/EN spellcheck** + **zero synchronous XPC calls** during fast letter typing.
final class KeyboardViewController: UIInputViewController {
    private var topBarHosting: UIHostingController<KeyboardTopBarView>?
    private var voicePadHosting: UIHostingController<VoiceOnlyPadView>?
    private let gridView = NativeKeyboardGridView()

    private let state = KeyboardState()
    private let bridge = SharedTranscriptionBridge()
    private let flowClient = FlowSessionClient()
    private let transcriptionClient = TranscriptionClient()
    private let spellChecker = BackgroundSpellChecker()
    private let webAudioCapture = WebAudioCapture()
    private let impactGenerator = UIImpactFeedbackGenerator(style: .light)

    // In-keyboard WebAudio capture buffer & config
    private var capturedPCM = Data()
    private var usingWebAudioCapture = false
    private var cachedConfig: SharedKeyboardTranscriptionConfig?
    private var hasRemoteFlowSession = false

    // Fast typing & auto-correction state
    private var lastSpaceTapDate: Date = .distantPast
    private var lastShiftTapDate: Date = .distantPast
    private var lastLocalEditTime: CFTimeInterval = 0
    private var backspaceRepeatTask: Task<Void, Never>?
    private var recordingTimerTask: Task<Void, Never>?
    private var suggestionTask: Task<Void, Never>?
    private var hapticsEnabled: Bool = true
    private var cachedCheckerLanguages: [String] = ["fr_FR", "en_US"]
    private var cachedPendingAutoCorrect: (word: String, corrected: String)?
    private var lastAutoCorrection: (original: String, corrected: String, suffix: String)?
    private var ignoredWords = Set<String>()

    private static let showKeysStorageKey = "talkflow.keyboard.showLetterKeys.v1"
    private static let cachedConfigStorageKey = "talkflow.keyboard.cachedConfig.v1"

    override func viewDidLoad() {
        super.viewDidLoad()

        view.isMultipleTouchEnabled = true
        reloadSharedPreferences()
        state.hasFullAccess = hasFullAccess
        state.needsInputModeSwitchKey = needsInputModeSwitchKey
        cachedCheckerLanguages = resolveCheckerLanguages()
        setupWebAudioCaptureCallbacks()

        // 1. Isolated 44 pt Top Bar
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

        // 2. Pure UIKit 120 Hz Multi-Touch Grid (direct UIKit subview, zero SwiftUI overhead)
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

        syncAutoCapitalization()
        syncGridVisibilityAndConfig()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadSharedPreferences()
        state.hasFullAccess = hasFullAccess
        state.needsInputModeSwitchKey = needsInputModeSwitchKey
        cachedCheckerLanguages = resolveCheckerLanguages()
        impactGenerator.prepare()
        syncAutoCapitalization()
        syncGridVisibilityAndConfig()

        if hasFullAccess {
            webAudioCapture.attachIfNeeded(to: view)
            loadCachedTranscriptionConfig()
            probeHostConfigAndSession()
        } else {
            state.isBackgroundSessionReachable = false
        }

        refreshAvailableText(autoInsertIfFreshFromAppGroup: true)
        scheduleSuggestionUpdate(delayMs: 50)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopBackspaceRepeat()
        stopRecordingTimer()
        suggestionTask?.cancel()
        if usingWebAudioCapture && webAudioCapture.isCapturing {
            webAudioCapture.stop()
            usingWebAudioCapture = false
            state.dictationMode = .idle
        }
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        // Skip redundant cross-process XPC reads triggered immediately by our own rapid keystrokes
        let sinceLocalEdit = CACurrentMediaTime() - lastLocalEditTime
        if sinceLocalEdit < 0.14 {
            return
        }
        state.hasFullAccess = hasFullAccess
        syncAutoCapitalization()
        scheduleSuggestionUpdate(delayMs: 50)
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
        triggerKeyHaptic(strong: true)
    }

    // MARK: - Config Sync (App Group + Loopback + Local Cache)

    private func loadCachedTranscriptionConfig() {
        if let appGroupConfig = bridge.readKeyboardConfig(), appGroupConfig.isUsable {
            cachedConfig = appGroupConfig
            persistLocalConfig(appGroupConfig)
        } else if let data = UserDefaults.standard.data(forKey: Self.cachedConfigStorageKey),
                  let local = try? JSONDecoder().decode(SharedKeyboardTranscriptionConfig.self, from: data),
                  local.isUsable {
            cachedConfig = local
        }
        updateDictationCapabilityFlag()
    }

    private func persistLocalConfig(_ config: SharedKeyboardTranscriptionConfig) {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: Self.cachedConfigStorageKey)
        }
    }

    private func updateDictationCapabilityFlag() {
        // In-place dictation works directly inside the keyboard whenever we have a synced API config
        // (via WebAudioCapture — zero app switching & instant mic shutoff!) OR an active host session.
        state.isBackgroundSessionReachable = hasFullAccess && ((cachedConfig?.isUsable == true) || hasRemoteFlowSession)
    }

    private func probeHostConfigAndSession() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            async let fetchedConfig = self.flowClient.fetchConfig(timeout: 0.5)
            async let healthCheck = self.flowClient.checkHealth(timeout: 0.5)

            if let fresh = await fetchedConfig, fresh.isUsable {
                self.cachedConfig = fresh
                self.persistLocalConfig(fresh)
            }
            if let health = await healthCheck, health.active {
                self.hasRemoteFlowSession = true
                if !self.usingWebAudioCapture {
                    self.state.dictationMode = switch health.status {
                    case .idle: .idle
                    case .recording: .recording
                    case .transcribing: .transcribing
                    }
                    if health.status == .recording {
                        self.state.recordingSeconds = health.elapsedSeconds
                        self.startRecordingTimer()
                    }
                }
            } else {
                self.hasRemoteFlowSession = false
            }
            self.updateDictationCapabilityFlag()
        }
    }

    // MARK: - Zero-Switch In-Keyboard Dictation (WebAudioCapture + Instant Mic Shutoff)

    private func setupWebAudioCaptureCallbacks() {
        webAudioCapture.onStarted = { [weak self] in
            guard let self, self.usingWebAudioCapture else { return }
            self.state.dictationMode = .recording
            self.state.recordingSeconds = 0
            self.startRecordingTimer()
        }

        webAudioCapture.onAudioChunk = { [weak self] pcmChunk in
            guard let self, self.usingWebAudioCapture else { return }
            self.capturedPCM.append(pcmChunk)
        }

        webAudioCapture.onInterrupted = { [weak self] _ in
            guard let self, self.usingWebAudioCapture else { return }
            self.stopRecordingTimer()
            let pcm = self.capturedPCM
            self.capturedPCM.removeAll(keepingCapacity: false)
            self.usingWebAudioCapture = false
            if pcm.count >= 3200 {
                self.transcribeCapturedPCM(pcm)
            } else {
                self.state.dictationMode = .idle
            }
        }

        webAudioCapture.onFailed = { [weak self] reason in
            guard let self else { return }
            self.stopRecordingTimer()
            self.usingWebAudioCapture = false
            self.capturedPCM.removeAll(keepingCapacity: false)
            self.state.dictationMode = .idle

            // Clean fallback: try remote host session if active, otherwise guide to open TalkFlow once
            if self.hasRemoteFlowSession {
                self.startRemoteHostDictation()
            } else {
                self.state.isBackgroundSessionReachable = false
                if reason.localizedCaseInsensitiveContains("NotAllowed") {
                    self.state.flashStatus("Autorise le micro dans TalkFlow")
                } else {
                    self.state.flashStatus("Appuie encore pour dicter via TalkFlow")
                }
            }
        }
    }

    private func startInPlaceDictation() {
        guard hasFullAccess, state.dictationMode == .idle else { return }
        triggerKeyHaptic(strong: true)

        // Priority 1: Direct in-keyboard WebAudioCapture (NEVER switches apps & cuts mic immediately on Stop!)
        if cachedConfig?.isUsable == true {
            webAudioCapture.attachIfNeeded(to: view)
            capturedPCM.removeAll(keepingCapacity: true)
            usingWebAudioCapture = true
            state.dictationMode = .recording
            state.recordingSeconds = 0
            startRecordingTimer()
            webAudioCapture.start()
            return
        }

        // Priority 2: Remote host session fallback
        if hasRemoteFlowSession {
            startRemoteHostDictation()
        } else {
            state.isBackgroundSessionReachable = false
            state.flashStatus("Ouvre TalkFlow 1 fois pour synchroniser la clé")
        }
    }

    private func stopInPlaceDictation() {
        guard state.dictationMode == .recording else { return }
        stopRecordingTimer()
        triggerKeyHaptic(strong: true)

        if usingWebAudioCapture {
            // Immediately stop WebKit mic tracks -> Dynamic Island orange dot disappears INSTANTLY!
            webAudioCapture.stop()
            usingWebAudioCapture = false
            let pcm = capturedPCM
            capturedPCM.removeAll(keepingCapacity: false)
            transcribeCapturedPCM(pcm)
            return
        }

        // Remote host fallback
        state.dictationMode = .transcribing
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let resp = await self.flowClient.stopAndTranscribe() else {
                self.state.dictationMode = .idle
                self.hasRemoteFlowSession = false
                self.updateDictationCapabilityFlag()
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
        triggerKeyHaptic(strong: false)

        if usingWebAudioCapture {
            webAudioCapture.stop()
            usingWebAudioCapture = false
            capturedPCM.removeAll(keepingCapacity: false)
            return
        }

        Task { [flowClient] in
            _ = await flowClient.cancelRecording()
        }
    }

    private func transcribeCapturedPCM(_ pcm: Data) {
        guard pcm.count >= 1600 else {
            state.dictationMode = .idle
            state.flashStatus("Audio trop court")
            return
        }
        guard let config = cachedConfig, config.isUsable else {
            state.dictationMode = .idle
            state.flashStatus("Clé API manquante")
            return
        }

        state.dictationMode = .transcribing
        let wavData = WAVEncoder.encodePCM16Mono(pcmData: pcm, sampleRate: 16_000)

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let text = try await self.transcriptionClient.transcribe(
                    audioData: wavData,
                    audioFormat: "wav",
                    provider: config.provider,
                    model: config.model,
                    apiKey: config.apiKey,
                    systemPrompt: config.systemPrompt
                )
                self.state.dictationMode = .idle
                self.insertDictatedText(text)
            } catch {
                self.state.dictationMode = .idle
                self.state.flashStatus(error.localizedDescription)
            }
        }
    }

    private func startRemoteHostDictation() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let resp = await self.flowClient.startRecording(style: self.state.selectedStyle) else {
                self.hasRemoteFlowSession = false
                self.updateDictationCapabilityFlag()
                self.state.flashStatus("Appuie encore pour ouvrir TalkFlow")
                return
            }

            if resp.ok {
                self.state.dictationMode = .recording
                self.state.recordingSeconds = 0
                self.startRecordingTimer()
            } else {
                self.hasRemoteFlowSession = false
                self.updateDictationCapabilityFlag()
                self.state.flashStatus("Appuie encore pour ouvrir TalkFlow")
            }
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

    // MARK: - Off-Main-Thread Bilingual FR/EN Auto-Correction & QuickType Bar

    private func scheduleSuggestionUpdate(delayMs: Int = 65) {
        suggestionTask?.cancel()
        let languages = cachedCheckerLanguages
        let ignored = ignoredWords
        suggestionTask = Task { @MainActor [weak self] in
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
            guard !Task.isCancelled, let self else { return }
            let context = self.textDocumentProxy.documentContextBeforeInput
            guard let currentWord = KeyboardLayoutEngine.currentWordBeforeCursor(
                contextBeforeInput: context
            ), currentWord.count >= 2 else {
                self.cachedPendingAutoCorrect = nil
                if !self.state.suggestions.isEmpty {
                    self.state.suggestions = []
                }
                return
            }

            let result = await self.spellChecker.computeSuggestionBar(
                for: currentWord,
                languages: languages,
                ignoredWords: ignored
            )
            guard !Task.isCancelled else { return }
            if let corrected = result.autoCorrection {
                self.cachedPendingAutoCorrect = (word: currentWord, corrected: corrected)
            } else {
                self.cachedPendingAutoCorrect = nil
            }
            if self.state.suggestions != result.bar {
                self.state.suggestions = result.bar
            }
        }
    }

    @discardableResult
    private func applyAutoCorrectionIfNeeded(suffix: String) -> Bool {
        guard let currentWord = KeyboardLayoutEngine.currentWordBeforeCursor(
            contextBeforeInput: textDocumentProxy.documentContextBeforeInput
        ) else {
            lastAutoCorrection = nil
            return false
        }

        // Fast path: reuse background spellchecker result (0 ms!)
        let corrected: String?
        if let cached = cachedPendingAutoCorrect, cached.word == currentWord {
            corrected = cached.corrected
        } else {
            corrected = spellChecker.findAutoCorrectionSync(
                for: currentWord,
                languages: cachedCheckerLanguages,
                ignoredWords: ignoredWords
            )
        }

        guard let finalCorrection = corrected else {
            lastAutoCorrection = nil
            return false
        }

        for _ in 0..<currentWord.count {
            textDocumentProxy.deleteBackward()
        }
        textDocumentProxy.insertText(finalCorrection)
        cachedPendingAutoCorrect = nil
        lastAutoCorrection = (original: currentWord, corrected: finalCorrection, suffix: suffix)
        return true
    }

    private func resolveCheckerLanguages() -> [String] {
        let available = Set(UITextChecker.availableLanguages)
        let candidates = state.layoutMode == .azerty
            ? ["fr_FR", "fr", "en_US", "en_GB", "en"]
            : ["en_US", "en_GB", "en", "fr_FR", "fr"]
        let matched = candidates.filter { available.contains($0) }
        return matched.isEmpty ? (UITextChecker.availableLanguages.first.map { [$0] } ?? ["fr_FR"]) : matched
    }

    private func applySuggestion(_ suggestion: KeyboardSuggestion) {
        lastLocalEditTime = CACurrentMediaTime()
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

        cachedPendingAutoCorrect = nil
        lastAutoCorrection = nil
        state.suggestions = []
        syncAutoCapitalization()
        triggerKeyHaptic(strong: false)
    }

    // MARK: - Zero-Latency 120 Hz Typing Hot Path (Zero Synchronous XPC on Letters!)

    private func handleCharacterTap(_ char: String) {
        lastLocalEditTime = CACurrentMediaTime()
        if !state.activeAccents.isEmpty {
            state.activeAccents = []
        }
        lastAutoCorrection = nil

        if char == "." || char == "," || char == "!" || char == "?" || char == ";" || char == ":" {
            _ = applyAutoCorrectionIfNeeded(suffix: char)
        }

        textDocumentProxy.insertText(char)
        triggerKeyHaptic(strong: false)

        if state.shift == .once {
            state.shift = .off
            gridView.setShift(.off)
        }
        scheduleSuggestionUpdate(delayMs: 65)
    }

    private func handleAccentReplaceTap(_ accent: String) {
        lastLocalEditTime = CACurrentMediaTime()
        state.activeAccents = []
        lastAutoCorrection = nil
        textDocumentProxy.deleteBackward()
        textDocumentProxy.insertText(accent)
        triggerKeyHaptic(strong: false)
        if state.shift == .once {
            state.shift = .off
            gridView.setShift(.off)
        }
        scheduleSuggestionUpdate(delayMs: 65)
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
        triggerKeyHaptic(strong: true)
    }

    private func handleSpaceTap() {
        lastLocalEditTime = CACurrentMediaTime()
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
        if !state.suggestions.isEmpty {
            state.suggestions = []
        }
        cachedPendingAutoCorrect = nil
        syncAutoCapitalization()
        triggerKeyHaptic(strong: false)
    }

    private func handleBackspace() {
        lastLocalEditTime = CACurrentMediaTime()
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
            scheduleSuggestionUpdate(delayMs: 40)
            triggerKeyHaptic(strong: true)
            return
        }

        lastAutoCorrection = nil
        textDocumentProxy.deleteBackward()
        scheduleSuggestionUpdate(delayMs: 65)
        triggerKeyHaptic(strong: true)
    }

    private func startBackspaceRepeat() {
        stopBackspaceRepeat()
        lastAutoCorrection = nil
        backspaceRepeatTask = Task { @MainActor [weak self] in
            var steps = 0
            while !Task.isCancelled {
                guard let self else { break }
                self.lastLocalEditTime = CACurrentMediaTime()
                if steps >= 8 {
                    let count = KeyboardLayoutEngine.deleteWordCharacterCount(
                        contextBeforeInput: self.textDocumentProxy.documentContextBeforeInput
                    )
                    for _ in 0..<count {
                        self.textDocumentProxy.deleteBackward()
                    }
                    self.triggerKeyHaptic(strong: false)
                    try? await Task.sleep(for: .milliseconds(140))
                } else {
                    self.textDocumentProxy.deleteBackward()
                    self.triggerKeyHaptic(strong: false)
                    try? await Task.sleep(for: .milliseconds(65))
                }
                steps += 1
            }
            self?.syncAutoCapitalization()
            self?.scheduleSuggestionUpdate(delayMs: 50)
        }
    }

    private func stopBackspaceRepeat() {
        backspaceRepeatTask?.cancel()
        backspaceRepeatTask = nil
    }

    private func handleReturnTap() {
        lastLocalEditTime = CACurrentMediaTime()
        if !state.activeAccents.isEmpty {
            state.activeAccents = []
        }
        _ = applyAutoCorrectionIfNeeded(suffix: "\n")
        lastAutoCorrection = nil
        cachedPendingAutoCorrect = nil
        textDocumentProxy.insertText("\n")
        if state.page != .letters {
            state.page = .letters
            gridView.setPage(.letters)
        }
        if !state.suggestions.isEmpty {
            state.suggestions = []
        }
        if state.shift != .capsLock && state.shift != .once {
            state.shift = .once
            gridView.setShift(.once)
        }
        triggerKeyHaptic(strong: true)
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
        lastLocalEditTime = CACurrentMediaTime()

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
        cachedPendingAutoCorrect = nil
        syncAutoCapitalization()
        if hapticsEnabled {
            let generator = UINotificationFeedbackGenerator()
            generator.notificationOccurred(.success)
        }
    }

    private func triggerKeyHaptic(strong: Bool) {
        guard hapticsEnabled else { return }
        impactGenerator.impactOccurred(intensity: strong ? 0.72 : 0.58)
    }
}
