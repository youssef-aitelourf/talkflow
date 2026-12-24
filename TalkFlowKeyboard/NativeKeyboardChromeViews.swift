import TalkFlowCore
import UIKit

enum KeyboardDictationMode: Equatable {
    case idle
    /// Mic requested, waiting for WebKit `getUserMedia` to actually start (cold `WKWebView`).
    case starting
    case recording
    case transcribing
}

/// 100% pure UIKit 44 pt Top Header Bar (zero SwiftUI runtime memory overhead in the keyboard extension!).
/// Pixel-identical to our verified iPhone 17 Pro calque:
/// - Left: waveform/keyboard toggle (typing vs voice-only mode)
/// - Center: Apple QuickType 3-slot bar ("original" | highlighted auto-correct | alt), status, or dictation insert pill
/// - Right: crisp pure-white circular mic button (42×42, black mic icon in dark mode)
/// - Recording state: Cancel (✕) — red dot + timer — Red Stop circle (■)
/// - Accent state: full-width French accent buttons + close (✕)
final class NativeKeyboardTopBarView: UIView {
    var onToggleTypingMode: (() -> Void)?
    var onSelectStyle: ((DictationStyle) -> Void)?
    var onMicTap: (() -> Void)?
    var onStopDictation: (() -> Void)?
    var onCancelDictation: (() -> Void)?
    var onSuggestionTap: ((KeyboardSuggestion) -> Void)?
    var onAccentReplaceTap: ((String) -> Void)?
    var onCloseAccents: (() -> Void)?
    var onInsertAvailableText: ((String) -> Void)?
    var onRetryPendingAudio: (() -> Void)?
    var onCycleOneHandedMode: (() -> Void)?
    var onTogglePrivateMode: (() -> Void)?
    var onToggleLayout: (() -> Void)?
    /// Fired on touch-down of suggestion / accent replacement buttons so the haptic lands with the finger.
    var onKeyDownFeedback: (() -> Void)?
    var allowsTypingToggle: Bool = true

    // Idle bar container
    private let idleStack = UIStackView()
    private let modeToggleButton = UIButton(type: .system)
    private let toneBadgeLabel = UILabel()
    private let centerContainer = UIView()
    private let suggestionsStack = UIStackView()
    /// Fixed QuickType pool: slots are retitled in place, never torn down, so the bar never flickers.
    private static let suggestionSlotCount = 3
    private let suggestionButtons: [UIButton] = (0..<NativeKeyboardTopBarView.suggestionSlotCount).map { _ in
        UIButton(type: .system)
    }
    private let suggestionDividers: [UIView] = (1..<NativeKeyboardTopBarView.suggestionSlotCount).map { _ in UIView() }
    private var suggestionEqualWidthConstraints: [NSLayoutConstraint] = []
    private var visibleSuggestionSlots = -1
    private let statusLabel = UILabel()
    private let insertPillButton = UIButton(type: .system)
    private let retryPendingButton = UIButton(type: .system)
    private let micButton = UIButton(type: .system)

    // Recording bar container
    private let recordingStack = UIStackView()
    private let cancelRecButton = UIButton(type: .system)
    private let recStatusStack = UIStackView()
    private let recDotView = UIView()
    private let waveformView = NativeWaveformBarsView(barCount: 9, barWidth: 3.0, barSpacing: 3.0, maxHeight: 24.0)
    private let recTimeLabel = UILabel()
    private let stopRecButton = UIButton(type: .system)

    // Transcribing bar container
    private let transcribingStack = UIStackView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let transcribingLabel = UILabel()

    // Accent bar container
    private let accentStack = UIStackView()

    // Inline tone/style switcher bar (zero UIMenu/extension crash risk, 100% pure UIKit)
    private let styleMenuStack = UIStackView()
    /// Holds the scrollable chips plus a close button pinned on the right.
    private let styleMenuContainer = UIView()
    private let styleMenuScroll = ButtonFriendlyScrollView()
    private let styleMenuCloseButton = UIButton(type: .system)

    private var currentSuggestions: [KeyboardSuggestion] = []
    /// Predictions shown in an empty field ("Je", "Le", "Bonjour"): banners may take their place.
    private var currentSuggestionsAreEmptyFieldPredictions = false
    /// The bar is no longer cleared after a tap, so a fast double tap would apply the same suggestion twice.
    private var currentSuggestionsConsumed = false
    private var currentLayoutMode: KeyboardLayoutMode = .azerty
    private var currentAccents: [String] = []
    private var currentAvailableText: String?
    private var currentPrivateMode = false
    private var currentOneHandedMode: KeyboardOneHandedMode = .full
    private var currentShowLetterKeys = true
    private var currentHasFullAccess = true
    private var currentStatusMessage: String?
    private var currentPendingRetryTitle: String?
    private var currentMode: KeyboardDictationMode = .idle
    private var currentStyle: DictationStyle = .natural
    private var isStyleMenuOpen = false

    private var showsToneStyleBadge: Bool {
        currentShowLetterKeys || !allowsTypingToggle
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        setupViews()
        registerForTraitChanges([
            UITraitUserInterfaceStyle.self,
            UITraitLegibilityWeight.self,
        ]) { (self: NativeKeyboardTopBarView, _) in
            self.applyTheme()
        }
        applyTheme()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        // 1. Idle bar
        idleStack.axis = .horizontal
        idleStack.alignment = .center
        idleStack.spacing = 8
        idleStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(idleStack)

        modeToggleButton.translatesAutoresizingMaskIntoConstraints = false
        modeToggleButton.addTarget(self, action: #selector(handleToggleTap), for: .touchUpInside)
        modeToggleButton.accessibilityIdentifier = "toggleTypingMode"

        toneBadgeLabel.font = .systemFont(ofSize: 8.5, weight: .bold)
        toneBadgeLabel.textAlignment = .center
        toneBadgeLabel.layer.cornerRadius = 6.5
        toneBadgeLabel.layer.masksToBounds = true
        toneBadgeLabel.isUserInteractionEnabled = false
        toneBadgeLabel.isAccessibilityElement = false
        toneBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        modeToggleButton.addSubview(toneBadgeLabel)

        centerContainer.translatesAutoresizingMaskIntoConstraints = false
        centerContainer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        centerContainer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        suggestionsStack.axis = .horizontal
        suggestionsStack.alignment = .center
        suggestionsStack.distribution = .fill
        suggestionsStack.spacing = 2
        suggestionsStack.translatesAutoresizingMaskIntoConstraints = false
        centerContainer.addSubview(suggestionsStack)
        setupSuggestionPool()

        statusLabel.font = .systemFont(ofSize: 15, weight: .medium)
        statusLabel.textAlignment = .center
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.isHidden = true
        centerContainer.addSubview(statusLabel)

        insertPillButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .regular)
        insertPillButton.titleLabel?.lineBreakMode = .byTruncatingTail
        insertPillButton.contentHorizontalAlignment = .leading
        insertPillButton.layer.cornerRadius = 18
        insertPillButton.layer.cornerCurve = .continuous
        insertPillButton.translatesAutoresizingMaskIntoConstraints = false
        insertPillButton.isHidden = true
        insertPillButton.addTarget(self, action: #selector(handleInsertPillTap), for: .touchUpInside)
        centerContainer.addSubview(insertPillButton)

        retryPendingButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        retryPendingButton.titleLabel?.lineBreakMode = .byTruncatingTail
        retryPendingButton.layer.cornerRadius = 17
        retryPendingButton.layer.cornerCurve = .continuous
        retryPendingButton.translatesAutoresizingMaskIntoConstraints = false
        retryPendingButton.isHidden = true
        retryPendingButton.addTarget(self, action: #selector(handleRetryPendingTap), for: .touchUpInside)
        centerContainer.addSubview(retryPendingButton)

        micButton.translatesAutoresizingMaskIntoConstraints = false
        micButton.addTarget(self, action: #selector(handleMicTap), for: .touchUpInside)
        micButton.accessibilityIdentifier = "micButton"
        micButton.accessibilityLabel = "Dicter"

        idleStack.addArrangedSubview(modeToggleButton)
        idleStack.addArrangedSubview(centerContainer)
        idleStack.addArrangedSubview(micButton)

        // 2. Recording bar
        recordingStack.axis = .horizontal
        recordingStack.alignment = .center
        recordingStack.spacing = 10
        recordingStack.translatesAutoresizingMaskIntoConstraints = false
        recordingStack.isHidden = true
        addSubview(recordingStack)

        cancelRecButton.translatesAutoresizingMaskIntoConstraints = false
        cancelRecButton.layer.cornerRadius = 18
        cancelRecButton.setImage(
            UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)),
            for: .normal
        )
        cancelRecButton.addTarget(self, action: #selector(handleCancelRecTap), for: .touchUpInside)
        cancelRecButton.accessibilityLabel = "Annuler la dictée"

        recDotView.backgroundColor = .systemRed
        recDotView.layer.cornerRadius = 3.5
        recDotView.translatesAutoresizingMaskIntoConstraints = false

        waveformView.translatesAutoresizingMaskIntoConstraints = false

        recTimeLabel.font = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
        recTimeLabel.text = "0:00"

        recStatusStack.axis = .horizontal
        recStatusStack.alignment = .center
        recStatusStack.spacing = 10
        recStatusStack.addArrangedSubview(recDotView)
        recStatusStack.addArrangedSubview(waveformView)
        recStatusStack.addArrangedSubview(recTimeLabel)

        let recCenterHolder = UIView()
        recCenterHolder.addSubview(recStatusStack)
        recStatusStack.translatesAutoresizingMaskIntoConstraints = false

        stopRecButton.translatesAutoresizingMaskIntoConstraints = false
        stopRecButton.backgroundColor = .systemRed
        stopRecButton.tintColor = .white
        stopRecButton.layer.cornerRadius = 21
        stopRecButton.setImage(
            UIImage(systemName: "stop.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .bold)),
            for: .normal
        )
        stopRecButton.addTarget(self, action: #selector(handleStopRecTap), for: .touchUpInside)
        stopRecButton.accessibilityLabel = "Arrêter et insérer la dictée"

        recordingStack.addArrangedSubview(cancelRecButton)
        recordingStack.addArrangedSubview(recCenterHolder)
        recordingStack.addArrangedSubview(stopRecButton)

        // 3. Transcribing bar
        transcribingStack.axis = .horizontal
        transcribingStack.alignment = .center
        transcribingStack.spacing = 8
        transcribingStack.translatesAutoresizingMaskIntoConstraints = false
        transcribingStack.isHidden = true
        transcribingLabel.text = "Nettoyage…"
        transcribingLabel.font = .systemFont(ofSize: 15, weight: .medium)
        transcribingStack.addArrangedSubview(spinner)
        transcribingStack.addArrangedSubview(transcribingLabel)
        addSubview(transcribingStack)

        // 4. Accent bar
        accentStack.axis = .horizontal
        accentStack.alignment = .center
        accentStack.spacing = 6
        accentStack.translatesAutoresizingMaskIntoConstraints = false
        accentStack.isHidden = true
        addSubview(accentStack)

        // 5. Inline Style/Tone Switcher bar (Naturel / Message / Pro / Brut + Mode toggle + Close)
        // Chips scroll horizontally so each one keeps a full-size label; close stays pinned right.
        styleMenuContainer.translatesAutoresizingMaskIntoConstraints = false
        styleMenuContainer.isHidden = true
        addSubview(styleMenuContainer)

        styleMenuScroll.translatesAutoresizingMaskIntoConstraints = false
        styleMenuScroll.showsHorizontalScrollIndicator = true
        styleMenuScroll.showsVerticalScrollIndicator = false
        styleMenuScroll.alwaysBounceHorizontal = true
        styleMenuScroll.alwaysBounceVertical = false
        styleMenuScroll.delaysContentTouches = false
        styleMenuContainer.addSubview(styleMenuScroll)

        styleMenuStack.axis = .horizontal
        styleMenuStack.alignment = .center
        styleMenuStack.spacing = 6
        styleMenuStack.translatesAutoresizingMaskIntoConstraints = false
        styleMenuScroll.addSubview(styleMenuStack)

        styleMenuCloseButton.translatesAutoresizingMaskIntoConstraints = false
        styleMenuCloseButton.setImage(
            UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold)),
            for: .normal
        )
        styleMenuCloseButton.tintColor = .secondaryLabel
        styleMenuCloseButton.layer.cornerRadius = 17
        styleMenuCloseButton.accessibilityLabel = "Fermer"
        styleMenuCloseButton.addTarget(self, action: #selector(handleCloseStyleMenuTap), for: .touchUpInside)
        styleMenuContainer.addSubview(styleMenuCloseButton)

        NSLayoutConstraint.activate([
            idleStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            idleStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            idleStack.topAnchor.constraint(equalTo: topAnchor),
            idleStack.bottomAnchor.constraint(equalTo: bottomAnchor),

            modeToggleButton.widthAnchor.constraint(equalToConstant: 36),
            modeToggleButton.heightAnchor.constraint(equalToConstant: 36),
            toneBadgeLabel.trailingAnchor.constraint(equalTo: modeToggleButton.trailingAnchor, constant: 1),
            toneBadgeLabel.bottomAnchor.constraint(equalTo: modeToggleButton.bottomAnchor, constant: 1),
            toneBadgeLabel.widthAnchor.constraint(equalToConstant: 13),
            toneBadgeLabel.heightAnchor.constraint(equalToConstant: 13),

            centerContainer.heightAnchor.constraint(equalToConstant: 40),
            suggestionsStack.leadingAnchor.constraint(equalTo: centerContainer.leadingAnchor),
            suggestionsStack.trailingAnchor.constraint(equalTo: centerContainer.trailingAnchor),
            suggestionsStack.topAnchor.constraint(equalTo: centerContainer.topAnchor),
            suggestionsStack.bottomAnchor.constraint(equalTo: centerContainer.bottomAnchor),

            statusLabel.leadingAnchor.constraint(equalTo: centerContainer.leadingAnchor, constant: 4),
            statusLabel.trailingAnchor.constraint(equalTo: centerContainer.trailingAnchor, constant: -4),
            statusLabel.centerYAnchor.constraint(equalTo: centerContainer.centerYAnchor),

            insertPillButton.leadingAnchor.constraint(equalTo: centerContainer.leadingAnchor),
            insertPillButton.trailingAnchor.constraint(equalTo: centerContainer.trailingAnchor),
            insertPillButton.centerYAnchor.constraint(equalTo: centerContainer.centerYAnchor),
            insertPillButton.heightAnchor.constraint(equalToConstant: 36),

            retryPendingButton.leadingAnchor.constraint(greaterThanOrEqualTo: centerContainer.leadingAnchor, constant: 4),
            retryPendingButton.trailingAnchor.constraint(lessThanOrEqualTo: centerContainer.trailingAnchor, constant: -4),
            retryPendingButton.centerXAnchor.constraint(equalTo: centerContainer.centerXAnchor),
            retryPendingButton.centerYAnchor.constraint(equalTo: centerContainer.centerYAnchor),
            retryPendingButton.heightAnchor.constraint(equalToConstant: 34),

            micButton.widthAnchor.constraint(equalToConstant: 36),
            micButton.heightAnchor.constraint(equalToConstant: 36),

            recordingStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            recordingStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            recordingStack.topAnchor.constraint(equalTo: topAnchor),
            recordingStack.bottomAnchor.constraint(equalTo: bottomAnchor),

            cancelRecButton.widthAnchor.constraint(equalToConstant: 36),
            cancelRecButton.heightAnchor.constraint(equalToConstant: 36),
            recDotView.widthAnchor.constraint(equalToConstant: 7),
            recDotView.heightAnchor.constraint(equalToConstant: 7),
            waveformView.heightAnchor.constraint(equalToConstant: 24),
            recStatusStack.centerXAnchor.constraint(equalTo: recCenterHolder.centerXAnchor),
            recStatusStack.centerYAnchor.constraint(equalTo: recCenterHolder.centerYAnchor),
            stopRecButton.widthAnchor.constraint(equalToConstant: 42),
            stopRecButton.heightAnchor.constraint(equalToConstant: 42),

            transcribingStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            transcribingStack.centerYAnchor.constraint(equalTo: centerYAnchor),

            accentStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            accentStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            accentStack.topAnchor.constraint(equalTo: topAnchor),
            accentStack.bottomAnchor.constraint(equalTo: bottomAnchor),

            styleMenuContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            styleMenuContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            styleMenuContainer.topAnchor.constraint(equalTo: topAnchor),
            styleMenuContainer.bottomAnchor.constraint(equalTo: bottomAnchor),

            styleMenuCloseButton.trailingAnchor.constraint(equalTo: styleMenuContainer.trailingAnchor),
            styleMenuCloseButton.centerYAnchor.constraint(equalTo: styleMenuContainer.centerYAnchor),
            styleMenuCloseButton.widthAnchor.constraint(equalToConstant: 34),
            styleMenuCloseButton.heightAnchor.constraint(equalToConstant: 34),

            styleMenuScroll.leadingAnchor.constraint(equalTo: styleMenuContainer.leadingAnchor),
            styleMenuScroll.trailingAnchor.constraint(equalTo: styleMenuCloseButton.leadingAnchor, constant: -6),
            styleMenuScroll.topAnchor.constraint(equalTo: styleMenuContainer.topAnchor),
            styleMenuScroll.bottomAnchor.constraint(equalTo: styleMenuContainer.bottomAnchor),

            styleMenuStack.leadingAnchor.constraint(equalTo: styleMenuScroll.contentLayoutGuide.leadingAnchor),
            styleMenuStack.trailingAnchor.constraint(equalTo: styleMenuScroll.contentLayoutGuide.trailingAnchor),
            styleMenuStack.topAnchor.constraint(equalTo: styleMenuScroll.contentLayoutGuide.topAnchor),
            styleMenuStack.bottomAnchor.constraint(equalTo: styleMenuScroll.contentLayoutGuide.bottomAnchor),
            styleMenuStack.heightAnchor.constraint(equalTo: styleMenuScroll.frameLayoutGuide.heightAnchor),
        ])
    }

    // MARK: - State Updates

    func setMode(_ mode: KeyboardDictationMode, recordingSeconds: Int = 0) {
        let enteringRecording = (mode == .recording && currentMode != .recording)
        currentMode = mode
        let isStarting = mode == .starting
        // While WebKit warms up there is no live mic yet: no red dot, no waveform, no running timer.
        recDotView.isHidden = isStarting
        waveformView.isHidden = isStarting
        recTimeLabel.text = isStarting
            ? "Préparation…"
            : String(format: "%d:%02d", recordingSeconds / 60, recordingSeconds % 60)
        if enteringRecording || mode != .recording {
            waveformView.reset()
        }
        if mode == .transcribing {
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
        }
        refreshVisibility()
    }

    func updateRecordingSeconds(_ seconds: Int) {
        guard currentMode == .recording else { return }
        recTimeLabel.text = String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    func pushAudioLevel(_ normalizedPower: Float) {
        guard currentMode == .recording else { return }
        waveformView.pushLevel(normalizedPower)
    }

    func setSelectedStyle(_ style: DictationStyle) {
        guard currentStyle != style || toneBadgeLabel.text == nil else { return }
        currentStyle = style
        updateModeToggleButtonAppearance()
        if isStyleMenuOpen {
            rebuildStyleMenu()
        }
    }

    func setLayoutMode(_ mode: KeyboardLayoutMode) {
        guard currentLayoutMode != mode else { return }
        currentLayoutMode = mode
        if isStyleMenuOpen {
            rebuildStyleMenu()
        }
    }

    func closeStyleMenuIfOpen() {
        guard isStyleMenuOpen else { return }
        isStyleMenuOpen = false
        refreshVisibility()
    }

    func setTypingMode(showLetterKeys: Bool, hasFullAccess: Bool) {
        currentShowLetterKeys = showLetterKeys
        currentHasFullAccess = hasFullAccess
        updateModeToggleButtonAppearance()
        micButton.isHidden = !(hasFullAccess && showLetterKeys)
        if isStyleMenuOpen {
            rebuildStyleMenu()
        }
        refreshCenterContent()
    }

    func setPrivateMode(_ enabled: Bool) {
        guard currentPrivateMode != enabled else { return }
        currentPrivateMode = enabled
        updateModeToggleButtonAppearance()
        if isStyleMenuOpen {
            rebuildStyleMenu()
        }
    }

    private func updateModeToggleButtonAppearance() {
        let iconName: String
        if !showsToneStyleBadge {
            iconName = "keyboard"
        } else if currentPrivateMode {
            iconName = "eye.slash.fill"
        } else {
            iconName = "slider.horizontal.3"
        }
        let cfg = UIImage.SymbolConfiguration(pointSize: 20, weight: .regular)
        modeToggleButton.setImage(UIImage(systemName: iconName, withConfiguration: cfg), for: .normal)
        modeToggleButton.tintColor = (currentPrivateMode && showsToneStyleBadge) ? .systemIndigo : .secondaryLabel
        modeToggleButton.accessibilityLabel = !showsToneStyleBadge
            ? "Afficher le clavier"
            : (currentPrivateMode
                ? "Mode privé actif (apprentissage en pause)"
                : "Ton et mode clavier, ton actif : \(currentStyle.displayName)")
        toneBadgeLabel.text = String(currentStyle.displayName.prefix(1)).uppercased()
        toneBadgeLabel.isHidden = !showsToneStyleBadge
    }

    func setStatusMessage(_ message: String?) {
        currentStatusMessage = message
        refreshCenterContent()
    }

    func setPendingRetryTitle(_ title: String?) {
        currentPendingRetryTitle = title
        refreshCenterContent()
    }

    func setAvailableText(_ text: String?) {
        currentAvailableText = text
        refreshCenterContent()
    }

    func setOneHandedMode(_ mode: KeyboardOneHandedMode) {
        guard currentOneHandedMode != mode else { return }
        currentOneHandedMode = mode
        if isStyleMenuOpen {
            rebuildStyleMenu()
        }
    }

    /// Replaces the QuickType content atomically (no intermediate empty state).
    func setSuggestions(_ suggestions: [KeyboardSuggestion], isEmptyFieldPrediction: Bool = false) {
        let capped = Array(suggestions.prefix(Self.suggestionSlotCount))
        guard currentSuggestions != capped || currentSuggestionsAreEmptyFieldPredictions != isEmptyFieldPrediction else {
            return
        }
        let contentChanged = currentSuggestions != capped
        currentSuggestions = capped
        currentSuggestionsAreEmptyFieldPredictions = isEmptyFieldPrediction
        if contentChanged {
            currentSuggestionsConsumed = false
            applySuggestionsToPool()
        }
        refreshCenterContent()
    }

    func setActiveAccents(_ accents: [String]) {
        guard currentAccents != accents else { return }
        currentAccents = accents
        rebuildAccents()
        refreshVisibility()
    }

    private func refreshVisibility() {
        let showingAccents = !currentAccents.isEmpty
        let showingStyleMenu = !showingAccents && isStyleMenuOpen && currentMode == .idle
        accentStack.isHidden = !showingAccents
        let wasShowingStyleMenu = !styleMenuContainer.isHidden
        styleMenuContainer.isHidden = !showingStyleMenu
        if showingStyleMenu && !wasShowingStyleMenu {
            // Slide in from the right, like a drawer.
            styleMenuScroll.contentOffset = .zero
            styleMenuContainer.alpha = 0
            styleMenuContainer.transform = CGAffineTransform(translationX: 40, y: 0)
            UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                self.styleMenuContainer.alpha = 1
                self.styleMenuContainer.transform = .identity
            } completion: { _ in
                // Hint that more options sit further right.
                self.styleMenuScroll.flashScrollIndicators()
            }
        }
        idleStack.isHidden = showingAccents || showingStyleMenu || currentMode != .idle
        recordingStack.isHidden = showingAccents || (currentMode != .recording && currentMode != .starting)
        transcribingStack.isHidden = showingAccents || currentMode != .transcribing
    }

    /// Priority: status > typing suggestions > retry > insert pill > Full Access alert > empty-field predictions.
    private func refreshCenterContent() {
        let hasTypingSuggestions = !currentSuggestions.isEmpty && !currentSuggestionsAreEmptyFieldPredictions
        if let status = currentStatusMessage, !status.isEmpty {
            statusLabel.text = status
            statusLabel.textColor = .secondaryLabel
            statusLabel.isHidden = false
            suggestionsStack.isHidden = true
            insertPillButton.isHidden = true
            retryPendingButton.isHidden = true
        } else if hasTypingSuggestions {
            statusLabel.isHidden = true
            suggestionsStack.isHidden = false
            insertPillButton.isHidden = true
            retryPendingButton.isHidden = true
        } else if let pendingTitle = currentPendingRetryTitle, !pendingTitle.isEmpty {
            statusLabel.isHidden = true
            suggestionsStack.isHidden = true
            insertPillButton.isHidden = true
            retryPendingButton.setTitle("  ↻ \(pendingTitle)  ", for: .normal)
            retryPendingButton.isHidden = false
        } else if let text = currentAvailableText, !text.isEmpty {
            statusLabel.isHidden = true
            suggestionsStack.isHidden = true
            insertPillButton.setTitle("  \(text)  ", for: .normal)
            insertPillButton.isHidden = false
            retryPendingButton.isHidden = true
        } else if !currentHasFullAccess {
            statusLabel.text = "Active « Accès complet » dans Réglages"
            statusLabel.textColor = .systemOrange
            statusLabel.isHidden = false
            suggestionsStack.isHidden = true
            insertPillButton.isHidden = true
            retryPendingButton.isHidden = true
        } else if !currentSuggestions.isEmpty {
            statusLabel.isHidden = true
            suggestionsStack.isHidden = false
            insertPillButton.isHidden = true
            retryPendingButton.isHidden = true
        } else {
            statusLabel.isHidden = true
            suggestionsStack.isHidden = true
            insertPillButton.isHidden = true
            retryPendingButton.isHidden = true
        }
    }

    private func setupSuggestionPool() {
        for (index, btn) in suggestionButtons.enumerated() {
            if index > 0 {
                let divider = suggestionDividers[index - 1]
                divider.translatesAutoresizingMaskIntoConstraints = false
                divider.isHidden = true
                NSLayoutConstraint.activate([
                    divider.widthAnchor.constraint(equalToConstant: 0.5),
                    divider.heightAnchor.constraint(equalToConstant: 20),
                ])
                suggestionsStack.addArrangedSubview(divider)
            }
            btn.tag = index
            btn.isHidden = true
            btn.layer.cornerRadius = 19
            btn.layer.cornerCurve = .continuous
            btn.titleLabel?.adjustsFontSizeToFitWidth = true
            btn.titleLabel?.minimumScaleFactor = 0.75
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.heightAnchor.constraint(equalToConstant: 38).isActive = true
            btn.addTarget(self, action: #selector(handleSuggestionTouchDown(_:)), for: .touchDown)
            btn.addTarget(self, action: #selector(handleSuggestionButtonTap(_:)), for: .touchUpInside)
            suggestionsStack.addArrangedSubview(btn)
        }
        if let first = suggestionButtons.first {
            suggestionEqualWidthConstraints = suggestionButtons.dropFirst().map {
                $0.widthAnchor.constraint(equalTo: first.widthAnchor)
            }
        }
    }

    private func applySuggestionsToPool() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let isBold = traitCollection.legibilityWeight == .bold
        // Apple: the pending auto-correction sits in a capsule (light: translucent white, dark: gray 118/255).
        let activePillBg = isDark ? UIColor(white: 118.0 / 255.0, alpha: 1.0) : UIColor(white: 1.0, alpha: 0.7)
        let fg: UIColor = isDark ? .white : .black
        let count = currentSuggestions.count
        let highlightedIndexes = Set(currentSuggestions.indices.filter {
            currentSuggestions[$0].isAutoCorrection || currentSuggestions[$0].isAutofill
        })

        // Equal-width constraints only bind visible slots (hidden arranged subviews collapse to zero width).
        if count != visibleSuggestionSlots {
            visibleSuggestionSlots = count
            for (offset, constraint) in suggestionEqualWidthConstraints.enumerated() {
                constraint.isActive = offset + 1 < count
            }
        }

        UIView.performWithoutAnimation {
            for (index, btn) in suggestionButtons.enumerated() {
                if index > 0 {
                    let divider = suggestionDividers[index - 1]
                    divider.backgroundColor = fg.withAlphaComponent(0.2)
                    // Separators next to the capsule are hidden.
                    divider.isHidden = index >= count
                        || highlightedIndexes.contains(index) || highlightedIndexes.contains(index - 1)
                }
                guard index < count else {
                    btn.isHidden = true
                    continue
                }
                let suggestion = currentSuggestions[index]
                if let symbolName = suggestion.sfSymbolName {
                    btn.setImage(
                        UIImage(
                            systemName: symbolName,
                            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
                        ),
                        for: .normal
                    )
                    btn.setTitle("\u{2009}" + suggestion.displayTitle, for: .normal)
                    btn.titleLabel?.lineBreakMode = .byTruncatingMiddle
                } else {
                    btn.setImage(nil, for: .normal)
                    btn.setTitle(suggestion.displayTitle, for: .normal)
                    btn.titleLabel?.lineBreakMode = .byTruncatingTail
                }
                let weight: UIFont.Weight = isBold ? .semibold : .regular
                btn.titleLabel?.font = .systemFont(ofSize: suggestion.sfSymbolName == nil ? 17 : 15, weight: weight)
                btn.setTitleColor(fg, for: .normal)
                btn.tintColor = fg
                btn.backgroundColor = (suggestion.isAutoCorrection || suggestion.isAutofill) ? activePillBg : .clear
                btn.accessibilityIdentifier = suggestion.isKeepOriginal
                    ? "keepOriginalSuggestion"
                    : (suggestion.isAutoCorrection
                        ? "autoCorrectSuggestion"
                        : (suggestion.isAutofill ? "autofillSuggestion_\(index)" : "suggestion_\(index)"))
                btn.isHidden = false
            }
            suggestionsStack.layoutIfNeeded()
        }
    }

    private func rebuildAccents() {
        for v in accentStack.arrangedSubviews {
            accentStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        guard !currentAccents.isEmpty else { return }

        let isDark = traitCollection.userInterfaceStyle == .dark
        let bg = isDark ? UIColor(white: 1.0, alpha: 0.175) : UIColor(white: 1.0, alpha: 0.96)
        let fg: UIColor = isDark ? .white : .black
        let weight: UIFont.Weight = traitCollection.legibilityWeight == .bold ? .semibold : .regular

        var accentButtons: [UIButton] = []
        for (idx, accent) in currentAccents.enumerated() {
            let btn = UIButton(type: .system)
            btn.tag = idx
            btn.setTitle(accent, for: .normal)
            btn.setTitleColor(fg, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 22, weight: weight)
            btn.backgroundColor = bg
            btn.layer.cornerRadius = 8.5
            btn.layer.cornerCurve = .continuous
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.heightAnchor.constraint(equalToConstant: 38).isActive = true
            btn.addTarget(self, action: #selector(handleAccentTouchDown(_:)), for: .touchDown)
            btn.addTarget(self, action: #selector(handleAccentButtonTap(_:)), for: .touchUpInside)
            accentStack.addArrangedSubview(btn)
            accentButtons.append(btn)
        }

        if let first = accentButtons.first {
            for other in accentButtons.dropFirst() {
                other.widthAnchor.constraint(equalTo: first.widthAnchor).isActive = true
            }
        }

        let closeBtn = UIButton(type: .system)
        closeBtn.setImage(
            UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)),
            for: .normal
        )
        closeBtn.tintColor = fg
        closeBtn.backgroundColor = bg
        closeBtn.layer.cornerRadius = 8.5
        closeBtn.layer.cornerCurve = .continuous
        closeBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            closeBtn.widthAnchor.constraint(equalToConstant: 38),
            closeBtn.heightAnchor.constraint(equalToConstant: 38),
        ])
        closeBtn.addTarget(self, action: #selector(handleCloseAccentsTap), for: .touchUpInside)
        accentStack.addArrangedSubview(closeBtn)
    }

    private func rebuildStyleMenu() {
        for sub in styleMenuStack.arrangedSubviews {
            styleMenuStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }

        let isDark = traitCollection.userInterfaceStyle == .dark
        let bg = isDark ? UIColor(white: 1.0, alpha: 0.14) : UIColor(white: 1.0, alpha: 0.92)
        let selectedBg = isDark ? UIColor.white : UIColor.black
        let selectedFg = isDark ? UIColor.black : UIColor.white
        let fg: UIColor = isDark ? .white : .black

        // Voice-only / typing toggle comes first, before the tones
        if allowsTypingToggle {
            let padBtn = UIButton(type: .system)
            padBtn.setImage(
                UIImage(
                    systemName: currentShowLetterKeys ? "waveform" : "keyboard",
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
                ),
                for: .normal
            )
            padBtn.tintColor = fg
            padBtn.backgroundColor = bg
            padBtn.layer.cornerRadius = 17
            padBtn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                padBtn.widthAnchor.constraint(equalToConstant: 34),
                padBtn.heightAnchor.constraint(equalToConstant: 34),
            ])
            padBtn.accessibilityLabel = currentShowLetterKeys ? "Mode dictée seule" : "Afficher les touches"
            padBtn.addTarget(self, action: #selector(handlePadToggleFromMenu), for: .touchUpInside)
            styleMenuStack.addArrangedSubview(padBtn)
        }

        let styles = DictationStyle.allCases
        for (idx, style) in styles.enumerated() {
            let isSelected = (style == currentStyle)
            let btn = UIButton(type: .system)
            btn.tag = idx
            var btnCfg = UIButton.Configuration.plain()
            btnCfg.title = style.displayName
            btnCfg.baseForegroundColor = isSelected ? selectedFg : fg
            btnCfg.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16)
            btnCfg.titleLineBreakMode = .byClipping
            btnCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
                var attrs = attrs
                attrs.font = .systemFont(ofSize: 16, weight: isSelected ? .semibold : .medium)
                return attrs
            }
            btn.configuration = btnCfg
            btn.setContentCompressionResistancePriority(.required, for: .horizontal)
            btn.backgroundColor = isSelected ? selectedBg : bg
            btn.layer.cornerRadius = 17
            btn.layer.cornerCurve = .continuous
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.heightAnchor.constraint(equalToConstant: 34).isActive = true
            btn.addTarget(self, action: #selector(handleStyleButtonTap(_:)), for: .touchUpInside)
            styleMenuStack.addArrangedSubview(btn)
        }

        // Layout, one-handed mode and incognito only make sense for the typing keyboard.
        // TalkFlow Voix keeps just the style chips (Naturel / Message / Pro / Brut).
        if allowsTypingToggle {
            // Quick AZERTY <-> QWERTY switch (shows the layout a tap will switch to)
            let nextLayoutTitle = currentLayoutMode == .azerty ? "QWERTY" : "AZERTY"
            let layoutBtn = UIButton(type: .system)
            var layoutCfg = UIButton.Configuration.plain()
            layoutCfg.title = nextLayoutTitle
            layoutCfg.baseForegroundColor = fg
            layoutCfg.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12)
            layoutCfg.titleLineBreakMode = .byClipping
            layoutCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
                var attrs = attrs
                attrs.font = .systemFont(ofSize: 13, weight: .semibold)
                return attrs
            }
            layoutBtn.configuration = layoutCfg
            layoutBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
            layoutBtn.backgroundColor = bg
            layoutBtn.layer.cornerRadius = 17
            layoutBtn.layer.cornerCurve = .continuous
            layoutBtn.translatesAutoresizingMaskIntoConstraints = false
            layoutBtn.heightAnchor.constraint(equalToConstant: 34).isActive = true
            layoutBtn.accessibilityIdentifier = "toggleLayoutButton"
            layoutBtn.accessibilityLabel = "Passer en \(nextLayoutTitle)"
            layoutBtn.addTarget(self, action: #selector(handleLayoutToggleFromMenu), for: .touchUpInside)
            styleMenuStack.addArrangedSubview(layoutBtn)

            // K6.8: One-handed mode cycle button (full -> right -> left -> full)
            let oneHandIcon: String = switch currentOneHandedMode {
            case .full: "rectangle.compress.vertical"
            case .left: "arrow.right.to.line"
            case .right: "arrow.left.to.line"
            }
            let oneHandBtn = UIButton(type: .system)
            oneHandBtn.setImage(
                UIImage(systemName: oneHandIcon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)),
                for: .normal
            )
            oneHandBtn.tintColor = currentOneHandedMode == .full ? fg : selectedFg
            oneHandBtn.backgroundColor = currentOneHandedMode == .full ? bg : selectedBg
            oneHandBtn.layer.cornerRadius = 17
            oneHandBtn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                oneHandBtn.widthAnchor.constraint(equalToConstant: 34),
                oneHandBtn.heightAnchor.constraint(equalToConstant: 34),
            ])
            oneHandBtn.accessibilityLabel = "Mode une main"
            oneHandBtn.addTarget(self, action: #selector(handleOneHandedFromMenu), for: .touchUpInside)
            styleMenuStack.addArrangedSubview(oneHandBtn)

            // Private / Incognito learning pause button (covers Safari Private Browsing where iOS exposes no API)
            let privateBtn = UIButton(type: .system)
            privateBtn.setImage(
                UIImage(
                    systemName: currentPrivateMode ? "eye.slash.fill" : "eye.slash",
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
                ),
                for: .normal
            )
            privateBtn.tintColor = currentPrivateMode ? .white : fg
            privateBtn.backgroundColor = currentPrivateMode ? .systemIndigo : bg
            privateBtn.layer.cornerRadius = 17
            privateBtn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                privateBtn.widthAnchor.constraint(equalToConstant: 34),
                privateBtn.heightAnchor.constraint(equalToConstant: 34),
            ])
            privateBtn.accessibilityIdentifier = "togglePrivateModeButton"
            privateBtn.accessibilityLabel = currentPrivateMode ? "Désactiver le mode privé" : "Activer le mode privé (ne rien apprendre)"
            privateBtn.addTarget(self, action: #selector(handlePrivateModeFromMenu), for: .touchUpInside)
            styleMenuStack.addArrangedSubview(privateBtn)
        }

        styleMenuCloseButton.backgroundColor = bg
    }

    private func applyTheme() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let keyCapBg = isDark ? UIColor(white: 1.0, alpha: 0.175) : UIColor(white: 1.0, alpha: 0.96)
        let fg: UIColor = isDark ? .white : .black

        modeToggleButton.tintColor = (currentPrivateMode && showsToneStyleBadge) ? .systemIndigo : .secondaryLabel
        // Plain, borderless mic with the weight of Apple's keyboard symbols.
        micButton.backgroundColor = .clear
        micButton.tintColor = .label
        micButton.setImage(
            UIImage(systemName: "mic", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .regular)),
            for: .normal
        )

        cancelRecButton.backgroundColor = keyCapBg
        cancelRecButton.tintColor = .secondaryLabel
        waveformView.setBarColor(fg)
        recTimeLabel.textColor = fg.withAlphaComponent(0.85)
        transcribingLabel.textColor = .secondaryLabel
        insertPillButton.backgroundColor = keyCapBg
        insertPillButton.setTitleColor(fg, for: .normal)
        retryPendingButton.backgroundColor = UIColor.systemOrange.withAlphaComponent(isDark ? 0.28 : 0.16)
        retryPendingButton.setTitleColor(.systemOrange, for: .normal)
        toneBadgeLabel.backgroundColor = isDark ? UIColor(white: 1.0, alpha: 0.22) : UIColor(white: 0.0, alpha: 0.10)
        toneBadgeLabel.textColor = fg.withAlphaComponent(0.8)

        if !currentSuggestions.isEmpty { applySuggestionsToPool() }
        if !currentAccents.isEmpty { rebuildAccents() }
        if isStyleMenuOpen { rebuildStyleMenu() }
    }

    // MARK: - Actions

    @objc private func handleToggleTap() {
        if allowsTypingToggle && !currentShowLetterKeys {
            // In Voice-Only mode, tapping the top-left keyboard icon immediately brings back the keys
            onToggleTypingMode?()
            return
        }
        isStyleMenuOpen.toggle()
        if isStyleMenuOpen {
            rebuildStyleMenu()
        }
        refreshVisibility()
    }

    @objc private func handleStyleButtonTap(_ sender: UIButton) {
        let styles = DictationStyle.allCases
        guard sender.tag >= 0 && sender.tag < styles.count else { return }
        let chosen = styles[sender.tag]
        currentStyle = chosen
        updateModeToggleButtonAppearance()
        isStyleMenuOpen = false
        refreshVisibility()
        onSelectStyle?(chosen)
    }

    @objc private func handlePadToggleFromMenu() {
        isStyleMenuOpen = false
        refreshVisibility()
        onToggleTypingMode?()
    }

    @objc private func handleOneHandedFromMenu() {
        isStyleMenuOpen = false
        refreshVisibility()
        onCycleOneHandedMode?()
    }

    @objc private func handlePrivateModeFromMenu() {
        isStyleMenuOpen = false
        refreshVisibility()
        onTogglePrivateMode?()
    }

    @objc private func handleLayoutToggleFromMenu() {
        isStyleMenuOpen = false
        refreshVisibility()
        onToggleLayout?()
    }

    @objc private func handleCloseStyleMenuTap() {
        isStyleMenuOpen = false
        refreshVisibility()
    }
    @objc private func handleMicTap() { onMicTap?() }
    @objc private func handleStopRecTap() { onStopDictation?() }
    @objc private func handleCancelRecTap() { onCancelDictation?() }
    @objc private func handleCloseAccentsTap() { onCloseAccents?() }

    @objc private func handleInsertPillTap() {
        if let text = currentAvailableText, !text.isEmpty {
            onInsertAvailableText?(text)
        }
    }

    @objc private func handleRetryPendingTap() {
        onRetryPendingAudio?()
    }

    @objc private func handleSuggestionTouchDown(_ sender: UIButton) {
        guard !currentSuggestionsConsumed,
              sender.tag >= 0 && sender.tag < currentSuggestions.count else { return }
        onKeyDownFeedback?()
    }

    @objc private func handleSuggestionButtonTap(_ sender: UIButton) {
        guard !currentSuggestionsConsumed,
              sender.tag >= 0 && sender.tag < currentSuggestions.count else { return }
        currentSuggestionsConsumed = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.currentSuggestionsConsumed = false
        }
        onSuggestionTap?(currentSuggestions[sender.tag])
    }

    @objc private func handleAccentTouchDown(_ sender: UIButton) {
        guard sender.tag >= 0 && sender.tag < currentAccents.count else { return }
        onKeyDownFeedback?()
    }

    @objc private func handleAccentButtonTap(_ sender: UIButton) {
        guard sender.tag >= 0 && sender.tag < currentAccents.count else { return }
        onAccentReplaceTap?(currentAccents[sender.tag])
    }
}

/// 100% pure UIKit Voice-Only Pad ("Ne pas écrire" mode) — lazily created ONLY when user toggles voice-only mode.
final class NativeVoicePadView: UIView {
    var onMicTap: (() -> Void)?
    var onStopDictation: (() -> Void)?
    var onToggleTypingMode: (() -> Void)?
    var onKeyDownFeedback: (() -> Void)?
    var onSpaceTap: (() -> Void)?
    var onBackspaceTap: (() -> Void)?
    var onReturnTap: (() -> Void)?
    var onNextKeyboard: (() -> Void)?
    var allowsTypingToggle: Bool = true {
        didSet { applyTypingToggleVisibility() }
    }

    private let bigActionButton = UIButton(type: .system)
    private let liveWaveform = NativeWaveformBarsView(barCount: 11, barWidth: 4.5, barSpacing: 5.0, maxHeight: 54.0)
    private let waveformTapButton = UIButton(type: .custom)
    private let spinner = UIActivityIndicatorView(style: .large)
    private let bottomRow = UIStackView()
    private let abcButton = UIButton(type: .system)
    private let globeButton = UIButton(type: .system)
    private let soloGlobeButton = UIButton(type: .system)
    private let spaceButton = UIButton(type: .system)
    private let backspaceButton = UIButton(type: .system)
    private let returnButton = UIButton(type: .system)

    private var currentMode: KeyboardDictationMode = .idle
    private var currentNeedsGlobe: Bool = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        setupViews()
        registerForTraitChanges([
            UITraitUserInterfaceStyle.self,
            UITraitLegibilityWeight.self,
        ]) { (self: NativeVoicePadView, _) in
            self.applyTheme()
        }
        applyTheme()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        bigActionButton.translatesAutoresizingMaskIntoConstraints = false
        bigActionButton.layer.cornerRadius = 43
        bigActionButton.addTarget(self, action: #selector(handleBigTap), for: .touchUpInside)
        addSubview(bigActionButton)

        liveWaveform.translatesAutoresizingMaskIntoConstraints = false
        liveWaveform.isHidden = true
        liveWaveform.isUserInteractionEnabled = false
        addSubview(liveWaveform)

        waveformTapButton.translatesAutoresizingMaskIntoConstraints = false
        waveformTapButton.isHidden = true
        waveformTapButton.accessibilityLabel = "Arrêter la dictée"
        waveformTapButton.addTarget(self, action: #selector(handleBigTap), for: .touchUpInside)
        addSubview(waveformTapButton)

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.isHidden = true
        addSubview(spinner)

        bottomRow.axis = .horizontal
        bottomRow.spacing = 6
        bottomRow.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bottomRow)

        abcButton.setTitle("ABC", for: .normal)
        abcButton.accessibilityIdentifier = "voicePadABC"
        abcButton.addTarget(self, action: #selector(handleABCTap), for: .touchUpInside)

        globeButton.addTarget(self, action: #selector(handleGlobeTap), for: .touchUpInside)
        spaceButton.setTitle("TalkFlow", for: .normal)
        spaceButton.addTarget(self, action: #selector(handleSpaceTap), for: .touchUpInside)
        backspaceButton.addTarget(self, action: #selector(handleBackspaceTap), for: .touchUpInside)
        returnButton.addTarget(self, action: #selector(handleReturnTap), for: .touchUpInside)
        for btn in [spaceButton, backspaceButton, returnButton] {
            btn.addTarget(self, action: #selector(handleBottomKeyDown), for: .touchDown)
        }

        for btn in [abcButton, globeButton, soloGlobeButton, spaceButton, backspaceButton, returnButton] {
            btn.layer.cornerRadius = 8.5
            btn.layer.cornerCurve = .continuous
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.heightAnchor.constraint(equalToConstant: 43).isActive = true
        }

        soloGlobeButton.isHidden = true
        soloGlobeButton.accessibilityLabel = "Changer de clavier"
        soloGlobeButton.addTarget(self, action: #selector(handleGlobeTap), for: .touchUpInside)
        addSubview(soloGlobeButton)

        bottomRow.addArrangedSubview(abcButton)
        bottomRow.addArrangedSubview(globeButton)
        bottomRow.addArrangedSubview(spaceButton)
        bottomRow.addArrangedSubview(backspaceButton)
        bottomRow.addArrangedSubview(returnButton)

        NSLayoutConstraint.activate([
            bigActionButton.centerXAnchor.constraint(equalTo: centerXAnchor),
            bigActionButton.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -24),
            bigActionButton.widthAnchor.constraint(equalToConstant: 86),
            bigActionButton.heightAnchor.constraint(equalToConstant: 86),

            liveWaveform.centerXAnchor.constraint(equalTo: bigActionButton.centerXAnchor),
            liveWaveform.centerYAnchor.constraint(equalTo: bigActionButton.centerYAnchor),
            liveWaveform.heightAnchor.constraint(equalToConstant: 56),

            waveformTapButton.centerXAnchor.constraint(equalTo: bigActionButton.centerXAnchor),
            waveformTapButton.centerYAnchor.constraint(equalTo: bigActionButton.centerYAnchor),
            waveformTapButton.widthAnchor.constraint(equalToConstant: 160),
            waveformTapButton.heightAnchor.constraint(equalToConstant: 76),

            spinner.centerXAnchor.constraint(equalTo: bigActionButton.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: bigActionButton.centerYAnchor),

            bottomRow.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomRow.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomRow.bottomAnchor.constraint(equalTo: bottomAnchor),

            abcButton.widthAnchor.constraint(equalToConstant: 70),
            globeButton.widthAnchor.constraint(equalToConstant: 42),
            backspaceButton.widthAnchor.constraint(equalToConstant: 46),
            returnButton.widthAnchor.constraint(equalToConstant: 70),

            soloGlobeButton.centerXAnchor.constraint(equalTo: centerXAnchor),
            soloGlobeButton.bottomAnchor.constraint(equalTo: bottomAnchor),
            soloGlobeButton.widthAnchor.constraint(equalToConstant: 52),
        ])
        applyTypingToggleVisibility()
    }

    /// Dedicated `TalkFlow Voix` shows only the record button and the globe key:
    /// no space / backspace / return / ABC keys since there is no letter grid.
    private func applyTypingToggleVisibility() {
        abcButton.isHidden = !allowsTypingToggle
        spaceButton.isHidden = !allowsTypingToggle
        backspaceButton.isHidden = !allowsTypingToggle
        returnButton.isHidden = !allowsTypingToggle
        bottomRow.isHidden = !allowsTypingToggle
        globeButton.isHidden = !allowsTypingToggle || !currentNeedsGlobe
        soloGlobeButton.isHidden = allowsTypingToggle || !currentNeedsGlobe
    }

    func update(mode: KeyboardDictationMode, needsGlobe: Bool, hasFullAccess: Bool) {
        let enteringRecording = (mode == .recording && currentMode != .recording)
        currentMode = mode
        currentNeedsGlobe = needsGlobe
        applyTypingToggleVisibility()
        let showLiveWave = (mode == .recording) && hasFullAccess
        // `.starting` keeps the big button visible as a Stop/cancel target until the mic is live.
        bigActionButton.isHidden = (mode != .idle && mode != .starting) || !hasFullAccess
        liveWaveform.isHidden = !showLiveWave
        waveformTapButton.isHidden = !showLiveWave
        if enteringRecording || !showLiveWave {
            liveWaveform.reset()
        }
        spinner.isHidden = mode != .transcribing
        if mode == .transcribing {
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
        }
        applyTheme()
    }

    func pushAudioLevel(_ normalizedPower: Float) {
        guard currentMode == .recording else { return }
        liveWaveform.pushLevel(normalizedPower)
    }

    private func applyTheme() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let weight: UIFont.Weight = traitCollection.legibilityWeight == .bold ? .semibold : .medium
        let symWeight: UIImage.SymbolWeight = traitCollection.legibilityWeight == .bold ? .semibold : .medium
        let keyCapBg = isDark ? UIColor(white: 1.0, alpha: 0.25) : UIColor(white: 1.0, alpha: 0.96)
        let specialBg = isDark ? UIColor(white: 1.0, alpha: 0.13) : UIColor(red: 0.68, green: 0.70, blue: 0.74, alpha: 0.92)
        let fg: UIColor = isDark ? .white : .black

        liveWaveform.setBarColor(fg)

        if currentMode == .recording || currentMode == .starting {
            bigActionButton.backgroundColor = .systemRed
            bigActionButton.tintColor = .white
            bigActionButton.setImage(
                UIImage(systemName: "stop.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 30, weight: .bold)),
                for: .normal
            )
        } else {
            bigActionButton.backgroundColor = isDark ? .white : .black
            bigActionButton.tintColor = isDark ? .black : .white
            bigActionButton.setImage(
                UIImage(systemName: "mic.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 34, weight: .semibold)),
                for: .normal
            )
        }

        abcButton.backgroundColor = specialBg
        abcButton.setTitleColor(fg, for: .normal)
        abcButton.titleLabel?.font = .systemFont(ofSize: 16, weight: weight)

        let symCfg = UIImage.SymbolConfiguration(pointSize: 18, weight: symWeight)
        globeButton.backgroundColor = specialBg
        globeButton.tintColor = fg
        globeButton.setImage(UIImage(systemName: "globe", withConfiguration: symCfg), for: .normal)
        soloGlobeButton.backgroundColor = specialBg
        soloGlobeButton.tintColor = fg
        soloGlobeButton.setImage(UIImage(systemName: "globe", withConfiguration: symCfg), for: .normal)

        spaceButton.backgroundColor = keyCapBg
        spaceButton.setTitleColor(fg.withAlphaComponent(0.85), for: .normal)
        spaceButton.titleLabel?.font = .systemFont(ofSize: 15.5, weight: weight)

        backspaceButton.backgroundColor = specialBg
        backspaceButton.tintColor = fg
        backspaceButton.setImage(UIImage(systemName: "delete.left", withConfiguration: symCfg), for: .normal)

        returnButton.backgroundColor = specialBg
        returnButton.tintColor = fg
        returnButton.setImage(UIImage(systemName: "return", withConfiguration: symCfg), for: .normal)
    }

    @objc private func handleBigTap() {
        if currentMode == .recording || currentMode == .starting {
            onStopDictation?()
        } else {
            onMicTap?()
        }
    }

    @objc private func handleABCTap() { onToggleTypingMode?() }
    @objc private func handleGlobeTap() { onNextKeyboard?() }
    @objc private func handleBottomKeyDown() { onKeyDownFeedback?() }
    @objc private func handleSpaceTap() { onSpaceTap?() }
    @objc private func handleBackspaceTap() { onBackspaceTap?() }
    @objc private func handleReturnTap() { onReturnTap?() }
}

/// Pure UIKit scrolling multi-bar live voice waveform (zero SwiftUI overhead).
/// Mirrors TalkFlowMac's floating HUD waveform so the iPhone keyboard reacts dynamically to speech.
final class NativeWaveformBarsView: UIView {
    private let barCount: Int
    private let barWidth: CGFloat
    private let barSpacing: CGFloat
    private let maxBarHeight: CGFloat
    private let minBarHeight: CGFloat
    private var barViews: [UIView] = []
    private var levels: [CGFloat]

    init(barCount: Int, barWidth: CGFloat, barSpacing: CGFloat, maxHeight: CGFloat) {
        self.barCount = max(3, barCount)
        self.barWidth = barWidth
        self.barSpacing = barSpacing
        self.maxBarHeight = maxHeight
        self.minBarHeight = max(4.0, maxHeight * 0.17)
        self.levels = Array(repeating: 0.08, count: max(3, barCount))
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear

        for _ in 0..<self.barCount {
            let bar = UIView()
            bar.backgroundColor = .label
            bar.layer.cornerRadius = barWidth / 2.0
            bar.layer.cornerCurve = .continuous
            addSubview(bar)
            barViews.append(bar)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: CGSize {
        let width = CGFloat(barCount) * barWidth + CGFloat(max(0, barCount - 1)) * barSpacing
        return CGSize(width: width, height: maxBarHeight)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyBarFrames()
    }

    func setBarColor(_ color: UIColor) {
        for bar in barViews {
            bar.backgroundColor = color
        }
    }

    func reset() {
        levels = Array(repeating: 0.08, count: barCount)
        applyBarFrames()
    }

    func pushLevel(_ normalizedPower: Float) {
        let clamped = CGFloat(max(0.08, min(1.0, normalizedPower)))
        levels.removeFirst()
        levels.append(clamped)
        UIView.animate(withDuration: 0.08, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
            self.applyBarFrames()
        }
    }

    private func applyBarFrames() {
        let totalW = CGFloat(barCount) * barWidth + CGFloat(max(0, barCount - 1)) * barSpacing
        let startX = (bounds.width - totalW) / 2.0
        let midY = bounds.height / 2.0
        let effectiveMax = min(maxBarHeight, bounds.height > 0 ? bounds.height : maxBarHeight)

        for (index, bar) in barViews.enumerated() {
            let level = index < levels.count ? levels[index] : 0.08
            // Subtle center-weighted envelope so waveform curves naturally like Apple / Wispr Flow
            let centerDist = abs(CGFloat(index) - CGFloat(barCount - 1) / 2.0) / max(1.0, CGFloat(barCount - 1) / 2.0)
            let envelope = 1.0 - 0.25 * centerDist
            let h = max(minBarHeight, min(effectiveMax, minBarHeight + (effectiveMax - minBarHeight) * level * envelope))
            let x = startX + CGFloat(index) * (barWidth + barSpacing)
            bar.frame = CGRect(x: x, y: midY - h / 2.0, width: barWidth, height: h)
        }
    }
}

/// Horizontal scroll view whose buttons still let a drag scroll the bar.
/// By default UIScrollView refuses to cancel touches that start on a UIControl,
/// so a bar made only of buttons could never be swiped.
final class ButtonFriendlyScrollView: UIScrollView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        canCancelContentTouches = true
        if #available(iOS 26.0, *) {
            // The bar touches the keyboard's edge: the system edge effect would blur its buttons.
            for effect in [topEdgeEffect, bottomEdgeEffect, leftEdgeEffect, rightEdgeEffect] {
                effect.isHidden = true
            }
        }
    }

    override func touchesShouldCancel(in view: UIView) -> Bool {
        true
    }
}
