import Observation
import SwiftUI
import TalkFlowCore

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
    var hasFullAccess: Bool = false
    var needsInputModeSwitchKey: Bool = true
    var isBackgroundSessionReachable: Bool = false
    var dictationMode: KeyboardDictationMode = .idle
    var recordingSeconds: Int = 0
    var suggestions: [String] = []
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
    let onStartInPlaceDictation: () -> Void
    let onStopInPlaceDictation: () -> Void
    let onCancelInPlaceDictation: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.legibilityWeight) private var legibilityWeight
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    // Respects iPhone Dynamic Type ("Taille du texte") & Bold Text ("Texte en gras")
    @ScaledMetric(relativeTo: .title2) private var rawLetterFontSize: CGFloat = 23
    @ScaledMetric(relativeTo: .body) private var rawSpecialFontSize: CGFloat = 16

    private var letterFontSize: CGFloat {
        min(max(rawLetterFontSize, 21), 29)
    }

    private var specialFontSize: CGFloat {
        min(max(rawSpecialFontSize, 15), 20)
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

    private let keyHeight: CGFloat = 44
    private let keyCornerRadius: CGFloat = 8.5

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
        .padding(.top, 4)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: - Minimal Apple-Native QuickType Bar + Icon-Only Mic / In-Place Recorder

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
        .frame(height: 38)
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private var idleTopBarContent: some View {
        if let status = state.statusMessage {
            Text(status)
                .font(.system(size: specialFontSize - 1, weight: .semibold))
                .foregroundStyle(.secondary)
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
                .frame(height: 34)
                .background(specialKeyFill, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Insérer : \(text)")
        } else if !state.hasFullAccess {
            Text("Active « Accès complet » dans Réglages")
                .font(.caption.weight(specialFontWeight))
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Spacer(minLength: 0)
        }

        // Right: Compact icon-only microphone button (no text)
        if state.hasFullAccess {
            if state.isBackgroundSessionReachable {
                // In-place background recording (stays inside WhatsApp / Messages!)
                Button(action: onStartInPlaceDictation) {
                    Image(systemName: "mic.fill")
                        .font(.system(size: specialFontSize + 1, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Color.accentColor, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dicter sur place")
            } else {
                // First wake-up via PAC-safe SwiftUI Link (activates Hi-Fi background session)
                Link(destination: KeyboardLayoutEngine.dictationURL(style: state.selectedStyle)) {
                    Image(systemName: "mic.fill")
                        .font(.system(size: specialFontSize + 1, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Color.accentColor, in: Circle())
                }
                .accessibilityLabel("Dicter")
            }
        }
    }

    private var inPlaceRecordingBar: some View {
        HStack(spacing: 10) {
            Button(action: onCancelInPlaceDictation) {
                Image(systemName: "xmark")
                    .font(.system(size: specialFontSize - 1, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 34)
                    .background(specialKeyFill, in: Circle())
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
                    .frame(width: 36, height: 36)
                    .background(Color.red, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Arrêter et insérer la dictée")
        }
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
                        .frame(height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Suggestion \(word)")
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - French Accent Picker Bar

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
                        .frame(height: 36)
                        .background(letterKeyFill, in: RoundedRectangle(cornerRadius: keyCornerRadius))
                        .overlay(keyBorder(cornerRadius: keyCornerRadius))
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
                    .frame(width: 36, height: 36)
                    .background(specialKeyFill, in: RoundedRectangle(cornerRadius: keyCornerRadius))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Fermer les accents")
        }
        .frame(height: 38)
        .padding(.horizontal, 4)
    }

    // MARK: - Pixel-Accurate iOS 27 Keyboard Grid

    private var keyboardGrid: some View {
        let rows = KeyboardLayoutEngine.rows(for: state.page, layout: state.layoutMode)

        return VStack(spacing: 10) {
            // Row 1 (10 keys)
            HStack(spacing: 5.5) {
                ForEach(rows[0], id: \.self) { key in
                    characterKey(key)
                }
            }

            // Row 2 (10 keys AZERTY / 9 keys QWERTY)
            HStack(spacing: 5.5) {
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

            // Row 3 (Native Apple layout: Shift + W X C V B N + Backspace)
            HStack(spacing: 5.5) {
                if state.page == .letters {
                    shiftKey
                } else {
                    symbolSubpageKey
                }

                Spacer(minLength: 4)

                ForEach(rows[2], id: \.self) { key in
                    characterKey(key)
                }

                Spacer(minLength: 4)

                backspaceKey
            }

            // Row 4 (123 + Globe if needed + clean FR EN spacebar + neutral Return key)
            HStack(spacing: 6) {
                pageToggleKey

                if state.needsInputModeSwitchKey {
                    Button(action: onNextKeyboard) {
                        Image(systemName: "globe")
                            .font(.system(size: specialFontSize + 2, weight: specialFontWeight))
                            .frame(width: 44, height: keyHeight)
                            .background(specialKeyFill, in: RoundedRectangle(cornerRadius: keyCornerRadius))
                            .overlay(keyBorder(cornerRadius: keyCornerRadius))
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Changer de clavier")
                }

                Button(action: onSpaceTap) {
                    ZStack(alignment: .bottomTrailing) {
                        RoundedRectangle(cornerRadius: keyCornerRadius)
                            .fill(letterKeyFill)
                            .overlay(keyBorder(cornerRadius: keyCornerRadius))
                            .shadow(color: keyShadow, radius: 0, y: 1)

                        Text(state.layoutMode == .azerty ? "FR EN" : "EN FR")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary.opacity(0.8))
                            .padding(.trailing, 8)
                            .padding(.bottom, 5)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: keyHeight)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Espace")
                .accessibilityAddTraits(.isKeyboardKey)

                Button(action: onReturnTap) {
                    Image(systemName: "return")
                        .font(.system(size: specialFontSize + 2, weight: specialFontWeight))
                        .frame(width: 82, height: keyHeight)
                        .background(specialKeyFill, in: RoundedRectangle(cornerRadius: keyCornerRadius))
                        .overlay(keyBorder(cornerRadius: keyCornerRadius))
                        .foregroundStyle(.primary)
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
            .minimumScaleFactor(0.75)
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .frame(height: keyHeight)
            .background(letterKeyFill, in: RoundedRectangle(cornerRadius: keyCornerRadius))
            .overlay(keyBorder(cornerRadius: keyCornerRadius))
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
                .frame(width: 48, height: keyHeight)
                .background(
                    state.shift.isUppercased ? letterKeyFill : specialKeyFill,
                    in: RoundedRectangle(cornerRadius: keyCornerRadius)
                )
                .overlay(keyBorder(cornerRadius: keyCornerRadius))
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
                .frame(width: 48, height: keyHeight)
                .background(specialKeyFill, in: RoundedRectangle(cornerRadius: keyCornerRadius))
                .overlay(keyBorder(cornerRadius: keyCornerRadius))
                .foregroundStyle(.primary)
                .shadow(color: keyShadow, radius: 0, y: 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state.page == .numbers ? "Symboles supplémentaires" : "Chiffres")
    }

    private var backspaceKey: some View {
        Image(systemName: "delete.left")
            .font(.system(size: specialFontSize + 2, weight: specialFontWeight))
            .frame(width: 48, height: keyHeight)
            .background(specialKeyFill, in: RoundedRectangle(cornerRadius: keyCornerRadius))
            .overlay(keyBorder(cornerRadius: keyCornerRadius))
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
                .frame(width: 52, height: keyHeight)
                .background(specialKeyFill, in: RoundedRectangle(cornerRadius: keyCornerRadius))
                .overlay(keyBorder(cornerRadius: keyCornerRadius))
                .foregroundStyle(.primary)
                .shadow(color: keyShadow, radius: 0, y: 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isLetters ? "Chiffres et symboles" : "Lettres")
    }

    private func formatTime(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    // MARK: - Exact iOS 27 Native Keyboard Colors

    private var letterKeyFill: Color {
        if colorScheme == .dark {
            return colorSchemeContrast == .increased ? Color(white: 0.32) : Color(white: 0.25)
        }
        return Color.white
    }

    private var specialKeyFill: Color {
        if colorScheme == .dark {
            return colorSchemeContrast == .increased ? Color(white: 0.22) : Color(white: 0.16)
        }
        return Color(red: 0.68, green: 0.70, blue: 0.74)
    }

    private var keyShadow: Color {
        colorScheme == .dark ? Color.black.opacity(0.35) : Color.black.opacity(0.28)
    }

    @ViewBuilder
    private func keyBorder(cornerRadius: CGFloat) -> some View {
        if colorSchemeContrast == .increased {
            RoundedRectangle(cornerRadius: cornerRadius)
                .stroke(Color.primary.opacity(0.35), lineWidth: 1)
        }
    }
}
