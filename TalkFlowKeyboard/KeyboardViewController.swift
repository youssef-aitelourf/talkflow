import AVFoundation
import TalkFlowCore
import UIKit

/// `@MainActor` `UITextChecker` adapter for `BilingualCorrectionEngine` with lazy init and memory-pressure release.
@MainActor
private final class UITextCheckerBacking: SpellCheckerBacking {
    private var tc: UITextChecker?
    private var frenchLanguages: [String] = []
    private var englishLanguages: [String] = []

    init() {
        refreshAvailableLanguages()
    }

    func refreshAvailableLanguages() {
        let available = Set(UITextChecker.availableLanguages)
        frenchLanguages = ["fr_FR", "fr"].filter { available.contains($0) }
        englishLanguages = ["en_US", "en_GB", "en"].filter { available.contains($0) }
        if frenchLanguages.isEmpty, let fallback = UITextChecker.availableLanguages.first(where: { $0.hasPrefix("fr") }) {
            frenchLanguages = [fallback]
        }
        if englishLanguages.isEmpty, let fallback = UITextChecker.availableLanguages.first(where: { $0.hasPrefix("en") }) {
            englishLanguages = [fallback]
        }
    }

    private func getChecker() -> UITextChecker {
        if let tc { return tc }
        let created = UITextChecker()
        tc = created
        return created
    }

    func releaseMemory() {
        tc = nil
    }

    private func codes(for language: BilingualLanguage) -> [String] {
        switch language {
        case .french: return frenchLanguages
        case .english: return englishLanguages
        }
    }

    func isValidWord(_ word: String, language: BilingualLanguage) -> Bool {
        let langCodes = codes(for: language)
        guard !langCodes.isEmpty else { return false }
        let checker = getChecker()
        let nsRange = NSRange(location: 0, length: word.utf16.count)
        for code in langCodes {
            let misspelled = checker.rangeOfMisspelledWord(
                in: word,
                range: nsRange,
                startingAt: 0,
                wrap: false,
                language: code
            )
            if misspelled.location == NSNotFound {
                return true
            }
        }
        return false
    }

    func guesses(for word: String, language: BilingualLanguage) -> [String] {
        let langCodes = codes(for: language)
        guard !langCodes.isEmpty else { return [] }
        let checker = getChecker()
        let nsRange = NSRange(location: 0, length: word.utf16.count)
        var results: [String] = []
        for code in langCodes {
            let misspelled = checker.rangeOfMisspelledWord(
                in: word,
                range: nsRange,
                startingAt: 0,
                wrap: false,
                language: code
            )
            if misspelled.location != NSNotFound,
               let found = checker.guesses(forWordRange: misspelled, in: word, language: code) {
                results.append(contentsOf: found.prefix(6))
                break
            }
        }
        return results
    }

    func completions(for prefix: String, language: BilingualLanguage) -> [String] {
        let langCodes = codes(for: language)
        guard !langCodes.isEmpty else { return [] }
        let checker = getChecker()
        let nsRange = NSRange(location: 0, length: prefix.utf16.count)
        for code in langCodes {
            if let found = checker.completions(forPartialWordRange: nsRange, in: prefix, language: code),
               !found.isEmpty {
                return Array(found.prefix(6))
            }
        }
        return []
    }

    func hasLearnedWord(_ word: String) -> Bool {
        UITextChecker.hasLearnedWord(word)
    }
}

/// Process-scoped dictation state shared across `KeyboardViewController` lifecycles so
/// iPhone screen rotation (which briefly calls `viewWillDisappear` or recreates the controller)
/// NEVER interrupts an active voice recording or drops in-flight transcription results.
@MainActor
private final class KeyboardDictationSession {
    static let shared = KeyboardDictationSession()

    var webAudioCapture: WebAudioCapture?
    var capturedPCM = Data()
    var usingWebAudioCapture = false
    var dictationMode: KeyboardDictationMode = .idle
    var recordingSeconds: Int = 0
    var speechMonitor: SpeechActivityMonitor?
    var activeConfig: SharedKeyboardTranscriptionConfig?
    var activeStyle: DictationStyle = .natural
    var disappearGraceTask: Task<Void, Never>?
    var activeTranscriptionTask: Task<Void, Never>?
    weak var activeController: KeyboardViewController?
    var isVisible: Bool = false

    private init() {}
}

/// 100% Pure UIKit Keyboard Extension (ZERO SwiftUI runtime in the extension process!):
/// - Cuts dirty RAM by ~22–25 MB so lazy `WKWebView` + `getUserMedia` stays safely under iOS's
///   keyboard Jetsam limit (eliminating crashes / forced fallback to another keyboard!).
/// - Direct UIKit multi-touch Voronoi grid (`NativeKeyboardGridView`) for true 120 Hz Apple typing.
/// - Zero-switch in-keyboard voice dictation with immediate mic + Dynamic Island shutoff on Stop.
final class KeyboardViewController: UIInputViewController {
    private let contentContainerView = UIView()
    private let oneHandedGutterView = UIView()
    private let oneHandedExpandButton = UIButton(type: .system)
    private let oneHandedFlipButton = UIButton(type: .system)
    private var contentLeadingConstraint: NSLayoutConstraint?
    private var contentTrailingConstraint: NSLayoutConstraint?
    private var contentWidthConstraint: NSLayoutConstraint?
    private var gutterLeadingConstraint: NSLayoutConstraint?
    private var gutterTrailingConstraint: NSLayoutConstraint?

    private let topBarView = NativeKeyboardTopBarView()
    private let gridView = NativeKeyboardGridView()
    private var voicePadView: NativeVoicePadView?
    private var numberPadView: NativeNumberPadView?

    private let bridge = SharedTranscriptionBridge()
    private let pendingAudioStore = PendingAudioStore()
    private lazy var flowClient = FlowSessionClient(authToken: bridge.loadOrCreateFlowBridgeToken())
    private let transcriptionClient = TranscriptionClient()
    private let secretStore = KeychainSecretStore(service: "com.youssef.talkflow.keyboard.cache")
    private let textCheckerBacking = UITextCheckerBacking()
    private let correctionEngine = BilingualCorrectionEngine()
    private let vocabularyStore = KeyboardVocabularyStore()
    private let impactGenerators: [KeyboardHapticWeight: UIImpactFeedbackGenerator] = [
        .light: UIImpactFeedbackGenerator(style: .light),
        .medium: UIImpactFeedbackGenerator(style: .medium),
        .heavy: UIImpactFeedbackGenerator(style: .heavy),
    ]
    private var impactGenerator: UIImpactFeedbackGenerator {
        impactGenerators[KeyboardHapticFeedback(sliderValue: hapticsIntensity).weight]!
    }
    private let selectionGenerator = UISelectionFeedbackGenerator()
    private var lastTrackpadHapticTime: CFTimeInterval = 0

    // Process-scoped dictation session survives screen rotation without cutting the mic
    private var dictationSession: KeyboardDictationSession { KeyboardDictationSession.shared }
    private var cachedConfig: SharedKeyboardTranscriptionConfig?
    private var hasRemoteFlowSession = false
    private var remoteTranscribingPollTask: Task<Void, Never>?
    private var remoteRecordingPollTask: Task<Void, Never>?
    private var isPairingInProgress = false
    private static let maxKeyboardRecordingSeconds = 240 // 4 min (~7.6 MB PCM, safely under 10 MB inline API cap)
    private static let pendingAudioMaxAgeSeconds: TimeInterval = 86_400 // 24 h

    // Native iPhone UILexicon (Contacts + Text Replacements) + TalkFlow personal dictionary + learned words
    private var lexiconReplacements: [String: String] = [:]
    private var knownVocabulary: [String: String] = [:]
    private var lexiconContactNames: [String] = []
    private var userProfile: UserProfileInfo = UserProfileInfo()
    private var lastLexiconLoadTime: CFTimeInterval = 0
    private var learnedWordsList: [String] = []

    // Keyboard state
    private var layoutMode: KeyboardLayoutMode = .azerty
    private var page: KeyboardPage = .letters
    private var shift: ShiftState = .once
    private var selectedStyle: DictationStyle = .natural
    private var showLetterKeys: Bool = true
    private var isPrivateMode: Bool = false
    private var oneHandedMode: KeyboardOneHandedMode = .full
    private var frenchSpaceBeforePunctuation: Bool = false
    private var dictationMode: KeyboardDictationMode = .idle
    private var recordingSeconds: Int = 0
    private var activeAccents: [String] = []
    private var availableText: String?

    // Typing, traits & auto-correction state
    private let timings = KeyboardTimings.default
    private var fieldTraits: KeyboardFieldTraits = .standard
    private var lastAppliedInputProfile: KeyboardInputProfile = .standard
    private var isReturnKeyEnabled: Bool = true
    private var lastSmartInsertedSuggestionSpace: Bool = false
    private var heightConstraint: NSLayoutConstraint?
    private var contextSyncTracker = ContextSyncTracker()
    private var hasManualShiftOverride = false
    private var hasTypedInCurrentPresentation = false
    private var lastSelectionContextBeforeInput: String?
    private var lastAppliedResetTimestamp: TimeInterval = 0
    private var lastSpaceTapDate: Date = .distantPast
    private var lastShiftTapDate: Date = .distantPast
    private var backspaceRepeatTask: Task<Void, Never>?
    private var recordingTimerTask: Task<Void, Never>?
    private var suggestionTask: Task<Void, Never>?
    private var statusTask: Task<Void, Never>?
    private var hapticsEnabled: Bool = true
    private var hapticsIntensity: Double = TranscriptionSettings.defaultKeyboardHapticsIntensity
    private var cachedAutoCorrectCheck: (word: String, corrected: String?, replaceCount: Int?)?
    private var lastAutoCorrection: (original: String, corrected: String, suffix: String)?
    private var currentWordTouchPoints: [KeyboardTouchPoint?] = []
    private var ignoredWords = Set<String>()

    private static let fixedKeyboardHeight: CGFloat = 273
    private static let showKeysStorageKey = "talkflow.keyboard.showLetterKeys.v1"
    private static let cachedConfigStorageKey = "talkflow.keyboard.cachedConfig.v1"
    private static let learnedWordsStorageKey = "talkflow.keyboard.learnedWords.v1"

    override func viewDidLoad() {
        super.viewDidLoad()

        view.isMultipleTouchEnabled = true
        reloadSharedPreferences()
        textCheckerBacking.refreshAvailableLanguages()

        // 0. One-handed content container + passive side gutter (K6.8: freed 15% gutter never steals letter touches)
        contentContainerView.translatesAutoresizingMaskIntoConstraints = false
        contentContainerView.backgroundColor = .clear
        contentContainerView.isMultipleTouchEnabled = true
        view.addSubview(contentContainerView)

        setupOneHandedGutter()

        // 1. Pure UIKit 44 pt Top Bar
        topBarView.translatesAutoresizingMaskIntoConstraints = false
        topBarView.onToggleTypingMode = { [weak self] in self?.toggleTypingMode() }
        topBarView.onSelectStyle = { [weak self] style in self?.selectStyleFromKeyboard(style) }
        topBarView.onMicTap = { [weak self] in self?.startInPlaceDictation() }
        topBarView.onStopDictation = { [weak self] in self?.stopInPlaceDictation() }
        topBarView.onCancelDictation = { [weak self] in self?.cancelInPlaceDictation() }
        topBarView.onSuggestionTap = { [weak self] suggestion in self?.applySuggestion(suggestion) }
        topBarView.onAccentReplaceTap = { [weak self] accent in self?.handleAccentReplaceTap(accent) }
        topBarView.onCloseAccents = { [weak self] in self?.setActiveAccents([]) }
        topBarView.onInsertAvailableText = { [weak self] text in self?.insertDictatedText(text) }
        topBarView.onRetryPendingAudio = { [weak self] in self?.retryLatestPendingAudio() }
        topBarView.onCycleOneHandedMode = { [weak self] in self?.cycleOneHandedMode() }
        topBarView.onTogglePrivateMode = { [weak self] in self?.togglePrivateMode() }
        contentContainerView.addSubview(topBarView)

        // 2. Pure UIKit 120 Hz Edge-to-Edge Multi-Touch Voronoi Grid (zero dead zones in outer margins or gaps!)
        gridView.translatesAutoresizingMaskIntoConstraints = false
        gridView.timings = timings
        gridView.contentInsets = UIEdgeInsets(top: 10, left: 6.5, bottom: 4, right: 6.5)
        gridView.onCharacterTap = { [weak self] char in self?.handleCharacterTap(char, touchPoint: nil) }
        gridView.onCharacterTapWithPoint = { [weak self] char, point in self?.handleCharacterTap(char, touchPoint: point) }
        gridView.onInsertString = { [weak self] text in self?.handleLiteralStringInsert(text) }
        gridView.onAccentReplace = { [weak self] accent in self?.handleAccentReplaceTap(accent) }
        gridView.onShiftTap = { [weak self] in self?.handleShiftTap() }
        gridView.onShiftChordEnd = { [weak self] in self?.handleShiftChordEnd() }
        gridView.onSpaceTap = { [weak self] in self?.handleSpaceTap() }
        gridView.onBackspaceTap = { [weak self] in self?.handleBackspace() }
        gridView.onBackspaceHoldStart = { [weak self] in self?.startBackspaceRepeat() }
        gridView.onBackspaceHoldEnd = { [weak self] in self?.stopBackspaceRepeat() }
        gridView.onReturnTap = { [weak self] in self?.handleReturnTap() }
        gridView.onNextKeyboard = { [weak self] in self?.advanceToNextInputMode() }
        gridView.onGlobeLongPress = { [weak self] sender, event in self?.handleInputModeList(from: sender, with: event) }
        gridView.onPageChange = { [weak self] next in self?.page = next }
        gridView.onTrackpadStart = { [weak self] in self?.handleTrackpadStart() }
        gridView.onTrackpadMove = { [weak self] delta in self?.handleTrackpadMove(delta) }
        gridView.onTrackpadEnd = { [weak self] in self?.handleTrackpadEnd() }
        contentContainerView.addSubview(gridView)

        let hc = view.heightAnchor.constraint(equalToConstant: Self.fixedKeyboardHeight)
        hc.priority = UILayoutPriority(999)
        self.heightConstraint = hc

        let lead = contentContainerView.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        let trail = contentContainerView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        let widthC = contentContainerView.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.85)
        self.contentLeadingConstraint = lead
        self.contentTrailingConstraint = trail
        self.contentWidthConstraint = widthC

        NSLayoutConstraint.activate([
            hc,
            contentContainerView.topAnchor.constraint(equalTo: view.topAnchor),
            contentContainerView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            lead,
            trail,

            topBarView.leadingAnchor.constraint(equalTo: contentContainerView.leadingAnchor, constant: 6.5),
            topBarView.trailingAnchor.constraint(equalTo: contentContainerView.trailingAnchor, constant: -6.5),
            topBarView.topAnchor.constraint(equalTo: contentContainerView.topAnchor, constant: 8),
            topBarView.heightAnchor.constraint(equalToConstant: 44),

            gridView.leadingAnchor.constraint(equalTo: contentContainerView.leadingAnchor),
            gridView.trailingAnchor.constraint(equalTo: contentContainerView.trailingAnchor),
            gridView.topAnchor.constraint(equalTo: topBarView.bottomAnchor),
            gridView.bottomAnchor.constraint(equalTo: contentContainerView.bottomAnchor),
        ])
        applyOneHandedLayout()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleHostWillEnterForeground),
            name: .NSExtensionHostWillEnterForeground,
            object: nil
        )

        loadPersistedLearnedWords()
        loadSupplementaryLexiconIfNeeded()
        refreshFieldTraitsAndSync(forceAutoCapReset: true)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        dictationSession.disappearGraceTask?.cancel()
        dictationSession.disappearGraceTask = nil
        dictationSession.activeController = self
        dictationSession.isVisible = true

        reassertKeyboardHeight()
        reloadSharedPreferences()
        textCheckerBacking.refreshAvailableLanguages()
        syncUnlearnedWordsFromHostApp()
        loadSupplementaryLexiconIfNeeded()
        impactGenerator.prepare()

        // Restore live dictation / in-flight transcribing state seamlessly after screen rotation!
        dictationMode = dictationSession.dictationMode
        recordingSeconds = dictationSession.recordingSeconds
        if dictationSession.usingWebAudioCapture, let liveCapture = dictationSession.webAudioCapture {
            liveCapture.reattach(to: view)
            bindWebAudioCaptureCallbacks(liveCapture)
            if dictationMode == .recording {
                startRecordingTimer()
            }
        }

        contextSyncTracker.reset()
        hasManualShiftOverride = false
        hasTypedInCurrentPresentation = false
        lastSelectionContextBeforeInput = textDocumentProxy.documentContextBeforeInput
        refreshFieldTraitsAndSync(forceAutoCapReset: true)

        if hasFullAccess {
            userProfile = bridge.readUserProfile()
            loadCachedTranscriptionConfig()
            refreshPendingAudioRetryBanner()
            probeHostConfigAndSession()
        }

        refreshAvailableText(autoInsertIfFreshFromAppGroup: true)
        scheduleSuggestionUpdate(delayMs: 50)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // K5: Re-assert fixed height after initial presentation (works around iOS 27 height/17pt strip bugs)
        reassertKeyboardHeight()
        // Resync late-arriving host field traits & auto-cap before the user begins typing
        if !hasTypedInCurrentPresentation && !hasManualShiftOverride {
            refreshFieldTraitsAndSync(forceAutoCapReset: true)
        }
        if hasFullAccess && cachedConfig == nil {
            probeHostConfigAndSession()
        }
        attemptOneTapPairingIfNeeded()
    }

    @objc private func handleHostWillEnterForeground() {
        reassertKeyboardHeight()
        if hasFullAccess {
            userProfile = bridge.readUserProfile()
        }
        hapticsEnabled = bridge.readKeyboardHapticsEnabled() ?? true
        hapticsIntensity = bridge.readKeyboardHapticsIntensity()
            ?? TranscriptionSettings.defaultKeyboardHapticsIntensity
        refreshFieldTraitsAndSync(forceAutoCapReset: false)
    }

    private func reassertKeyboardHeight() {
        if let hc = heightConstraint {
            hc.constant = Self.fixedKeyboardHeight
            hc.priority = UILayoutPriority(999)
            if !hc.isActive {
                hc.isActive = true
            }
        } else {
            let hc = view.heightAnchor.constraint(equalToConstant: Self.fixedKeyboardHeight)
            hc.priority = UILayoutPriority(999)
            hc.isActive = true
            heightConstraint = hc
        }
        view.setNeedsLayout()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        vocabularyStore.flush()
        if dictationSession.activeController === self {
            dictationSession.activeController = nil
            dictationSession.isVisible = false
        }
        stopBackspaceRepeat()
        stopRecordingTimer()
        remoteTranscribingPollTask?.cancel()
        remoteTranscribingPollTask = nil
        suggestionTask?.cancel()
        statusTask?.cancel()

        // Grace period (1.2 s) so iPhone screen rotation (viewWillDisappear -> viewWillAppear)
        // keeps recording seamlessly without cutting the mic!
        if dictationSession.usingWebAudioCapture && dictationSession.dictationMode == .recording {
            let bridge = self.bridge
            let pendingStore = self.pendingAudioStore
            let client = self.transcriptionClient
            dictationSession.disappearGraceTask?.cancel()
            dictationSession.disappearGraceTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1200))
                guard !Task.isCancelled else { return }
                let session = KeyboardDictationSession.shared
                guard !session.isVisible, session.usingWebAudioCapture else { return }
                let pcm = session.capturedPCM
                let hadSpeech = session.speechMonitor?.hasDetectedSpeech ?? false
                let elapsed = max(1, session.recordingSeconds)
                let config = session.activeConfig
                let style = session.activeStyle

                session.capturedPCM.removeAll(keepingCapacity: false)
                session.usingWebAudioCapture = false
                session.speechMonitor = nil
                session.webAudioCapture?.tearDown()
                session.webAudioCapture = nil

                if hadSpeech, pcm.count >= 3200, let config, config.isUsable {
                    let wavData = WAVEncoder.encodePCM16Mono(pcmData: pcm, sampleRate: 16_000)
                    Self.runCrashProofSessionTranscription(
                        wavData: wavData,
                        durationSeconds: TimeInterval(elapsed),
                        config: config,
                        style: style,
                        bridge: bridge,
                        pendingStore: pendingStore,
                        client: client
                    )
                } else {
                    session.dictationMode = .idle
                    session.recordingSeconds = 0
                }
            }
        }
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        textCheckerBacking.releaseMemory()
        correctionEngine.clearCache()
        if !dictationSession.usingWebAudioCapture {
            tearDownWebAudioCapture()
        }
    }

    override func selectionDidChange(_ textInput: (any UITextInput)?) {
        super.selectionDidChange(textInput)
        let actualContext = textDocumentProxy.documentContextBeforeInput
        let contextMoved = actualContext != lastSelectionContextBeforeInput
        lastSelectionContextBeforeInput = actualContext
        // K4: Always resync auto-cap, field traits, hit-target bias, and suggestions when cursor moves,
        // while respecting a manual Shift tap if the cursor hasn't actually moved.
        contextSyncTracker.reset()
        if contextMoved {
            hasManualShiftOverride = false
        }
        currentWordTouchPoints.removeAll(keepingCapacity: true)
        lastAutoCorrection = nil
        cachedAutoCorrectCheck = nil
        refreshFieldTraitsAndSync(forceAutoCapReset: true, respectManualOverride: !contextMoved)
        scheduleSuggestionUpdate(delayMs: 35)
        attemptOneTapPairingIfNeeded()
    }

    override func textWillChange(_ textInput: (any UITextInput)?) {
        super.textWillChange(textInput)
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        // K4: Compare actual host context against our queued expected local edits (bridging IPC lag)
        let actualContext = textDocumentProxy.documentContextBeforeInput
        if contextSyncTracker.consumeIfExpectedEcho(actualContextBeforeInput: actualContext) {
            lastSelectionContextBeforeInput = actualContext
            refreshReturnKeyEnabledStateOnly()
            return
        }
        let contextChanged = actualContext != lastSelectionContextBeforeInput
        lastSelectionContextBeforeInput = actualContext
        if contextChanged {
            hasManualShiftOverride = false
        }
        currentWordTouchPoints.removeAll(keepingCapacity: true)
        lastAutoCorrection = nil
        cachedAutoCorrectCheck = nil
        refreshFieldTraitsAndSync(forceAutoCapReset: true, respectManualOverride: !contextChanged)
        scheduleSuggestionUpdate(delayMs: 40)
        attemptOneTapPairingIfNeeded()
    }

    private func refreshFieldTraitsAndSync(forceAutoCapReset: Bool, respectManualOverride: Bool = true) {
        let nextTraits = currentFieldTraits()
        let profileChanged = nextTraits.inputProfile != lastAppliedInputProfile
        fieldTraits = nextTraits
        lastAppliedInputProfile = nextTraits.inputProfile

        // K6.1: `.numbersAndPunctuation` opens directly on page 123 (user can still switch back to ABC)
        if profileChanged {
            hasManualShiftOverride = false
            if nextTraits.fieldContext.startsOnNumbersPage {
                page = .numbers
            } else if page != .letters && !nextTraits.inputProfile.isNumericPad {
                page = .letters
            }
        }

        isReturnKeyEnabled = !fieldTraits.enablesReturnKeyAutomatically || textDocumentProxy.hasText
        applyForcedAppearance(fieldTraits.appearance)
        syncAutoCapitalization(
            allowDeactivate: forceAutoCapReset,
            respectManualOverride: respectManualOverride
        )
        updateHitTargetBias()
        syncViewsState()
    }

    private func refreshReturnKeyEnabledStateOnly() {
        let nextEnabled = !fieldTraits.enablesReturnKeyAutomatically || textDocumentProxy.hasText
        if nextEnabled != isReturnKeyEnabled {
            isReturnKeyEnabled = nextEnabled
            syncViewsState()
        }
    }

    private func applyForcedAppearance(_ appearance: KeyboardColorAppearance) {
        let style: UIUserInterfaceStyle = switch appearance {
        case .dark: .dark
        case .light: .light
        case .default: .unspecified
        }
        if view.overrideUserInterfaceStyle != style {
            view.overrideUserInterfaceStyle = style
        }
        if topBarView.overrideUserInterfaceStyle != style {
            topBarView.overrideUserInterfaceStyle = style
        }
    }

    private func updateHitTargetBias(contextOverride: String? = nil) {
        let ctx = contextOverride ?? textDocumentProxy.documentContextBeforeInput
        gridView.updateHitTargetContext(
            previousCharacter: ctx?.last,
            languageProbabilities: correctionEngine.languageModel.currentProbabilities
        )
    }

    private func syncViewsState() {
        topBarView.setSelectedStyle(selectedStyle)
        topBarView.setOneHandedMode(oneHandedMode)
        topBarView.setPrivateMode(isPrivateMode)
        topBarView.setTypingMode(showLetterKeys: showLetterKeys, hasFullAccess: hasFullAccess)
        topBarView.setMode(dictationMode, recordingSeconds: recordingSeconds)

        let isNumPad = fieldTraits.inputProfile.isNumericPad && showLetterKeys
        let isGrid = showLetterKeys && !isNumPad

        gridView.isHidden = !isGrid
        gridView.updateConfiguration(
            layoutMode: layoutMode,
            page: page,
            shift: shift,
            needsInputModeSwitchKey: needsInputModeSwitchKey,
            inputProfile: fieldTraits.inputProfile,
            returnKeyStyle: fieldTraits.returnKeyStyle,
            isReturnKeyEnabled: isReturnKeyEnabled,
            appearance: fieldTraits.appearance
        )

        if isNumPad {
            let pad = ensureNumberPadView()
            pad.isHidden = false
            pad.update(
                profile: fieldTraits.inputProfile,
                needsGlobe: needsInputModeSwitchKey,
                appearance: fieldTraits.appearance
            )
            topBarView.setSuggestions([])
            contentContainerView.bringSubviewToFront(pad)
        } else {
            numberPadView?.isHidden = true
        }

        if !showLetterKeys {
            let pad = ensureVoicePadView()
            pad.isHidden = false
            pad.update(mode: dictationMode, needsGlobe: needsInputModeSwitchKey, hasFullAccess: hasFullAccess)
        } else {
            voicePadView?.isHidden = true
            if isGrid {
                contentContainerView.bringSubviewToFront(gridView)
            }
        }
        applyOneHandedLayout()
    }

    private func ensureNumberPadView() -> NativeNumberPadView {
        if let existing = numberPadView { return existing }
        let pad = NativeNumberPadView()
        pad.translatesAutoresizingMaskIntoConstraints = false
        pad.timings = timings
        pad.onDigitTap = { [weak self] digit in self?.handleLiteralStringInsert(digit) }
        pad.onBackspaceTap = { [weak self] in self?.handleBackspace() }
        pad.onBackspaceHoldStart = { [weak self] in self?.startBackspaceRepeat() }
        pad.onBackspaceHoldEnd = { [weak self] in self?.stopBackspaceRepeat() }
        pad.onNextKeyboard = { [weak self] in self?.advanceToNextInputMode() }
        pad.onGlobeLongPress = { [weak self] sender, event in self?.handleInputModeList(from: sender, with: event) }
        contentContainerView.addSubview(pad)
        NSLayoutConstraint.activate([
            pad.leadingAnchor.constraint(equalTo: contentContainerView.leadingAnchor),
            pad.trailingAnchor.constraint(equalTo: contentContainerView.trailingAnchor),
            pad.topAnchor.constraint(equalTo: topBarView.bottomAnchor),
            pad.bottomAnchor.constraint(equalTo: contentContainerView.bottomAnchor),
        ])
        numberPadView = pad
        return pad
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
        contentContainerView.addSubview(pad)
        NSLayoutConstraint.activate([
            pad.leadingAnchor.constraint(equalTo: contentContainerView.leadingAnchor, constant: 6.5),
            pad.trailingAnchor.constraint(equalTo: contentContainerView.trailingAnchor, constant: -6.5),
            pad.topAnchor.constraint(equalTo: topBarView.bottomAnchor, constant: 10),
            pad.heightAnchor.constraint(equalToConstant: NativeKeyboardGridView.gridHeight),
        ])
        voicePadView = pad
        return pad
    }

    // MARK: - K6.8 One-Handed Mode & K6.6 Clipboard

    private func setupOneHandedGutter() {
        oneHandedGutterView.translatesAutoresizingMaskIntoConstraints = false
        oneHandedGutterView.backgroundColor = .clear
        oneHandedGutterView.isHidden = true
        view.addSubview(oneHandedGutterView)

        oneHandedExpandButton.translatesAutoresizingMaskIntoConstraints = false
        oneHandedExpandButton.accessibilityLabel = "Revenir au clavier plein écran"
        oneHandedExpandButton.accessibilityIdentifier = "oneHandedExpandButton"
        oneHandedExpandButton.addTarget(self, action: #selector(handleOneHandedExpandTap), for: .touchUpInside)

        oneHandedFlipButton.translatesAutoresizingMaskIntoConstraints = false
        oneHandedFlipButton.setImage(
            UIImage(systemName: "arrow.left.arrow.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)),
            for: .normal
        )
        oneHandedFlipButton.tintColor = .secondaryLabel
        oneHandedFlipButton.accessibilityLabel = "Inverser le côté une main"
        oneHandedFlipButton.addTarget(self, action: #selector(handleOneHandedFlipTap), for: .touchUpInside)

        oneHandedGutterView.addSubview(oneHandedExpandButton)
        oneHandedGutterView.addSubview(oneHandedFlipButton)

        let gLead = oneHandedGutterView.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        let gTrail = oneHandedGutterView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        self.gutterLeadingConstraint = gLead
        self.gutterTrailingConstraint = gTrail

        NSLayoutConstraint.activate([
            oneHandedGutterView.topAnchor.constraint(equalTo: view.topAnchor, constant: 52),
            oneHandedGutterView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -4),
            oneHandedGutterView.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.15),

            oneHandedExpandButton.centerXAnchor.constraint(equalTo: oneHandedGutterView.centerXAnchor),
            oneHandedExpandButton.centerYAnchor.constraint(equalTo: oneHandedGutterView.centerYAnchor, constant: -24),
            oneHandedExpandButton.widthAnchor.constraint(equalToConstant: 40),
            oneHandedExpandButton.heightAnchor.constraint(equalToConstant: 40),

            oneHandedFlipButton.centerXAnchor.constraint(equalTo: oneHandedGutterView.centerXAnchor),
            oneHandedFlipButton.centerYAnchor.constraint(equalTo: oneHandedGutterView.centerYAnchor, constant: 24),
            oneHandedFlipButton.widthAnchor.constraint(equalToConstant: 40),
            oneHandedFlipButton.heightAnchor.constraint(equalToConstant: 40),
        ])
    }

    private func applyOneHandedLayout() {
        switch oneHandedMode {
        case .full:
            contentWidthConstraint?.isActive = false
            contentLeadingConstraint?.isActive = true
            contentTrailingConstraint?.isActive = true
            gutterLeadingConstraint?.isActive = false
            gutterTrailingConstraint?.isActive = false
            oneHandedGutterView.isHidden = true
        case .left:
            contentTrailingConstraint?.isActive = false
            contentLeadingConstraint?.isActive = true
            contentWidthConstraint?.isActive = true
            gutterLeadingConstraint?.isActive = false
            gutterTrailingConstraint?.isActive = true
            oneHandedGutterView.isHidden = false
            oneHandedExpandButton.setImage(
                UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)),
                for: .normal
            )
            oneHandedExpandButton.tintColor = .label
        case .right:
            contentLeadingConstraint?.isActive = false
            contentTrailingConstraint?.isActive = true
            contentWidthConstraint?.isActive = true
            gutterTrailingConstraint?.isActive = false
            gutterLeadingConstraint?.isActive = true
            oneHandedGutterView.isHidden = false
            oneHandedExpandButton.setImage(
                UIImage(systemName: "chevron.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)),
                for: .normal
            )
            oneHandedExpandButton.tintColor = .label
        }
        view.setNeedsLayout()
    }

    private func cycleOneHandedMode() {
        switch oneHandedMode {
        case .full: oneHandedMode = .right
        case .right: oneHandedMode = .left
        case .left: oneHandedMode = .full
        }
        bridge.saveOneHandedMode(oneHandedMode)
        syncViewsState()
        triggerKeyHaptic(strong: false)
    }

    @objc private func handleOneHandedExpandTap() {
        oneHandedMode = .full
        bridge.saveOneHandedMode(.full)
        syncViewsState()
        triggerKeyHaptic(strong: false)
    }

    @objc private func handleOneHandedFlipTap() {
        oneHandedMode = (oneHandedMode == .left) ? .right : .left
        bridge.saveOneHandedMode(oneHandedMode)
        syncViewsState()
        triggerKeyHaptic(strong: false)
    }

    private func togglePrivateMode() {
        isPrivateMode.toggle()
        topBarView.setPrivateMode(isPrivateMode)
        triggerKeyHaptic(strong: false)
        flashStatus(isPrivateMode ? "Mode privé actif (apprentissage en pause)" : "Mode privé désactivé")
    }

    private var isLearningAllowed: Bool {
        !isPrivateMode && !fieldTraits.shouldSuppressLearning
    }

    private func setDictationMode(_ mode: KeyboardDictationMode) {
        dictationMode = mode
        dictationSession.dictationMode = mode
        if mode == .idle {
            recordingSeconds = 0
            dictationSession.recordingSeconds = 0
        }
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
        } else if let localStyleRaw = UserDefaults.standard.string(forKey: "talkflow.keyboard.style"),
                  let localStyle = DictationStyle(rawValue: localStyleRaw) {
            selectedStyle = localStyle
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
        if let savedIntensity = bridge.readKeyboardHapticsIntensity() {
            hapticsIntensity = savedIntensity
        } else {
            hapticsIntensity = TranscriptionSettings.defaultKeyboardHapticsIntensity
        }
        frenchSpaceBeforePunctuation = bridge.readFrenchSpaceBeforePunctuation()
        oneHandedMode = bridge.readOneHandedMode()
        if UserDefaults.standard.object(forKey: Self.showKeysStorageKey) != nil {
            showLetterKeys = UserDefaults.standard.bool(forKey: Self.showKeysStorageKey)
        } else {
            showLetterKeys = true
        }
    }

    private func selectStyleFromKeyboard(_ style: DictationStyle) {
        selectedStyle = style
        bridge.savePreferredStyle(style)
        UserDefaults.standard.set(style.rawValue, forKey: "talkflow.keyboard.style")
        triggerKeyHaptic(strong: false)
        flashStatus("Ton : \(style.displayName)")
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

    private func syncUnlearnedWordsFromHostApp() {
        vocabularyStore.reload()
        let resetTimestamp = vocabularyStore.lastResetTimestamp
        let didFullReset = resetTimestamp > 0 && resetTimestamp > lastAppliedResetTimestamp
        if didFullReset {
            lastAppliedResetTimestamp = resetTimestamp
            for word in learnedWordsList {
                UITextChecker.unlearnWord(word)
            }
            knownVocabulary.removeAll()
            ignoredWords.removeAll()
            learnedWordsList.removeAll()
            UserDefaults.standard.removeObject(forKey: Self.learnedWordsStorageKey)
        }

        let unlearned = vocabularyStore.drainPendingUnlearnWords()
        if !unlearned.isEmpty {
            for word in unlearned {
                UITextChecker.unlearnWord(word)
                let lower = word.lowercased()
                knownVocabulary.removeValue(forKey: lower)
                ignoredWords.remove(lower)
                learnedWordsList.removeAll { $0.caseInsensitiveCompare(word) == .orderedSame }
            }
            UserDefaults.standard.set(learnedWordsList, forKey: Self.learnedWordsStorageKey)
        }
        if didFullReset || !unlearned.isEmpty {
            correctionEngine.clearCache()
        }
    }

    private func rememberUserWord(_ word: String) {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return }
        let lower = trimmed.lowercased()
        // Always stop auto-correcting this word for the rest of the current typing session
        ignoredWords.insert(lower)
        // Don't permanently learn in Private Mode, search/URL/no-autocorrect fields, or if blocked by filter
        guard isLearningAllowed else { return }
        guard lexiconReplacements[lower] == nil else { return }
        guard VocabularyLearningFilter.isEligibleForLearning(trimmed, explicit: true) else { return }
        // An unaccented copy of a common French word ("probleme") is kept for this session only:
        // learning it for good would silence accent restoration forever after one Backspace.
        guard correctionEngine.accentRestorationCandidate(for: trimmed) == nil else { return }

        knownVocabulary[lower] = trimmed
        let probs = correctionEngine.languageModel.currentProbabilities
        let inferredLang: BilingualLanguage? = probs.french >= 0.60 ? .french : (probs.english >= 0.60 ? .english : nil)
        if vocabularyStore.protectExplicitWord(trimmed, language: inferredLang) {
            UITextChecker.learnWord(trimmed)
            learnedWordsList.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
            learnedWordsList.append(trimmed)
            if learnedWordsList.count > 500 {
                learnedWordsList.removeFirst(learnedWordsList.count - 500)
            }
            UserDefaults.standard.set(learnedWordsList, forKey: Self.learnedWordsStorageKey)
        }
        correctionEngine.clearCache()
    }

    private func loadSupplementaryLexiconIfNeeded() {
        let now = CACurrentMediaTime()
        guard lastLexiconLoadTime == 0 || (now - lastLexiconLoadTime) >= 60.0 else { return }
        lastLexiconLoadTime = now
        Task { @MainActor [weak self] in
            guard let self else { return }
            let lexicon = await self.requestSupplementaryLexicon()
            var refreshedReplacements: [String: String] = [:]
            var contacts: [String] = []
            for entry in lexicon.entries {
                let input = entry.userInput.trimmingCharacters(in: .whitespacesAndNewlines)
                let doc = entry.documentText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !input.isEmpty else { continue }
                if !doc.isEmpty && input.caseInsensitiveCompare(doc) != .orderedSame {
                    refreshedReplacements[input.lowercased()] = doc
                } else {
                    let display = doc.isEmpty ? input : doc
                    self.knownVocabulary[input.lowercased()] = display
                    if display.first?.isUppercase == true && display.count >= 2 {
                        contacts.append(display)
                    }
                }
            }
            self.lexiconReplacements = refreshedReplacements
            self.lexiconContactNames = contacts
            self.correctionEngine.clearCache()
        }
    }

    /// TalkFlow is accounts-only: any config that is not a TalkFlow server session is ignored.
    private static func isAcceptableConfig(_ config: SharedKeyboardTranscriptionConfig) -> Bool {
        config.isUsable && config.provider == .talkflowServer
    }

    /// Drops the keyboard's own Keychain copy of the session (logout, 401, or host has no session).
    private func purgeCachedTranscriptionConfig() {
        cachedConfig = nil
        dictationSession.activeConfig = nil
        try? secretStore.deleteSecret(for: Self.cachedConfigStorageKey)
        UserDefaults.standard.removeObject(forKey: Self.cachedConfigStorageKey)
    }

    /// Same as `purgeCachedTranscriptionConfig()`, callable from the process-scoped transcription task.
    @MainActor
    private static func purgeKeyboardSessionCache() {
        if let controller = KeyboardDictationSession.shared.activeController {
            controller.purgeCachedTranscriptionConfig()
        } else {
            KeyboardDictationSession.shared.activeConfig = nil
            try? KeychainSecretStore(service: "com.youssef.talkflow.keyboard.cache").deleteSecret(for: cachedConfigStorageKey)
        }
    }

    private func loadCachedTranscriptionConfig() {
        if let appGroupConfig = bridge.readKeyboardConfig(), Self.isAcceptableConfig(appGroupConfig) {
            cachedConfig = appGroupConfig
            persistLocalConfig(appGroupConfig)
            mergeCustomDictionary(appGroupConfig.customDictionary)
        } else if let raw = try? secretStore.readSecret(for: Self.cachedConfigStorageKey),
                  let data = raw.data(using: .utf8),
                  let local = try? JSONDecoder().decode(SharedKeyboardTranscriptionConfig.self, from: data),
                  Self.isAcceptableConfig(local) {
            cachedConfig = local
            mergeCustomDictionary(local.customDictionary)
        } else if let legacyData = UserDefaults.standard.data(forKey: Self.cachedConfigStorageKey),
                  let local = try? JSONDecoder().decode(SharedKeyboardTranscriptionConfig.self, from: legacyData),
                  Self.isAcceptableConfig(local) {
            // Migrate legacy UserDefaults cache into Keychain and scrub plaintext copy
            cachedConfig = local
            persistLocalConfig(local)
            UserDefaults.standard.removeObject(forKey: Self.cachedConfigStorageKey)
            mergeCustomDictionary(local.customDictionary)
        } else {
            // Nothing acceptable anywhere (e.g. a legacy API-key config): make sure no stale copy survives.
            purgeCachedTranscriptionConfig()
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

    private func attemptOneTapPairingIfNeeded() {
        guard !bridge.isAppGroupAvailable, hasFullAccess, !isPairingInProgress else { return }
        guard let before = textDocumentProxy.documentContextBeforeInput,
              before.hasSuffix("TFPAIR:")
        else { return }
        isPairingInProgress = true
        let token = SharedTranscriptionBridge.generateRandomBridgeToken()
        bridge.savePairedBridgeToken(token)
        flowClient = FlowSessionClient(authToken: token)
        recordExpectedLocalEdit(contextBefore: before, inserted: token)
        textDocumentProxy.insertText(token)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self else { return }
            self.isPairingInProgress = false
            self.probeHostConfigAndSession()
        }
    }

    private func probeHostConfigAndSession() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            async let fetchedConfigResult = self.flowClient.fetchConfigResult(timeout: 0.5)
            async let healthCheck = self.flowClient.checkHealth(timeout: 0.5)

            let configResult = await fetchedConfigResult
            let health = await healthCheck
            switch configResult {
            case .config(let fresh):
                if Self.isAcceptableConfig(fresh) {
                    let wasDisconnected = self.cachedConfig == nil || self.cachedConfig?.apiKey != fresh.apiKey
                    self.cachedConfig = fresh
                    self.persistLocalConfig(fresh)
                    self.refreshPendingAudioRetryBanner()
                    if wasDisconnected && self.dictationMode == .idle {
                        self.flashStatus("✓ Clavier connecté")
                    }
                }
            case .noSession:
                // Host app explicitly returned 404 (no TalkFlow session): purge keyboard cache.
                self.purgeCachedTranscriptionConfig()
                self.refreshPendingAudioRetryBanner()
            case .unauthorized, .unreachable:
                // Never purge Keychain cache on simple timeout/network error or unauthenticated loopback.
                break
            }
            if let health, health.active {
                self.hasRemoteFlowSession = true
                if !self.dictationSession.usingWebAudioCapture {
                    let mapped: KeyboardDictationMode = switch health.status {
                    case .idle: .idle
                    case .recording: .recording
                    case .transcribing: .transcribing
                    }
                    self.recordingSeconds = health.elapsedSeconds
                    self.dictationSession.recordingSeconds = health.elapsedSeconds
                    self.setDictationMode(mapped)
                    if mapped == .recording {
                        self.startRecordingTimer()
                    } else if mapped == .transcribing,
                              KeyboardDictationSession.shared.activeTranscriptionTask == nil {
                        self.startRemoteTranscribingPoll()
                    }
                }
            } else {
                self.hasRemoteFlowSession = false
            }
        }
    }

    private func refreshPendingAudioRetryBanner() {
        guard !bridge.isAppGroupAvailable else {
            topBarView.setPendingRetryTitle(nil)
            return
        }
        let validRecords = pendingAudioStore.purgeExpired(maxAgeSeconds: Self.pendingAudioMaxAgeSeconds)
        if !validRecords.isEmpty, let config = cachedConfig, Self.isAcceptableConfig(config) {
            topBarView.setPendingRetryTitle("Réessayer la dictée")
        } else {
            topBarView.setPendingRetryTitle(nil)
        }
    }

    private func retryLatestPendingAudio() {
        guard dictationMode == .idle,
              hasFullAccess,
              !bridge.isAppGroupAvailable,
              let config = cachedConfig,
              Self.isAcceptableConfig(config)
        else { return }
        let validRecords = pendingAudioStore.purgeExpired(maxAgeSeconds: Self.pendingAudioMaxAgeSeconds)
        guard let pending = validRecords.first,
              let wavData = pendingAudioStore.readAudioData(for: pending.id)
        else {
            topBarView.setPendingRetryTitle(nil)
            return
        }
        statusTask?.cancel()
        topBarView.setStatusMessage(nil)
        topBarView.setPendingRetryTitle(nil)
        triggerKeyHaptic(strong: true)
        Self.runCrashProofSessionTranscription(
            wavData: wavData,
            durationSeconds: pending.durationSeconds,
            config: config,
            style: pending.style,
            bridge: bridge,
            pendingStore: pendingAudioStore,
            client: transcriptionClient,
            existingPendingID: pending.id
        )
    }

    // MARK: - Zero-Switch In-Keyboard Dictation (Lazy WebAudioCapture + 5s Auto-Stop + Rotation Continuity)

    private func ensureWebAudioCapture() -> WebAudioCapture {
        if let existing = dictationSession.webAudioCapture {
            existing.attachIfNeeded(to: view)
            bindWebAudioCaptureCallbacks(existing)
            return existing
        }
        let capture = WebAudioCapture()
        bindWebAudioCaptureCallbacks(capture)
        capture.attachIfNeeded(to: view)
        dictationSession.webAudioCapture = capture
        return capture
    }

    private func bindWebAudioCaptureCallbacks(_ capture: WebAudioCapture) {
        capture.onStarted = { [weak self] in
            guard let self, self.dictationSession.usingWebAudioCapture else { return }
            let now = CACurrentMediaTime()
            self.dictationSession.speechMonitor = SpeechActivityMonitor(startedAt: now)
            self.recordingSeconds = 0
            self.dictationSession.recordingSeconds = 0
            self.setDictationMode(.recording)
            self.startRecordingTimer()
        }
        capture.onAudioChunk = { [weak self] pcmChunk in
            guard let self, self.dictationSession.usingWebAudioCapture else { return }
            self.dictationSession.capturedPCM.append(pcmChunk)

            let rms = SpeechActivityMonitor.computePCM16RMS(pcmChunk)
            let db = 20.0 * log10(max(rms, 1e-5))
            let normalizedPower = max(0.0, min(1.0, (db + 50.0) / 46.0))
            self.topBarView.pushAudioLevel(normalizedPower)
            self.voicePadView?.pushAudioLevel(normalizedPower)

            let now = CACurrentMediaTime()
            if self.dictationSession.speechMonitor == nil {
                self.dictationSession.speechMonitor = SpeechActivityMonitor(startedAt: now)
            }
            if let decision = self.dictationSession.speechMonitor?.ingest(level: rms, now: now) {
                self.handleSilenceDecision(decision)
            }
        }
        capture.onInterrupted = { [weak self] _ in
            guard let self, self.dictationSession.usingWebAudioCapture else { return }
            self.stopRecordingTimer()
            let pcm = self.dictationSession.capturedPCM
            let hadSpeech = self.dictationSession.speechMonitor?.hasDetectedSpeech ?? false
            let elapsed = max(1, self.recordingSeconds)
            self.dictationSession.capturedPCM.removeAll(keepingCapacity: false)
            self.tearDownWebAudioCapture()
            if hadSpeech && pcm.count >= 3200 {
                self.transcribeCapturedPCM(pcm, durationSeconds: TimeInterval(elapsed))
            } else {
                self.setDictationMode(.idle)
            }
        }
        capture.onFailed = { [weak self] reason in
            guard let self else { return }
            self.stopRecordingTimer()
            self.dictationSession.capturedPCM.removeAll(keepingCapacity: false)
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
    }

    private func handleSilenceDecision(_ decision: SpeechActivityMonitor.Decision) {
        guard dictationSession.usingWebAudioCapture, dictationMode == .recording else { return }
        switch decision {
        case .continueRecording:
            break
        case .autoStopWithSpeech:
            stopInPlaceDictation()
        case .autoCancelNoSpeech:
            cancelInPlaceDictation(statusMessage: "Aucune voix détectée")
        }
    }

    private func tearDownWebAudioCapture() {
        dictationSession.disappearGraceTask?.cancel()
        dictationSession.disappearGraceTask = nil
        dictationSession.usingWebAudioCapture = false
        dictationSession.speechMonitor = nil
        dictationSession.webAudioCapture?.tearDown()
        dictationSession.webAudioCapture = nil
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
        if let config = cachedConfig, Self.isAcceptableConfig(config) {
            guard AVAudioApplication.shared.recordPermission == .granted else {
                flashStatus("Ouvre TalkFlow pour autoriser le micro")
                return
            }
            // Release spellchecker memory before starting WebKit capture to stay far below Jetsam cap
            textCheckerBacking.releaseMemory()
            correctionEngine.clearCache()
            dictationSession.capturedPCM.removeAll(keepingCapacity: true)
            dictationSession.usingWebAudioCapture = true
            dictationSession.activeConfig = config
            dictationSession.activeStyle = selectedStyle
            dictationSession.speechMonitor = SpeechActivityMonitor(startedAt: CACurrentMediaTime())
            recordingSeconds = 0
            dictationSession.recordingSeconds = 0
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
            flashStatus("Ouvre TalkFlow pour te connecter")
        }
    }

    private func stopInPlaceDictation() {
        guard dictationMode == .recording else { return }
        let elapsed = max(1, recordingSeconds)
        stopRecordingTimer()
        triggerKeyHaptic(strong: true)

        if dictationSession.usingWebAudioCapture {
            let pcm = dictationSession.capturedPCM
            dictationSession.capturedPCM.removeAll(keepingCapacity: false)
            // Immediately stop WebKit mic tracks & free WKWebView -> Dynamic Island disappears & AirPods music resumes!
            tearDownWebAudioCapture()
            guard SpeechActivityMonitor.containsSpeech(inPCM16: pcm) else {
                setDictationMode(.idle)
                flashStatus("Aucune voix détectée")
                return
            }
            transcribeCapturedPCM(pcm, durationSeconds: TimeInterval(elapsed))
            return
        }

        setDictationMode(.transcribing)
        fetchRemoteStopResultFromHost()
    }

    private func cancelInPlaceDictation(statusMessage: String? = nil) {
        stopRecordingTimer()
        setDictationMode(.idle)
        triggerKeyHaptic(strong: false)

        if dictationSession.usingWebAudioCapture {
            dictationSession.capturedPCM.removeAll(keepingCapacity: false)
            tearDownWebAudioCapture()
            if let statusMessage {
                flashStatus(statusMessage)
            }
            return
        }

        Task { [flowClient] in
            _ = await flowClient.cancelRecording()
        }
        if let statusMessage {
            flashStatus(statusMessage)
        }
    }

    private func transcribeCapturedPCM(_ pcm: Data, durationSeconds: TimeInterval) {
        guard pcm.count >= 1600 else {
            setDictationMode(.idle)
            flashStatus("Audio trop court")
            return
        }
        guard let config = dictationSession.activeConfig ?? cachedConfig, Self.isAcceptableConfig(config) else {
            setDictationMode(.idle)
            flashStatus("Connecte-toi dans l'app TalkFlow")
            return
        }

        setDictationMode(.transcribing)
        let wavData = WAVEncoder.encodePCM16Mono(pcmData: pcm, sampleRate: 16_000)
        Self.runCrashProofSessionTranscription(
            wavData: wavData,
            durationSeconds: durationSeconds,
            config: config,
            style: dictationSession.activeStyle,
            bridge: bridge,
            pendingStore: pendingAudioStore,
            client: transcriptionClient
        )
    }

    /// Process-scoped, rotation-proof and crash-proof transcription pipeline:
    /// 1. Write-ahead saves the encoded WAV to shared App Group `PendingAudioStore` BEFORE calling the API
    ///    so even an iOS Jetsam kill or app switch during a 2m50+ inference NEVER loses the recording.
    /// 2. Runs inside `KeyboardDictationSession.shared` (not tied to a single `KeyboardViewController` instance),
    ///    so rotating the iPhone mid-inference seamlessly delivers the result to the newly recreated controller!
    /// 3. Deletes the pending backup on success and persists the transcript atomically to the shared History queue.
    private static func isTalkFlowLoginRequired(_ error: Error) -> Bool {
        if case TranscriptionError.sessionExpired(.talkflowServer) = error {
            return true
        }
        if case TranscriptionError.missingAPIKey(.talkflowServer) = error {
            return true
        }
        if case TranscriptionError.invalidAPIKey(.talkflowServer) = error {
            return true
        }
        return false
    }

    @MainActor
    private static func runCrashProofSessionTranscription(
        wavData: Data,
        durationSeconds: TimeInterval,
        config: SharedKeyboardTranscriptionConfig,
        style: DictationStyle,
        bridge: SharedTranscriptionBridge,
        pendingStore: PendingAudioStore,
        client: TranscriptionClient,
        existingPendingID: UUID? = nil
    ) {
        let session = KeyboardDictationSession.shared
        session.dictationMode = .transcribing
        session.activeController?.setDictationMode(.transcribing)

        // Write-ahead persistence BEFORE network upload: guarantees recovery in TalkFlow History (or keyboard) if killed mid-flight
        let writeAheadRecord: PendingAudioRecord?
        if let existingPendingID,
           let existing = pendingStore.load().first(where: { $0.id == existingPendingID }) {
            writeAheadRecord = existing
        } else {
            writeAheadRecord = pendingStore.save(
                audioData: wavData,
                durationSeconds: durationSeconds,
                style: style,
                audioFormat: "wav",
                lastError: "Transcription interrompue, appuie sur Réessayer",
                sourceWasKeyboard: true
            )
        }
        let effectivePrompt = config.effectiveSystemPrompt(for: style)

        session.activeTranscriptionTask = Task { @MainActor in
            defer {
                KeyboardDictationSession.shared.activeTranscriptionTask = nil
            }
            do {
                let output = try await client.transcribeDetailed(
                    audioData: wavData,
                    audioFormat: "wav",
                    provider: config.provider,
                    model: config.model,
                    apiKey: config.apiKey,
                    systemPrompt: effectivePrompt,
                    baseURL: config.resolvedServerBaseURL,
                    style: style,
                    device: "keyboard",
                    durationSeconds: durationSeconds
                )
                let text = output.text

                // Transcription succeeded -> remove the write-ahead backup WAV
                if let savedID = writeAheadRecord?.id {
                    pendingStore.delete(id: savedID)
                }

                // Always persist atomically into shared History & Bridge so nothing is ever lost
                let record = TranscriptionRecord(
                    id: output.serverRecordID.map(ServerHistoryMapper.uuid(from:)) ?? UUID(),
                    text: text,
                    durationSeconds: durationSeconds,
                    provider: config.provider,
                    model: config.model,
                    style: style,
                    serverID: output.serverRecordID
                )
                bridge.appendKeyboardHistoryRecord(record)
                let payload = SharedDictationPayload(text: text, style: style, sourceWasKeyboard: true)
                bridge.publish(payload)

                let activeSession = KeyboardDictationSession.shared
                activeSession.dictationMode = .idle
                activeSession.recordingSeconds = 0

                if let controller = activeSession.activeController, activeSession.isVisible {
                    controller.setDictationMode(.idle)
                    controller.refreshPendingAudioRetryBanner()
                    controller.insertDictatedText(text, markBridgeID: payload.id)
                }
            } catch {
                // Keep the write-ahead WAV on disk and record the exact failure reason for 1-tap retry
                if let savedID = writeAheadRecord?.id {
                    pendingStore.updateError(id: savedID, message: error.localizedDescription)
                } else {
                    pendingStore.save(
                        audioData: wavData,
                        durationSeconds: durationSeconds,
                        style: style,
                        audioFormat: "wav",
                        lastError: error.localizedDescription,
                        sourceWasKeyboard: true
                    )
                }
                let activeSession = KeyboardDictationSession.shared
                activeSession.dictationMode = .idle
                activeSession.recordingSeconds = 0
                let loginRequired = Self.isTalkFlowLoginRequired(error)
                if loginRequired {
                    Self.purgeKeyboardSessionCache()
                }
                if let controller = activeSession.activeController {
                    controller.setDictationMode(.idle)
                    if loginRequired {
                        controller.topBarView.setPendingRetryTitle(nil)
                        controller.flashStatus("Connecte-toi dans l'app TalkFlow")
                    } else if !bridge.isAppGroupAvailable {
                        controller.statusTask?.cancel()
                        controller.topBarView.setStatusMessage(nil)
                        controller.topBarView.setPendingRetryTitle("Échec réseau — Réessayer")
                    } else {
                        controller.flashStatus("Audio sauvé (Réessayer dans TalkFlow)")
                    }
                }
            }
        }
    }

    private func fetchRemoteStopResultFromHost() {
        stopRecordingTimer()
        setDictationMode(.transcribing)
        let flowClient = self.flowClient
        KeyboardDictationSession.shared.activeTranscriptionTask = Task { @MainActor in
            let resp = await flowClient.stopAndTranscribe()
            let session = KeyboardDictationSession.shared
            session.dictationMode = .idle
            session.recordingSeconds = 0
            session.activeTranscriptionTask = nil
            guard let controller = session.activeController else { return }
            controller.setDictationMode(.idle)
            guard let resp else {
                controller.hasRemoteFlowSession = false
                controller.flashStatus("Session expirée")
                return
            }
            if resp.ok, let text = resp.text, !text.isEmpty {
                let markID = resp.payloadID.flatMap(UUID.init(uuidString:))
                if let markID, controller.bridge.isMarkedInserted(id: markID) {
                    return
                }
                controller.insertDictatedText(text, markBridgeID: markID)
            } else if let error = resp.error, error != "Aucun enregistrement actif" {
                controller.flashStatus(error)
            }
        }
    }

    private func startRemoteRecordingHealthPoll() {
        remoteRecordingPollTask?.cancel()
        remoteRecordingPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled, let self else { return }
                guard self.dictationMode == .recording,
                      !self.dictationSession.usingWebAudioCapture
                else { return }

                guard let health = await self.flowClient.checkHealth(timeout: 0.5) else {
                    continue
                }
                switch health.status {
                case .recording:
                    if health.elapsedSeconds > self.recordingSeconds {
                        self.recordingSeconds = health.elapsedSeconds
                        self.dictationSession.recordingSeconds = health.elapsedSeconds
                        self.topBarView.updateRecordingSeconds(health.elapsedSeconds)
                    }
                case .transcribing, .idle:
                    self.fetchRemoteStopResultFromHost()
                    return
                }
            }
        }
    }

    /// The host app is transcribing a dictation this keyboard instance did not start (or lost track of):
    /// poll `/health` until the host leaves `.transcribing`, so the bar never stays stuck on "Nettoyage…".
    private func startRemoteTranscribingPoll() {
        remoteTranscribingPollTask?.cancel()
        remoteTranscribingPollTask = Task { @MainActor [weak self] in
            for _ in 0..<120 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                guard self.dictationMode == .transcribing,
                      KeyboardDictationSession.shared.activeTranscriptionTask == nil
                else { return }
                let health = await self.flowClient.checkHealth(timeout: 0.5)
                guard let health, health.active, health.status == .transcribing else {
                    if let health, health.status == .idle {
                        self.fetchRemoteStopResultFromHost()
                    } else {
                        self.setDictationMode(.idle)
                        if health == nil {
                            self.hasRemoteFlowSession = false
                        }
                    }
                    return
                }
            }
            self?.setDictationMode(.idle)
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
        if !dictationSession.usingWebAudioCapture {
            startRemoteRecordingHealthPoll()
        }
        recordingTimerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.dictationMode == .recording else { break }
                self.recordingSeconds += 1
                self.dictationSession.recordingSeconds = self.recordingSeconds
                self.topBarView.updateRecordingSeconds(self.recordingSeconds)
                if self.dictationSession.usingWebAudioCapture {
                    if let decision = self.dictationSession.speechMonitor?.evaluate(now: CACurrentMediaTime()),
                       decision != .continueRecording {
                        self.handleSilenceDecision(decision)
                        break
                    }
                    if self.recordingSeconds >= Self.maxKeyboardRecordingSeconds {
                        self.stopInPlaceDictation()
                        break
                    }
                }
            }
        }
    }

    private func stopRecordingTimer() {
        recordingTimerTask?.cancel()
        recordingTimerTask = nil
        remoteRecordingPollTask?.cancel()
        remoteRecordingPollTask = nil
    }

    // MARK: - Debounced Cached Bilingual FR/EN Auto-Correction

    private func currentFieldTraits() -> KeyboardFieldTraits {
        let proxy = textDocumentProxy
        let kbType = proxy.keyboardType ?? .default
        let isNonProse: Bool
        let profile: KeyboardInputProfile
        switch kbType {
        case .emailAddress:
            isNonProse = true
            profile = .email
        case .URL:
            isNonProse = true
            profile = .url
        case .webSearch:
            isNonProse = false
            profile = .webSearch
        case .twitter:
            isNonProse = false
            profile = .twitter
        case .numberPad, .asciiCapableNumberPad:
            isNonProse = true
            profile = .numberPad
        case .decimalPad:
            isNonProse = true
            profile = .decimalPad
        case .phonePad, .namePhonePad:
            isNonProse = true
            profile = .phonePad
        case .numbersAndPunctuation:
            isNonProse = false
            profile = .numbersAndPunctuation
        default:
            isNonProse = false
            profile = .standard
        }

        let rawAutoCap: KeyboardAutoCapitalizationMode = switch proxy.autocapitalizationType ?? .sentences {
        case .none: .none
        case .words: .words
        case .sentences: .sentences
        case .allCharacters: .allCharacters
        @unknown default: .sentences
        }
        // K6.1: Never force auto-capitalization in URL, webSearch, or email fields
        let autoCap: KeyboardAutoCapitalizationMode = (profile == .url || profile == .webSearch || profile == .email)
            ? .none
            : rawAutoCap

        let returnStyle: KeyboardReturnKeyStyle = switch proxy.returnKeyType ?? .default {
        case .default: .default
        case .go: .go
        case .google: .google
        case .join: .join
        case .next: .next
        case .route: .route
        case .search: .search
        case .send: .send
        case .yahoo: .yahoo
        case .done: .done
        case .emergencyCall: .emergencyCall
        case .continue: .continue
        @unknown default: .default
        }

        let appearance: KeyboardColorAppearance = switch proxy.keyboardAppearance ?? .default {
        case .dark: .dark
        case .light: .light
        default: .default
        }

        let contentType = Self.mapContentType(proxy.textContentType)

        return KeyboardFieldTraits(
            autocorrectionDisabled: proxy.autocorrectionType == .no,
            spellCheckingDisabled: proxy.spellCheckingType == .no,
            isSecureTextEntry: proxy.isSecureTextEntry == true,
            isNonProseKeyboardType: isNonProse,
            autocapitalization: autoCap,
            returnKeyStyle: returnStyle,
            enablesReturnKeyAutomatically: proxy.enablesReturnKeyAutomatically == true,
            inputProfile: profile,
            appearance: appearance,
            smartQuotesEnabled: proxy.smartQuotesType != .no,
            smartDashesEnabled: proxy.smartDashesType != .no,
            smartInsertDeleteEnabled: proxy.smartInsertDeleteType != .no,
            textContentType: contentType
        )
    }

    private static func mapContentType(_ type: UITextContentType?) -> KeyboardTextContentType {
        guard let type else { return .none }
        switch type {
        case .name: return .name
        case .givenName: return .givenName
        case .familyName: return .familyName
        case .nickname: return .nickname
        case .emailAddress: return .emailAddress
        case .telephoneNumber: return .telephoneNumber
        case .fullStreetAddress: return .fullStreetAddress
        case .streetAddressLine1: return .streetAddressLine1
        case .streetAddressLine2: return .streetAddressLine2
        case .addressCity: return .addressCity
        case .postalCode: return .postalCode
        case .countryName: return .countryName
        case .addressState: return .addressState
        case .organizationName: return .organizationName
        case .username: return .username
        case .password, .newPassword, .oneTimeCode,
             .creditCardNumber, .creditCardSecurityCode, .creditCardName,
             .creditCardType, .creditCardExpiration, .creditCardExpirationMonth, .creditCardExpirationYear:
            return .sensitive
        default: return .none
        }
    }

    private func recordExpectedLocalEdit(contextBefore: String?, deletedCount: Int = 0, inserted: String = "") {
        var expected = contextBefore ?? ""
        if deletedCount > 0 {
            expected = String(expected.dropLast(min(expected.count, deletedCount)))
        }
        if !inserted.isEmpty {
            expected += inserted
        }
        contextSyncTracker.recordLocalEdit(expectedContextBeforeInput: expected)
        updateHitTargetBias(contextOverride: expected)
    }

    private func scheduleSuggestionUpdate(delayMs: Int = 75) {
        suggestionTask?.cancel()
        let ignored = ignoredWords
        suggestionTask = Task { @MainActor [weak self] in
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
            guard !Task.isCancelled, let self else { return }
            let context = self.textDocumentProxy.documentContextBeforeInput
            let traits = self.currentFieldTraits()
            if traits.shouldSuppressSuggestions {
                self.cachedAutoCorrectCheck = nil
                self.topBarView.setSuggestions([])
                return
            }

            // K6.4: Homemade AutoFill ("Mes infos") + UILexicon contact names on semantic fields or >= 3-char prefix
            let rawToken = KeyboardLayoutEngine.currentRawTokenBeforeCursor(contextBeforeInput: context)
            let currentWord = KeyboardLayoutEngine.currentWordBeforeCursor(contextBeforeInput: context)
            if self.hasFullAccess {
                let autofillPrefix = (traits.textContentType == .emailAddress || traits.textContentType == .username)
                    ? rawToken
                    : (rawToken ?? currentWord)
                let autofillSuggestions = UserProfileAutofillEngine.suggestions(
                    contentType: traits.textContentType,
                    typedPrefix: autofillPrefix,
                    profile: self.userProfile,
                    contactNames: self.lexiconContactNames
                )
                if !autofillSuggestions.isEmpty && (traits.textContentType != .none || currentWord != nil) {
                    self.cachedAutoCorrectCheck = nil
                    self.topBarView.setSuggestions(autofillSuggestions)
                    self.updateHitTargetBias(contextOverride: context)
                    return
                }
            }

            let touchPoints: [KeyboardTouchPoint?]? = {
                guard let currentWord, self.currentWordTouchPoints.count == currentWord.count else {
                    return nil
                }
                return self.currentWordTouchPoints
            }()

            let result = self.correctionEngine.computeSuggestionBar(
                contextBeforeInput: context,
                layoutMode: self.layoutMode,
                fieldTraits: traits,
                lexiconReplacements: self.lexiconReplacements,
                knownWords: self.knownVocabulary,
                vocabularyStore: self.vocabularyStore,
                ignoredWords: ignored,
                touchPoints: touchPoints,
                backing: self.textCheckerBacking
            )

            if let rawToken,
               self.lexiconReplacements[rawToken.lowercased()] != nil {
                self.cachedAutoCorrectCheck = (word: rawToken, corrected: result.autoCorrection, replaceCount: nil)
            } else if let currentWord {
                self.cachedAutoCorrectCheck = (
                    word: currentWord,
                    corrected: result.autoCorrection,
                    replaceCount: result.autoCorrectionReplaceCount
                )
            } else {
                self.cachedAutoCorrectCheck = nil
            }
            self.topBarView.setSuggestions(result.bar)
            self.updateHitTargetBias(contextOverride: context)
        }
    }

    @discardableResult
    private func applyAutoCorrectionIfNeeded(suffix: String, context: String? = nil) -> Bool {
        let resolvedContext = context ?? textDocumentProxy.documentContextBeforeInput
        let traits = currentFieldTraits()
        defer { currentWordTouchPoints.removeAll(keepingCapacity: true) }

        if traits.shouldSuppressAutoCorrection {
            lastAutoCorrection = nil
            return false
        }

        // Priority 0: Apple Text Replacement shortcut on raw token (handles "@@", ";;", etc.)
        if let rawToken = KeyboardLayoutEngine.currentRawTokenBeforeCursor(contextBeforeInput: resolvedContext),
           let shortcutExpansion = lexiconReplacements[rawToken.lowercased()],
           !ignoredWords.contains(rawToken.lowercased()) {
            recordExpectedLocalEdit(
                contextBefore: resolvedContext,
                deletedCount: rawToken.count,
                inserted: shortcutExpansion
            )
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

        let prevWord = LanguageContextModel.previousWord(from: resolvedContext, currentWord: currentWord)
        let touchPoints: [KeyboardTouchPoint?]? = currentWordTouchPoints.count == currentWord.count
            ? currentWordTouchPoints
            : nil

        let corrected: String?
        let replaceCount: Int?
        if let cached = cachedAutoCorrectCheck, cached.word == currentWord {
            corrected = cached.corrected
            replaceCount = cached.replaceCount
        } else if let found = correctionEngine.findAutoCorrection(
            contextBeforeInput: resolvedContext,
            layoutMode: layoutMode,
            fieldTraits: traits,
            lexiconReplacements: lexiconReplacements,
            knownWords: knownVocabulary,
            vocabularyStore: vocabularyStore,
            ignoredWords: ignoredWords,
            touchPoints: touchPoints,
            backing: textCheckerBacking
        ) {
            corrected = found.replacement
            replaceCount = found.replaceCount
        } else {
            corrected = nil
            replaceCount = nil
        }

        let probs = correctionEngine.languageModel.currentProbabilities
        let inferredLang: BilingualLanguage? = probs.french >= 0.60 ? .french : (probs.english >= 0.60 ? .english : nil)

        guard let finalCorrection = corrected else {
            // P6 safe learning: only learn passively after >= 3 uses AND never if near a frequent word / private / blocked
            if isLearningAllowed {
                let isNearFrequent = correctionEngine.isNearFrequentWord(currentWord)
                if vocabularyStore.recordTypedWord(
                    currentWord,
                    language: inferredLang,
                    isNearFrequentWord: isNearFrequent
                ) {
                    UITextChecker.learnWord(currentWord)
                }
                if let prevWord {
                    vocabularyStore.recordBigram(previousWord: prevWord, nextWord: currentWord)
                }
            }
            correctionEngine.recordCommittedContext(
                contextBeforeInput: resolvedContext,
                vocabularyStore: vocabularyStore,
                backing: textCheckerBacking
            )
            lastAutoCorrection = nil
            return false
        }

        let deleteLen = replaceCount ?? currentWord.count
        let originalText: String = {
            if let replaceCount, let resolvedContext, resolvedContext.count >= replaceCount {
                return String(resolvedContext.suffix(replaceCount))
            }
            return currentWord
        }()

        recordExpectedLocalEdit(contextBefore: resolvedContext, deletedCount: deleteLen, inserted: finalCorrection)
        for _ in 0..<deleteLen {
            textDocumentProxy.deleteBackward()
        }
        textDocumentProxy.insertText(finalCorrection)

        if isLearningAllowed {
            vocabularyStore.recordTypedWord(finalCorrection, language: inferredLang, isNearFrequentWord: false)
            if let prevWord, replaceCount == nil {
                vocabularyStore.recordBigram(previousWord: prevWord, nextWord: finalCorrection)
            }
        }
        correctionEngine.recordCommittedContext(
            contextBeforeInput: (resolvedContext.map { String($0.dropLast(min($0.count, deleteLen))) } ?? "") + finalCorrection,
            vocabularyStore: vocabularyStore,
            backing: textCheckerBacking
        )

        cachedAutoCorrectCheck = nil
        lastAutoCorrection = (original: originalText, corrected: finalCorrection, suffix: suffix)
        return true
    }

    private func applySuggestion(_ suggestion: KeyboardSuggestion) {
        let context = textDocumentProxy.documentContextBeforeInput
        let traits = currentFieldTraits()
        fieldTraits = traits
        // Do not append trailing space for structured AutoFill fields (email, phone, postal code, username)
        let appendTrailingSpace = !(suggestion.isAutofill && (
            traits.textContentType == .emailAddress ||
            traits.textContentType == .username ||
            traits.textContentType == .telephoneNumber ||
            traits.textContentType == .postalCode ||
            traits.inputProfile == .email ||
            traits.inputProfile == .url
        ))
        let suffix = appendTrailingSpace ? " " : ""

        if suggestion.isKeepOriginal {
            rememberUserWord(suggestion.replacementText)
            recordExpectedLocalEdit(contextBefore: context, inserted: " ")
            textDocumentProxy.insertText(" ")
            lastSmartInsertedSuggestionSpace = traits.smartInsertDeleteEnabled
        } else if let explicitCount = suggestion.replaceCharacterCount {
            if explicitCount > 0 {
                for _ in 0..<explicitCount {
                    textDocumentProxy.deleteBackward()
                }
            }
            let baseContext = context.map { String($0.dropLast(min($0.count, explicitCount))) }
            let smart = SmartPunctuationEngine.smartInsertText(
                suggestion.replacementText,
                contextBeforeInput: baseContext,
                smartInsertDeleteEnabled: traits.smartInsertDeleteEnabled && explicitCount == 0 && !suggestion.isAutofill,
                appendTrailingSpace: appendTrailingSpace
            )
            let toInsert = smart.textToInsert.isEmpty ? (suggestion.replacementText + suffix) : smart.textToInsert
            recordExpectedLocalEdit(contextBefore: context, deletedCount: explicitCount, inserted: toInsert)
            textDocumentProxy.insertText(toInsert)
            lastSmartInsertedSuggestionSpace = traits.smartInsertDeleteEnabled && smart.addedTrailingSpace

            if isLearningAllowed && !suggestion.isAutofill {
                let probs = correctionEngine.languageModel.currentProbabilities
                let inferredLang: BilingualLanguage? = probs.french >= 0.60 ? .french : (probs.english >= 0.60 ? .english : nil)
                vocabularyStore.recordTypedWord(suggestion.replacementText, language: inferredLang, isNearFrequentWord: false)
                if explicitCount == 0,
                   let prev = LanguageContextModel.previousWord(from: context, currentWord: nil) {
                    vocabularyStore.recordBigram(previousWord: prev, nextWord: suggestion.replacementText)
                }
            }
        } else {
            let tokenToReplace: String?
            if let raw = KeyboardLayoutEngine.currentRawTokenBeforeCursor(contextBeforeInput: context),
               lexiconReplacements[raw.lowercased()] != nil {
                tokenToReplace = raw
            } else {
                tokenToReplace = KeyboardLayoutEngine.currentWordBeforeCursor(contextBeforeInput: context)
            }
            let prevWord = LanguageContextModel.previousWord(from: context, currentWord: tokenToReplace)
            let deleteCount = tokenToReplace?.count ?? 0
            if deleteCount > 0 {
                for _ in 0..<deleteCount {
                    textDocumentProxy.deleteBackward()
                }
            }
            let toInsert = suggestion.replacementText + suffix
            recordExpectedLocalEdit(contextBefore: context, deletedCount: deleteCount, inserted: toInsert)
            textDocumentProxy.insertText(toInsert)
            lastSmartInsertedSuggestionSpace = traits.smartInsertDeleteEnabled && appendTrailingSpace

            if isLearningAllowed && !suggestion.isAutofill {
                let probs = correctionEngine.languageModel.currentProbabilities
                let inferredLang: BilingualLanguage? = probs.french >= 0.60 ? .french : (probs.english >= 0.60 ? .english : nil)
                vocabularyStore.recordTypedWord(suggestion.replacementText, language: inferredLang, isNearFrequentWord: false)
                if let prevWord {
                    vocabularyStore.recordBigram(previousWord: prevWord, nextWord: suggestion.replacementText)
                }
            }
        }

        hasManualShiftOverride = false
        hasTypedInCurrentPresentation = true
        currentWordTouchPoints.removeAll(keepingCapacity: true)
        cachedAutoCorrectCheck = nil
        lastAutoCorrection = nil
        topBarView.setSuggestions([])
        refreshReturnKeyEnabledStateOnly()
        syncAutoCapitalization(allowDeactivate: true, respectManualOverride: false)
        scheduleSuggestionUpdate(delayMs: 30)
        triggerKeyHaptic(strong: false)
    }

    // MARK: - Zero-Latency 120 Hz Typing Hot Path

    /// Inserts a literal string (TLD `.com`, `@`, `#`, `/`, or numeric digit) without smart typography rewriting (K6.1).
    private func handleLiteralStringInsert(_ text: String) {
        topBarView.closeStyleMenuIfOpen()
        hasManualShiftOverride = false
        hasTypedInCurrentPresentation = true
        if !activeAccents.isEmpty {
            setActiveAccents([])
        }
        lastAutoCorrection = nil
        lastSmartInsertedSuggestionSpace = false
        currentWordTouchPoints.removeAll(keepingCapacity: true)

        let before = contextSyncTracker.effectiveContextBeforeInput(proxyContext: textDocumentProxy.documentContextBeforeInput)
        recordExpectedLocalEdit(contextBefore: before, inserted: text)
        textDocumentProxy.insertText(text)
        triggerKeyHaptic(strong: false)
        refreshReturnKeyEnabledStateOnly()
        if !fieldTraits.inputProfile.isNumericPad {
            scheduleSuggestionUpdate(delayMs: 75)
        }
    }

    private func handleCharacterTap(_ char: String, touchPoint: KeyboardTouchPoint? = nil) {
        topBarView.closeStyleMenuIfOpen()
        hasManualShiftOverride = false
        hasTypedInCurrentPresentation = true
        if !activeAccents.isEmpty {
            setActiveAccents([])
        }
        lastAutoCorrection = nil

        let contextBeforeAutoCorrect = contextSyncTracker.effectiveContextBeforeInput(
            proxyContext: textDocumentProxy.documentContextBeforeInput
        )
        if char == "." || char == "," || char == "!" || char == "?" || char == ";" || char == ":" {
            _ = applyAutoCorrectionIfNeeded(suffix: char, context: contextBeforeAutoCorrect)
        } else if let ch = char.first, ch.isLetter || ch == "'" || ch == "\u{2019}" || ch == "-" {
            currentWordTouchPoints.append(touchPoint)
        } else {
            currentWordTouchPoints.removeAll(keepingCapacity: true)
        }

        let contextBeforeInsert = contextSyncTracker.effectiveContextBeforeInput(
            proxyContext: textDocumentProxy.documentContextBeforeInput
        )
        let transformed = SmartPunctuationEngine.transformTypedCharacter(
            char,
            contextBeforeInput: contextBeforeInsert,
            traits: fieldTraits,
            languageProbabilities: correctionEngine.languageModel.currentProbabilities,
            frenchSpaceBeforePunctuation: frenchSpaceBeforePunctuation,
            justInsertedTrailingSpace: lastSmartInsertedSuggestionSpace
        )
        lastSmartInsertedSuggestionSpace = false

        if transformed.deleteCount > 0 {
            for _ in 0..<transformed.deleteCount {
                textDocumentProxy.deleteBackward()
            }
        }
        recordExpectedLocalEdit(
            contextBefore: contextBeforeInsert,
            deletedCount: transformed.deleteCount,
            inserted: transformed.insertText
        )
        textDocumentProxy.insertText(transformed.insertText)
        triggerKeyHaptic(strong: false)

        // K5: Typing apostrophe on numbers/symbols page returns automatically to letters (like iOS)
        if KeyboardLayoutEngine.shouldReturnToLettersAfterTyping(char, currentPage: page) {
            page = .letters
            gridView.setPage(.letters)
        }

        // Apple-faithful Shift consumption:
        // - Keep Shift active while physically held (Shift chord: Shift + a + b -> AB)
        // - Keep Shift armed after opening quotes/brackets/dashes (`"`, `« `, `(`, `-`) so the first letter is capitalized!
        if shift == .once
            && !gridView.isShiftKeyHeld
            && fieldTraits.autocapitalization != .allCharacters
            && KeyboardLayoutEngine.shouldDeactivateShiftAfterTyping(transformed.insertText) {
            shift = .off
            gridView.setShift(.off)
        } else if fieldTraits.autocapitalization == .allCharacters && shift == .off {
            shift = .once
            gridView.setShift(.once)
        }

        refreshReturnKeyEnabledStateOnly()
        scheduleSuggestionUpdate(delayMs: 75)
    }

    private func handleAccentReplaceTap(_ accent: String) {
        setActiveAccents([])
        lastAutoCorrection = nil
        if !currentWordTouchPoints.isEmpty {
            currentWordTouchPoints[currentWordTouchPoints.count - 1] = nil
        }
        let contextBefore = textDocumentProxy.documentContextBeforeInput
        recordExpectedLocalEdit(contextBefore: contextBefore, deletedCount: 1, inserted: accent)
        textDocumentProxy.deleteBackward()
        textDocumentProxy.insertText(accent)
        triggerKeyHaptic(strong: false)
        if shift == .once && !gridView.isShiftKeyHeld && fieldTraits.autocapitalization != .allCharacters {
            shift = .off
            gridView.setShift(.off)
        }
        refreshReturnKeyEnabledStateOnly()
        scheduleSuggestionUpdate(delayMs: 75)
    }

    private func handleShiftTap() {
        let now = Date()
        let isDoubleTap = now.timeIntervalSince(lastShiftTapDate) < timings.doubleTapWindow
        lastShiftTapDate = now
        hasManualShiftOverride = true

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

    private func handleShiftChordEnd() {
        guard shift != .capsLock, fieldTraits.autocapitalization != .allCharacters else { return }
        hasManualShiftOverride = false
        shift = .off
        gridView.setShift(.off)
    }

    private func handleSpaceTap() {
        hasManualShiftOverride = false
        hasTypedInCurrentPresentation = true
        if !activeAccents.isEmpty {
            setActiveAccents([])
        }
        let now = Date()
        let isDoubleTap = now.timeIntervalSince(lastSpaceTapDate) < timings.doubleTapWindow
        lastSpaceTapDate = now

        let context = contextSyncTracker.effectiveContextBeforeInput(
            proxyContext: textDocumentProxy.documentContextBeforeInput
        )
        if isDoubleTap && KeyboardLayoutEngine.shouldInsertPeriodOnDoubleSpace(contextBeforeInput: context) {
            lastAutoCorrection = nil
            currentWordTouchPoints.removeAll(keepingCapacity: true)
            let predicted = (context.map { String($0.dropLast()) } ?? "") + ". "
            recordExpectedLocalEdit(contextBefore: context, deletedCount: 1, inserted: ". ")
            textDocumentProxy.deleteBackward()
            textDocumentProxy.insertText(". ")
            syncAutoCapitalization(allowDeactivate: true, contextOverride: predicted, respectManualOverride: false)
        } else {
            _ = applyAutoCorrectionIfNeeded(suffix: " ", context: context)
            let postCorrectionContext = contextSyncTracker.effectiveContextBeforeInput(
                proxyContext: textDocumentProxy.documentContextBeforeInput
            )
            let predicted = (postCorrectionContext ?? "") + " "
            recordExpectedLocalEdit(contextBefore: postCorrectionContext, inserted: " ")
            textDocumentProxy.insertText(" ")
            syncAutoCapitalization(allowDeactivate: true, contextOverride: predicted, respectManualOverride: false)
        }

        if page != .letters {
            page = .letters
            gridView.setPage(.letters)
        }
        cachedAutoCorrectCheck = nil
        topBarView.setSuggestions([])
        refreshReturnKeyEnabledStateOnly()
        scheduleSuggestionUpdate(delayMs: 30)
        triggerKeyHaptic(strong: false)
    }

    // MARK: - Spacebar Trackpad Cursor Scrubbing

    private func handleTrackpadStart() {
        contextSyncTracker.reset()
        if !activeAccents.isEmpty {
            setActiveAccents([])
        }
        suggestionTask?.cancel()
        currentWordTouchPoints.removeAll(keepingCapacity: true)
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
        syncAutoCapitalization(allowDeactivate: true)
        updateHitTargetBias()
        scheduleSuggestionUpdate(delayMs: 60)
    }

    private func handleBackspace() {
        hasManualShiftOverride = false
        hasTypedInCurrentPresentation = true
        if !activeAccents.isEmpty {
            setActiveAccents([])
        }

        let effectiveBefore = contextSyncTracker.effectiveContextBeforeInput(
            proxyContext: textDocumentProxy.documentContextBeforeInput
        )
        if let pendingRevert = lastAutoCorrection,
           let before = effectiveBefore,
           before.hasSuffix(pendingRevert.corrected + pendingRevert.suffix) {
            let deleteCount = pendingRevert.corrected.count + pendingRevert.suffix.count
            for _ in 0..<deleteCount {
                textDocumentProxy.deleteBackward()
            }
            recordExpectedLocalEdit(contextBefore: before, deletedCount: deleteCount, inserted: pendingRevert.original)
            textDocumentProxy.insertText(pendingRevert.original)
            rememberUserWord(pendingRevert.original)
            currentWordTouchPoints.removeAll(keepingCapacity: true)
            lastAutoCorrection = nil
            refreshReturnKeyEnabledStateOnly()
            let revertedContext = String(before.dropLast(min(before.count, deleteCount))) + pendingRevert.original
            syncAutoCapitalization(allowDeactivate: true, contextOverride: revertedContext, respectManualOverride: false)
            scheduleSuggestionUpdate(delayMs: 40)
            triggerKeyHaptic(strong: true)
            return
        }

        lastAutoCorrection = nil
        if !currentWordTouchPoints.isEmpty {
            currentWordTouchPoints.removeLast()
        }
        let before = effectiveBefore
        // K6.3: Smart delete right after a suggestion insertion removes the added trailing space as well
        let deleteCount: Int
        if lastSmartInsertedSuggestionSpace,
           fieldTraits.smartInsertDeleteEnabled,
           let before, before.hasSuffix(" "), before.count >= 2 {
            deleteCount = 2
        } else {
            deleteCount = 1
        }
        lastSmartInsertedSuggestionSpace = false

        recordExpectedLocalEdit(contextBefore: before, deletedCount: deleteCount)
        for _ in 0..<deleteCount {
            textDocumentProxy.deleteBackward()
        }
        refreshReturnKeyEnabledStateOnly()
        let postDeleteContext = before.map { String($0.dropLast(min($0.count, deleteCount))) }
        syncAutoCapitalization(allowDeactivate: true, contextOverride: postDeleteContext, respectManualOverride: false)
        scheduleSuggestionUpdate(delayMs: 75)
        triggerKeyHaptic(strong: true)
    }

    private func startBackspaceRepeat() {
        stopBackspaceRepeat()
        lastAutoCorrection = nil
        currentWordTouchPoints.removeAll(keepingCapacity: true)
        let wordThreshold = timings.backspaceWordStepThreshold
        let charRepeatMs = Int((timings.backspaceCharRepeatInterval * 1000).rounded())
        let wordRepeatMs = Int((timings.backspaceWordRepeatInterval * 1000).rounded())

        backspaceRepeatTask = Task { @MainActor [weak self] in
            var steps = 0
            while !Task.isCancelled {
                guard let self else { break }
                let before = self.textDocumentProxy.documentContextBeforeInput
                if steps >= wordThreshold {
                    let count = KeyboardLayoutEngine.deleteWordCharacterCount(
                        contextBeforeInput: before
                    )
                    self.recordExpectedLocalEdit(contextBefore: before, deletedCount: count)
                    for _ in 0..<count {
                        self.textDocumentProxy.deleteBackward()
                    }
                    self.triggerKeyHaptic(strong: false)
                    try? await Task.sleep(for: .milliseconds(wordRepeatMs))
                } else {
                    self.recordExpectedLocalEdit(contextBefore: before, deletedCount: 1)
                    self.textDocumentProxy.deleteBackward()
                    self.triggerKeyHaptic(strong: false)
                    try? await Task.sleep(for: .milliseconds(charRepeatMs))
                }
                steps += 1
            }
            self?.refreshReturnKeyEnabledStateOnly()
            self?.syncAutoCapitalization(allowDeactivate: true)
            self?.scheduleSuggestionUpdate(delayMs: 50)
        }
    }

    private func stopBackspaceRepeat() {
        backspaceRepeatTask?.cancel()
        backspaceRepeatTask = nil
    }

    private func handleReturnTap() {
        guard isReturnKeyEnabled else { return }
        hasManualShiftOverride = false
        hasTypedInCurrentPresentation = true
        if !activeAccents.isEmpty {
            setActiveAccents([])
        }
        let contextBeforeAutoCorrect = contextSyncTracker.effectiveContextBeforeInput(
            proxyContext: textDocumentProxy.documentContextBeforeInput
        )
        _ = applyAutoCorrectionIfNeeded(suffix: "\n", context: contextBeforeAutoCorrect)
        lastAutoCorrection = nil
        cachedAutoCorrectCheck = nil
        currentWordTouchPoints.removeAll(keepingCapacity: true)
        let before = contextSyncTracker.effectiveContextBeforeInput(
            proxyContext: textDocumentProxy.documentContextBeforeInput
        )
        recordExpectedLocalEdit(contextBefore: before, inserted: "\n")
        textDocumentProxy.insertText("\n")
        if page != .letters {
            page = .letters
            gridView.setPage(.letters)
        }
        topBarView.setSuggestions([])
        refreshReturnKeyEnabledStateOnly()
        syncAutoCapitalization(allowDeactivate: true, contextOverride: (before ?? "") + "\n", respectManualOverride: false)
        triggerKeyHaptic(strong: true)
    }

    private func syncAutoCapitalization(
        allowDeactivate: Bool = false,
        contextOverride: String? = nil,
        respectManualOverride: Bool = true
    ) {
        guard shift != .capsLock else { return }
        guard !gridView.isShiftKeyHeld else { return }
        if respectManualOverride && hasManualShiftOverride { return }
        let context = contextOverride ?? contextSyncTracker.effectiveContextBeforeInput(
            proxyContext: textDocumentProxy.documentContextBeforeInput
        )
        let effectiveHasText: Bool? = contextOverride == nil ? textDocumentProxy.hasText : !(context?.isEmpty ?? true)
        let shouldCap = KeyboardLayoutEngine.shouldAutoCapitalize(
            contextBeforeInput: context,
            contextAfterInput: contextOverride == nil ? textDocumentProxy.documentContextAfterInput : nil,
            hasText: effectiveHasText,
            mode: fieldTraits.autocapitalization
        )
        if shouldCap {
            if shift != .once {
                shift = .once
                gridView.setShift(.once)
            }
        } else if allowDeactivate && shift == .once {
            shift = .off
            gridView.setShift(.off)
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

        let before = textDocumentProxy.documentContextBeforeInput
        let smart = SmartPunctuationEngine.smartInsertText(
            trimmed,
            contextBeforeInput: before,
            smartInsertDeleteEnabled: fieldTraits.smartInsertDeleteEnabled,
            appendTrailingSpace: false
        )
        let insertion = smart.textToInsert
        recordExpectedLocalEdit(contextBefore: before, inserted: insertion)
        textDocumentProxy.insertText(insertion)

        if let markBridgeID {
            bridge.markInserted(id: markBridgeID)
        }

        lastAutoCorrection = nil
        lastSmartInsertedSuggestionSpace = false
        cachedAutoCorrectCheck = nil
        refreshReturnKeyEnabledStateOnly()
        syncAutoCapitalization(allowDeactivate: true, contextOverride: (before ?? "") + insertion)
        if hapticsEnabled {
            let generator = UINotificationFeedbackGenerator()
            generator.notificationOccurred(.success)
        }
    }

    private func triggerKeyHaptic(strong: Bool) {
        guard hapticsEnabled else { return }
        let feedback = KeyboardHapticFeedback(sliderValue: hapticsIntensity, strong: strong)
        guard let generator = impactGenerators[feedback.weight] else { return }
        generator.impactOccurred(intensity: feedback.intensity)
        Task { @MainActor in
            generator.prepare()
        }
    }
}
