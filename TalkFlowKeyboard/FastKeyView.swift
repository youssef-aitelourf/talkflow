import SwiftUI
import UIKit

/// Native UIKit multi-touch key control with 0 ms touch-down response, zero SwiftUI gesture lag,
/// extended gap-forgiving hit-testing, and continuous iOS 27 squircle corners.
struct FastKeyView: UIViewRepresentable {
    let title: String?
    let systemImage: String?
    let fontSize: CGFloat
    let fontWeight: UIFont.Weight
    let backgroundColor: UIColor
    let highlightedBackgroundColor: UIColor
    let foregroundColor: UIColor
    let cornerRadius: CGFloat
    let shadowColor: UIColor
    let shadowOpacity: Float
    let borderColor: UIColor?
    let accessibilityLabelText: String
    let accessibilityIdentifierText: String?
    let accessibilityHintText: String?
    let isKeyboardKeyTrait: Bool
    let isSelectedTrait: Bool
    let supportsLongPress: Bool
    let onTap: () -> Void
    let onLongPressStart: (() -> Void)?
    let onLongPressEnd: (() -> Void)?

    init(
        title: String? = nil,
        systemImage: String? = nil,
        fontSize: CGFloat,
        fontWeight: UIFont.Weight,
        backgroundColor: UIColor,
        highlightedBackgroundColor: UIColor,
        foregroundColor: UIColor,
        cornerRadius: CGFloat = 8.5,
        shadowColor: UIColor,
        shadowOpacity: Float = 0.25,
        borderColor: UIColor? = nil,
        accessibilityLabelText: String,
        accessibilityIdentifierText: String? = nil,
        accessibilityHintText: String? = nil,
        isKeyboardKeyTrait: Bool = true,
        isSelectedTrait: Bool = false,
        supportsLongPress: Bool = false,
        onTap: @escaping () -> Void,
        onLongPressStart: (() -> Void)? = nil,
        onLongPressEnd: (() -> Void)? = nil
    ) {
        self.title = title
        self.systemImage = systemImage
        self.fontSize = fontSize
        self.fontWeight = fontWeight
        self.backgroundColor = backgroundColor
        self.highlightedBackgroundColor = highlightedBackgroundColor
        self.foregroundColor = foregroundColor
        self.cornerRadius = cornerRadius
        self.shadowColor = shadowColor
        self.shadowOpacity = shadowOpacity
        self.borderColor = borderColor
        self.accessibilityLabelText = accessibilityLabelText
        self.accessibilityIdentifierText = accessibilityIdentifierText
        self.accessibilityHintText = accessibilityHintText
        self.isKeyboardKeyTrait = isKeyboardKeyTrait
        self.isSelectedTrait = isSelectedTrait
        self.supportsLongPress = supportsLongPress
        self.onTap = onTap
        self.onLongPressStart = onLongPressStart
        self.onLongPressEnd = onLongPressEnd
    }

    func makeUIView(context: Context) -> FastKeyControl {
        let control = FastKeyControl()
        apply(to: control)
        return control
    }

    func updateUIView(_ uiView: FastKeyControl, context: Context) {
        apply(to: uiView)
    }

    private func apply(to control: FastKeyControl) {
        control.configure(
            title: title,
            systemImage: systemImage,
            fontSize: fontSize,
            fontWeight: fontWeight,
            normalBg: backgroundColor,
            highlightedBg: highlightedBackgroundColor,
            fgColor: foregroundColor,
            cornerRadius: cornerRadius,
            shadowColor: shadowColor,
            shadowOpacity: shadowOpacity,
            borderColor: borderColor,
            supportsLongPress: supportsLongPress,
            onTap: onTap,
            onLongPressStart: onLongPressStart,
            onLongPressEnd: onLongPressEnd
        )
        control.isAccessibilityElement = true
        control.accessibilityLabel = accessibilityLabelText
        control.accessibilityIdentifier = accessibilityIdentifierText ?? accessibilityLabelText
        control.accessibilityHint = accessibilityHintText
        var traits: UIAccessibilityTraits = isKeyboardKeyTrait ? .keyboardKey : .button
        if isSelectedTrait {
            traits.insert(.selected)
        }
        control.accessibilityTraits = traits
    }
}

final class FastKeyControl: UIControl {
    private let label = UILabel()
    private let imageView = UIImageView()

    private var normalBg: UIColor = .darkGray
    private var highlightedBg: UIColor = .gray
    private var supportsLongPress = false
    private var onTap: (() -> Void)?
    private var onLongPressStart: (() -> Void)?
    private var onLongPressEnd: (() -> Void)?

    // Cached render state to skip redundant UIKit re-layout on 120 Hz keystrokes
    private var lastTitle: String?
    private var lastSystemImage: String?
    private var lastFontSize: CGFloat = 0
    private var lastFontWeight: UIFont.Weight = .regular

    private var longPressTimer: Timer?
    private var longPressTriggered = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        isExclusiveTouch = false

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
            label.topAnchor.constraint(equalTo: topAnchor),
            label.bottomAnchor.constraint(equalTo: bottomAnchor),
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        layer.cornerCurve = .continuous
        layer.shadowOffset = CGSize(width: 0, height: 1)
        layer.shadowRadius = 0
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Extend hit area halfway into inter-key gaps so rapid thumb typing never drops taps.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -3.0, dy: -5.5).contains(point)
    }

    func configure(
        title: String?,
        systemImage: String?,
        fontSize: CGFloat,
        fontWeight: UIFont.Weight,
        normalBg: UIColor,
        highlightedBg: UIColor,
        fgColor: UIColor,
        cornerRadius: CGFloat,
        shadowColor: UIColor,
        shadowOpacity: Float,
        borderColor: UIColor?,
        supportsLongPress: Bool,
        onTap: @escaping () -> Void,
        onLongPressStart: (() -> Void)?,
        onLongPressEnd: (() -> Void)?
    ) {
        self.normalBg = normalBg
        self.highlightedBg = highlightedBg
        self.supportsLongPress = supportsLongPress
        self.onTap = onTap
        self.onLongPressStart = onLongPressStart
        self.onLongPressEnd = onLongPressEnd

        if !isHighlighted {
            backgroundColor = normalBg
        }
        if layer.cornerRadius != cornerRadius {
            layer.cornerRadius = cornerRadius
        }
        layer.shadowColor = shadowColor.cgColor
        layer.shadowOpacity = shadowOpacity
        if let borderColor {
            layer.borderColor = borderColor.cgColor
            layer.borderWidth = 1
        } else if layer.borderWidth != 0 {
            layer.borderWidth = 0
        }

        let fontChanged = lastFontSize != fontSize || lastFontWeight != fontWeight
        if let title {
            if label.isHidden { label.isHidden = false }
            if !imageView.isHidden { imageView.isHidden = true }
            if lastTitle != title {
                label.text = title
                lastTitle = title
                lastSystemImage = nil
            }
            if fontChanged || label.font == nil {
                label.font = UIFont.systemFont(ofSize: fontSize, weight: fontWeight)
                lastFontSize = fontSize
                lastFontWeight = fontWeight
            }
            label.textColor = fgColor
        } else if let systemImage {
            if !label.isHidden { label.isHidden = true }
            if imageView.isHidden { imageView.isHidden = false }
            if lastSystemImage != systemImage || fontChanged {
                let symWeight: UIImage.SymbolWeight = fontWeight == .bold ? .bold : (fontWeight == .semibold ? .semibold : .medium)
                let config = UIImage.SymbolConfiguration(pointSize: fontSize, weight: symWeight)
                imageView.image = UIImage(systemName: systemImage, withConfiguration: config)
                lastSystemImage = systemImage
                lastTitle = nil
                lastFontSize = fontSize
                lastFontWeight = fontWeight
            }
            imageView.tintColor = fgColor
        }
    }

    override var isHighlighted: Bool {
        didSet {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            backgroundColor = isHighlighted ? highlightedBg : normalBg
            CATransaction.commit()
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        isHighlighted = true
        longPressTriggered = false

        // Fire immediately on touch-down for 0 ms latency and deterministic two-thumb ordering.
        // For accent keys, holding 0.36s opens the accent picker which replaces the just-typed base letter.
        onTap?()

        if supportsLongPress {
            longPressTimer?.invalidate()
            longPressTimer = Timer.scheduledTimer(withTimeInterval: 0.36, repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isHighlighted else { return }
                    self.longPressTriggered = true
                    self.onLongPressStart?()
                }
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        longPressTimer?.invalidate()
        longPressTimer = nil
        isHighlighted = false

        if longPressTriggered {
            onLongPressEnd?()
            longPressTriggered = false
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        longPressTimer?.invalidate()
        longPressTimer = nil
        isHighlighted = false
        if longPressTriggered {
            onLongPressEnd?()
            longPressTriggered = false
        }
    }
}
