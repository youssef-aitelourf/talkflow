import TalkFlowCore
import UIKit

/// Dedicated pure-UIKit 3×4 numeric keypad for `.numberPad`, `.asciiCapableNumberPad`, and `.decimalPad` (K6.1).
/// Respects locale decimal separator (`,` in `fr_FR`, `.` in `en_US`), Globe tap/long-press, and hold-to-repeat Backspace.
final class NativeNumberPadView: UIView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
    var timings: KeyboardTimings = .default

    var onKeyDownFeedback: (() -> Void)?
    var onDigitTap: ((String) -> Void)?
    var onBackspaceTap: (() -> Void)?
    var onBackspaceHoldStart: (() -> Void)?
    var onBackspaceHoldEnd: (() -> Void)?
    var onNextKeyboard: (() -> Void)?
    var onGlobeLongPress: ((UIView, UIEvent) -> Void)?

    private var profile: KeyboardInputProfile = .numberPad
    private var needsGlobe: Bool = false
    private var forcedAppearance: KeyboardColorAppearance = .default

    private var gridButtons: [[UIButton]] = []
    private var backspaceTimer: Timer?
    private var backspaceHoldActive = false
    private var globeTimer: Timer?
    private var globeLongPressFired = false

    private let hGap: CGFloat = 6.0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        registerForTraitChanges([
            UITraitUserInterfaceStyle.self,
            UITraitLegibilityWeight.self,
        ]) { (self: NativeNumberPadView, _) in
            self.applyTheme()
        }
        rebuildButtons()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(profile: KeyboardInputProfile, needsGlobe: Bool, appearance: KeyboardColorAppearance) {
        let structureChanged = self.profile != profile || self.needsGlobe != needsGlobe
        self.profile = profile
        self.needsGlobe = needsGlobe
        self.forcedAppearance = appearance
        switch appearance {
        case .dark: overrideUserInterfaceStyle = .dark
        case .light: overrideUserInterfaceStyle = .light
        case .default: overrideUserInterfaceStyle = .unspecified
        }
        if structureChanged {
            rebuildButtons()
            setNeedsLayout()
        } else {
            applyTheme()
        }
    }

    private var effectiveIsDark: Bool {
        switch forcedAppearance {
        case .dark: return true
        case .light: return false
        case .default: return traitCollection.userInterfaceStyle == .dark
        }
    }

    private func rebuildButtons() {
        for row in gridButtons {
            for btn in row {
                btn.removeFromSuperview()
            }
        }
        gridButtons.removeAll()

        let rows = KeyboardLayoutEngine.numericPadRows(for: profile, locale: .current)
        for rowIdx in 0..<3 {
            let btns = rows[rowIdx].map { makeDigitButton($0) }
            btns.forEach { addSubview($0) }
            gridButtons.append(btns)
        }

        // Bottom row: [optional globe, optional decimal separator, "0", backspace]
        var r3: [UIButton] = []
        if needsGlobe {
            r3.append(makeGlobeButton())
        }
        let bottomLeft = rows[3][0]
        if !bottomLeft.isEmpty {
            r3.append(makeDigitButton(bottomLeft, isUtility: true))
        }
        r3.append(makeDigitButton("0"))
        r3.append(makeBackspaceButton())
        r3.forEach { addSubview($0) }
        gridButtons.append(r3)

        applyTheme()
    }

    private func makeDigitButton(_ digit: String, isUtility: Bool = false) -> UIButton {
        let btn = UIButton(type: .system)
        btn.setTitle(digit, for: .normal)
        btn.titleLabel?.font = .systemFont(ofSize: isUtility ? 24 : 25, weight: .regular)
        btn.layer.cornerRadius = 8.5
        btn.layer.cornerCurve = .continuous
        btn.tag = isUtility ? 1 : 0
        btn.accessibilityLabel = digit
        btn.accessibilityIdentifier = "numpad_\(digit)"
        btn.addTarget(self, action: #selector(handleKeyDown), for: .touchDown)
        btn.addAction(UIAction { [weak self] _ in
            self?.onDigitTap?(digit)
        }, for: .touchUpInside)
        return btn
    }

    @objc private func handleKeyDown() {
        UIDevice.current.playInputClick()
        onKeyDownFeedback?()
    }

    private func makeGlobeButton() -> UIButton {
        let btn = UIButton(type: .system)
        btn.tag = 2
        btn.layer.cornerRadius = 8.5
        btn.layer.cornerCurve = .continuous
        btn.accessibilityLabel = "Changer de clavier"
        btn.accessibilityIdentifier = "numpad_globe"
        btn.addTarget(self, action: #selector(handleGlobeDown(_:forEvent:)), for: .touchDown)
        btn.addTarget(self, action: #selector(handleGlobeUp(_:)), for: .touchUpInside)
        btn.addTarget(self, action: #selector(handleGlobeCancel), for: [.touchUpOutside, .touchCancel])
        return btn
    }

    private func makeBackspaceButton() -> UIButton {
        let btn = UIButton(type: .system)
        btn.tag = 3
        btn.layer.cornerRadius = 8.5
        btn.layer.cornerCurve = .continuous
        btn.accessibilityLabel = "Supprimer"
        btn.accessibilityIdentifier = "numpad_backspace"
        btn.addTarget(self, action: #selector(handleBackspaceDown), for: .touchDown)
        btn.addTarget(self, action: #selector(handleBackspaceUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        return btn
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard gridButtons.count == 4, bounds.width > 0 else { return }

        let insetX: CGFloat = 6.5
        let topY: CGFloat = 8.0
        let bottomInset: CGFloat = 4.0
        // Landscape keyboards are ~60 pt shorter: shrink rows to the available height instead of overflowing.
        let vGap: CGFloat = bounds.height < 190 ? 6.0 : 10.0
        let keyHeight = max(26.0, min(44.0, (bounds.height - topY - bottomInset - 3 * vGap) / 4.0))
        let totalW = max(180, bounds.width - insetX * 2)
        let colW = (totalW - 2 * hGap) / 3.0

        for rowIdx in 0..<3 {
            let y = topY + CGFloat(rowIdx) * (keyHeight + vGap)
            for (colIdx, btn) in gridButtons[rowIdx].enumerated() {
                btn.frame = CGRect(
                    x: insetX + CGFloat(colIdx) * (colW + hGap),
                    y: y,
                    width: colW,
                    height: keyHeight
                )
            }
        }

        let r3 = gridButtons[3]
        let r3Y = topY + 3 * (keyHeight + vGap)
        if r3.count == 4 {
            let halfLeft = (colW - hGap) / 2.0
            r3[0].frame = CGRect(x: insetX, y: r3Y, width: halfLeft, height: keyHeight)
            r3[1].frame = CGRect(x: insetX + halfLeft + hGap, y: r3Y, width: halfLeft, height: keyHeight)
            r3[2].frame = CGRect(x: insetX + colW + hGap, y: r3Y, width: colW, height: keyHeight)
            r3[3].frame = CGRect(x: insetX + 2 * (colW + hGap), y: r3Y, width: colW, height: keyHeight)
        } else if r3.count == 3 {
            r3[0].frame = CGRect(x: insetX, y: r3Y, width: colW, height: keyHeight)
            r3[1].frame = CGRect(x: insetX + colW + hGap, y: r3Y, width: colW, height: keyHeight)
            r3[2].frame = CGRect(x: insetX + 2 * (colW + hGap), y: r3Y, width: colW, height: keyHeight)
        } else if r3.count == 2 {
            r3[0].frame = CGRect(x: insetX + colW + hGap, y: r3Y, width: colW, height: keyHeight)
            r3[1].frame = CGRect(x: insetX + 2 * (colW + hGap), y: r3Y, width: colW, height: keyHeight)
        }
    }

    private func applyTheme() {
        let isDark = effectiveIsDark
        let digitBg = isDark ? UIColor(white: 1.0, alpha: 0.25) : UIColor(white: 1.0, alpha: 0.96)
        let utilBg = isDark ? UIColor(white: 1.0, alpha: 0.13) : UIColor(red: 0.72, green: 0.74, blue: 0.78, alpha: 0.85)
        let fg: UIColor = isDark ? .white : .black
        let symCfg = UIImage.SymbolConfiguration(pointSize: 19, weight: .medium)

        for row in gridButtons {
            for btn in row {
                switch btn.tag {
                case 0:
                    btn.backgroundColor = digitBg
                    btn.setTitleColor(fg, for: .normal)
                case 1:
                    btn.backgroundColor = utilBg
                    btn.setTitleColor(fg, for: .normal)
                case 2:
                    btn.backgroundColor = utilBg
                    btn.setImage(UIImage(systemName: "globe", withConfiguration: symCfg), for: .normal)
                    btn.tintColor = fg
                case 3:
                    btn.backgroundColor = utilBg
                    btn.setImage(UIImage(systemName: "delete.left", withConfiguration: symCfg), for: .normal)
                    btn.tintColor = fg
                default:
                    break
                }
            }
        }
    }

    @objc private func handleBackspaceDown() {
        UIDevice.current.playInputClick()
        onKeyDownFeedback?()
        onBackspaceTap?()
        backspaceTimer?.invalidate()
        backspaceHoldActive = false
        backspaceTimer = Timer.scheduledTimer(withTimeInterval: timings.backspaceHoldDelay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.backspaceHoldActive = true
                self.onBackspaceHoldStart?()
            }
        }
    }

    @objc private func handleBackspaceUp() {
        backspaceTimer?.invalidate()
        backspaceTimer = nil
        if backspaceHoldActive {
            backspaceHoldActive = false
            onBackspaceHoldEnd?()
        }
    }

    @objc private func handleGlobeDown(_ sender: UIButton, forEvent event: UIEvent) {
        globeTimer?.invalidate()
        globeLongPressFired = false
        globeTimer = Timer.scheduledTimer(withTimeInterval: 0.30, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.globeLongPressFired = true
                self.onGlobeLongPress?(sender, event)
            }
        }
    }

    @objc private func handleGlobeUp(_ sender: UIButton) {
        globeTimer?.invalidate()
        globeTimer = nil
        if !globeLongPressFired {
            UIDevice.current.playInputClick()
            onNextKeyboard?()
        }
        globeLongPressFired = false
    }

    @objc private func handleGlobeCancel() {
        globeTimer?.invalidate()
        globeTimer = nil
        globeLongPressFired = false
    }
}
