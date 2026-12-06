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
    var availableText: String?
    var statusMessage: String?
    var activeAccents: [String] = []

    private var statusTask: Task<Void, Never>?

    func flashStatus(_ message: String) {
        statusMessage = message
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            self?.statusMessage = nil
        }
    }

    func cycleStyle() -> DictationStyle {
        let all = DictationStyle.allCases
        guard let idx = all.firstIndex(of: selectedStyle) else { return .natural }
        let next = all[(idx + 1) % all.count]
        selectedStyle = next
        return next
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
    let onInsertDictatedText: (String) -> Void
    let onSelectStyle: (DictationStyle) -> Void
    let onToggleLayout: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.legibilityWeight) private var legibilityWeight
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    // Respects iOS Dynamic Type ("Taille du texte") while staying clean on 10-key rows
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
                wisprTopBar
            }

            keyboardGrid
        }
        .padding(.horizontal, 4)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Wispr Flow Top Bar (Apple HIG accessible, respects Bold Text & Dynamic Type)

    private var wisprTopBar: some View {
        HStack(spacing: 6) {
            // Native SwiftUI Link — PAC-safe on arm64e (iPhone 17 Pro / iOS 18–27), zero unsafeBitCast
            if state.hasFullAccess {
                Link(destination: KeyboardLayoutEngine.dictationURL(style: state.selectedStyle)) {
                    HStack(spacing: 6) {
                        Image(systemName: "mic.fill")
                            .font(.system(size: specialFontSize, weight: .bold))
                        Text("Dicter")
                            .font(.system(size: specialFontSize, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .background(
                        LinearGradient(
                            colors: [Color(red: 0.36, green: 0.35, blue: 0.92), Color(red: 0.25, green: 0.21, blue: 0.78)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: Capsule()
                    )
                }
                .accessibilityLabel("Dicter en mode \(state.selectedStyle.displayName)")
            } else {
                HStack(spacing: 5) {
                    Image(systemName: "lock.open.fill")
                        .font(.caption.weight(.bold))
                    Text("Accès complet requis")
                        .font(.caption.weight(specialFontWeight))
                        .lineLimit(1)
                }
                .foregroundStyle(.orange)
                .padding(.horizontal, 10)
                .frame(height: 40)
                .background(Color.orange.opacity(0.14), in: Capsule())
                .accessibilityLabel("Active Autoriser l'accès complet dans Réglages Clavier TalkFlow")
            }

            // Style cycler pill
            Button {
                let next = state.cycleStyle()
                onSelectStyle(next)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: state.selectedStyle.systemImage)
                        .font(.caption2.weight(specialFontWeight))
                    Text(state.selectedStyle.displayName)
                        .font(.caption.weight(specialFontWeight))
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .frame(height: 40)
                .background(specialKeyFill, in: Capsule())
                .foregroundStyle(.primary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Style de dictée : \(state.selectedStyle.displayName). Appuie pour changer.")

            // Insert / status pill (when dictation or clipboard text is ready)
            if let status = state.statusMessage {
                Text(status)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.green)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 4)
            } else if let text = state.availableText, !text.isEmpty {
                Button {
                    onInsertDictatedText(text)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "text.insert")
                            .font(.caption.weight(.bold))
                        Text(text)
                            .font(.caption.weight(specialFontWeight))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 40)
                    .background(Color.green.opacity(0.9), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Insérer le texte dicté : \(text)")
            } else {
                Spacer(minLength: 4)
            }

            // AZERTY / QWERTY quick toggle
            Button(action: onToggleLayout) {
                Text(state.layoutMode == .azerty ? "AZ" : "QW")
                    .font(.caption2.weight(.bold))
                    .frame(width: 34, height: 40)
                    .background(specialKeyFill, in: Capsule())
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Disposition clavier \(state.layoutMode.displayName). Appuie pour basculer.")
        }
        .frame(height: 44)
        .padding(.horizontal, 2)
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
                        .frame(height: 42)
                        .background(letterKeyFill, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(keyBorder(cornerRadius: 7))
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
                    .frame(width: 40, height: 42)
                    .background(specialKeyFill, in: RoundedRectangle(cornerRadius: 7))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Fermer les accents")
        }
        .frame(height: 44)
        .padding(.horizontal, 2)
    }

    // MARK: - Full Native-Styled AZERTY / QWERTY Keyboard Grid

    private var keyboardGrid: some View {
        let rows = KeyboardLayoutEngine.rows(for: state.page, layout: state.layoutMode)

        return VStack(spacing: 8) {
            // Row 1
            HStack(spacing: 5) {
                ForEach(rows[0], id: \.self) { key in
                    characterKey(key)
                }
            }

            // Row 2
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

            // Row 3 (Shift / Symbols + keys + Backspace)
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

            // Row 4 (123/ABC + Globe + Space + Return)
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
