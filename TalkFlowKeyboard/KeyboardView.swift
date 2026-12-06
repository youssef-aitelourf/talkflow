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

    // MARK: - Wispr Flow Top Bar (48 pt height, Apple HIG accessible)

    private var wisprTopBar: some View {
        HStack(spacing: 6) {
            // Native SwiftUI Link — PAC-safe on arm64e (iPhone 17 Pro / iOS 18–27), zero unsafeBitCast
            if state.hasFullAccess {
                Link(destination: KeyboardLayoutEngine.dictationURL(style: state.selectedStyle)) {
                    HStack(spacing: 6) {
                        Image(systemName: "mic.fill")
                            .font(.subheadline.weight(.bold))
                        Text("Dicter")
                            .font(.subheadline.weight(.bold))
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
                        .font(.caption.weight(.semibold))
                    Text("Accès complet requis")
                        .font(.caption.weight(.semibold))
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
                        .font(.caption2.weight(.semibold))
                    Text(state.selectedStyle.displayName)
                        .font(.caption.weight(.semibold))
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
                    .font(.caption.weight(.semibold))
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
                            .font(.caption.weight(.medium))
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
                        .font(.title3.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(letterKeyFill, in: RoundedRectangle(cornerRadius: 8))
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
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 40, height: 42)
                    .background(specialKeyFill, in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Fermer les accents")
        }
        .frame(height: 44)
        .padding(.horizontal, 2)
    }

    // MARK: - Full AZERTY / QWERTY Keyboard Grid

    private var keyboardGrid: some View {
        let rows = KeyboardLayoutEngine.rows(for: state.page, layout: state.layoutMode)

        return VStack(spacing: 7) {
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
                            .font(.body.weight(.medium))
                            .frame(width: 42, height: 42)
                            .background(specialKeyFill, in: RoundedRectangle(cornerRadius: 7))
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Changer de clavier")
                }

                Button(action: onSpaceTap) {
                    Text("espace")
                        .font(.subheadline)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(letterKeyFill, in: RoundedRectangle(cornerRadius: 7))
                        .foregroundStyle(.primary)
                        .shadow(color: keyShadow, radius: 0, y: 1)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Espace")
                .accessibilityAddTraits(.isKeyboardKey)

                Button(action: onReturnTap) {
                    Image(systemName: "return")
                        .font(.body.weight(.semibold))
                        .frame(width: 72, height: 42)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 7))
                        .foregroundStyle(.white)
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
            .font(.system(size: 21, weight: .regular))
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(letterKeyFill, in: RoundedRectangle(cornerRadius: 6))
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
                .font(.body.weight(.medium))
                .frame(width: 44, height: 44)
                .background(
                    state.shift.isUppercased ? letterKeyFill : specialKeyFill,
                    in: RoundedRectangle(cornerRadius: 6)
                )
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
                .font(.footnote.weight(.semibold))
                .frame(width: 44, height: 44)
                .background(specialKeyFill, in: RoundedRectangle(cornerRadius: 6))
                .foregroundStyle(.primary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state.page == .numbers ? "Symboles supplémentaires" : "Chiffres")
    }

    private var backspaceKey: some View {
        Image(systemName: "delete.left")
            .font(.body.weight(.medium))
            .frame(width: 44, height: 44)
            .background(specialKeyFill, in: RoundedRectangle(cornerRadius: 6))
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
                .font(.subheadline.weight(.medium))
                .frame(width: 46, height: 42)
                .background(specialKeyFill, in: RoundedRectangle(cornerRadius: 7))
                .foregroundStyle(.primary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isLetters ? "Chiffres et symboles" : "Lettres")
    }

    // MARK: - Adaptive High-Contrast Colors

    private var letterKeyFill: Color {
        colorScheme == .dark ? Color(white: 0.36) : Color.white
    }

    private var specialKeyFill: Color {
        colorScheme == .dark ? Color(white: 0.22) : Color(red: 0.69, green: 0.71, blue: 0.75)
    }

    private var keyShadow: Color {
        colorScheme == .dark ? Color.black.opacity(0.45) : Color.black.opacity(0.28)
    }
}
