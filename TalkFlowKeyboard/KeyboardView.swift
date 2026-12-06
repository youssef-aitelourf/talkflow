import Observation
import SwiftUI
import TalkFlowCore

@MainActor
@Observable
final class KeyboardState {
    var layoutMode: KeyboardLayoutMode = .azerty
    var page: KeyboardPage = .letters
    var shift: ShiftState = .once
    var selectedStyle: DictationStyle = .natural
    var hasFullAccess: Bool = false
    var needsInputModeSwitchKey: Bool = true
    var suggestions: [String] = []
    var availableText: String?
    var statusMessage: String?
    var activeAccents: [String] = []

    private var statusTask: Task<Void, Never>?

    func flashStatus(_ message: String) {
        statusMessage = message
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.statusMessage = nil
        }
    }
}

struct KeyboardView: View {
    let state: KeyboardState
    let onCharacterTap: (String) -> Void
    let onShiftTap: () -> Void
    let onSpaceTap: () -> Void
    let onBackspaceTap: () -> Void
    let onBackspaceHoldStart: () -> Void
    let onBackspaceHoldEnd: () -> Void
    let onReturnTap: () -> Void
    let onNextKeyboard: () -> Void
    let onSuggestionTap: (String) -> Void
    let onInsertDictatedText: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.legibilityWeight) private var legibilityWeight
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    // Follows iPhone Dynamic Type ("Taille du texte") + Bold Text ("Texte en gras")
    @ScaledMetric(relativeTo: .title2) private var rawLetterFontSize: CGFloat = 22
    @ScaledMetric(relativeTo: .body) private var rawSpecialFontSize: CGFloat = 15
    @ScaledMetric(relativeTo: .body) private var rawKeyHeight: CGFloat = 44

    private var letterFontSize: CGFloat {
        min(max(rawLetterFontSize, 20), 30)
    }

    private var specialFontSize: CGFloat {
        min(max(rawSpecialFontSize, 14), 20)
    }

    private var keyHeight: CGFloat {
        min(max(rawKeyHeight, 43), 50)
    }

    private var isBoldTextEnabled: Bool {
        legibilityWeight == .bold
    }

    private var letterFontWeight: Font.Weight {
        isBoldTextEnabled ? .semibold : .regular
    }

    private var specialFontWeight: Font.Weight {
        isBoldTextEnabled ? .bold : .medium
    }

    var body: some View {
        VStack(spacing: 6) {
            if !state.activeAccents.isEmpty {
                accentPickerBar
            } else {
                nativeTopBar
            }

            keyboardGrid
        }
        .padding(.horizontal, 4)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Minimal Apple-Native QuickType Bar + Icon-Only Mic Button

    private var nativeTopBar: some View {
        HStack(spacing: 6) {
            // Left/Center: QuickType suggestions (or subtle App Group insert pill if available)
            if let status = state.statusMessage {
                Text(status)
                    .font(.system(size: specialFontSize, weight: .semibold))
                    .foregroundStyle(.green)
                    .frame(maxWidth: .infinity, alignment: .center)
            } else if !state.suggestions.isEmpty {
                suggestionsStrip
            } else if let text = state.availableText, !text.isEmpty {
                Button {
                    onInsertDictatedText(text)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "text.insert")
                            .font(.caption.weight(.bold))
                        Text(text)
                            .font(.system(size: specialFontSize - 1, weight: letterFontWeight))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 36)
                    .background(specialKeyFill.opacity(0.65), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Insérer : \(text)")
            } else if !state.hasFullAccess {
                Text("Active « Accès complet » dans Réglages")
                    .font(.caption.weight(specialFontWeight))
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 6)
            } else {
                Spacer(minLength: 0)
            }

            // Right: Single icon-only dictation button (no text), PAC-safe SwiftUI Link
            if state.hasFullAccess {
                Link(destination: KeyboardLayoutEngine.dictationURL(style: state.selectedStyle)) {
                    Image(systemName: "mic.fill")
                        .font(.system(size: specialFontSize + 2, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 36)
                        .background(Color.accentColor, in: Circle())
                }
                .accessibilityLabel("Dicter")
            }
        }
        .frame(height: 40)
        .padding(.horizontal, 4)
    }

    private var suggestionsStrip: some View {
        HStack(spacing: 0) {
            ForEach(Array(state.suggestions.enumerated()), id: \.offset) { index, word in
                if index > 0 {
                    Rectangle()
                        .fill(Color.primary.opacity(0.14))
                        .frame(width: 1, height: 20)
                }
                Button {
                    onSuggestionTap(word)
                } label: {
                    Text(word)
                        .font(.system(size: specialFontSize + 1, weight: letterFontWeight))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Suggestion \(word)")
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - French Accent Picker Bar (on long-press vowel/c)

    private var accentPickerBar: some View {
        HStack(spacing: 8) {
            ForEach(state.activeAccents, id: \.self) { accent in
                Button {
                    onCharacterTap(accent)
                } label: {
                    Text(accent)
                        .font(.system(size: letterFontSize, weight: letterFontWeight))
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .background(letterKeyFill, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(keyBorder(cornerRadius: 6))
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(accent)
                .accessibilityAddTraits(.isKeyboardKey)
            }

            Button {
                state.activeAccents = []
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: specialFontSize, weight: specialFontWeight))
                    .frame(width: 38, height: 38)
                    .background(specialKeyFill, in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Fermer les accents")
        }
        .frame(height: 40)
        .padding(.horizontal, 4)
    }

    // MARK: - Native-Styled AZERTY / QWERTY Keyboard Grid

    private var keyboardGrid: some View {
        let rows = KeyboardLayoutEngine.rows(for: state.page, layout: state.layoutMode)

        return VStack(spacing: 8) {
            HStack(spacing: 5) {
                ForEach(rows[0], id: \.self) { key in
                    characterKey(key)
                }
            }

            HStack(spacing: 5) {
                if state.page == .letters && state.layoutMode == .qwerty {
                    Spacer(minLength: 10)
                }
                ForEach(rows[1], id: \.self) { key in
                    characterKey(key)
                }
                if state.page == .letters && state.layoutMode == .qwerty {
                    Spacer(minLength: 10)
                }
            }

            HStack(spacing: 5) {
                if state.page == .letters {
                    shiftKey
                } else {
                    symbolSubpageKey
                }

                ForEach(rows[2], id: \.self) { key in
                    characterKey(key)
                }

                backspaceKey
            }

            HStack(spacing: 5) {
                pageToggleKey

                if state.needsInputModeSwitchKey {
                    Button(action: onNextKeyboard) {
                        Image(systemName: "globe")
                            .font(.system(size: specialFontSize + 2, weight: specialFontWeight))
                            .frame(width: 42, height: keyHeight - 2)
                            .background(specialKeyFill, in: RoundedRectangle(cornerRadius: 7))
                            .overlay(keyBorder(cornerRadius: 7))
                            .foregroundStyle(.primary)
                            .shadow(color: keyShadow, radius: 0, y: 1)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Changer de clavier")
                }

                Button(action: onSpaceTap) {
                    Text("espace")
                        .font(.system(size: specialFontSize, weight: letterFontWeight))
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                        .frame(height: keyHeight - 2)
                        .background(letterKeyFill, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(keyBorder(cornerRadius: 7))
                        .foregroundStyle(.primary)
                        .shadow(color: keyShadow, radius: 0, y: 1)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Espace")
                .accessibilityAddTraits(.isKeyboardKey)

                Button(action: onReturnTap) {
                    Image(systemName: "return")
                        .font(.system(size: specialFontSize + 2, weight: .semibold))
                        .frame(width: 72, height: keyHeight - 2)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 7))
                        .foregroundStyle(.white)
                        .shadow(color: keyShadow, radius: 0, y: 1)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Retour")
            }
        }
    }

    private func characterKey(_ base: String) -> some View {
        let display = state.page == .letters
            ? KeyboardLayoutEngine.displayCharacter(base, shift: state.shift)
            : base
        let accents = state.page == .letters
            ? KeyboardLayoutEngine.accents(for: base, shift: state.shift)
            : []

        return Text(display)
            .font(.system(size: letterFontSize, weight: letterFontWeight))
            .minimumScaleFactor(0.72)
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .frame(height: keyHeight)
            .background(letterKeyFill, in: RoundedRectangle(cornerRadius: 6))
            .overlay(keyBorder(cornerRadius: 6))
            .foregroundStyle(.primary)
            .shadow(color: keyShadow, radius: 0, y: 1)
            .contentShape(Rectangle())
            .onTapGesture {
                onCharacterTap(display)
            }
            .onLongPressGesture(minimumDuration: 0.35) {
                if !accents.isEmpty {
                    state.activeAccents = accents
                }
            }
            .accessibilityElement()
            .accessibilityLabel(display)
            .accessibilityHint(accents.isEmpty ? "" : "Appui long pour les accents")
            .accessibilityAddTraits(.isKeyboardKey)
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

        return Button(action: onShiftTap) {
            Image(systemName: iconName)
                .font(.system(size: specialFontSize + 2, weight: specialFontWeight))
                .frame(width: 44, height: keyHeight)
                .background(
                    state.shift.isUppercased ? letterKeyFill : specialKeyFill,
                    in: RoundedRectangle(cornerRadius: 6)
                )
                .overlay(keyBorder(cornerRadius: 6))
                .foregroundStyle(.primary)
                .shadow(color: keyShadow, radius: 0, y: 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(state.shift.isUppercased ? [.isButton, .isSelected] : .isButton)
    }

    private var symbolSubpageKey: some View {
        let title = state.page == .numbers ? "#+=" : "123"
        return Button {
            state.page = (state.page == .numbers) ? .symbols : .numbers
        } label: {
            Text(title)
                .font(.system(size: specialFontSize - 1, weight: specialFontWeight))
                .minimumScaleFactor(0.8)
                .frame(width: 44, height: keyHeight)
                .background(specialKeyFill, in: RoundedRectangle(cornerRadius: 6))
                .overlay(keyBorder(cornerRadius: 6))
                .foregroundStyle(.primary)
                .shadow(color: keyShadow, radius: 0, y: 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state.page == .numbers ? "Symboles supplémentaires" : "Chiffres")
    }

    private var backspaceKey: some View {
        Image(systemName: "delete.left")
            .font(.system(size: specialFontSize + 2, weight: specialFontWeight))
            .frame(width: 44, height: keyHeight)
            .background(specialKeyFill, in: RoundedRectangle(cornerRadius: 6))
            .overlay(keyBorder(cornerRadius: 6))
            .foregroundStyle(.primary)
            .shadow(color: keyShadow, radius: 0, y: 1)
            .contentShape(Rectangle())
            .onTapGesture {
                onBackspaceTap()
            }
            .onLongPressGesture(minimumDuration: 0.35, pressing: { isPressing in
                if isPressing {
                    onBackspaceHoldStart()
                } else {
                    onBackspaceHoldEnd()
                }
            }, perform: {})
            .accessibilityElement()
            .accessibilityLabel("Supprimer")
            .accessibilityAddTraits(.isButton)
    }

    private var pageToggleKey: some View {
        let isLetters = state.page == .letters
        return Button {
            state.activeAccents = []
            state.page = isLetters ? .numbers : .letters
        } label: {
            Text(isLetters ? "123" : "ABC")
                .font(.system(size: specialFontSize, weight: specialFontWeight))
                .minimumScaleFactor(0.8)
                .frame(width: 46, height: keyHeight - 2)
                .background(specialKeyFill, in: RoundedRectangle(cornerRadius: 7))
                .overlay(keyBorder(cornerRadius: 7))
                .foregroundStyle(.primary)
                .shadow(color: keyShadow, radius: 0, y: 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isLetters ? "Chiffres et symboles" : "Lettres")
    }

    // MARK: - Native Apple Keyboard Adaptive Colors & Contrast

    private var letterKeyFill: Color {
        if colorScheme == .dark {
            return colorSchemeContrast == .increased ? Color(white: 0.42) : Color(white: 0.34)
        }
        return Color.white
    }

    private var specialKeyFill: Color {
        if colorScheme == .dark {
            return colorSchemeContrast == .increased ? Color(white: 0.28) : Color(white: 0.21)
        }
        return Color(red: 0.68, green: 0.70, blue: 0.74)
    }

    private var keyShadow: Color {
        colorScheme == .dark ? Color.black.opacity(0.45) : Color.black.opacity(0.32)
    }

    @ViewBuilder
    private func keyBorder(cornerRadius: CGFloat) -> some View {
        if colorSchemeContrast == .increased {
            RoundedRectangle(cornerRadius: cornerRadius)
                .stroke(Color.primary.opacity(0.35), lineWidth: 1)
        }
    }
}
