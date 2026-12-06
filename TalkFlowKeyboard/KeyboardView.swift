import Observation
import SwiftUI
import TalkFlowCore
import UIKit

enum KeyboardDictationMode: Equatable {
    case idle
    case recording
    case transcribing
}

@MainActor
@Observable
final class KeyboardState {
    var layoutMode: KeyboardLayoutMode = .azerty
    var page: KeyboardPage = .letters
    var shift: ShiftState = .once
    var selectedStyle: DictationStyle = .natural
    var showLetterKeys: Bool = true
    var hasFullAccess: Bool = false
    var needsInputModeSwitchKey: Bool = false
    var isBackgroundSessionReachable: Bool = false
    var dictationMode: KeyboardDictationMode = .idle
    var recordingSeconds: Int = 0
    var suggestions: [KeyboardSuggestion] = []
    var availableText: String?
    var statusMessage: String?
    var activeAccents: [String] = []

    private var statusTask: Task<Void, Never>?

    func flashStatus(_ message: String) {
        statusMessage = message
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.0))
            guard !Task.isCancelled else { return }
            self?.statusMessage = nil
        }
    }
}

/// Exact iOS 27 / Wispr Flow visual calque with 120 Hz UIKit multi-touch keys,
/// Apple QuickType 3-slot auto-correction ("typed" | auto-correct | alt),
/// Dynamic Type + Bold Text support, and typing / voice-only mode toggle.
struct KeyboardView: View {
    static let totalHeight: CGFloat = 273

    let state: KeyboardState
    let onCharacterTap: (String) -> Void
    let onAccentReplaceTap: (String) -> Void
    let onShiftTap: () -> Void
    let onSpaceTap: () -> Void
    let onBackspaceTap: () -> Void
    let onBackspaceHoldStart: () -> Void
    let onBackspaceHoldEnd: () -> Void
    let onReturnTap: () -> Void
    let onNextKeyboard: () -> Void
    let onSuggestionTap: (KeyboardSuggestion) -> Void
    let onInsertDictatedText: (String) -> Void
    let onStartInPlaceDictation: () -> Void
    let onStopInPlaceDictation: () -> Void
    let onCancelInPlaceDictation: () -> Void
    let onToggleTypingMode: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.legibilityWeight) private var legibilityWeight
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    // Respects iPhone Dynamic Type ("Taille du texte") & Bold Text ("Texte en gras")
    @ScaledMetric(relativeTo: .title2) private var rawUppercaseFontSize: CGFloat = 21.5
    @ScaledMetric(relativeTo: .title2) private var rawLowercaseFontSize: CGFloat = 24.0
    @ScaledMetric(relativeTo: .body) private var rawSpecialFontSize: CGFloat = 16.0

    private var uppercaseFontSize: CGFloat {
        min(max(rawUppercaseFontSize, 20), 26)
    }

    private var lowercaseFontSize: CGFloat {
        min(max(rawLowercaseFontSize, 22), 28)
    }

    private var specialFontSize: CGFloat {
        min(max(rawSpecialFontSize, 15), 19)
    }

    private var isBoldTextEnabled: Bool {
        legibilityWeight == .bold
    }

    private var letterUIWeight: UIFont.Weight {
        isBoldTextEnabled ? .semibold : .regular
    }

    private var specialUIWeight: UIFont.Weight {
        isBoldTextEnabled ? .semibold : .medium
    }

    private var letterFontWeight: Font.Weight {
        isBoldTextEnabled ? .semibold : .regular
    }

    private var specialFontWeight: Font.Weight {
        isBoldTextEnabled ? .semibold : .medium
    }

    // Exact iOS 27 measurements from user's iPhone 17 Pro screenshots
    private let outerHorizontalPadding: CGFloat = 6.5
    private let keyHorizontalGap: CGFloat = 6.0
    private let rowVerticalGap: CGFloat = 11.5
    private let keyHeight: CGFloat = 43.0
    private let modifierKeyWidth: CGFloat = 46.0
    private let keyCornerRadius: CGFloat = 8.5

    var body: some View {
        VStack(spacing: 10) {
            if !state.activeAccents.isEmpty {
                accentPickerBar
            } else {
                nativeTopBar
            }

            if state.showLetterKeys {
                keyboardGrid
            } else {
                voiceOnlyPad
            }
        }
        .padding(.horizontal, outerHorizontalPadding)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: - Top Header Bar (Mode Toggle + Apple QuickType Bar + Wispr White Mic Circle)

    private var nativeTopBar: some View {
        HStack(spacing: 8) {
            switch state.dictationMode {
            case .recording:
                inPlaceRecordingBar
            case .transcribing:
                HStack(spacing: 8) {
                    ProgressView()
                        .scaleEffect(0.85)
                    Text("Nettoyage…")
                        .font(.system(size: specialFontSize - 1, weight: letterFontWeight))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .center)
            case .idle:
                idleTopBarContent
            }
        }
        .frame(height: 44)
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private var idleTopBarContent: some View {
        // Left: Clean Wispr-style icon toggle between typing keyboard and voice-only pad
        Button(action: onToggleTypingMode) {
            Image(systemName: state.showLetterKeys ? "waveform" : "keyboard")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("toggleTypingMode")
        .accessibilityLabel(state.showLetterKeys ? "Mode dictée seule" : "Afficher le clavier")

        if let status = state.statusMessage {
            Text(status)
                .font(.system(size: specialFontSize - 1, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .center)
        } else if !state.suggestions.isEmpty {
            suggestionsStrip
        } else if let text = state.availableText, !text.isEmpty {
            Button {
                onInsertDictatedText(text)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "text.insert")
                        .font(.caption.weight(.semibold))
                    Text(text)
                        .font(.system(size: specialFontSize - 1, weight: letterFontWeight))
                        .lineLimit(1)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 36)
                .background(Color(keyCapUIColor), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Insérer : \(text)")
        } else if !state.hasFullAccess {
            Text("Active « Accès complet » dans Réglages")
                .font(.caption.weight(specialFontWeight))
                .foregroundStyle(.orange)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Spacer(minLength: 0)
        }

        // Right: Exact Wispr Flow crisp pure-white circle (42×42) with black mic icon
        if state.hasFullAccess && state.showLetterKeys {
            micActionView(size: 42, iconSize: 19)
        }
    }

    @ViewBuilder
    private func micActionView(size: CGFloat, iconSize: CGFloat) -> some View {
        if state.isBackgroundSessionReachable {
            Button(action: onStartInPlaceDictation) {
                micCircleIcon(size: size, iconSize: iconSize)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("micButton")
            .accessibilityLabel("Dicter")
        } else {
            Link(destination: KeyboardLayoutEngine.dictationURL(style: state.selectedStyle)) {
                micCircleIcon(size: size, iconSize: iconSize)
            }
            .accessibilityIdentifier("micButton")
            .accessibilityLabel("Dicter")
        }
    }

    private func micCircleIcon(size: CGFloat, iconSize: CGFloat) -> some View {
        Image(systemName: "mic.fill")
            .font(.system(size: iconSize, weight: .semibold))
            .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
            .frame(width: size, height: size)
            .background(colorScheme == .dark ? Color.white : Color.black, in: Circle())
    }

    private var inPlaceRecordingBar: some View {
        HStack(spacing: 10) {
            Button(action: onCancelInPlaceDictation) {
                Image(systemName: "xmark")
                    .font(.system(size: specialFontSize - 1, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
                    .background(Color(keyCapUIColor), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Annuler la dictée")

            HStack(spacing: 6) {
                Circle()
                    .fill(Color.red)
                    .frame(width: 8, height: 8)
                Text(formatTime(state.recordingSeconds))
                    .font(.system(size: specialFontSize, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity)

            Button(action: onStopInPlaceDictation) {
                Image(systemName: "stop.fill")
                    .font(.system(size: specialFontSize - 1, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .background(Color.red, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Arrêter et insérer la dictée")
        }
    }

    private var suggestionsStrip: some View {
        HStack(spacing: 2) {
            ForEach(Array(state.suggestions.enumerated()), id: \.element.id) { index, suggestion in
                if index > 0 {
                    Rectangle()
                        .fill(Color.primary.opacity(0.14))
                        .frame(width: 1, height: 20)
                }
                Button {
                    onSuggestionTap(suggestion)
                } label: {
                    Text(suggestion.displayTitle)
                        .font(.system(
                            size: specialFontSize,
                            weight: suggestion.isAutoCorrection ? .semibold : letterFontWeight
                        ))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(
                            suggestion.isAutoCorrection
                                ? Color(activeShiftUIColor).opacity(0.75)
                                : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(
                    suggestion.isKeepOriginal
                        ? "keepOriginalSuggestion"
                        : (suggestion.isAutoCorrection ? "autoCorrectSuggestion" : "suggestion_\(index)")
                )
                .accessibilityLabel(
                    suggestion.isKeepOriginal
                        ? "Garder \(suggestion.replacementText)"
                        : (suggestion.isAutoCorrection ? "Corriger en \(suggestion.replacementText)" : suggestion.replacementText)
                )
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Voice-Only Pad ("Ne pas écrire" mode)

    private var voiceOnlyPad: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 4)

            if state.dictationMode == .recording {
                Button(action: onStopInPlaceDictation) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 32, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 86, height: 86)
                        .background(Color.red, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Arrêter la dictée")
            } else if state.dictationMode == .transcribing {
                ProgressView()
                    .scaleEffect(1.3)
                    .frame(width: 86, height: 86)
            } else if state.hasFullAccess {
                micActionView(size: 86, iconSize: 34)
            }

            Spacer(minLength: 4)

            HStack(spacing: keyHorizontalGap) {
                FastKeyView(
                    title: "ABC",
                    fontSize: specialFontSize,
                    fontWeight: specialUIWeight,
                    backgroundColor: specialKeyUIColor,
                    highlightedBackgroundColor: keyHighlightUIColor,
                    foregroundColor: fgUIColor,
                    cornerRadius: keyCornerRadius,
                    shadowColor: shadowUIColor,
                    shadowOpacity: shadowOpacity,
                    borderColor: borderUIColor,
                    accessibilityLabelText: "Afficher le clavier",
                    accessibilityIdentifierText: "voicePadABC",
                    isKeyboardKeyTrait: false,
                    onTap: onToggleTypingMode
                )
                .frame(width: 70, height: keyHeight)

                if state.needsInputModeSwitchKey {
                    globeKey
                }

                spacebarKey

                backspaceKey

                returnKey(width: 70)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - French Accent Picker Bar

    private var accentPickerBar: some View {
        HStack(spacing: 6) {
            ForEach(state.activeAccents, id: \.self) { accent in
                FastKeyView(
                    title: accent,
                    fontSize: lowercaseFontSize - 1,
                    fontWeight: letterUIWeight,
                    backgroundColor: keyCapUIColor,
                    highlightedBackgroundColor: keyHighlightUIColor,
                    foregroundColor: fgUIColor,
                    cornerRadius: keyCornerRadius,
                    shadowColor: shadowUIColor,
                    shadowOpacity: shadowOpacity,
                    borderColor: borderUIColor,
                    accessibilityLabelText: accent,
                    onTap: { onAccentReplaceTap(accent) }
                )
                .frame(maxWidth: .infinity)
                .frame(height: 38)
            }

            FastKeyView(
                systemImage: "xmark",
                fontSize: specialFontSize,
                fontWeight: specialUIWeight,
                backgroundColor: specialKeyUIColor,
                highlightedBackgroundColor: keyHighlightUIColor,
                foregroundColor: fgUIColor,
                cornerRadius: keyCornerRadius,
                shadowColor: shadowUIColor,
                shadowOpacity: shadowOpacity,
                borderColor: borderUIColor,
                accessibilityLabelText: "Fermer les accents",
                isKeyboardKeyTrait: false,
                onTap: { state.activeAccents = [] }
            )
            .frame(width: 38, height: 38)
        }
        .frame(height: 44)
        .padding(.horizontal, 4)
    }

    // MARK: - Pixel-Accurate iOS 27 Keyboard Grid (Uniform Key Width Across All Rows)

    private var keyboardGrid: some View {
        let rows = KeyboardLayoutEngine.rows(for: state.page, layout: state.layoutMode)

        return GeometryReader { geo in
            let totalWidth = max(geo.size.width, 280)
            let letterKeyWidth = max(24, (totalWidth - 9 * keyHorizontalGap) / 10.0)
            let bottomSideWidth = state.needsInputModeSwitchKey ? CGFloat(48) : min(94, max(78, totalWidth * 0.235))

            VStack(spacing: rowVerticalGap) {
                // Row 1: 10 uniform keys
                HStack(spacing: keyHorizontalGap) {
                    ForEach(rows[0], id: \.self) { key in
                        characterKey(key, width: letterKeyWidth)
                    }
                }

                // Row 2: 10 uniform keys (AZERTY) or 9 centered uniform keys (QWERTY)
                HStack(spacing: keyHorizontalGap) {
                    if rows[1].count < 10 {
                        Spacer(minLength: 0)
                    }
                    ForEach(rows[1], id: \.self) { key in
                        characterKey(key, width: letterKeyWidth)
                    }
                    if rows[1].count < 10 {
                        Spacer(minLength: 0)
                    }
                }

                // Row 3: Shift + centered uniform keys (exact column alignment) + Backspace
                HStack(spacing: keyHorizontalGap) {
                    if state.page == .letters {
                        shiftKey
                    } else {
                        symbolSubpageKey
                    }

                    Spacer(minLength: 6)

                    if state.page == .letters {
                        ForEach(rows[2], id: \.self) { key in
                            characterKey(key, width: letterKeyWidth)
                        }
                    } else {
                        // Numbers / symbols row 3 (. , ? ! ') stretches cleanly like native iOS
                        ForEach(rows[2], id: \.self) { key in
                            characterKey(key, width: nil)
                        }
                    }

                    Spacer(minLength: 6)

                    backspaceKey
                }

                // Row 4: Symmetrical iOS 27 / Wispr Flow bottom bar (123 — spacebar — return)
                HStack(spacing: keyHorizontalGap) {
                    pageToggleKey(width: bottomSideWidth)

                    if state.needsInputModeSwitchKey {
                        globeKey
                    }

                    spacebarKey

                    returnKey(width: min(94, max(78, totalWidth * 0.235)))
                }
            }
            .frame(width: totalWidth, alignment: .top)
        }
        .frame(height: 4 * keyHeight + 3 * rowVerticalGap)
    }

    @ViewBuilder
    private func characterKey(_ base: String, width: CGFloat?) -> some View {
        let display = state.page == .letters
            ? KeyboardLayoutEngine.displayCharacter(base, shift: state.shift)
            : base
        let accents = state.page == .letters
            ? KeyboardLayoutEngine.accents(for: base, shift: state.shift)
            : []
        let fontSize: CGFloat = (state.page == .letters && !state.shift.isUppercased)
            ? lowercaseFontSize
            : uppercaseFontSize

        let keyView = FastKeyView(
            title: display,
            fontSize: fontSize,
            fontWeight: letterUIWeight,
            backgroundColor: keyCapUIColor,
            highlightedBackgroundColor: keyHighlightUIColor,
            foregroundColor: fgUIColor,
            cornerRadius: keyCornerRadius,
            shadowColor: shadowUIColor,
            shadowOpacity: shadowOpacity,
            borderColor: borderUIColor,
            accessibilityLabelText: display,
            accessibilityIdentifierText: "key_\(base)",
            accessibilityHintText: accents.isEmpty ? nil : "Appui long pour les accents",
            supportsLongPress: !accents.isEmpty,
            onTap: { onCharacterTap(display) },
            onLongPressStart: accents.isEmpty ? nil : { state.activeAccents = accents }
        )

        if let width {
            keyView.frame(width: width, height: keyHeight)
        } else {
            keyView
                .frame(maxWidth: .infinity)
                .frame(height: keyHeight)
        }
    }

    private var shiftKey: some View {
        let iconName: String = switch state.shift {
        case .off: "shift"
        case .once: "shift.fill"
        case .capsLock: "capslock.fill"
        }

        let label: String = switch state.shift {
        case .off: "Majuscule"
        case .once: "Majuscule activée"
        case .capsLock: "Verrouillage majuscules activé"
        }

        return FastKeyView(
            systemImage: iconName,
            fontSize: specialFontSize + 2,
            fontWeight: specialUIWeight,
            backgroundColor: state.shift.isUppercased ? activeShiftUIColor : specialKeyUIColor,
            highlightedBackgroundColor: keyHighlightUIColor,
            foregroundColor: state.shift.isUppercased && colorScheme == .light ? .black : fgUIColor,
            cornerRadius: keyCornerRadius,
            shadowColor: shadowUIColor,
            shadowOpacity: shadowOpacity,
            borderColor: borderUIColor,
            accessibilityLabelText: label,
            accessibilityIdentifierText: "key_shift",
            isKeyboardKeyTrait: false,
            isSelectedTrait: state.shift.isUppercased,
            onTap: onShiftTap
        )
        .frame(width: modifierKeyWidth, height: keyHeight)
    }

    private var symbolSubpageKey: some View {
        let title = state.page == .numbers ? "#+=" : "123"
        return FastKeyView(
            title: title,
            fontSize: specialFontSize - 1,
            fontWeight: specialUIWeight,
            backgroundColor: specialKeyUIColor,
            highlightedBackgroundColor: keyHighlightUIColor,
            foregroundColor: fgUIColor,
            cornerRadius: keyCornerRadius,
            shadowColor: shadowUIColor,
            shadowOpacity: shadowOpacity,
            borderColor: borderUIColor,
            accessibilityLabelText: state.page == .numbers ? "Symboles supplémentaires" : "Chiffres",
            accessibilityIdentifierText: "key_subpage",
            isKeyboardKeyTrait: false,
            onTap: { state.page = (state.page == .numbers) ? .symbols : .numbers }
        )
        .frame(width: modifierKeyWidth, height: keyHeight)
    }

    private var backspaceKey: some View {
        FastKeyView(
            systemImage: "delete.left",
            fontSize: specialFontSize + 2,
            fontWeight: specialUIWeight,
            backgroundColor: specialKeyUIColor,
            highlightedBackgroundColor: keyHighlightUIColor,
            foregroundColor: fgUIColor,
            cornerRadius: keyCornerRadius,
            shadowColor: shadowUIColor,
            shadowOpacity: shadowOpacity,
            borderColor: borderUIColor,
            accessibilityLabelText: "Supprimer",
            accessibilityIdentifierText: "key_backspace",
            isKeyboardKeyTrait: false,
            supportsLongPress: true,
            onTap: onBackspaceTap,
            onLongPressStart: onBackspaceHoldStart,
            onLongPressEnd: onBackspaceHoldEnd
        )
        .frame(width: modifierKeyWidth, height: keyHeight)
    }

    private var globeKey: some View {
        FastKeyView(
            systemImage: "globe",
            fontSize: specialFontSize + 2,
            fontWeight: specialUIWeight,
            backgroundColor: specialKeyUIColor,
            highlightedBackgroundColor: keyHighlightUIColor,
            foregroundColor: fgUIColor,
            cornerRadius: keyCornerRadius,
            shadowColor: shadowUIColor,
            shadowOpacity: shadowOpacity,
            borderColor: borderUIColor,
            accessibilityLabelText: "Changer de clavier",
            accessibilityIdentifierText: "key_globe",
            isKeyboardKeyTrait: false,
            onTap: onNextKeyboard
        )
        .frame(width: 42, height: keyHeight)
    }

    private var spacebarKey: some View {
        FastKeyView(
            title: "TalkFlow",
            fontSize: specialFontSize - 0.5,
            fontWeight: specialUIWeight,
            backgroundColor: keyCapUIColor,
            highlightedBackgroundColor: keyHighlightUIColor,
            foregroundColor: fgUIColor.withAlphaComponent(colorScheme == .dark ? 0.85 : 0.72),
            cornerRadius: keyCornerRadius,
            shadowColor: shadowUIColor,
            shadowOpacity: shadowOpacity,
            borderColor: borderUIColor,
            accessibilityLabelText: "Espace",
            accessibilityIdentifierText: "key_space",
            onTap: onSpaceTap
        )
        .frame(maxWidth: .infinity)
        .frame(height: keyHeight)
    }

    private func pageToggleKey(width: CGFloat) -> some View {
        let isLetters = state.page == .letters
        return FastKeyView(
            title: isLetters ? "123" : "ABC",
            fontSize: specialFontSize,
            fontWeight: specialUIWeight,
            backgroundColor: specialKeyUIColor,
            highlightedBackgroundColor: keyHighlightUIColor,
            foregroundColor: fgUIColor,
            cornerRadius: keyCornerRadius,
            shadowColor: shadowUIColor,
            shadowOpacity: shadowOpacity,
            borderColor: borderUIColor,
            accessibilityLabelText: isLetters ? "Chiffres et symboles" : "Lettres",
            accessibilityIdentifierText: "key_123",
            isKeyboardKeyTrait: false,
            onTap: {
                state.activeAccents = []
                state.page = isLetters ? .numbers : .letters
            }
        )
        .frame(width: width, height: keyHeight)
    }

    private func returnKey(width: CGFloat) -> some View {
        FastKeyView(
            systemImage: "return",
            fontSize: specialFontSize + 2,
            fontWeight: specialUIWeight,
            backgroundColor: specialKeyUIColor,
            highlightedBackgroundColor: keyHighlightUIColor,
            foregroundColor: fgUIColor,
            cornerRadius: keyCornerRadius,
            shadowColor: shadowUIColor,
            shadowOpacity: shadowOpacity,
            borderColor: borderUIColor,
            accessibilityLabelText: "Retour",
            accessibilityIdentifierText: "key_return",
            isKeyboardKeyTrait: false,
            onTap: onReturnTap
        )
        .frame(width: width, height: keyHeight)
    }

    private func formatTime(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    // MARK: - Exact Measured iOS 27 Liquid Glass Key Colors

    /// Unified translucent dark gray measured directly from iOS 27 Native AZERTY & Wispr Flow:
    /// RGB(0.27, 0.27, 0.28) over the iOS 27 RGB(0.12) glass surface.
    private var keyCapUIColor: UIColor {
        if colorScheme == .dark {
            if colorSchemeContrast == .increased {
                return UIColor(white: 1.0, alpha: 0.26)
            }
            return UIColor(white: 1.0, alpha: 0.175)
        }
        return UIColor(white: 1.0, alpha: 0.96)
    }

    /// On iOS 27 Dark Mode, special keys (123, Backspace, Return, unshifted Shift) match the unified keycap tone.
    private var specialKeyUIColor: UIColor {
        if colorScheme == .dark {
            if colorSchemeContrast == .increased {
                return UIColor(white: 1.0, alpha: 0.24)
            }
            return UIColor(white: 1.0, alpha: 0.175)
        }
        return UIColor(red: 0.68, green: 0.70, blue: 0.74, alpha: 0.92)
    }

    /// Active Shift key (measured RGB(0.42) in Wispr Flow screenshot)
    private var activeShiftUIColor: UIColor {
        if colorScheme == .dark {
            return UIColor(white: 1.0, alpha: 0.34)
        }
        return .white
    }

    private var keyHighlightUIColor: UIColor {
        colorScheme == .dark ? UIColor(white: 1.0, alpha: 0.38) : UIColor(white: 0.84, alpha: 1.0)
    }

    private var fgUIColor: UIColor {
        colorScheme == .dark ? .white : .black
    }

    private var shadowUIColor: UIColor {
        UIColor.black
    }

    private var shadowOpacity: Float {
        colorScheme == .dark ? 0.18 : 0.24
    }

    private var borderUIColor: UIColor? {
        colorSchemeContrast == .increased ? fgUIColor.withAlphaComponent(0.35) : nil
    }
}
