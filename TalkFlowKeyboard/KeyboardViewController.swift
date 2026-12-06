import AVFoundation
import TalkFlowCore
import UIKit

/// Cached `@MainActor` FR/EN `UITextChecker` engine with lazy init and memory-pressure release.
@MainActor
private final class SpellCheckerEngine {
    private var tc: UITextChecker?
    private var cache: [String: (bar: [KeyboardSuggestion], autoCorrection: String?)] = [:]

    private func getChecker() -> UITextChecker {
        if let tc { return tc }
        let created = UITextChecker()
        tc = created
        return created
    }

    func releaseMemory() {
        cache.removeAll(keepingCapacity: false)
        tc = nil
    }

    func computeSuggestionBar(
        for word: String,
        languages: [String],
        ignoredWords: Set<String>
    ) -> (bar: [KeyboardSuggestion], autoCorrection: String?) {
        let cacheKey = "\(word)|\(languages.first ?? "")|\(ignoredWords.contains(word.lowercased()))"
        if let hit = cache[cacheKey] {
            return hit
        }

        let checker = getChecker()
        let correction = findAutoCorrection(for: word, languages: languages, ignoredWords: ignoredWords, checker: checker)
        var alternatives: [String] = []

        let (prefix, stem) = KeyboardLayoutEngine.splitFrenchElision(word) ?? ("", word)
        let nsRange = NSRange(location: 0, length: stem.utf16.count)

        for lang in languages {
            let misspelled = checker.rangeOfMisspelledWord(
                in: stem,
                range: nsRange,
                startingAt: 0,
                wrap: false,
                language: lang
            )
            if misspelled.location != NSNotFound,
               let guesses = checker.guesses(forWordRange: misspelled, in: stem, language: lang) {
                for guess in guesses.prefix(4) {
                    alternatives.append(prefix + Self.matchCasing(of: guess, to: stem))
                }
            }
            if alternatives.count >= 4 { break }
        }

        if alternatives.count < 4 {
            for lang in languages {
                if let completions = checker.completions(forPartialWordRange: nsRange, in: stem, language: lang) {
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
        let result = (bar, correction)
        if cache.count > 128 { cache.removeAll(keepingCapacity: true) }
        cache[cacheKey] = result
        return result
    }

    func findAutoCorrection(
        for word: String,
        languages: [String],
        ignoredWords: Set<String>
    ) -> String? {
        findAutoCorrection(for: word, languages: languages, ignoredWords: ignoredWords, checker: getChecker())
    }

    private func findAutoCorrection(
        for word: String,
        languages: [String],
        ignoredWords: Set<String>,
        checker: UITextChecker
    ) -> String? {
        guard word.count >= 2 else { return nil }
        if ignoredWords.contains(word.lowercased()) { return nil }
        if word == word.uppercased() && word.count >= 2 { return nil }
        if word.contains(where: \.isNumber) { return nil }

        if isWordValidInAnyLanguage(word, languages: languages, checker: checker) {
            return nil
        }

        if let (prefix, stem) = KeyboardLayoutEngine.splitFrenchElision(word) {
            if isWordValidInAnyLanguage(stem, languages: languages, checker: checker) {
                return nil
            }
            if let bestStem = bestGuess(for: stem, languages: languages, checker: checker) {
                let reassembled = prefix + Self.matchCasing(of: bestStem, to: stem)
                if reassembled.caseInsensitiveCompare(word) != .orderedSame {
                    return reassembled
                }
            }
            return nil
        }

        guard let best = bestGuess(for: word, languages: languages, checker: checker),
              best.caseInsensitiveCompare(word) != .orderedSame else {
            return nil
        }
        return Self.matchCasing(of: best, to: word)
    }

    private func isWordValidInAnyLanguage(_ word: String, languages: [String], checker: UITextChecker) -> Bool {
        let nsRange = NSRange(location: 0, length: word.utf16.count)
        for lang in languages {
            let misspelled = checker.rangeOfMisspelledWord(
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

    private func bestGuess(for word: String, languages: [String], checker: UITextChecker) -> String? {
        let nsRange = NSRange(location: 0, length: word.utf16.count)
        for lang in languages {
            let misspelled = checker.rangeOfMisspelledWord(
                in: word,
                range: nsRange,
                startingAt: 0,
                wrap: false,
                language: lang
            )
            if misspelled.location != NSNotFound,
               let guess = checker.guesses(forWordRange: misspelled, in: word, language: lang)?.first {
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

/// 100% Pure UIKit Keyboard Extension (ZERO SwiftUI runtime in the extension process!):
/// - Cuts dirty RAM by ~22–25 MB so lazy `WKWebView` + `getUserMedia` stays safely under iOS's
///   keyboard Jetsam limit (eliminating crashes / forced fallback to another keyboard!).
/// - Direct UIKit multi-touch Voronoi grid (`NativeKeyboardGridView`) for true 120 Hz Apple typing.
/// - Zero-switch in-keyboard voice dictation with immediate mic + Dynamic Island shutoff on Stop.
final class KeyboardViewController: UIInputViewController {
    private let topBarView = NativeKeyboardTopBarView()
    private let gridView = NativeKeyboardGridView()
    private var voicePadView: NativeVoicePadView?

    private let bridge = SharedTranscriptionBridge()
    private let flowClient = FlowSessionClient()
    private let transcriptionClient = TranscriptionClient()
    private let spellChecker = SpellCheckerEngine()
    private let impactGenerator = UIImpactFeedbackGenerator(style: .light)

    // Lazily allocated ONLY during active dictation & torn down immediately after to stay way below Jetsam limit
    private var webAudioCapture: WebAudioCapture?
    private var capturedPCM = Data()
    private var usingWebAudioCapture = false
    private var cachedConfig: SharedKeyboardTranscriptionConfig?
    private var hasRemoteFlowSession = false

    // Keyboard state
    private var layoutMode: KeyboardLayoutMode = .azerty
    private var page: KeyboardPage = .letters
    private var shift: ShiftState = .once
    private var selectedStyle: DictationStyle = .natural
    private var showLetterKeys: Bool = true
    private var dictationMode: KeyboardDictationMode = .idle
    private var recordingSeconds: Int = 0
    private var activeAccents: [String] = []
    private var availableText: String?

    // Typing & auto-correction state
    private var lastSpaceTapDate: Date = .distantPast
    private var lastShiftTapDate: Date = .distantPast
    private var lastLocalEditTime: CFTimeInterval = 0
    private var backspaceRepeatTask: Task<Void, Never>?
    private var recordingTimerTask: Task<Void, Never>?
    private var suggestionTask: Task<Void, Never>?
    private var statusTask: Task<Void, Never>?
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
        cachedCheckerLanguages = resolveCheckerLanguages()

        // 1. Pure UIKit 44 pt Top Bar
        topBarView.translatesAutoresizingMaskIntoConstraints = false
        topBarView.onToggleTypingMode = { [weak self] in self?.toggleTypingMode() }
        topBarView.onMicTap = { [weak self] in self?.startInPlaceDictation() }
        topBarView.onStopDictation = { [weak self] in self?.stopInPlaceDictation() }
        topBarView.onCancelDictation = { [weak self] in self?.cancelInPlaceDictation() }
        topBarView.onSuggestionTap = { [weak self] suggestion in self?.applySuggestion(suggestion) }
        topBarView.onAccentReplaceTap = { [weak self] accent in self?.handleAccentReplaceTap(accent) }
        topBarView.onCloseAccents = { [weak self] in self?.setActiveAccents([]) }
        topBarView.onInsertAvailableText = { [weak self] text in self?.insertDictatedText(text) }
        view.addSubview(topBarView)

        // 2. Pure UIKit 120 Hz Multi-Touch Grid
        gridView.translatesAutoresizingMaskIntoConstraints = false
        gridView.onCharacterTap = { [weak self] char in self?.handleCharacterTap(char) }
        gridView.onAccentLongPress = { [weak self] accents in self?.setActiveAccents(accents) }
        gridView.onShiftTap = { [weak self] in self?.handleShiftTap() }
        gridView.onSpaceTap = { [weak self] in self?.handleSpaceTap() }
        gridView.onBackspaceTap = { [weak self] in self?.handleBackspace() }
        gridView.onBackspaceHoldStart = { [weak self] in self?.startBackspaceRepeat() }
        gridView.onBackspaceHoldEnd = { [weak self] in self?.stopBackspaceRepeat() }
        gridView.onReturnTap = { [weak self] in self?.handleReturnTap() }
        gridView.onNextKeyboard = { [weak self] in self?.advanceToNextInputMode() }
        gridView.onPageChange = { [weak self] next in self?.page = next }
        view.addSubview(gridView)

        let heightConstraint = view.heightAnchor.constraint(equalToConstant: 273)
        heightConstraint.priority = .defaultHigh

        NSLayoutConstraint.activate([
            heightConstraint,

            topBarView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6.5),
            topBarView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6.5),
            topBarView.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            topBarView.heightAnchor.constraint(equalToConstant: 44),

            gridView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6.5),
            gridView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6.5),
            gridView.topAnchor.constraint(equalTo: topBarView.bottomAnchor, constant: 10),
            gridView.heightAnchor.constraint(equalToConstant: NativeKeyboardGridView.gridHeight),
        ])

        syncAutoCapitalization()
        syncViewsState()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadSharedPreferences()
        cachedCheckerLanguages = resolveCheckerLanguages()
        impactGenerator.prepare()
        syncAutoCapitalization()
        syncViewsState()

        if hasFullAccess {
            loadCachedTranscriptionConfig()
            probeHostConfigAndSession()
        }

        refreshAvailableText(autoInsertIfFreshFromAppGroup: true)
        scheduleSuggestionUpdate(delayMs: 50)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopBackspaceRepeat()
        stopRecordingTimer()
        suggestionTask?.cancel()
        statusTask?.cancel()
        if usingWebAudioCapture {
            tearDownWebAudioCapture()
            setDictationMode(.idle)
        }
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        spellChecker.releaseMemory()
        if !usingWebAudioCapture {
            tearDownWebAudioCapture()
        }
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        let sinceLocalEdit = CACurrentMediaTime() - lastLocalEditTime
        if sinceLocalEdit < 0.14 {
            return
        }
        syncAutoCapitalization()
        scheduleSuggestionUpdate(delayMs: 50)
    }

    private func syncViewsState() {
        topBarView.setTypingMode(showLetterKeys: showLetterKeys, hasFullAccess: hasFullAccess)
        topBarView.setMode(dictationMode, recordingSeconds: recordingSeconds)
        gridView.isHidden = !showLetterKeys
        gridView.updateConfiguration(
            layoutMode: layoutMode,
            page: page,
            shift: shift,
            needsInputModeSwitchKey: needsInputModeSwitchKey
        )

        if !showLetterKeys {
            let pad = ensureVoicePadView()
            pad.isHidden = false
            pad.update(mode: dictationMode, needsGlobe: needsInputModeSwitchKey, hasFullAccess: hasFullAccess)
        } else {
            voicePadView?.isHidden = true
        }
    }

    private func ensureVoicePadView() -> NativeVoicePadView {
        if let existing = voicePadView { return existing }
        let pad = NativeVoicePadView()
        pad.translatesAutoresizingMaskIntoConstraints = false
        pad.onMicTap = { [weak self] in self?.startInPlaceDictation() }
        pad.onStopDictation = { [weak self] in self?.stopInPlaceDictation() }
        pad.onToggleTypingMode = { [weak self] in self?.toggleTypingMode() }
        pad.onSpaceTap = { [weak self] in self?.handleSpaceTap() }
        pad.onBackspaceTap = { [weak self] in self?.handleBackspace() }
        pad.onReturnTap = { [weak self] in self?.handleReturnTap() }
        pad.onNextKeyboard = { [weak self] in self?.advanceToNextInputMode() }
        view.addSubview(pad)
        NSLayoutConstraint.activate([
            pad.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6.5),
            pad.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6.5),
            pad.topAnchor.constraint(equalTo: topBarView.bottomAnchor, constant: 10),
            pad.heightAnchor.constraint(equalToConstant: NativeKeyboardGridView.gridHeight),
        ])
        voicePadView = pad
        return pad
    }

    private func setDictationMode(_ mode: KeyboardDictationMode) {
        dictationMode = mode
        topBarView.setMode(mode, recordingSeconds: recordingSeconds)
        voicePadView?.update(mode: mode, needsGlobe: needsInputModeSwitchKey, hasFullAccess: hasFullAccess)
    }

    private func setActiveAccents(_ accents: [String]) {
        activeAccents = accents
        topBarView.setActiveAccents(accents)
    }

    private func flashStatus(_ message: String) {
        topBarView.setStatusMessage(message)
        statusTask?.cancel()
        statusTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled, let self else { return }
            self.topBarView.setStatusMessage(nil)
        }
    }

    private func reloadSharedPreferences() {
        if let savedStyle = bridge.readPreferredStyle() {
            selectedStyle = savedStyle
        }
        if let savedLayout = bridge.readPreferredLayout() {
            layoutMode = savedLayout
        } else if let localRaw = UserDefaults.standard.string(forKey: "talkflow.keyboard.layout"),
                  let localLayout = KeyboardLayoutMode(rawValue: localRaw) {
            layoutMode = localLayout
        }
        if let savedHaptics = bridge.readKeyboardHapticsEnabled() {
            hapticsEnabled = savedHaptics
        } else {
            hapticsEnabled = true
        }
        if UserDefaults.standard.object(forKey: Self.showKeysStorageKey) != nil {
            showLetterKeys = UserDefaults.standard.bool(forKey: Self.showKeysStorageKey)
        } else {
            showLetterKeys = true
        }
    }

    private func toggleTypingMode() {
        showLetterKeys.toggle()
        UserDefaults.standard.set(showLetterKeys, forKey: Self.showKeysStorageKey)
        syncViewsState()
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
    }

    private func persistLocalConfig(_ config: SharedKeyboardTranscriptionConfig) {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: Self.cachedConfigStorageKey)
        }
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
                    let mapped: KeyboardDictationMode = switch health.status {
                    case .idle: .idle
                    case .recording: .recording
                    case .transcribing: .transcribing
                    }
                    self.recordingSeconds = health.elapsedSeconds
                    self.setDictationMode(mapped)
                    if mapped == .recording {
                        self.startRecordingTimer()
                    }
                }
            } else {
                self.hasRemoteFlowSession = false
            }
        }
    }

    // MARK: - Zero-Switch In-Keyboard Dictation (Lazy WebAudioCapture + Instant Mic Shutoff)

    private func ensureWebAudioCapture() -> WebAudioCapture {
        if let existing = webAudioCapture {
            return existing
        }
        let capture = WebAudioCapture()
        capture.onStarted = { [weak self] in
            guard let self, self.usingWebAudioCapture else { return }
            self.recordingSeconds = 0
            self.setDictationMode(.recording)
            self.startRecordingTimer()
        }
        capture.onAudioChunk = { [weak self] pcmChunk in
            guard let self, self.usingWebAudioCapture else { return }
            self.capturedPCM.append(pcmChunk)
        }
        capture.onInterrupted = { [weak self] _ in
            guard let self, self.usingWebAudioCapture else { return }
            self.stopRecordingTimer()
            let pcm = self.capturedPCM
            self.capturedPCM.removeAll(keepingCapacity: false)
            self.tearDownWebAudioCapture()
            if pcm.count >= 3200 {
                self.transcribeCapturedPCM(pcm)
            } else {
                self.setDictationMode(.idle)
            }
        }
        capture.onFailed = { [weak self] reason in
            guard let self else { return }
            self.stopRecordingTimer()
            self.capturedPCM.removeAll(keepingCapacity: false)
            self.tearDownWebAudioCapture()
            self.setDictationMode(.idle)

            if self.hasRemoteFlowSession {
                self.startRemoteHostDictation()
            } else if reason.localizedCaseInsensitiveContains("NotAllowed") {
                self.flashStatus("Autorise le micro dans TalkFlow")
            } else {
                self.flashStatus("Erreur micro : \(reason.prefix(32))")
            }
        }
        capture.attachIfNeeded(to: view)
        webAudioCapture = capture
        return capture
    }

    private func tearDownWebAudioCapture() {
        usingWebAudioCapture = false
        webAudioCapture?.tearDown()
        webAudioCapture = nil
    }

    private func startInPlaceDictation() {
        guard hasFullAccess else {
            flashStatus("Active « Accès complet » dans Réglages")
            return
        }
        guard dictationMode == .idle else { return }
        triggerKeyHaptic(strong: true)

        // Refresh config from App Group first (in case user just opened TalkFlow)
        loadCachedTranscriptionConfig()

        // Priority 1: Direct in-keyboard WebAudioCapture (NEVER switches apps & cuts mic immediately on Stop!)
        if cachedConfig?.isUsable == true {
            guard AVAudioApplication.shared.recordPermission == .granted else {
                flashStatus("Ouvre TalkFlow pour autoriser le micro")
                return
            }
            // Release spellchecker memory before starting WebKit capture to stay far below Jetsam cap
            spellChecker.releaseMemory()
            capturedPCM.removeAll(keepingCapacity: true)
            usingWebAudioCapture = true
            recordingSeconds = 0
            setDictationMode(.recording)
            startRecordingTimer()
            let capture = ensureWebAudioCapture()
            capture.start()
            return
        }

        // Priority 2: Remote host session fallback
        if hasRemoteFlowSession {
            startRemoteHostDictation()
        } else {
            flashStatus("Ouvre TalkFlow 1 fois pour synchroniser la clé")
        }
    }

    private func stopInPlaceDictation() {
        guard dictationMode == .recording else { return }
        stopRecordingTimer()
        triggerKeyHaptic(strong: true)

        if usingWebAudioCapture {
            let pcm = capturedPCM
            capturedPCM.removeAll(keepingCapacity: false)
            // Immediately stop WebKit mic tracks & free WKWebView -> Dynamic Island disappears INSTANTLY!
            tearDownWebAudioCapture()
            transcribeCapturedPCM(pcm)
            return
        }

        setDictationMode(.transcribing)
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let resp = await self.flowClient.stopAndTranscribe() else {
                self.setDictationMode(.idle)
                self.hasRemoteFlowSession = false
                self.flashStatus("Session expirée")
                return
            }

            self.setDictationMode(.idle)
            if resp.ok, let text = resp.text, !text.isEmpty {
                self.insertDictatedText(text)
            } else {
                self.flashStatus(resp.error ?? "Erreur transcription")
            }
        }
    }

    private func cancelInPlaceDictation() {
        stopRecordingTimer()
        setDictationMode(.idle)
        triggerKeyHaptic(strong: false)

        if usingWebAudioCapture {
            capturedPCM.removeAll(keepingCapacity: false)
            tearDownWebAudioCapture()
            return
        }

        Task { [flowClient] in
            _ = await flowClient.cancelRecording()
        }
    }

    private func transcribeCapturedPCM(_ pcm: Data) {
        guard pcm.count >= 1600 else {
            setDictationMode(.idle)
            flashStatus("Audio trop court")
            return
        }
        guard let config = cachedConfig, config.isUsable else {
            setDictationMode(.idle)
            flashStatus("Clé API manquante")
            return
        }

        setDictationMode(.transcribing)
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
                self.setDictationMode(.idle)
                self.insertDictatedText(text)
            } catch {
                self.setDictationMode(.idle)
                self.flashStatus(error.localizedDescription)
            }
        }
    }

    private func startRemoteHostDictation() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let resp = await self.flowClient.startRecording(style: self.selectedStyle) else {
                self.hasRemoteFlowSession = false
                self.flashStatus("Ouvre TalkFlow 1 fois pour synchroniser")
                return
            }

            if resp.ok {
                self.recordingSeconds = 0
                self.setDictationMode(.recording)
                self.startRecordingTimer()
            } else {
                self.hasRemoteFlowSession = false
                self.flashStatus(resp.error ?? "Ouvre TalkFlow 1 fois")
            }
        }
    }

    private func startRecordingTimer() {
        stopRecordingTimer()
        recordingTimerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.dictationMode == .recording else { break }
                self.recordingSeconds += 1
                self.topBarView.updateRecordingSeconds(self.recordingSeconds)
            }
        }
    }

    private func stopRecordingTimer() {
        recordingTimerTask?.cancel()
        recordingTimerTask = nil
    }

    // MARK: - Debounced Cached Bilingual FR/EN Auto-Correction

    private func scheduleSuggestionUpdate(delayMs: Int = 75) {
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
                self.topBarView.setSuggestions([])
                return
            }

            let result = self.spellChecker.computeSuggestionBar(
                for: currentWord,
                languages: languages,
                ignoredWords: ignored
            )
            if let corrected = result.autoCorrection {
                self.cachedPendingAutoCorrect = (word: currentWord, corrected: corrected)
            } else {
                self.cachedPendingAutoCorrect = nil
            }
            self.topBarView.setSuggestions(result.bar)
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

        let corrected: String?
        if let cached = cachedPendingAutoCorrect, cached.word == currentWord {
            corrected = cached.corrected
        } else {
            corrected = spellChecker.findAutoCorrection(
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
        let candidates = layoutMode == .azerty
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
        topBarView.setSuggestions([])
        syncAutoCapitalization()
        triggerKeyHaptic(strong: false)
    }

    // MARK: - Zero-Latency 120 Hz Typing Hot Path

    private func handleCharacterTap(_ char: String) {
        lastLocalEditTime = CACurrentMediaTime()
        if !activeAccents.isEmpty {
            setActiveAccents([])
        }
        lastAutoCorrection = nil

        if char == "." || char == "," || char == "!" || char == "?" || char == ";" || char == ":" {
            _ = applyAutoCorrectionIfNeeded(suffix: char)
        }

        textDocumentProxy.insertText(char)
        triggerKeyHaptic(strong: false)

        if shift == .once {
            shift = .off
            gridView.setShift(.off)
        }
        scheduleSuggestionUpdate(delayMs: 75)
    }

    private func handleAccentReplaceTap(_ accent: String) {
        lastLocalEditTime = CACurrentMediaTime()
        setActiveAccents([])
        lastAutoCorrection = nil
        textDocumentProxy.deleteBackward()
        textDocumentProxy.insertText(accent)
        triggerKeyHaptic(strong: false)
        if shift == .once {
            shift = .off
            gridView.setShift(.off)
        }
        scheduleSuggestionUpdate(delayMs: 75)
    }

    private func handleShiftTap() {
        let now = Date()
        let isDoubleTap = now.timeIntervalSince(lastShiftTapDate) < 0.32
        lastShiftTapDate = now

        if isDoubleTap {
            shift = (shift == .capsLock) ? .off : .capsLock
        } else {
            switch shift {
            case .off:
                shift = .once
            case .once, .capsLock:
                shift = .off
            }
        }
        gridView.setShift(shift)
        triggerKeyHaptic(strong: true)
    }

    private func handleSpaceTap() {
        lastLocalEditTime = CACurrentMediaTime()
        if !activeAccents.isEmpty {
            setActiveAccents([])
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

        if page != .letters {
            page = .letters
            gridView.setPage(.letters)
        }
        cachedPendingAutoCorrect = nil
        topBarView.setSuggestions([])
        syncAutoCapitalization()
        triggerKeyHaptic(strong: false)
    }

    private func handleBackspace() {
        lastLocalEditTime = CACurrentMediaTime()
        if !activeAccents.isEmpty {
            setActiveAccents([])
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
        scheduleSuggestionUpdate(delayMs: 75)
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
        if !activeAccents.isEmpty {
            setActiveAccents([])
        }
        _ = applyAutoCorrectionIfNeeded(suffix: "\n")
        lastAutoCorrection = nil
        cachedPendingAutoCorrect = nil
        textDocumentProxy.insertText("\n")
        if page != .letters {
            page = .letters
            gridView.setPage(.letters)
        }
        topBarView.setSuggestions([])
        if shift != .capsLock && shift != .once {
            shift = .once
            gridView.setShift(.once)
        }
        triggerKeyHaptic(strong: true)
    }

    private func syncAutoCapitalization() {
        guard shift != .capsLock else { return }
        if KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: textDocumentProxy.documentContextBeforeInput) {
            if shift != .once {
                shift = .once
                gridView.setShift(.once)
            }
        }
    }

    // MARK: - App Group Bridge (never reads UIPasteboard automatically)

    private func refreshAvailableText(autoInsertIfFreshFromAppGroup: Bool) {
        if let pending = bridge.readPendingPayload() {
            availableText = pending.text
            topBarView.setAvailableText(pending.text)
            if autoInsertIfFreshFromAppGroup {
                insertDictatedText(pending.text, markBridgeID: pending.id)
            }
            return
        }

        if let latest = bridge.readLatestPayload() {
            availableText = latest.text
            topBarView.setAvailableText(latest.text)
            return
        }

        availableText = nil
        topBarView.setAvailableText(nil)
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
