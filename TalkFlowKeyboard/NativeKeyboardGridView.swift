import TalkFlowCore
import CoreText
import UIKit

enum NativeKeyAction: Equatable, Sendable {
    case character(String)
    case insertString(String)
    case shift
    case symbolSubpage
    case backspace
    case pageToggle
    case globe
    case space
    case returnKey
    /// AZERTY accent / apostrophe key right of `n` (`AccentKeyLogic`).
    case accentKey
}

/// Pure UIKit 120 Hz multi-touch keyboard grid — zero SwiftUI wrappers in the touch path.
///
/// Key properties matching Apple's native `UIKeyboardImpl`:
/// - Direct `UIView` touch routing (`isMultipleTouchEnabled = true`, `isExclusiveTouch = false`)
///   tracking every simultaneous finger independently (`activeTouches`, `pendingCommits`).
/// - Release-commit with instant two-thumb rollover (K1): single-finger slide-to-correct,
///   clean long-press accent insertion without flash, Shift chord/slide, and 123-to-digit slide.
/// - Dynamic bigram-weighted Voronoi nearest-key resolution in inter-key gaps (K5).
/// - Full host field traits: return key label/enabled state, email/URL/Twitter/numpad layouts, dark appearance (K2).
/// - System-respecting input click audio via `UIInputViewAudioFeedback` (K5).
final class NativeKeyboardGridView: UIView, UIInputViewAudioFeedback {
    static let gridHeight: CGFloat = 4 * 43.0 + 3 * 11.0 // 205 pt (Apple: row pitch 54)

    /// Required by `UIInputViewAudioFeedback` so `UIDevice.current.playInputClick()` works when visible (K5).
    var enableInputClicksWhenVisible: Bool { true }

    var timings: KeyboardTimings = .default

    var onCharacterTap: ((String) -> Void)?
    var onCharacterTapWithPoint: ((String, KeyboardTouchPoint?) -> Void)?
    var onInsertString: ((String) -> Void)?
    /// Fired on touch-down for letters, Space and string keys (or on release for slid-in keys) so the host
    /// can play its haptic exactly once, in sync with the input click.
    var onKeyDownFeedback: (() -> Void)?
    /// Accent / symbol callout pick, to be inserted literally (no smart punctuation rewrite).
    var onCalloutSelection: ((String) -> Void)?
    var onAccentReplace: ((String) -> Void)?
    var onShiftTap: (() -> Void)?
    var onShiftChordEnd: (() -> Void)?
    var onSpaceTap: (() -> Void)?
    var onBackspaceTap: (() -> Void)?
    var onBackspaceHoldStart: (() -> Void)?
    var onBackspaceHoldEnd: (() -> Void)?
    var onReturnTap: (() -> Void)?
    var onNextKeyboard: (() -> Void)?
    var onGlobeLongPress: ((UIView, UIEvent) -> Void)?
    var onPageChange: ((KeyboardPage) -> Void)?
    var onTrackpadStart: (() -> Void)?
    var onTrackpadMove: ((Int) -> Void)?
    var onTrackpadEnd: (() -> Void)?
    var onAccentKeyTap: (() -> Void)?

    /// Context of the accent key (`AccentKeyLogic`): label and long-press options follow the text before the cursor.
    private var accentKeyShowsAcute = true
    private var accentKeyCalloutOptions: [String] = ["'"]
    private var accentCalloutFromAccentKey = false

    private(set) var layoutMode: KeyboardLayoutMode = .azerty
    private(set) var page: KeyboardPage = .letters
    private(set) var shift: ShiftState = .once
    private(set) var needsInputModeSwitchKey: Bool = false
    private(set) var inputProfile: KeyboardInputProfile = .standard
    private(set) var returnKeyStyle: KeyboardReturnKeyStyle = .default
    private(set) var isReturnKeyEnabled: Bool = true
    private(set) var forcedAppearance: KeyboardColorAppearance = .default

    /// Dynamic context for bigram-weighted Voronoi hit targets (K5).
    private var previousCharacterForBias: Character?
    private var languageProbabilitiesForBias = LanguageProbabilities(french: 0.5)

    /// True while the user is physically holding the Shift key (enables Shift chord: Shift + a + b -> AB).
    var isShiftKeyHeld: Bool {
        activeShiftTouchID != nil
    }

    private struct PendingKeyTouch {
        var key: KeyCapView
        var touchPoint: KeyboardTouchPoint?
        var shiftAtTouch: ShiftState
        var sequence: UInt64
        var feedbackFired: Bool
    }

    private var rowKeys: [[KeyCapView]] = []
    private var allKeys: [KeyCapView] = []
    /// Bigram hit-target bonus per key (same indices as `allKeys`), `nil` when no bias applies.
    private var keyHitBiases: [CGFloat?] = []
    private var activeTouches: [ObjectIdentifier: KeyCapView] = [:]
    private var pendingCommits: [ObjectIdentifier: PendingKeyTouch] = [:]
    private var touchSequenceCounter: UInt64 = 0
    private var activeShiftTouchID: ObjectIdentifier?
    private var shiftChordUsedLetter = false
    /// Shift was already armed (`.once`) at touch-down: only a tap without slide disarms it, on release.
    private var shiftTapDeferred = false
    private var lastShiftDownAt: CFTimeInterval = 0
    private var activePageToggleTouchID: ObjectIdentifier?
    private var pageToggleWasDraggedToKey = false
    private var activePopups: [ObjectIdentifier: KeyPressPopupView] = [:]
    private var popupPool: [KeyPressPopupView] = []
    private var accentCalloutPopup: AccentCalloutPopupView?
    private var accentTouchID: ObjectIdentifier?
    private var accentOriginalChar: String?
    private var accentAnchorFrame: CGRect = .zero
    private let accentSelectionHaptic = UISelectionFeedbackGenerator()
    private var longPressTimers: [ObjectIdentifier: Timer] = [:]
    private var globeLongPressFiredTouches = Set<ObjectIdentifier>()
    private var backspaceLongPressActive = false
    private var pendingSpaceTouchID: ObjectIdentifier?
    private var trackpadTouchID: ObjectIdentifier?
    private var trackpadLastX: CGFloat = 0
    private var trackpadResidualX: CGFloat = 0

    /// Visual padding inside the edge-to-edge touch canvas so outer margins still capture touches (zero dead zones).
    var contentInsets: UIEdgeInsets = .zero {
        didSet { setNeedsLayout() }
    }

    /// Landscape iPhone (`verticalSizeClass == .compact`): key height shrinks to fit the available grid height.
    var isCompactHeight: Bool = false {
        didSet {
            if oldValue != isCompactHeight { setNeedsLayout() }
        }
    }

    private let hGap: CGFloat = 6.0
    private var vGap: CGFloat = 11.0
    private var keyHeight: CGFloat = 43.0
    private var modifierWidth: CGFloat = 46.0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        isExclusiveTouch = false
        clipsToBounds = false
        // Near-zero alpha (visually invisible, guarantees remote UIInputView compositor hit-testing in gaps)
        backgroundColor = UIColor.black.withAlphaComponent(0.004)

        registerForTraitChanges([
            UITraitUserInterfaceStyle.self,
            UITraitLegibilityWeight.self,
            UITraitPreferredContentSizeCategory.self,
            UITraitAccessibilityContrast.self,
        ]) { (self: NativeKeyboardGridView, _) in
            self.applyThemeAndFontsToAllKeys()
        }

        rebuildKeys()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateConfiguration(
        layoutMode: KeyboardLayoutMode,
        page: KeyboardPage,
        shift: ShiftState,
        needsInputModeSwitchKey: Bool,
        inputProfile: KeyboardInputProfile = .standard,
        returnKeyStyle: KeyboardReturnKeyStyle = .default,
        isReturnKeyEnabled: Bool = true,
        appearance: KeyboardColorAppearance = .default
    ) {
        let structureChanged =
            self.layoutMode != layoutMode ||
            self.page != page ||
            self.needsInputModeSwitchKey != needsInputModeSwitchKey ||
            self.inputProfile != inputProfile

        let shiftChanged = self.shift != shift
        let chromeChanged =
            self.returnKeyStyle != returnKeyStyle ||
            self.isReturnKeyEnabled != isReturnKeyEnabled ||
            self.forcedAppearance != appearance

        self.layoutMode = layoutMode
        self.page = page
        self.shift = shift
        self.needsInputModeSwitchKey = needsInputModeSwitchKey
        self.inputProfile = inputProfile
        self.returnKeyStyle = returnKeyStyle
        self.isReturnKeyEnabled = isReturnKeyEnabled
        self.forcedAppearance = appearance

        switch appearance {
        case .dark: overrideUserInterfaceStyle = .dark
        case .light: overrideUserInterfaceStyle = .light
        case .default: overrideUserInterfaceStyle = .unspecified
        }

        if structureChanged {
            cancelAllActiveTouches()
            rebuildKeys()
            setNeedsLayout()
        } else if chromeChanged {
            applyThemeAndFontsToAllKeys()
        } else if shiftChanged {
            updateShiftAppearanceInPlace()
        }
    }

    /// Updates dynamic hit-target context (previous character + FR/EN probabilities) for Voronoi weighting (K5).
    func updateHitTargetContext(previousCharacter: Character?, languageProbabilities: LanguageProbabilities) {
        guard previousCharacter != previousCharacterForBias || languageProbabilities != languageProbabilitiesForBias else {
            return
        }
        self.previousCharacterForBias = previousCharacter
        self.languageProbabilitiesForBias = languageProbabilities
        recomputeHitBiases()
    }

    /// Precomputes bigram bonuses once per context change so `nearestKey` stays allocation-free in `touchesMoved`.
    private func recomputeHitBiases() {
        let applies = page == .letters && !inputProfile.isNumericPad
        keyHitBiases = allKeys.map { key in
            guard applies, case .character(let base) = key.action, base.count == 1 else { return nil }
            return CGFloat(
                CharacterBigramModel.hitTargetBiasPoints(
                    candidate: base,
                    after: previousCharacterForBias,
                    languageProbabilities: languageProbabilitiesForBias,
                    maxBonusPoints: 5.5
                )
            )
        }
    }

    /// Refreshes the accent key label (`´` or `'`) and its long-press options from the text before the cursor.
    func updateAccentKeyContext(contextBefore: String?) {
        let showsAcute = AccentKeyLogic.showsAcuteLabel(contextBefore: contextBefore)
        accentKeyCalloutOptions = AccentKeyLogic.longPressOptions(contextBefore: contextBefore)
        guard showsAcute != accentKeyShowsAcute else { return }
        accentKeyShowsAcute = showsAcute
        if let key = allKeys.first(where: { $0.action == .accentKey }) {
            configureAccentKey(key, style: currentVisualStyle())
        }
    }

    func setShift(_ newShift: ShiftState) {
        guard shift != newShift else { return }
        shift = newShift
        updateShiftAppearanceInPlace()
    }

    func setPage(_ newPage: KeyboardPage) {
        guard page != newPage else { return }
        page = newPage
        cancelAllActiveTouches()
        rebuildKeys()
        setNeedsLayout()
    }

    private func switchPagePreservingToggleTouch(_ newPage: KeyboardPage, toggleTouchID: ObjectIdentifier) {
        guard page != newPage else { return }
        page = newPage
        // Dismiss any popups/timers except the active 123 slide touch
        for (tid, timer) in longPressTimers where tid != toggleTouchID {
            timer.invalidate()
        }
        longPressTimers = longPressTimers.filter { $0.key == toggleTouchID }
        for tid in Array(activePopups.keys) where tid != toggleTouchID {
            dismissKeyPopup(for: tid, immediate: true)
        }
        pendingCommits.removeValue(forKey: toggleTouchID)
        rebuildKeys()
        layoutIfNeeded()
        setNeedsLayout()
        if let toggleKey = allKeys.first(where: { $0.action == .pageToggle }) {
            activeTouches[toggleTouchID] = toggleKey
            toggleKey.setHighlighted(true)
        }
    }

    // MARK: - Key Construction & In-Place Shift Updates

    private func rebuildKeys() {
        for key in allKeys {
            key.removeFromSuperview()
        }
        rowKeys.removeAll()
        allKeys.removeAll()

        if inputProfile.isNumericPad {
            let padRows = KeyboardLayoutEngine.numericPadRows(for: inputProfile)
            let r0 = padRows[0].map { makeKey(action: .character($0)) }
            let r1 = padRows[1].map { makeKey(action: .character($0)) }
            let r2 = padRows[2].map { makeKey(action: .character($0)) }
            var r3: [KeyCapView] = []
            if needsInputModeSwitchKey {
                r3.append(makeKey(action: .globe))
            }
            let bottomLeft = padRows[3][0]
            if !bottomLeft.isEmpty {
                r3.append(makeKey(action: .character(bottomLeft)))
            }
            r3.append(makeKey(action: .character("0")))
            r3.append(makeKey(action: .backspace))

            rowKeys = [r0, r1, r2, r3]
            allKeys = r0 + r1 + r2 + r3
            for key in allKeys {
                addSubview(key)
            }
            accessibilityElements = allKeys
            recomputeHitBiases()
            applyThemeAndFontsToAllKeys()
            return
        }

        let rows = KeyboardLayoutEngine.rows(for: page, layout: layoutMode)

        // Row 0
        let r0 = rows[0].map { makeKey(action: .character($0)) }
        // Row 1
        let r1 = rows[1].map { makeKey(action: .character($0)) }
        // Row 2
        var r2: [KeyCapView] = []
        r2.append(makeKey(action: page == .letters ? .shift : .symbolSubpage))
        r2.append(contentsOf: rows[2].map { makeKey(action: .character($0)) })
        if KeyboardLayoutEngine.hasAccentKey(page: page, layout: layoutMode) {
            r2.append(makeKey(action: .accentKey))
        }
        r2.append(makeKey(action: .backspace))
        // Row 3: Contextual bottom bar driven by KeyboardFieldContext (K6.1)
        let fieldContext = inputProfile.fieldContext
        let bottomTokens = KeyboardLayoutEngine.bottomRowTokens(
            for: fieldContext,
            needsGlobe: needsInputModeSwitchKey
        )
        var r3: [KeyCapView] = []
        for token in bottomTokens {
            switch token {
            case "123": r3.append(makeKey(action: .pageToggle))
            case "globe": r3.append(makeKey(action: .globe))
            case "space": r3.append(makeKey(action: .space))
            case "return": r3.append(makeKey(action: .returnKey))
            default: r3.append(makeKey(action: .insertString(token)))
            }
        }

        rowKeys = [r0, r1, r2, r3]
        allKeys = r0 + r1 + r2 + r3

        for key in allKeys {
            addSubview(key)
        }
        accessibilityElements = allKeys
        recomputeHitBiases()
        applyThemeAndFontsToAllKeys()
    }

    private func makeKey(action: NativeKeyAction) -> KeyCapView {
        let key = KeyCapView(action: action)
        key.isUserInteractionEnabled = false
        return key
    }

    /// Ultra-fast (~0.02 ms) in-place update of letter casing & Shift key appearance — zero view rebuilds.
    private func updateShiftAppearanceInPlace() {
        let style = currentVisualStyle()
        for key in allKeys {
            switch key.action {
            case .character(let base):
                if page == .letters {
                    let display = KeyboardLayoutEngine.displayCharacter(base, shift: shift)
                    let font = shift.isUppercased ? style.uppercaseFont : style.lowercaseFont
                    key.updateLabel(text: display, font: font, fgColor: style.fgColor, lift: shift.isUppercased ? 0.8 : 2)
                    key.accessibilityLabel = display
                }
            case .shift:
                configureShiftKey(key, style: style)
            default:
                break
            }
        }
    }

    /// Glyph drawn on the key, like Apple: curly quotes and a centered asterisk. The typed character is unchanged.
    private static func keycapGlyph(_ character: String) -> String {
        switch character {
        case "'": "\u{2019}"
        case "\"": "\u{201D}"
        case "*": "\u{2217}"
        default: character
        }
    }

    private func applyThemeAndFontsToAllKeys() {
        let style = currentVisualStyle()
        for key in allKeys {
            key.applyChrome(cornerRadius: 8.5, borderColor: style.borderColor)
            switch key.action {
            case .character(let base):
                let display = page == .letters
                    ? KeyboardLayoutEngine.displayCharacter(base, shift: shift)
                    : base
                let isLowercase = page == .letters && !shift.isUppercased
                let font = isLowercase ? style.lowercaseFont : (page == .letters ? style.uppercaseFont : style.symbolFont)
                key.setColors(normal: style.keyColor, highlighted: style.highlightColor)
                key.updateLabel(text: Self.keycapGlyph(display), font: font, fgColor: style.fgColor, lift: isLowercase ? 2 : 0.8)
                key.accessibilityLabel = display
                key.accessibilityIdentifier = "key_\(base)"
                key.accessibilityTraits = .keyboardKey

            case .insertString(let value):
                key.setColors(normal: style.keyColor, highlighted: style.highlightColor)
                key.updateLabel(text: value, font: style.specialFont, fgColor: style.fgColor)
                key.accessibilityLabel = value
                key.accessibilityIdentifier = "key_\(value)"
                key.accessibilityTraits = .keyboardKey

            case .shift:
                configureShiftKey(key, style: style)

            case .accentKey:
                configureAccentKey(key, style: style)

            case .symbolSubpage:
                let title = page == .numbers ? "#+=" : "123"
                key.setColors(normal: style.keyColor, highlighted: style.highlightColor)
                key.updateLabel(text: title, font: style.subpageFont, fgColor: style.fgColor)
                key.accessibilityLabel = page == .numbers ? "Symboles supplémentaires" : "Chiffres"
                key.accessibilityIdentifier = "key_subpage"
                key.accessibilityTraits = .button

            case .backspace:
                key.setColors(normal: style.keyColor, highlighted: style.highlightColor)
                key.updateSymbol(name: "delete.left", config: style.symbolConfig, fgColor: style.fgColor)
                key.accessibilityLabel = "Supprimer"
                key.accessibilityIdentifier = "key_backspace"
                key.accessibilityTraits = .button

            case .pageToggle:
                let title = page == .letters ? "123" : "ABC"
                key.setColors(normal: style.keyColor, highlighted: style.highlightColor)
                key.updateLabel(text: title, font: style.specialFont, fgColor: style.fgColor)
                key.accessibilityLabel = page == .letters ? "Chiffres et symboles" : "Lettres"
                key.accessibilityIdentifier = "key_123"
                key.accessibilityTraits = .button

            case .globe:
                key.setColors(normal: style.keyColor, highlighted: style.highlightColor)
                key.updateSymbol(name: "globe", config: style.symbolConfig, fgColor: style.fgColor)
                key.accessibilityLabel = "Changer de clavier"
                key.accessibilityIdentifier = "key_globe"
                key.accessibilityTraits = .button

            case .space:
                key.setColors(normal: style.keyColor, highlighted: style.highlightColor)
                key.updateLabel(text: "", font: style.specialFont, fgColor: style.fgColor)
                key.accessibilityLabel = "Espace"
                key.accessibilityIdentifier = "key_space"
                key.accessibilityTraits = .keyboardKey

            case .returnKey:
                let isProminent = returnKeyStyle.isProminentAction && isReturnKeyEnabled
                let bg = isProminent ? UIColor.systemBlue : style.keyColor
                let hl = isProminent ? UIColor.systemBlue.withAlphaComponent(0.75) : style.highlightColor
                let fg: UIColor = {
                    if !isReturnKeyEnabled {
                        return style.fgColor.withAlphaComponent(0.35)
                    }
                    return isProminent ? .white : style.fgColor
                }()
                key.setColors(normal: bg, highlighted: hl)
                // iOS 27 draws Go/Search/Send as a compact icon, the same size as backspace — not a wide text key.
                key.updateSymbol(name: returnKeySymbolName, config: style.symbolConfig, fgColor: fg)
                key.accessibilityLabel = returnKeyStyle.localizedTitle(locale: .current) ?? "Retour"
                key.accessibilityIdentifier = "key_return"
                var traits: UIAccessibilityTraits = .button
                if !isReturnKeyEnabled {
                    traits.insert(.notEnabled)
                }
                key.accessibilityTraits = traits
            }
        }
    }

    private var returnKeySymbolName: String {
        switch returnKeyStyle {
        case .search, .google, .yahoo: "magnifyingglass"
        case .done: "checkmark"
        case .send: "paperplane.fill"
        case .next, .continue: "arrow.right.to.line"
        case .go, .join, .route, .emergencyCall: "arrow.right"
        case .default: "return"
        }
    }

    private func configureShiftKey(_ key: KeyCapView, style: VisualStyle) {
        let iconName: String = switch shift {
        case .off: "shift"
        case .once: "shift.fill"
        case .capsLock: "capslock.fill"
        }
        let label: String = switch shift {
        case .off: "Majuscule"
        case .once: "Majuscule activée"
        case .capsLock: "Verrouillage majuscules activé"
        }
        // Apple: the active shift keeps the common key color, only the symbol is filled.
        key.setColors(normal: style.keyColor, highlighted: style.highlightColor)
        key.updateSymbol(name: iconName, config: style.symbolConfig, fgColor: style.fgColor)
        key.accessibilityLabel = label
        key.accessibilityIdentifier = "key_shift"
        var traits: UIAccessibilityTraits = .button
        if shift.isUppercased { traits.insert(.selected) }
        key.accessibilityTraits = traits
    }

    private func configureAccentKey(_ key: KeyCapView, style: VisualStyle) {
        key.setColors(normal: style.keyColor, highlighted: style.highlightColor)
        // Typographic look: the acute accent `´` or the apostrophe `'` (a straight one is inserted either way).
        let title = accentKeyShowsAcute ? "\u{00B4}" : "\u{2019}"
        key.updateLabel(text: title, font: style.lowercaseFont, fgColor: style.fgColor, lift: 2)
        key.accessibilityLabel = accentKeyShowsAcute ? "Accent" : "Apostrophe"
        key.accessibilityIdentifier = "key_accent"
        key.accessibilityTraits = .keyboardKey
    }

    // MARK: - Exact iOS 27 Pixel Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        guard rowKeys.count == 4, bounds.width > 0 else { return }

        let leftX = contentInsets.left
        let topY = contentInsets.top
        let totalWidth = max(240, bounds.width - contentInsets.left - contentInsets.right)

        if isCompactHeight {
            vGap = 7.0
            let availableHeight = bounds.height - contentInsets.top - contentInsets.bottom
            keyHeight = max(26.0, min(43.0, (availableHeight - 3 * vGap) / 4.0))
        } else {
            vGap = 11.0
            keyHeight = 43.0
        }

        // Dedicated 3-column numeric keypad layout for .numberPad / .decimalPad / .phonePad (K2)
        if inputProfile.isNumericPad {
            let colW = (totalWidth - 2 * hGap) / 3.0
            for rowIdx in 0..<3 {
                let y = topY + CGFloat(rowIdx) * (keyHeight + vGap)
                for (colIdx, key) in rowKeys[rowIdx].enumerated() {
                    key.frame = CGRect(
                        x: leftX + CGFloat(colIdx) * (colW + hGap),
                        y: y,
                        width: colW,
                        height: keyHeight
                    )
                }
            }
            let r3 = rowKeys[3]
            let r3Y = topY + 3 * (keyHeight + vGap)
            // Bottom row: [optional globe, optional left symbol, "0", backspace]
            if r3.count == 4 {
                let halfLeft = (colW - hGap) / 2.0
                r3[0].frame = CGRect(x: leftX, y: r3Y, width: halfLeft, height: keyHeight)
                r3[1].frame = CGRect(x: leftX + halfLeft + hGap, y: r3Y, width: halfLeft, height: keyHeight)
                r3[2].frame = CGRect(x: leftX + colW + hGap, y: r3Y, width: colW, height: keyHeight)
                r3[3].frame = CGRect(x: leftX + 2 * (colW + hGap), y: r3Y, width: colW, height: keyHeight)
            } else if r3.count == 3 {
                r3[0].frame = CGRect(x: leftX, y: r3Y, width: colW, height: keyHeight)
                r3[1].frame = CGRect(x: leftX + colW + hGap, y: r3Y, width: colW, height: keyHeight)
                r3[2].frame = CGRect(x: leftX + 2 * (colW + hGap), y: r3Y, width: colW, height: keyHeight)
            } else if r3.count == 2 {
                // Only "0" (centered) and Backspace (right)
                r3[0].frame = CGRect(x: leftX + colW + hGap, y: r3Y, width: colW, height: keyHeight)
                r3[1].frame = CGRect(x: leftX + 2 * (colW + hGap), y: r3Y, width: colW, height: keyHeight)
            }
            return
        }

        let letterW = max(24, (totalWidth - 9 * hGap) / 10.0)
        // Shift/Backspace/Return scale with the letters on narrow widths (one-handed mode, small phones).
        // Apple: shift / backspace are 44.5 pt at 402 pt wide (1.33 letter widths).
        modifierWidth = min(46.0, max(34.0, (letterW * 1.33 * 2).rounded() / 2))
        let widthScale = totalWidth / 388.0

        // Row 0: 10 uniform keys
        let r0 = rowKeys[0]
        for (i, key) in r0.enumerated() {
            key.frame = CGRect(x: leftX + CGFloat(i) * (letterW + hGap), y: topY, width: letterW, height: keyHeight)
        }

        // Row 1: 10 aligned keys (AZERTY/numbers) or 9 centered keys (QWERTY)
        let r1 = rowKeys[1]
        let r1Y = topY + keyHeight + vGap
        let r1TotalW = CGFloat(r1.count) * letterW + CGFloat(max(0, r1.count - 1)) * hGap
        let r1StartX = leftX + (totalWidth - r1TotalW) / 2.0
        for (i, key) in r1.enumerated() {
            key.frame = CGRect(x: r1StartX + CGFloat(i) * (letterW + hGap), y: r1Y, width: letterW, height: keyHeight)
        }

        // Row 2: Shift/Subpage + centered letter keys (exact column alignment) + Backspace
        let r2 = rowKeys[2]
        let r2Y = topY + 2 * (keyHeight + vGap)
        if let first = r2.first, let last = r2.last, r2.count >= 2 {
            first.frame = CGRect(x: leftX, y: r2Y, width: modifierWidth, height: keyHeight)
            last.frame = CGRect(x: leftX + totalWidth - modifierWidth, y: r2Y, width: modifierWidth, height: keyHeight)

            let midKeys = Array(r2.dropFirst().dropLast())
            if page == .letters {
                let midTotalW = CGFloat(midKeys.count) * letterW + CGFloat(max(0, midKeys.count - 1)) * hGap
                let midStartX = leftX + (totalWidth - midTotalW) / 2.0
                for (i, key) in midKeys.enumerated() {
                    key.frame = CGRect(x: midStartX + CGFloat(i) * (letterW + hGap), y: r2Y, width: letterW, height: keyHeight)
                }
            } else {
                // Apple: 5 punctuation keys, first at 63.5 pt, pitch 55.4 pt, width 49.4 pt (at 402 pt).
                let symW = 49.4 * widthScale
                let pitch = 55.4 * widthScale
                let startX = leftX + (63.5 - 7.0) * widthScale
                for (i, key) in midKeys.enumerated() {
                    key.frame = CGRect(x: startX + CGFloat(i) * pitch, y: r2Y, width: symW, height: keyHeight)
                }
            }
        }

        // Row 3: Contextual bottom bar driven by KeyboardFieldContext (K6.1 + K6.2 + K6.9)
        let r3 = rowKeys[3]
        let r3Y = topY + 3 * (keyHeight + vGap)
        let fieldContext = inputProfile.fieldContext
        let accessories = fieldContext.bottomRowAccessoryKeys
        let hasAccessories = !accessories.isEmpty
        let hasExtraLeftKey = needsInputModeSwitchKey
        // `.url` row only (the other contexts use `bottomRowWidths`): Return stays backspace-sized.
        let returnW = modifierWidth
        let toggleW: CGFloat = (hasExtraLeftKey || hasAccessories) ? 46 : 42.5 * widthScale
        let leftAuxW: CGFloat = 40

        if fieldContext.showsSpaceBar {
            // Space absorbs the free width so gaps stay uniform; 123 and Return mirror each other.
            let tokens = KeyboardLayoutEngine.bottomRowTokens(
                for: fieldContext,
                needsGlobe: needsInputModeSwitchKey
            )
            let widths = KeyboardLayoutEngine.bottomRowWidths(
                tokens: tokens,
                totalWidth: Double(totalWidth),
                gap: Double(hGap),
                letterWidth: Double(letterW),
                modifierWidth: Double(modifierWidth)
            )
            var x = leftX
            for (offset, width) in widths.enumerated() where offset < r3.count {
                r3[offset].frame = CGRect(x: x, y: r3Y, width: CGFloat(width), height: keyHeight)
                x += CGFloat(width) + hGap
            }
        } else {
            // `.url` mode (K6.1): no wide space bar. `/` and `.` share the center, Return stays backspace-sized.
            var cursorX = leftX
            var idx = 0
            if idx < r3.count, r3[idx].action == .pageToggle {
                r3[idx].frame = CGRect(x: cursorX, y: r3Y, width: toggleW, height: keyHeight)
                cursorX += toggleW + hGap
                idx += 1
            }
            if idx < r3.count, r3[idx].action == .globe {
                r3[idx].frame = CGRect(x: cursorX, y: r3Y, width: leftAuxW, height: keyHeight)
                cursorX += leftAuxW + hGap
                idx += 1
            }
            let middleCount = max(1, r3.count - idx - 1)
            let availableMiddle = max(60, (leftX + totalWidth) - cursorX - returnW - hGap)
            let itemW = (availableMiddle - CGFloat(max(0, middleCount - 1)) * hGap) / CGFloat(middleCount)
            for _ in 0..<middleCount where idx < r3.count - 1 {
                r3[idx].frame = CGRect(x: cursorX, y: r3Y, width: itemW, height: keyHeight)
                cursorX += itemW + hGap
                idx += 1
            }
            if idx < r3.count {
                r3[idx].frame = CGRect(x: leftX + totalWidth - returnW, y: r3Y, width: returnW, height: keyHeight)
            }
        }
    }

    // MARK: - 120 Hz Multi-Touch Voronoi Routing

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, isUserInteractionEnabled, alpha > 0.01 else { return nil }
        return bounds.contains(point) ? self : nil
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // Ignore stray touches while spacebar trackpad cursor mode or accent callout picker is active
        if trackpadTouchID != nil || accentTouchID != nil { return }

        for touch in touches {
            let pt = touch.location(in: self)
            guard let key = nearestKey(to: pt) else { continue }
            if key.action == .returnKey && !isReturnKeyEnabled { continue }
            let tid = ObjectIdentifier(touch)

            // Play the input click + haptic FIRST for the new touch, before any synchronous rollover
            // work (committing the previous character, autocorrect on space, autocap, suggestions)
            // so the feedback lands in sync with the finger even during fast typing.
            if key.action != .globe {
                playKeyDownFeedback()
            }

            // Fast two-thumb rollover (K1): when a second finger touches down (not Shift / 123),
            // commit all pending touches in chronological order so rapid typing never drops or reorders characters!
            if key.action != .shift && key.action != .pageToggle {
                commitAllPendingTouches(excluding: tid)
                if key.action != .space, let pendingID = pendingSpaceTouchID {
                    flushPendingSpace(touchID: pendingID)
                }
            }

            activeTouches[tid] = key
            key.setHighlighted(true)

            switch key.action {
            case .space:
                pendingSpaceTouchID = tid
                trackpadLastX = pt.x
                trackpadResidualX = 0
                scheduleSpaceTrackpadTimer(touchID: tid)

            case .backspace:
                // Backspace fires immediately on touch down (native iOS behavior, K1)
                onBackspaceTap?()
                scheduleLongPressIfNeeded(for: key, touchID: tid, shiftAtTouch: shift, insertedChar: nil)

            case .shift:
                // Shift fires on touch down and supports chord + slide-to-letter (K1). When Shift is already
                // armed (sentence start), disarming waits for release so a slide still types a capital.
                let now = CACurrentMediaTime()
                let isQuickRepeat = now - lastShiftDownAt < timings.doubleTapWindow
                lastShiftDownAt = now
                activeShiftTouchID = tid
                shiftChordUsedLetter = false
                if shift == .once && !isQuickRepeat {
                    shiftTapDeferred = true
                } else {
                    shiftTapDeferred = false
                    onShiftTap?()
                }

            case .pageToggle:
                // Switch immediately on touch down so the user can slide onto a digit/symbol and release to return (K1)
                let next: KeyboardPage = (page == .letters) ? .numbers : .letters
                activePageToggleTouchID = tid
                pageToggleWasDraggedToKey = false
                switchPagePreservingToggleTouch(next, toggleTouchID: tid)
                onPageChange?(next)

            case .character(let base):
                // K1: highlight + key popup + click/haptic on touch down; the character is emitted on release or rollover
                let shiftAtTouch = shift
                let char = page == .letters
                    ? KeyboardLayoutEngine.displayCharacter(base, shift: shiftAtTouch)
                    : base
                let touchPoint = normalizedTouchPoint(for: pt)
                touchSequenceCounter &+= 1
                pendingCommits[tid] = PendingKeyTouch(
                    key: key,
                    touchPoint: touchPoint,
                    shiftAtTouch: shiftAtTouch,
                    sequence: touchSequenceCounter,
                    feedbackFired: true
                )
                showKeyPopup(for: key, character: char, touchID: tid)
                scheduleLongPressIfNeeded(for: key, touchID: tid, shiftAtTouch: shiftAtTouch, insertedChar: char)

            case .insertString(let value):
                touchSequenceCounter &+= 1
                pendingCommits[tid] = PendingKeyTouch(
                    key: key,
                    touchPoint: nil,
                    shiftAtTouch: .off,
                    sequence: touchSequenceCounter,
                    feedbackFired: true
                )
                showKeyPopup(for: key, character: value, touchID: tid)
                scheduleLongPressIfNeeded(for: key, touchID: tid, shiftAtTouch: .off, insertedChar: value, event: event)

            case .globe:
                touchSequenceCounter &+= 1
                pendingCommits[tid] = PendingKeyTouch(
                    key: key,
                    touchPoint: nil,
                    shiftAtTouch: shift,
                    sequence: touchSequenceCounter,
                    feedbackFired: false
                )
                scheduleLongPressIfNeeded(for: key, touchID: tid, shiftAtTouch: shift, insertedChar: nil, event: event)

            case .accentKey:
                touchSequenceCounter &+= 1
                pendingCommits[tid] = PendingKeyTouch(
                    key: key,
                    touchPoint: nil,
                    shiftAtTouch: shift,
                    sequence: touchSequenceCounter,
                    feedbackFired: true
                )
                showKeyPopup(for: key, character: accentKeyShowsAcute ? "\u{00B4}" : "\u{2019}", touchID: tid)
                scheduleLongPressIfNeeded(for: key, touchID: tid, shiftAtTouch: shift, insertedChar: "'")

            case .symbolSubpage, .returnKey:
                touchSequenceCounter &+= 1
                pendingCommits[tid] = PendingKeyTouch(
                    key: key,
                    touchPoint: nil,
                    shiftAtTouch: shift,
                    sequence: touchSequenceCounter,
                    feedbackFired: true
                )
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let tid = ObjectIdentifier(touch)
            let pt = touch.location(in: self)

            if accentTouchID == tid, let callout = accentCalloutPopup {
                // Sliding down past the held key abandons the callout without inserting anything.
                if pt.y > accentAnchorFrame.maxY + 14 {
                    cancelAccentCallout(touchID: tid)
                    continue
                }
                if callout.updateSelection(forPointInParent: pt) {
                    accentSelectionHaptic.selectionChanged()
                }
                continue
            }

            if trackpadTouchID == tid {
                let dx = pt.x - trackpadLastX
                trackpadLastX = pt.x
                trackpadResidualX += dx

                // Smooth Apple-like cursor scrubbing: ~9 pt/char normal, ~6 pt/char on swift drags
                let stepWidth: CGFloat = abs(dx) > 14.0 ? 6.0 : 9.0
                let steps = Int(trackpadResidualX / stepWidth)
                if steps != 0 {
                    trackpadResidualX -= CGFloat(steps) * stepWidth
                    onTrackpadMove?(steps)
                }
                continue
            }

            if pendingSpaceTouchID == tid {
                // Trackpad only engages after the hold delay; a quick slide still types a space on release.
                trackpadLastX = pt.x
                continue
            }

            // K1: Shift -> drag onto letter (slide-to-uppercase)
            if activeShiftTouchID == tid {
                if let current = pendingCommits[tid]?.key, current.frame.insetBy(dx: 4, dy: 4).contains(pt) {
                    continue
                }
                let targetKey = pt.y < -28 ? nil : nearestKey(to: pt)
                if let targetKey, case .character(let base) = targetKey.action {
                    if pendingCommits[tid]?.key !== targetKey {
                        updateHighlightedKey(for: tid, to: targetKey)
                        let char = page == .letters
                            ? KeyboardLayoutEngine.displayCharacter(base, shift: shift)
                            : base
                        touchSequenceCounter &+= 1
                        pendingCommits[tid] = PendingKeyTouch(
                            key: targetKey,
                            touchPoint: normalizedTouchPoint(for: pt),
                            shiftAtTouch: shift,
                            sequence: touchSequenceCounter,
                            feedbackFired: true
                        )
                        shiftChordUsedLetter = true
                        showKeyPopup(for: targetKey, character: char, touchID: tid)
                    }
                } else if targetKey == nil {
                    pendingCommits.removeValue(forKey: tid)
                    dismissKeyPopup(for: tid, immediate: true)
                }
                continue
            }

            // K1: 123 -> drag onto digit/symbol (commits & auto-returns to letters on release)
            if activePageToggleTouchID == tid {
                let targetKey = pt.y < -28 ? nil : nearestKey(to: pt)
                if let targetKey, case .character(let base) = targetKey.action {
                    if pendingCommits[tid]?.key !== targetKey {
                        updateHighlightedKey(for: tid, to: targetKey)
                        touchSequenceCounter &+= 1
                        pendingCommits[tid] = PendingKeyTouch(
                            key: targetKey,
                            touchPoint: nil,
                            shiftAtTouch: .off,
                            sequence: touchSequenceCounter,
                            feedbackFired: true
                        )
                        pageToggleWasDraggedToKey = true
                        showKeyPopup(for: targetKey, character: base, touchID: tid)
                    }
                } else if targetKey == nil || targetKey?.action == .pageToggle {
                    pendingCommits.removeValue(forKey: tid)
                    dismissKeyPopup(for: tid, immediate: true)
                    if let targetKey {
                        updateHighlightedKey(for: tid, to: targetKey)
                    }
                }
                continue
            }

            // K1: Slide-to-correct on pending character/action keys
            if let existing = pendingCommits[tid] {
                if pt.y < -28 {
                    // Dragged far above keyboard -> cancel tap cleanly
                    longPressTimers[tid]?.invalidate()
                    longPressTimers[tid] = nil
                    pendingCommits.removeValue(forKey: tid)
                    dismissKeyPopup(for: tid, immediate: true)
                    updateHighlightedKey(for: tid, to: nil)
                    continue
                }

                if existing.key.frame.insetBy(dx: 4, dy: 4).contains(pt) { continue }
                guard let newKey = nearestKey(to: pt) else { continue }
                if newKey !== existing.key {
                    // Do not slide a character tap into Shift/Backspace/Space accidentally if user slides off;
                    // allow retargeting cleanly across character keys or back onto original action key.
                    longPressTimers[tid]?.invalidate()
                    longPressTimers[tid] = nil
                    updateHighlightedKey(for: tid, to: newKey)

                    if case .character(let base) = newKey.action {
                        let shiftNow = existing.shiftAtTouch
                        let char = page == .letters
                            ? KeyboardLayoutEngine.displayCharacter(base, shift: shiftNow)
                            : base
                        pendingCommits[tid] = PendingKeyTouch(
                            key: newKey,
                            touchPoint: normalizedTouchPoint(for: pt),
                            shiftAtTouch: shiftNow,
                            sequence: existing.sequence,
                            feedbackFired: existing.feedbackFired
                        )
                        showKeyPopup(for: newKey, character: char, touchID: tid)
                        scheduleLongPressIfNeeded(for: newKey, touchID: tid, shiftAtTouch: shiftNow, insertedChar: char)
                    } else if newKey.action == .accentKey {
                        pendingCommits[tid] = PendingKeyTouch(
                            key: newKey,
                            touchPoint: nil,
                            shiftAtTouch: existing.shiftAtTouch,
                            sequence: existing.sequence,
                            feedbackFired: existing.feedbackFired
                        )
                        showKeyPopup(for: newKey, character: accentKeyShowsAcute ? "\u{00B4}" : "\u{2019}", touchID: tid)
                        scheduleLongPressIfNeeded(for: newKey, touchID: tid, shiftAtTouch: existing.shiftAtTouch, insertedChar: "'")
                    } else if newKey.action == .returnKey && isReturnKeyEnabled || newKey.action == .symbolSubpage
                                || newKey.action == .globe {
                        pendingCommits[tid] = PendingKeyTouch(
                            key: newKey,
                            touchPoint: nil,
                            shiftAtTouch: existing.shiftAtTouch,
                            sequence: existing.sequence,
                            feedbackFired: existing.feedbackFired
                        )
                        dismissKeyPopup(for: tid, immediate: true)
                    } else {
                        pendingCommits.removeValue(forKey: tid)
                        dismissKeyPopup(for: tid, immediate: true)
                    }
                }
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            finishTouch(ObjectIdentifier(touch), cancelled: false)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            finishTouch(ObjectIdentifier(touch), cancelled: true)
        }
    }

    private func updateHighlightedKey(for tid: ObjectIdentifier, to newKey: KeyCapView?) {
        if let oldKey = activeTouches[tid], oldKey !== newKey {
            activeTouches.removeValue(forKey: tid)
            if !activeTouches.values.contains(where: { $0 === oldKey }) {
                oldKey.setHighlighted(false)
            }
        }
        if let newKey {
            activeTouches[tid] = newKey
            newKey.setHighlighted(true)
        }
    }

    private func commitAllPendingTouches(excluding excludedTID: ObjectIdentifier) {
        let toCommit = pendingCommits
            .filter { $0.key != excludedTID && $0.key != activeShiftTouchID && $0.key != activePageToggleTouchID }
            .sorted { $0.value.sequence < $1.value.sequence }

        for (tid, pending) in toCommit {
            pendingCommits.removeValue(forKey: tid)
            longPressTimers[tid]?.invalidate()
            longPressTimers[tid] = nil
            dismissKeyPopup(for: tid, immediate: true)
            commitPendingKey(pending, fromTouchID: tid)
        }
    }

    private func commitPendingKey(_ pending: PendingKeyTouch, fromTouchID tid: ObjectIdentifier) {
        if pending.key.action == .returnKey && !isReturnKeyEnabled {
            return
        }
        if !pending.feedbackFired {
            UIDevice.current.playInputClick()
            switch pending.key.action {
            case .character, .insertString: onKeyDownFeedback?()
            default: break
            }
        }
        if case .character = pending.key.action,
           activeShiftTouchID != nil,
           tid != activeShiftTouchID {
            shiftChordUsedLetter = true
        }
        fireKeyAction(pending.key.action, touchPoint: pending.touchPoint, shiftOverride: pending.shiftAtTouch)
    }

    private func finishTouch(_ tid: ObjectIdentifier, cancelled: Bool) {
        longPressTimers[tid]?.invalidate()
        longPressTimers[tid] = nil
        dismissKeyPopup(for: tid, immediate: false)

        // K1: Accent / TLD callout inserts the chosen string directly on release (zero flash!)
        if accentTouchID == tid {
            let chosen = accentCalloutPopup?.selectedCharacter
            pendingCommits.removeValue(forKey: tid)
            dismissAccentCallout()
            let fromAccentKey = accentCalloutFromAccentKey
            accentCalloutFromAccentKey = false
            if !cancelled, let chosen {
                if activeShiftTouchID != nil && tid != activeShiftTouchID {
                    shiftChordUsedLetter = true
                }
                if fromAccentKey && chosen != "'", let onAccentReplace {
                    // Accent key callout: the accent replaces the letter before the cursor.
                    onAccentReplace(chosen)
                } else if let onCalloutSelection {
                    onCalloutSelection(chosen)
                } else if chosen.count > 1, let onInsertString {
                    onInsertString(chosen)
                } else if let onCharacterTapWithPoint {
                    onCharacterTapWithPoint(chosen, nil)
                } else {
                    onCharacterTap?(chosen)
                }
            }
        } else if globeLongPressFiredTouches.remove(tid) != nil {
            pendingCommits.removeValue(forKey: tid)
        } else if let pending = pendingCommits.removeValue(forKey: tid) {
            if !cancelled {
                commitPendingKey(pending, fromTouchID: tid)
                if tid == activePageToggleTouchID && pageToggleWasDraggedToKey {
                    setPage(.letters)
                    onPageChange?(.letters)
                }
            }
        }

        if tid == activeShiftTouchID {
            activeShiftTouchID = nil
            let usedChord = shiftChordUsedLetter
            let tapWasDeferred = shiftTapDeferred
            shiftChordUsedLetter = false
            shiftTapDeferred = false
            if usedChord {
                if shift != .capsLock {
                    onShiftChordEnd?()
                }
            } else if tapWasDeferred && !cancelled {
                onShiftTap?()
            }
        }

        if tid == activePageToggleTouchID {
            activePageToggleTouchID = nil
            pageToggleWasDraggedToKey = false
        }

        if trackpadTouchID == tid {
            trackpadTouchID = nil
            trackpadResidualX = 0
            setTrackpadVisualMode(false)
            onTrackpadEnd?()
        } else if pendingSpaceTouchID == tid {
            pendingSpaceTouchID = nil
            if !cancelled {
                onSpaceTap?()
            }
        }

        if let key = activeTouches.removeValue(forKey: tid) {
            if !activeTouches.values.contains(where: { $0 === key }) {
                key.setHighlighted(false)
            }
            if key.action == .backspace && backspaceLongPressActive {
                backspaceLongPressActive = false
                onBackspaceHoldEnd?()
            }
        }
    }

    private func cancelAllActiveTouches() {
        for timer in longPressTimers.values {
            timer.invalidate()
        }
        longPressTimers.removeAll()
        globeLongPressFiredTouches.removeAll()
        pendingCommits.removeAll()
        activeShiftTouchID = nil
        shiftChordUsedLetter = false
        shiftTapDeferred = false
        activePageToggleTouchID = nil
        pageToggleWasDraggedToKey = false
        pendingSpaceTouchID = nil
        if trackpadTouchID != nil {
            trackpadTouchID = nil
            trackpadResidualX = 0
            setTrackpadVisualMode(false)
            onTrackpadEnd?()
        }
        for tid in Array(activePopups.keys) {
            dismissKeyPopup(for: tid, immediate: true)
        }
        dismissAccentCallout()
        for key in activeTouches.values {
            key.setHighlighted(false)
        }
        activeTouches.removeAll()
        if backspaceLongPressActive {
            backspaceLongPressActive = false
            onBackspaceHoldEnd?()
        }
    }

    private func scheduleSpaceTrackpadTimer(touchID: ObjectIdentifier) {
        longPressTimers[touchID]?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: timings.spaceTrackpadHoldDelay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.pendingSpaceTouchID == touchID else { return }
                self.activateTrackpadMode(for: touchID, currentX: self.trackpadLastX)
            }
        }
        longPressTimers[touchID] = timer
    }

    private func activateTrackpadMode(for touchID: ObjectIdentifier, currentX: CGFloat) {
        longPressTimers[touchID]?.invalidate()
        longPressTimers[touchID] = nil
        pendingSpaceTouchID = nil
        trackpadTouchID = touchID
        trackpadLastX = currentX
        trackpadResidualX = 0
        setTrackpadVisualMode(true)
        onTrackpadStart?()
    }

    private func flushPendingSpace(touchID: ObjectIdentifier) {
        longPressTimers[touchID]?.invalidate()
        longPressTimers[touchID] = nil
        pendingSpaceTouchID = nil
        onSpaceTap?()
    }

    private func playKeyDownFeedback() {
        UIDevice.current.playInputClick()
        onKeyDownFeedback?()
    }

    private func setTrackpadVisualMode(_ active: Bool) {
        let targetAlpha: CGFloat = active ? 0.14 : 1.0
        UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            for key in self.allKeys {
                key.setContentAlpha(targetAlpha)
            }
        }
    }

    private var effectiveIsDark: Bool {
        switch forcedAppearance {
        case .dark: return true
        case .light: return false
        case .default: return traitCollection.userInterfaceStyle == .dark
        }
    }

    /// Highest y (in this view's coordinates) that is still inside the keyboard: popups cannot draw above it.
    private var visibleTopLimit: CGFloat {
        -(frame.minY + (superview?.frame.minY ?? 0)) + 1
    }

    private func showKeyPopup(for key: KeyCapView, character: String, touchID: ObjectIdentifier) {
        dismissKeyPopup(for: touchID, immediate: true)
        let popup: KeyPressPopupView
        if let recycled = popupPool.popLast() {
            popup = recycled
        } else {
            popup = KeyPressPopupView()
            addSubview(popup)
        }
        let isDark = effectiveIsDark
        let isBold = traitCollection.legibilityWeight == .bold
        popup.present(
            character: character,
            over: key.frame,
            containerWidth: bounds.width,
            topLimit: visibleTopLimit,
            isDark: isDark,
            isBold: isBold
        )
        bringSubviewToFront(popup)
        activePopups[touchID] = popup
    }

    private func dismissKeyPopup(for touchID: ObjectIdentifier, immediate: Bool) {
        guard let popup = activePopups.removeValue(forKey: touchID) else { return }
        popup.dismiss(immediate: immediate) { [weak self, weak popup] in
            guard let self, let popup else { return }
            if self.popupPool.count < 3 {
                self.popupPool.append(popup)
            } else {
                popup.removeFromSuperview()
            }
        }
    }

    /// Dynamic bigram-weighted Voronoi key resolution (K5):
    /// - A direct tap inside a key's inner core ALWAYS resolves deterministically to that key.
    /// - In edge / inter-key gap zones, probable next letters (FR/EN character bigrams weighted by P(lang))
    ///   receive a subtle target expansion bonus so rapid mobile typing hits the intended letter more often.
    private func nearestKey(to point: CGPoint) -> KeyCapView? {
        // 1. Direct inner-core hit (inset by 4 pt horizontally/vertically): never overridden by bigram bias
        for key in allKeys {
            let core = key.frame.insetBy(dx: 4, dy: 4)
            if !core.isNull && core.contains(point) {
                return key
            }
        }

        // 2. Edge / gap resolution with dynamic FR/EN character bigram weighting (letters page only),
        //    using biases precomputed in `recomputeHitBiases()`.
        var bestKey: KeyCapView?
        var bestScore: CGFloat = .greatestFiniteMagnitude

        for (index, key) in allKeys.enumerated() {
            let f = key.frame
            let dx = max(f.minX - point.x, 0, point.x - f.maxX)
            let dy = max(f.minY - point.y, 0, point.y - f.maxY)
            var score = hypot(dx, dy)

            if key.isCharacterKey {
                score = max(0, score - 2.0)
                if index < keyHitBiases.count, let bias = keyHitBiases[index] {
                    // Use distance to center slightly when comparing two adjacent edges
                    let centerDist = hypot(point.x - f.midX, point.y - f.midY)
                    score = score + centerDist * 0.12 - bias
                }
            }
            if score < bestScore {
                bestScore = score
                bestKey = key
            }
        }
        return bestKey
    }

    /// Converts a UIKit touch point into normalized key-unit coordinates for `SpatialKeyboardModel` (P3).
    private func normalizedTouchPoint(for point: CGPoint) -> KeyboardTouchPoint? {
        guard page == .letters,
              !inputProfile.isNumericPad,
              let firstRow = rowKeys.first,
              firstRow.count >= 2 else {
            return nil
        }
        let origin = firstRow[0].center
        let keyPitch = firstRow[1].center.x - origin.x
        let rowPitch = keyHeight + vGap
        guard keyPitch > 1.0, rowPitch > 1.0 else { return nil }
        return KeyboardTouchPoint(
            x: Double((point.x - origin.x) / keyPitch),
            y: Double((point.y - origin.y) / rowPitch)
        )
    }

    private func fireKeyAction(
        _ action: NativeKeyAction,
        touchPoint: KeyboardTouchPoint? = nil,
        shiftOverride: ShiftState? = nil
    ) {
        switch action {
        case .character(let base):
            let activeShift = shiftOverride ?? shift
            let char = (page == .letters && !inputProfile.isNumericPad)
                ? KeyboardLayoutEngine.displayCharacter(base, shift: activeShift)
                : base
            if let onCharacterTapWithPoint {
                onCharacterTapWithPoint(char, touchPoint)
            } else {
                onCharacterTap?(char)
            }

        case .insertString(let value):
            if let onInsertString {
                onInsertString(value)
            } else if let onCharacterTapWithPoint {
                onCharacterTapWithPoint(value, nil)
            } else {
                onCharacterTap?(value)
            }

        case .shift:
            onShiftTap?()

        case .symbolSubpage:
            let next: KeyboardPage = (page == .numbers) ? .symbols : .numbers
            setPage(next)
            onPageChange?(next)

        case .backspace:
            onBackspaceTap?()

        case .pageToggle:
            let next: KeyboardPage = (page == .letters) ? .numbers : .letters
            setPage(next)
            onPageChange?(next)

        case .globe:
            onNextKeyboard?()

        case .space:
            onSpaceTap?()

        case .returnKey:
            if isReturnKeyEnabled {
                onReturnTap?()
            }

        case .accentKey:
            onAccentKeyTap?()

        }
    }

    private func presentAccentCallout(
        for key: KeyCapView,
        variants: [String],
        insertedChar: String,
        touchID: ObjectIdentifier
    ) {
        dismissKeyPopup(for: touchID, immediate: true)
        let callout: AccentCalloutPopupView
        if let existing = accentCalloutPopup {
            callout = existing
        } else {
            callout = AccentCalloutPopupView()
            addSubview(callout)
            accentCalloutPopup = callout
        }

        // Apple iOS convention: the base character sits over the finger and is selected first;
        // the bar extends toward the side with room (rightward on the left half, leftward on the right half).
        let isRightHalf = key.frame.midX >= bounds.width * 0.5
        let orderedItems: [String]
        let defaultIndex: Int
        if isRightHalf {
            orderedItems = Array(variants.reversed()) + [insertedChar]
            defaultIndex = orderedItems.count - 1
        } else {
            orderedItems = [insertedChar] + variants
            defaultIndex = 0
        }
        accentCalloutFromAccentKey = key.action == .accentKey

        let isDark = effectiveIsDark
        let isBold = traitCollection.legibilityWeight == .bold
        callout.present(
            options: orderedItems,
            defaultIndex: defaultIndex,
            over: key.frame,
            containerWidth: bounds.width,
            topLimit: visibleTopLimit,
            isDark: isDark,
            isBold: isBold
        )
        bringSubviewToFront(callout)
        accentTouchID = touchID
        accentOriginalChar = insertedChar
        accentAnchorFrame = key.frame
        accentSelectionHaptic.prepare()
        accentSelectionHaptic.selectionChanged()
    }

    private func dismissAccentCallout() {
        accentTouchID = nil
        accentOriginalChar = nil
        accentCalloutPopup?.dismiss()
    }

    private func cancelAccentCallout(touchID: ObjectIdentifier) {
        dismissAccentCallout()
        pendingCommits.removeValue(forKey: touchID)
        longPressTimers[touchID]?.invalidate()
        longPressTimers[touchID] = nil
        updateHighlightedKey(for: touchID, to: nil)
    }

    private func scheduleLongPressIfNeeded(
        for key: KeyCapView,
        touchID: ObjectIdentifier,
        shiftAtTouch: ShiftState,
        insertedChar: String?,
        event: UIEvent? = nil
    ) {
        let action = key.action
        switch action {
        case .character(let base):
            let tldVariants = (base == ".") ? KeyboardLayoutEngine.tldLongPressVariants(for: inputProfile.fieldContext, locale: .current) : []
            let variants = !tldVariants.isEmpty
                ? tldVariants
                : KeyboardLayoutEngine.longPressVariants(for: base, page: page, shift: shiftAtTouch)
            guard !variants.isEmpty, let insertedChar else { return }
            let timer = Timer.scheduledTimer(withTimeInterval: timings.accentLongPressDelay, repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, let activeKey = self.activeTouches[touchID], activeKey.action == action else { return }
                    self.presentAccentCallout(
                        for: activeKey,
                        variants: variants,
                        insertedChar: insertedChar,
                        touchID: touchID
                    )
                }
            }
            longPressTimers[touchID] = timer

        case .insertString(let value):
            guard value == "." else { return }
            let variants = KeyboardLayoutEngine.tldLongPressVariants(for: inputProfile.fieldContext, locale: .current)
            guard !variants.isEmpty else { return }
            let timer = Timer.scheduledTimer(withTimeInterval: timings.accentLongPressDelay, repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, let activeKey = self.activeTouches[touchID], activeKey.action == action else { return }
                    self.presentAccentCallout(
                        for: activeKey,
                        variants: variants,
                        insertedChar: value,
                        touchID: touchID
                    )
                }
            }
            longPressTimers[touchID] = timer

        case .accentKey:
            let variants = Array(accentKeyCalloutOptions.dropFirst())
            guard !variants.isEmpty else { return }
            let timer = Timer.scheduledTimer(withTimeInterval: timings.accentLongPressDelay, repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, let activeKey = self.activeTouches[touchID], activeKey.action == action else { return }
                    self.presentAccentCallout(
                        for: activeKey,
                        variants: variants,
                        insertedChar: "'",
                        touchID: touchID
                    )
                }
            }
            longPressTimers[touchID] = timer

        case .globe:
            guard let event else { return }
            let timer = Timer.scheduledTimer(withTimeInterval: 0.30, repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, let activeKey = self.activeTouches[touchID], activeKey.action == .globe else { return }
                    self.globeLongPressFiredTouches.insert(touchID)
                    self.pendingCommits.removeValue(forKey: touchID)
                    self.onGlobeLongPress?(activeKey, event)
                }
            }
            longPressTimers[touchID] = timer

        case .backspace:
            let timer = Timer.scheduledTimer(withTimeInterval: timings.backspaceHoldDelay, repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.activeTouches[touchID]?.action == .backspace else { return }
                    self.backspaceLongPressActive = true
                    self.onBackspaceHoldStart?()
                }
            }
            longPressTimers[touchID] = timer

        default:
            break
        }
    }

    // MARK: - Trait-Aware iOS 27 Theme

    private struct VisualStyle {
        let isDark: Bool
        let uppercaseFont: UIFont
        let lowercaseFont: UIFont
        /// Numbers and symbols pages: brackets, dashes and operators centered on the capitals' height.
        let symbolFont: UIFont
        /// `123` / `ABC` (18 pt).
        let specialFont: UIFont
        /// `#+=` / `123` subpage key (15 pt).
        let subpageFont: UIFont
        let symbolConfig: UIImage.SymbolConfiguration
        /// iOS 27: every key (letters, shift, 123, backspace, return, space) shares this one color.
        let keyColor: UIColor
        let highlightColor: UIColor
        let fgColor: UIColor
        let borderColor: UIColor?
    }

    private func currentVisualStyle() -> VisualStyle {
        let isDark = effectiveIsDark
        let isBold = traitCollection.legibilityWeight == .bold
        let highContrast = traitCollection.accessibilityContrast == .high

        let titleMetrics = UIFontMetrics(forTextStyle: .title2)
        let bodyMetrics = UIFontMetrics(forTextStyle: .body)
        // Measured on Apple's iOS 27 keyboard: lowercase 25, uppercase 21.7, 123/ABC 18, #+= 15, all regular.
        let upper = min(max(titleMetrics.scaledValue(for: 21.7, compatibleWith: traitCollection), 20), 27)
        let lower = min(max(titleMetrics.scaledValue(for: 25.0, compatibleWith: traitCollection), 23), 29)
        let special = min(max(bodyMetrics.scaledValue(for: 18.0, compatibleWith: traitCollection), 16), 21)
        let subpage = min(max(bodyMetrics.scaledValue(for: 15.0, compatibleWith: traitCollection), 14), 18)

        let weight: UIFont.Weight = isBold ? .semibold : .regular
        let symWeight: UIImage.SymbolWeight = isBold ? .semibold : .regular

        // One color for every key, no shadow, no border (except with Increase Contrast).
        // Dark: white at alpha 0.158 over the keyboard, i.e. solid 68/255 over 33/255.
        let key: UIColor = isDark
            ? UIColor(white: 1.0, alpha: highContrast ? 0.26 : 0.158)
            : .white
        let highlight: UIColor = isDark
            ? UIColor(white: 1.0, alpha: highContrast ? 0.40 : 0.28)
            : UIColor(white: 228.0 / 255.0, alpha: 1.0)
        let fg: UIColor = isDark ? .white : .black

        return VisualStyle(
            isDark: isDark,
            uppercaseFont: UIFont.systemFont(ofSize: upper, weight: weight),
            lowercaseFont: UIFont.systemFont(ofSize: lower, weight: weight),
            symbolFont: UIFont(
                descriptor: UIFont.systemFont(ofSize: upper, weight: weight).fontDescriptor.addingAttributes([
                    .featureSettings: [[
                        UIFontDescriptor.FeatureKey.type: kCaseSensitiveLayoutType,
                        UIFontDescriptor.FeatureKey.selector: kCaseSensitiveLayoutOnSelector,
                    ]],
                ]),
                size: upper
            ),
            specialFont: UIFont.systemFont(ofSize: special, weight: weight),
            subpageFont: UIFont.systemFont(ofSize: subpage, weight: weight),
            symbolConfig: UIImage.SymbolConfiguration(pointSize: 20, weight: symWeight),
            keyColor: key,
            highlightColor: highlight,
            fgColor: fg,
            borderColor: highContrast ? fg.withAlphaComponent(0.35) : nil
        )
    }
}

/// Lightweight UIKit keycap rendered directly inside `NativeKeyboardGridView`.
final class KeyCapView: UIView {
    let action: NativeKeyAction
    let isCharacterKey: Bool
    private let label = UILabel()
    private let imageView = UIImageView()
    private lazy var labelCenterY = label.centerYAnchor.constraint(equalTo: centerYAnchor)

    private var normalBg: UIColor = .darkGray
    private var highlightedBg: UIColor = .gray
    private var isKeyHighlighted = false
    private var unhighlightTask: Task<Void, Never>?
    private var highlightBeganAt: CFTimeInterval = 0

    init(action: NativeKeyAction) {
        self.action = action
        switch action {
        case .character, .accentKey:
            isCharacterKey = true
        default:
            isCharacterKey = false
        }
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = true

        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.72
        label.isUserInteractionEnabled = false
        label.translatesAutoresizingMaskIntoConstraints = false

        imageView.contentMode = .center
        imageView.isUserInteractionEnabled = false
        imageView.translatesAutoresizingMaskIntoConstraints = false

        addSubview(label)
        addSubview(imageView)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1),
            labelCenterY,
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        layer.cornerCurve = .continuous
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Flat keys: no shadow, and a border only when Increase Contrast asks for one.
    func applyChrome(cornerRadius: CGFloat, borderColor: UIColor?) {
        layer.cornerRadius = cornerRadius
        if let borderColor {
            layer.borderColor = borderColor.cgColor
            layer.borderWidth = 1
        } else if layer.borderWidth != 0 {
            layer.borderWidth = 0
        }
    }

    func setColors(normal: UIColor, highlighted: UIColor) {
        normalBg = normal
        highlightedBg = highlighted
        if !isKeyHighlighted {
            backgroundColor = normalBg
        }
    }

    func setHighlighted(_ highlighted: Bool) {
        if highlighted {
            unhighlightTask?.cancel()
            unhighlightTask = nil
            highlightBeganAt = CACurrentMediaTime()
            guard !isKeyHighlighted else { return }
            isKeyHighlighted = true
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            backgroundColor = highlightedBg
            CATransaction.commit()
        } else {
            guard isKeyHighlighted else { return }
            let elapsed = CACurrentMediaTime() - highlightBeganAt
            let remainingMs = Int(max(0, 0.055 - elapsed) * 1000)
            if remainingMs >= 5 {
                unhighlightTask?.cancel()
                unhighlightTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(remainingMs))
                    guard !Task.isCancelled, let self else { return }
                    self.applyUnhighlight()
                }
            } else {
                applyUnhighlight()
            }
        }
    }

    private func applyUnhighlight() {
        isKeyHighlighted = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundColor = normalBg
        CATransaction.commit()
    }

    func updateLabel(text: String, font: UIFont, fgColor: UIColor, lift: CGFloat = 0) {
        if labelCenterY.constant != -lift { labelCenterY.constant = -lift }
        if label.isHidden { label.isHidden = false }
        if !imageView.isHidden { imageView.isHidden = true }
        if label.text != text {
            label.text = text
        }
        if label.font !== font {
            label.font = font
        }
        label.textColor = fgColor
    }

    func updateSymbol(name: String, config: UIImage.SymbolConfiguration, fgColor: UIColor) {
        if !label.isHidden { label.isHidden = true }
        if imageView.isHidden { imageView.isHidden = false }
        imageView.image = UIImage(systemName: name, withConfiguration: config)
        imageView.tintColor = fgColor
    }

    func setContentAlpha(_ alpha: CGFloat) {
        label.alpha = alpha
        imageView.alpha = alpha
    }
}

/// Apple-style magnified keycap preview callout floating above pressed character keys.
/// Pure UIKit (`CAShapeLayer` + `UILabel`), pooled by `NativeKeyboardGridView` for zero-allocation 120 Hz typing.
private final class KeyPressPopupView: UIView {
    private let shapeLayer = CAShapeLayer()
    private let label = UILabel()
    private var presentedAt: CFTimeInterval = 0
    private var dismissTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        backgroundColor = .clear
        isHidden = true

        layer.addSublayer(shapeLayer)

        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.65
        label.isUserInteractionEnabled = false
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func present(
        character: String,
        over keyFrame: CGRect,
        containerWidth: CGFloat,
        topLimit: CGFloat,
        isDark: Bool,
        isBold: Bool
    ) {
        dismissTask?.cancel()
        dismissTask = nil
        presentedAt = CACurrentMediaTime()

        // iOS 27: a detached rounded rectangle (about 57 x 65, radius 13) centered on the key,
        // 3 pt above it, with a soft shadow. No neck. Top-row keys get a shorter one: nothing draws above the keyboard.
        let width = max(57.0, keyFrame.width * 1.76)
        let bottom = keyFrame.minY - 3.0
        let height = min(65.0, max(40.0, bottom - topLimit))
        let minX = min(max(3.0, keyFrame.midX - width / 2.0), max(3.0, containerWidth - width - 3.0))

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        frame = CGRect(x: minX, y: bottom - height, width: width, height: height)
        shapeLayer.frame = bounds

        let cgPath = UIBezierPath(roundedRect: bounds, cornerRadius: 13.0).cgPath
        shapeLayer.path = cgPath
        shapeLayer.fillColor = isDark
            ? UIColor(white: 0.42, alpha: 1.0).cgColor
            : UIColor.white.cgColor
        shapeLayer.strokeColor = nil
        shapeLayer.lineWidth = 0
        shapeLayer.shadowPath = cgPath
        shapeLayer.shadowColor = UIColor.black.cgColor
        shapeLayer.shadowOpacity = isDark ? 0.30 : 0.16
        shapeLayer.shadowRadius = 7.0
        shapeLayer.shadowOffset = CGSize(width: 0, height: 2)

        label.frame = bounds
        label.text = character
        label.font = UIFont.systemFont(ofSize: height < 60 ? 30 : 34, weight: isBold ? .medium : .regular)
        label.textColor = isDark ? .white : .black

        isHidden = false
        CATransaction.commit()
    }

    func dismiss(immediate: Bool, completion: @escaping @MainActor () -> Void) {
        dismissTask?.cancel()
        dismissTask = nil

        if immediate {
            hideAndComplete(completion)
            return
        }

        let elapsed = CACurrentMediaTime() - presentedAt
        let remainingMs = Int(max(0, 0.065 - elapsed) * 1000)
        if remainingMs >= 6 {
            dismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(remainingMs))
                guard !Task.isCancelled, let self else { return }
                self.hideAndComplete(completion)
            }
        } else {
            hideAndComplete(completion)
        }
    }

    private func hideAndComplete(_ completion: @MainActor () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        isHidden = true
        CATransaction.commit()
        completion()
    }
}

/// Apple-style floating accent/symbol callout anchored directly above the held key.
/// Supports smooth horizontal slide-to-select without lifting the finger, clamped strictly inside the keyboard width.
private final class AccentCalloutPopupView: UIView {
    private let shapeLayer = CAShapeLayer()
    private let highlightPill = UIView()
    private var optionLabels: [UILabel] = []

    private var options: [String] = []
    private var selectedIndex: Int = 0
    private var isDarkMode: Bool = false
    private var cellsOriginXInParent: CGFloat = 0
    private var cellWidth: CGFloat = 38.0
    private var cellFrames: [CGRect] = []

    var selectedCharacter: String? {
        guard options.indices.contains(selectedIndex) else { return nil }
        return options[selectedIndex]
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        backgroundColor = .clear
        isHidden = true

        layer.addSublayer(shapeLayer)

        highlightPill.layer.cornerRadius = 9.0
        highlightPill.layer.cornerCurve = .continuous
        highlightPill.isUserInteractionEnabled = false
        addSubview(highlightPill)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func present(
        options: [String],
        defaultIndex: Int,
        over keyFrame: CGRect,
        containerWidth: CGFloat,
        topLimit: CGFloat,
        isDark: Bool,
        isBold: Bool
    ) {
        guard !options.isEmpty else { return }
        self.options = options
        self.selectedIndex = min(max(0, defaultIndex), options.count - 1)
        self.isDarkMode = isDark

        // iOS 27: a detached rounded bar (65 pt high, 37 pt cell pitch) 3 pt above the key. The default cell
        // (the base character) is centered over the key; the bar extends toward the side with room.
        let padX: CGFloat = 10.0
        let hasMultiChar = options.contains { $0.count > 1 }
        let maxBarW = max(120.0, containerWidth - 8.0)
        let idealCellW: CGFloat = hasMultiChar ? 52.0 : 37.0
        let fittedCellW = min(idealCellW, (maxBarW - 2 * padX) / CGFloat(options.count))
        let cellW = max(hasMultiChar ? 38.0 : 28.0, fittedCellW)
        let barW = CGFloat(options.count) * cellW + 2 * padX
        let bottom = keyFrame.minY - 3.0
        let barH = min(65.0, max(44.0, bottom - topLimit))
        let cellH = min(47.0, barH - 12.0)

        let desiredBarMinX = keyFrame.midX - (padX + (CGFloat(self.selectedIndex) + 0.5) * cellW)
        let barMinX = min(max(4.0, desiredBarMinX), max(4.0, containerWidth - barW - 4.0))

        self.cellWidth = cellW
        self.cellsOriginXInParent = barMinX + padX

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        frame = CGRect(x: barMinX, y: bottom - barH, width: barW, height: barH)
        shapeLayer.frame = bounds

        let cgPath = UIBezierPath(roundedRect: bounds, cornerRadius: min(17.0, barH / 3.5)).cgPath
        shapeLayer.path = cgPath
        shapeLayer.fillColor = isDark
            ? UIColor(white: 0.36, alpha: 1.0).cgColor
            : UIColor.white.cgColor
        shapeLayer.strokeColor = nil
        shapeLayer.lineWidth = 0
        shapeLayer.shadowPath = cgPath
        shapeLayer.shadowColor = UIColor.black.cgColor
        shapeLayer.shadowOpacity = isDark ? 0.34 : 0.18
        shapeLayer.shadowRadius = 8.0
        shapeLayer.shadowOffset = CGSize(width: 0, height: 2)
        let padY = (barH - cellH) / 2.0

        // Reuse or create option labels
        while optionLabels.count < options.count {
            let lbl = UILabel()
            lbl.textAlignment = .center
            lbl.isUserInteractionEnabled = false
            lbl.adjustsFontSizeToFitWidth = true
            lbl.minimumScaleFactor = 0.72
            addSubview(lbl)
            optionLabels.append(lbl)
        }

        let font = UIFont.systemFont(ofSize: hasMultiChar ? 15.5 : 25, weight: isBold ? .medium : .regular)
        cellFrames = []
        for (idx, lbl) in optionLabels.enumerated() {
            if idx < options.count {
                let cellFrame = CGRect(
                    x: padX + CGFloat(idx) * cellW,
                    y: padY,
                    width: cellW,
                    height: cellH
                )
                cellFrames.append(cellFrame)
                lbl.frame = cellFrame
                lbl.text = options[idx]
                lbl.font = font
                lbl.isHidden = false
            } else {
                lbl.isHidden = true
            }
        }

        applySelectionVisuals()
        isHidden = false
        CATransaction.commit()
    }

    @discardableResult
    func updateSelection(forPointInParent point: CGPoint) -> Bool {
        guard !options.isEmpty else { return false }
        let raw = Int(floor((point.x - cellsOriginXInParent) / max(1, cellWidth)))
        let clamped = min(max(0, raw), options.count - 1)
        guard clamped != selectedIndex else { return false }
        selectedIndex = clamped
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applySelectionVisuals()
        CATransaction.commit()
        return true
    }

    func dismiss() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        isHidden = true
        CATransaction.commit()
    }

    private func applySelectionVisuals() {
        guard cellFrames.indices.contains(selectedIndex) else { return }
        highlightPill.frame = cellFrames[selectedIndex]
        // Selected cell: light gray rounded rect with unchanged (black / white) text, not blue.
        highlightPill.backgroundColor = isDarkMode ? UIColor(white: 0.52, alpha: 1.0) : UIColor(white: 0.87, alpha: 1.0)
        let textColor: UIColor = isDarkMode ? .white : .black
        for lbl in optionLabels.prefix(options.count) {
            lbl.textColor = textColor
        }
    }
}
