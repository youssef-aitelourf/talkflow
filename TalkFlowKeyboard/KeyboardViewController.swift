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
        preferFrenchFastCorrections: Bool,
        lexiconReplacements: [String: String],
        knownWords: [String: String],
        vocabularyStore: KeyboardVocabularyStore,
        ignoredWords: Set<String>
    ) -> (bar: [KeyboardSuggestion], autoCorrection: String?) {
        let lower = word.lowercased()
        let cacheKey = "\(word)|\(languages.first ?? "")|\(preferFrenchFastCorrections)|\(ignoredWords.contains(lower))|\(vocabularyStore.isKnownWord(word))"
        if let hit = cache[cacheKey] {
            return hit
        }

        let checker = getChecker()
        let correction = findAutoCorrection(
            for: word,
            languages: languages,
            preferFrenchFastCorrections: preferFrenchFastCorrections,
            lexiconReplacements: lexiconReplacements,
            knownWords: knownWords,
            vocabularyStore: vocabularyStore,
            ignoredWords: ignoredWords,
            checker: checker
        )
        var alternatives: [String] = []

        // 1. Prioritize words the user actually types every day, ranked by frequency & recency
        if lower.count >= 2 {
            for dailyWord in vocabularyStore.topCompletions(for: word, limit: 2) {
                alternatives.append(Self.matchCasing(of: dailyWord, to: word))
            }
        }

        // 2. Suggest matching words from the user's iPhone lexicon / TalkFlow dictionary (preserving proper casing)
        if lower.count >= 2 && alternatives.count < 3 {
            for (knownLower, displayWord) in knownWords where knownLower.hasPrefix(lower) && knownLower != lower {
                alternatives.append(displayWord)
                if alternatives.count >= 3 { break }
            }
        }

        let (prefix, stem) = KeyboardLayoutEngine.splitFrenchElision(word) ?? ("", word)
        let nsRange = NSRange(location: 0, length: stem.utf16.count)

        // Always collect Apple's completions FIRST for partial words (e.g. "bonj" -> "bonjour")
        // so spelling guesses never crowd out word completions!
        for lang in languages {
            if let completions = checker.completions(forPartialWordRange: nsRange, in: stem, language: lang) {
                for completion in completions.prefix(3) {
                    alternatives.append(prefix + Self.matchCasing(of: completion, to: stem))
                }
            }
            if alternatives.count >= 4 { break }
        }

        // Also include spelling guesses across both FR & EN for typos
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
                for guess in guesses.prefix(3) {
                    alternatives.append(prefix + Self.matchCasing(of: guess, to: stem))
                }
            }
            if alternatives.count >= 7 { break }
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
        preferFrenchFastCorrections: Bool,
        lexiconReplacements: [String: String],
        knownWords: [String: String],
        vocabularyStore: KeyboardVocabularyStore,
        ignoredWords: Set<String>
    ) -> String? {
        let lower = word.lowercased()
        let cacheKey = "\(word)|\(languages.first ?? "")|\(preferFrenchFastCorrections)|\(ignoredWords.contains(lower))|\(vocabularyStore.isKnownWord(word))"
        if let hit = cache[cacheKey] {
            return hit.autoCorrection
        }
        return findAutoCorrection(
            for: word,
            languages: languages,
            preferFrenchFastCorrections: preferFrenchFastCorrections,
            lexiconReplacements: lexiconReplacements,
            knownWords: knownWords,
            vocabularyStore: vocabularyStore,
            ignoredWords: ignoredWords,
            checker: getChecker()
        )
    }

    private func findAutoCorrection(
        for word: String,
        languages: [String],
        preferFrenchFastCorrections: Bool,
        lexiconReplacements: [String: String],
        knownWords: [String: String],
        vocabularyStore: KeyboardVocabularyStore,
        ignoredWords: Set<String>,
        checker: UITextChecker
    ) -> String? {
        guard word.count >= 2 else { return nil }
        let lower = word.lowercased()
        if ignoredWords.contains(lower) { return nil }

        // 1. User's native iPhone Text Replacements ("Remplacement de texte")
        if let shortcutExpansion = lexiconReplacements[lower] {
            return shortcutExpansion
        }

        // 2. Respect user's iPhone Contacts / TalkFlow dictionary / daily learned vocabulary
        if knownWords[lower] != nil || vocabularyStore.isKnownWord(word) { return nil }

        if word == word.uppercased() && word.count >= 2 { return nil }
        if word.contains(where: \.isNumber) { return nil }

        // 3. Unambiguous French contractions & unaccented words (ca -> ça, cest -> c'est, jai -> j'ai, meme -> même...)
        if preferFrenchFastCorrections, let fast = KeyboardLayoutEngine.frenchFastCorrection(for: word) {
            return fast
        }

        if isWordValidInAnyLanguage(word, languages: languages, checker: checker) {
            return nil
        }

        if let (prefix, stem) = KeyboardLayoutEngine.splitFrenchElision(word) {
            if knownWords[stem.lowercased()] != nil || isWordValidInAnyLanguage(stem, languages: languages, checker: checker) {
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
        if UITextChecker.hasLearnedWord(word) {
            return true
        }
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

    /// Ranks Apple `UITextChecker` guesses across both FR & EN dictionaries using Damerau-Levenshtein
    /// edit distance (diacritic/apostrophe-aware), so English typos on AZERTY (e.g. "tomorow" -> "tomorrow")
    /// beat unrelated French guesses while preserving primary-language preference on exact ties.
    private func bestGuess(for word: String, languages: [String], checker: UITextChecker) -> String? {
        let nsRange = NSRange(location: 0, length: word.utf16.count)
        var bestCandidate: String?
        var bestScore = Int.max

        for (langIndex, lang) in languages.enumerated() {
            let misspelled = checker.rangeOfMisspelledWord(
                in: word,
                range: nsRange,
                startingAt: 0,
                wrap: false,
                language: lang
            )
            guard misspelled.location != NSNotFound,
                  let guesses = checker.guesses(forWordRange: misspelled, in: word, language: lang) else {
                continue
            }
            // Small +1 tie-breaker for secondary languages so primary language wins exact ties
            let langPenalty = langIndex == 0 ? 0 : 1
            for (rankIndex, guess) in guesses.prefix(4).enumerated() {
                let dist = KeyboardLayoutEngine.correctionDistanceScore(typed: word, candidate: guess)
                // Prefer top Apple-ranked guesses slightly when edit distance is equal
                let totalScore = dist * 4 + langPenalty + (rankIndex == 0 ? 0 : 1)
                if totalScore < bestScore {
                    bestScore = totalScore
                    bestCandidate = guess
                }
            }
        }
        return bestCandidate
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
    private let secretStore = KeychainSecretStore(service: "com.youssef.talkflow.keyboard.cache")
    private let spellChecker = SpellCheckerEngine()
    private let vocabularyStore = KeyboardVocabularyStore()
    private let impactGenerator = UIImpactFeedbackGenerator(style: .light)
    private let selectionGenerator = UISelectionFeedbackGenerator()
    private var lastTrackpadHapticTime: CFTimeInterval = 0

    // Lazily allocated ONLY during active dictation & torn down immediately after to stay way below Jetsam limit
    private var webAudioCapture: WebAudioCapture?
    private var capturedPCM = Data()
    private var usingWebAudioCapture = false
    private var cachedConfig: SharedKeyboardTranscriptionConfig?
    private var hasRemoteFlowSession = false
    private static let maxKeyboardRecordingSeconds = 180 // 3 min (~5.7 MB PCM, safe under Jetsam & 10 MB API cap)

    // Native iPhone UILexicon (Contacts + Text Replacements) + TalkFlow personal dictionary + learned words
    private var lexiconReplacements: [String: String] = [:]
    private var knownVocabulary: [String: String] = [:]
    private var lastLexiconLoadTime: CFTimeInterval = 0
    private var learnedWordsList: [String] = []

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
    private var cachedAutoCorrectCheck: (word: String, corrected: String?)?
    private var lastAutoCorrection: (original: String, corrected: String, suffix: String)?
    private var ignoredWords = Set<String>()

    private static let showKeysStorageKey = "talkflow.keyboard.showLetterKeys.v1"
    private static let cachedConfigStorageKey = "talkflow.keyboard.cachedConfig.v1"
    private static let learnedWordsStorageKey = "talkflow.keyboard.learnedWords.v1"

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

        // 2. Pure UIKit 120 Hz Edge-to-Edge Multi-Touch Voronoi Grid (zero dead zones in outer margins or gaps!)
        gridView.translatesAutoresizingMaskIntoConstraints = false
        gridView.contentInsets = UIEdgeInsets(top: 10, left: 6.5, bottom: 4, right: 6.5)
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
        gridView.onTrackpadStart = { [weak self] in self?.handleTrackpadStart() }
        gridView.onTrackpadMove = { [weak self] delta in self?.handleTrackpadMove(delta) }
        gridView.onTrackpadEnd = { [weak self] in self?.handleTrackpadEnd() }
        view.addSubview(gridView)

        let heightConstraint = view.heightAnchor.constraint(equalToConstant: 273)
        heightConstraint.priority = .defaultHigh

        NSLayoutConstraint.activate([
            heightConstraint,

            topBarView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6.5),
            topBarView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6.5),
            topBarView.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            topBarView.heightAnchor.constraint(equalToConstant: 44),

            gridView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            gridView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            gridView.topAnchor.constraint(equalTo: topBarView.bottomAnchor),
            gridView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        loadPersistedLearnedWords()
        loadSupplementaryLexiconIfNeeded()
        syncAutoCapitalization()
        syncViewsState()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadSharedPreferences()
        cachedCheckerLanguages = resolveCheckerLanguages()
        loadSupplementaryLexiconIfNeeded()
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
        vocabularyStore.flush()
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

    private func loadPersistedLearnedWords() {
        guard let saved = UserDefaults.standard.stringArray(forKey: Self.learnedWordsStorageKey) else { return }
        learnedWordsList = saved
        for word in saved {
            let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            knownVocabulary[trimmed.lowercased()] = trimmed
            ignoredWords.insert(trimmed.lowercased())
        }
    }

    private func rememberUserWord(_ word: String) {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return }
        let lower = trimmed.lowercased()
        ignoredWords.insert(lower)
        // Don't permanently suppress explicit iOS Text Replacement shortcuts across sessions
        guard lexiconReplacements[lower] == nil else { return }
        knownVocabulary[lower] = trimmed
        vocabularyStore.protectExplicitWord(trimmed)
        UITextChecker.learnWord(trimmed)

        learnedWordsList.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
        learnedWordsList.append(trimmed)
        if learnedWordsList.count > 500 {
            learnedWordsList.removeFirst(learnedWordsList.count - 500)
        }
        UserDefaults.standard.set(learnedWordsList, forKey: Self.learnedWordsStorageKey)
        spellChecker.releaseMemory()
    }

    private func loadSupplementaryLexiconIfNeeded() {
        let now = CACurrentMediaTime()
        guard lastLexiconLoadTime == 0 || (now - lastLexiconLoadTime) >= 60.0 else { return }
        lastLexiconLoadTime = now
        Task { @MainActor [weak self] in
            guard let self else { return }
            let lexicon = await self.requestSupplementaryLexicon()
            var refreshedReplacements: [String: String] = [:]
            for entry in lexicon.entries {
                let input = entry.userInput.trimmingCharacters(in: .whitespacesAndNewlines)
                let doc = entry.documentText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !input.isEmpty else { continue }
                if !doc.isEmpty && input.caseInsensitiveCompare(doc) != .orderedSame {
                    refreshedReplacements[input.lowercased()] = doc
                } else {
                    self.knownVocabulary[input.lowercased()] = doc.isEmpty ? input : doc
                }
            }
            self.lexiconReplacements = refreshedReplacements
            self.spellChecker.releaseMemory()
        }
    }

    private func loadCachedTranscriptionConfig() {
        if let appGroupConfig = bridge.readKeyboardConfig(), appGroupConfig.isUsable {
            cachedConfig = appGroupConfig
            persistLocalConfig(appGroupConfig)
            mergeCustomDictionary(appGroupConfig.customDictionary)
        } else if let raw = try? secretStore.readSecret(for: Self.cachedConfigStorageKey),
                  let data = raw.data(using: .utf8),
                  let local = try? JSONDecoder().decode(SharedKeyboardTranscriptionConfig.self, from: data),
                  local.isUsable {
            cachedConfig = local
            mergeCustomDictionary(local.customDictionary)
        } else if let legacyData = UserDefaults.standard.data(forKey: Self.cachedConfigStorageKey),
                  let local = try? JSONDecoder().decode(SharedKeyboardTranscriptionConfig.self, from: legacyData),
                  local.isUsable {
            // Migrate legacy UserDefaults cache into Keychain and scrub plaintext copy
            cachedConfig = local
            persistLocalConfig(local)
            UserDefaults.standard.removeObject(forKey: Self.cachedConfigStorageKey)
            mergeCustomDictionary(local.customDictionary)
        }
    }

    private func persistLocalConfig(_ config: SharedKeyboardTranscriptionConfig) {
        if let data = try? JSONEncoder().encode(config),
           let json = String(data: data, encoding: .utf8) {
            try? secretStore.saveSecret(json, for: Self.cachedConfigStorageKey)
        }
        mergeCustomDictionary(config.customDictionary)
    }

    private func mergeCustomDictionary(_ words: [String]) {
        for word in words {
            let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                knownVocabulary[trimmed.lowercased()] = trimmed
            }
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
                if self.usingWebAudioCapture && self.recordingSeconds >= Self.maxKeyboardRecordingSeconds {
                    self.stopInPlaceDictation()
                    break
                }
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

            // Check raw token first so Apple Text Replacements with symbols (e.g. "@@", ";;", "r/") work too
            if let rawToken = KeyboardLayoutEngine.currentRawTokenBeforeCursor(contextBeforeInput: context),
               let shortcutExpansion = self.lexiconReplacements[rawToken.lowercased()],
               !ignored.contains(rawToken.lowercased()) {
                let bar = KeyboardLayoutEngine.buildSuggestionBar(
                    typedWord: rawToken,
                    autoCorrection: shortcutExpansion,
                    alternatives: [],
                    ignoredWords: ignored
                )
                self.cachedAutoCorrectCheck = (word: rawToken, corrected: shortcutExpansion)
                self.topBarView.setSuggestions(bar)
                return
            }

            guard let currentWord = KeyboardLayoutEngine.currentWordBeforeCursor(
                contextBeforeInput: context
            ), currentWord.count >= 2 else {
                self.cachedAutoCorrectCheck = nil
                self.topBarView.setSuggestions([])
                return
            }

            let result = self.spellChecker.computeSuggestionBar(
                for: currentWord,
                languages: languages,
                preferFrenchFastCorrections: self.layoutMode == .azerty,
                lexiconReplacements: self.lexiconReplacements,
                knownWords: self.knownVocabulary,
                vocabularyStore: self.vocabularyStore,
                ignoredWords: ignored
            )
            self.cachedAutoCorrectCheck = (word: currentWord, corrected: result.autoCorrection)
            self.topBarView.setSuggestions(result.bar)
        }
    }

    @discardableResult
    private func applyAutoCorrectionIfNeeded(suffix: String, context: String? = nil) -> Bool {
        let resolvedContext = context ?? textDocumentProxy.documentContextBeforeInput

        // Priority 0: Apple Text Replacement shortcut on raw token (handles "@@", ";;", etc.)
        if let rawToken = KeyboardLayoutEngine.currentRawTokenBeforeCursor(contextBeforeInput: resolvedContext),
           let shortcutExpansion = lexiconReplacements[rawToken.lowercased()],
           !ignoredWords.contains(rawToken.lowercased()) {
            for _ in 0..<rawToken.count {
                textDocumentProxy.deleteBackward()
            }
            textDocumentProxy.insertText(shortcutExpansion)
            cachedAutoCorrectCheck = nil
            lastAutoCorrection = (original: rawToken, corrected: shortcutExpansion, suffix: suffix)
            return true
        }

        guard let currentWord = KeyboardLayoutEngine.currentWordBeforeCursor(
            contextBeforeInput: resolvedContext
        ) else {
            lastAutoCorrection = nil
            return false
        }

        let corrected: String?
        if let cached = cachedAutoCorrectCheck, cached.word == currentWord {
            corrected = cached.corrected
        } else {
            corrected = spellChecker.findAutoCorrection(
                for: currentWord,
                languages: cachedCheckerLanguages,
                preferFrenchFastCorrections: layoutMode == .azerty,
                lexiconReplacements: lexiconReplacements,
                knownWords: knownVocabulary,
                vocabularyStore: vocabularyStore,
                ignoredWords: ignoredWords
            )
        }

        guard let finalCorrection = corrected else {
            // Learn words the user types naturally every day (protects after 2 uses & boosts completions)
            if vocabularyStore.recordTypedWord(currentWord) {
                UITextChecker.learnWord(currentWord)
            }
            lastAutoCorrection = nil
            return false
        }

        for _ in 0..<currentWord.count {
            textDocumentProxy.deleteBackward()
        }
        textDocumentProxy.insertText(finalCorrection)
        vocabularyStore.recordTypedWord(finalCorrection)
        cachedAutoCorrectCheck = nil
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
            rememberUserWord(suggestion.replacementText)
            textDocumentProxy.insertText(" ")
        } else {
            let context = textDocumentProxy.documentContextBeforeInput
            let tokenToReplace: String?
            if let raw = KeyboardLayoutEngine.currentRawTokenBeforeCursor(contextBeforeInput: context),
               lexiconReplacements[raw.lowercased()] != nil {
                tokenToReplace = raw
            } else {
                tokenToReplace = KeyboardLayoutEngine.currentWordBeforeCursor(contextBeforeInput: context)
            }
            if let tokenToReplace {
                for _ in 0..<tokenToReplace.count {
                    textDocumentProxy.deleteBackward()
                }
            }
            textDocumentProxy.insertText(suggestion.replacementText + " ")
            vocabularyStore.recordTypedWord(suggestion.replacementText)
        }

        cachedAutoCorrectCheck = nil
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

        let context = textDocumentProxy.documentContextBeforeInput
        if isDoubleTap && KeyboardLayoutEngine.shouldInsertPeriodOnDoubleSpace(contextBeforeInput: context) {
            lastAutoCorrection = nil
            textDocumentProxy.deleteBackward()
            textDocumentProxy.insertText(". ")
            if shift != .capsLock && shift != .once {
                shift = .once
                gridView.setShift(.once)
            }
        } else {
            _ = applyAutoCorrectionIfNeeded(suffix: " ", context: context)
            textDocumentProxy.insertText(" ")
            if shift != .capsLock {
                let endsSentence = context?.last.map { $0 == "." || $0 == "!" || $0 == "?" } ?? false
                if endsSentence && shift != .once {
                    shift = .once
                    gridView.setShift(.once)
                }
            }
        }

        if page != .letters {
            page = .letters
            gridView.setPage(.letters)
        }
        cachedAutoCorrectCheck = nil
        topBarView.setSuggestions([])
        triggerKeyHaptic(strong: false)
    }

    // MARK: - Spacebar Trackpad Cursor Scrubbing

    private func handleTrackpadStart() {
        lastLocalEditTime = CACurrentMediaTime()
        if !activeAccents.isEmpty {
            setActiveAccents([])
        }
        suggestionTask?.cancel()
        topBarView.setSuggestions([])
        cachedAutoCorrectCheck = nil
        lastAutoCorrection = nil
        if hapticsEnabled {
            selectionGenerator.prepare()
            triggerKeyHaptic(strong: true)
        }
    }

    private func handleTrackpadMove(_ delta: Int) {
        guard delta != 0 else { return }
        lastLocalEditTime = CACurrentMediaTime()
        textDocumentProxy.adjustTextPosition(byCharacterOffset: delta)
        if hapticsEnabled {
            let now = CACurrentMediaTime()
            if now - lastTrackpadHapticTime >= 0.045 {
                lastTrackpadHapticTime = now
                selectionGenerator.selectionChanged()
                selectionGenerator.prepare()
            }
        }
    }

    private func handleTrackpadEnd() {
        syncAutoCapitalization()
        scheduleSuggestionUpdate(delayMs: 60)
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
            rememberUserWord(pendingRevert.original)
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
        cachedAutoCorrectCheck = nil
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
        cachedAutoCorrectCheck = nil
        syncAutoCapitalization()
        if hapticsEnabled {
            let generator = UINotificationFeedbackGenerator()
            generator.notificationOccurred(.success)
        }
    }

    private func triggerKeyHaptic(strong: Bool) {
        guard hapticsEnabled else { return }
        impactGenerator.impactOccurred(intensity: strong ? 0.72 : 0.58)
        Task { @MainActor [weak self] in
            self?.impactGenerator.prepare()
        }
    }
}
