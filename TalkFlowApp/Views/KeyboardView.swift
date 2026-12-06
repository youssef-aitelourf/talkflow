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

/// Decoupled 44 pt Top Header Bar (Typing/Voice Toggle + Apple QuickType 3-Slot Auto-Correct + Wispr White Mic Circle).
/// Isolated from `NativeKeyboardGridView` so suggestion updates NEVER cause key grid layout or touch lag.
struct KeyboardTopBarView: View {
    let state: KeyboardState
    let onAccentReplaceTap: (String) -> Void
    let onSuggestionTap: (KeyboardSuggestion) -> Void
    let onInsertDictatedText: (String) -> Void
    let onStartInPlaceDictation: () -> Void
    let onStopInPlaceDictation: () -> Void
    let onCancelInPlaceDictation: () -> Void
    let onToggleTypingMode: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.legibilityWeight) private var legibilityWeight
    @ScaledMetric(relativeTo: .body) private var rawSpecialFontSize: CGFloat = 16.0

    private var specialFontSize: CGFloat {
        min(max(rawSpecialFontSize, 15), 19)
    }

    private var isBold: Bool {
        legibilityWeight == .bold
    }

    private var letterFontWeight: Font.Weight {
        isBold ? .semibold : .regular
    }

    private var specialFontWeight: Font.Weight {
        isBold ? .semibold : .medium
    }

    private var keyCapColor: Color {
        colorScheme == .dark ? Color(white: 1.0, opacity: 0.175) : Color(white: 1.0, opacity: 0.96)
    }

    private var activePillColor: Color {
        colorScheme == .dark ? Color(white: 1.0, opacity: 0.28) : Color(white: 1.0, opacity: 0.96)
    }

    var body: some View {
        Group {
            if !state.activeAccents.isEmpty {
                accentPickerBar
            } else {
                nativeTopBar
            }
        }
        .frame(height: 44)
        .padding(.horizontal, 4)
    }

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
    }

    @ViewBuilder
    private var idleTopBarContent: some View {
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
                .background(keyCapColor, in: Capsule())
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

        if state.hasFullAccess && state.showLetterKeys {
            KeyboardMicActionView(
                state: state,
                size: 42,
                iconSize: 19,
                onStartInPlaceDictation: onStartInPlaceDictation
            )
        }
    }

    private var inPlaceRecordingBar: some View {
        HStack(spacing: 10) {
            Button(action: onCancelInPlaceDictation) {
                Image(systemName: "xmark")
                    .font(.system(size: specialFontSize - 1, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
                    .background(keyCapColor, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Annuler la dictée")

            HStack(spacing: 6) {
                Circle()
                    .fill(Color.red)
                    .frame(width: 8, height: 8)
                Text(String(format: "%d:%02d", state.recordingSeconds / 60, state.recordingSeconds % 60))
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
                            suggestion.isAutoCorrection ? activePillColor : Color.clear,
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

    private var accentPickerBar: some View {
        HStack(spacing: 6) {
            ForEach(state.activeAccents, id: \.self) { accent in
                Button {
                    onAccentReplaceTap(accent)
                } label: {
                    Text(accent)
                        .font(.system(size: 22, weight: letterFontWeight))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .background(keyCapColor, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(accent)
            }

            Button {
                state.activeAccents = []
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: specialFontSize, weight: specialFontWeight))
                    .foregroundStyle(.primary)
                    .frame(width: 38, height: 38)
                    .background(keyCapColor, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Fermer les accents")
        }
    }
}

struct KeyboardMicActionView: View {
    let state: KeyboardState
    let size: CGFloat
    let iconSize: CGFloat
    let onStartInPlaceDictation: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if state.isBackgroundSessionReachable {
            Button(action: onStartInPlaceDictation) {
                micCircleIcon
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("micButton")
            .accessibilityLabel("Dicter")
        } else {
            Link(destination: KeyboardLayoutEngine.dictationURL(style: state.selectedStyle)) {
                micCircleIcon
            }
            .accessibilityIdentifier("micButton")
            .accessibilityLabel("Dicter")
        }
    }

    private var micCircleIcon: some View {
        Image(systemName: "mic.fill")
            .font(.system(size: iconSize, weight: .semibold))
            .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
            .frame(width: size, height: size)
            .background(colorScheme == .dark ? Color.white : Color.black, in: Circle())
    }
}

/// Clean Voice-Only Pad ("Ne pas écrire" mode).
struct VoiceOnlyPadView: View {
    let state: KeyboardState
    let onSpaceTap: () -> Void
    let onBackspaceTap: () -> Void
    let onReturnTap: () -> Void
    let onNextKeyboard: () -> Void
    let onStartInPlaceDictation: () -> Void
    let onStopInPlaceDictation: () -> Void
    let onToggleTypingMode: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.legibilityWeight) private var legibilityWeight

    private var keyCapColor: Color {
        colorScheme == .dark ? Color(white: 1.0, opacity: 0.175) : Color(white: 1.0, opacity: 0.96)
    }

    private var specialColor: Color {
        colorScheme == .dark ? Color(white: 1.0, opacity: 0.175) : Color(red: 0.68, green: 0.70, blue: 0.74, opacity: 0.92)
    }

    private var weight: Font.Weight {
        legibilityWeight == .bold ? .semibold : .medium
    }

    var body: some View {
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
                KeyboardMicActionView(
                    state: state,
                    size: 86,
                    iconSize: 34,
                    onStartInPlaceDictation: onStartInPlaceDictation
                )
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                Button(action: onToggleTypingMode) {
                    Text("ABC")
                        .font(.system(size: 16, weight: weight))
                        .foregroundStyle(.primary)
                        .frame(width: 70, height: 43)
                        .background(specialColor, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("voicePadABC")
                .accessibilityLabel("Afficher le clavier")

                if state.needsInputModeSwitchKey {
                    Button(action: onNextKeyboard) {
                        Image(systemName: "globe")
                            .font(.system(size: 18, weight: weight))
                            .foregroundStyle(.primary)
                            .frame(width: 42, height: 43)
                            .background(specialColor, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Changer de clavier")
                }

                Button(action: onSpaceTap) {
                    Text("TalkFlow")
                        .font(.system(size: 15.5, weight: weight))
                        .foregroundStyle(.primary.opacity(0.85))
                        .frame(maxWidth: .infinity)
                        .frame(height: 43)
                        .background(keyCapColor, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Espace")

                Button(action: onBackspaceTap) {
                    Image(systemName: "delete.left")
                        .font(.system(size: 18, weight: weight))
                        .foregroundStyle(.primary)
                        .frame(width: 46, height: 43)
                        .background(specialColor, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Supprimer")

                Button(action: onReturnTap) {
                    Image(systemName: "return")
                        .font(.system(size: 18, weight: weight))
                        .foregroundStyle(.primary)
                        .frame(width: 70, height: 43)
                        .background(specialColor, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Retour")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Combined SwiftUI container used by `KeyboardPreviewView` in the host app & UI tests
/// (embeds the exact same `NativeKeyboardGridView` used directly by `KeyboardViewController`).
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

    var body: some View {
        VStack(spacing: 10) {
            KeyboardTopBarView(
                state: state,
                onAccentReplaceTap: onAccentReplaceTap,
                onSuggestionTap: onSuggestionTap,
                onInsertDictatedText: onInsertDictatedText,
                onStartInPlaceDictation: onStartInPlaceDictation,
                onStopInPlaceDictation: onStopInPlaceDictation,
                onCancelInPlaceDictation: onCancelInPlaceDictation,
                onToggleTypingMode: onToggleTypingMode
            )

            if state.showLetterKeys {
                NativeKeyboardGridRepresentable(
                    layoutMode: state.layoutMode,
                    page: state.page,
                    shift: state.shift,
                    needsInputModeSwitchKey: state.needsInputModeSwitchKey,
                    onCharacterTap: onCharacterTap,
                    onAccentLongPress: { state.activeAccents = $0 },
                    onShiftTap: onShiftTap,
                    onSpaceTap: onSpaceTap,
                    onBackspaceTap: onBackspaceTap,
                    onBackspaceHoldStart: onBackspaceHoldStart,
                    onBackspaceHoldEnd: onBackspaceHoldEnd,
                    onReturnTap: onReturnTap,
                    onNextKeyboard: onNextKeyboard,
                    onPageChange: { state.page = $0 }
                )
                .frame(height: NativeKeyboardGridView.gridHeight)
            } else {
                VoiceOnlyPadView(
                    state: state,
                    onSpaceTap: onSpaceTap,
                    onBackspaceTap: onBackspaceTap,
                    onReturnTap: onReturnTap,
                    onNextKeyboard: onNextKeyboard,
                    onStartInPlaceDictation: onStartInPlaceDictation,
                    onStopInPlaceDictation: onStopInPlaceDictation,
                    onToggleTypingMode: onToggleTypingMode
                )
            }
        }
        .padding(.horizontal, 6.5)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

struct NativeKeyboardGridRepresentable: UIViewRepresentable {
    let layoutMode: KeyboardLayoutMode
    let page: KeyboardPage
    let shift: ShiftState
    let needsInputModeSwitchKey: Bool
    let onCharacterTap: (String) -> Void
    let onAccentLongPress: ([String]) -> Void
    let onShiftTap: () -> Void
    let onSpaceTap: () -> Void
    let onBackspaceTap: () -> Void
    let onBackspaceHoldStart: () -> Void
    let onBackspaceHoldEnd: () -> Void
    let onReturnTap: () -> Void
    let onNextKeyboard: () -> Void
    let onPageChange: (KeyboardPage) -> Void

    func makeUIView(context: Context) -> NativeKeyboardGridView {
        let view = NativeKeyboardGridView()
        apply(to: view)
        return view
    }

    func updateUIView(_ uiView: NativeKeyboardGridView, context: Context) {
        apply(to: uiView)
    }

    private func apply(to view: NativeKeyboardGridView) {
        view.onCharacterTap = onCharacterTap
        view.onAccentLongPress = onAccentLongPress
        view.onShiftTap = onShiftTap
        view.onSpaceTap = onSpaceTap
        view.onBackspaceTap = onBackspaceTap
        view.onBackspaceHoldStart = onBackspaceHoldStart
        view.onBackspaceHoldEnd = onBackspaceHoldEnd
        view.onReturnTap = onReturnTap
        view.onNextKeyboard = onNextKeyboard
        view.onPageChange = onPageChange
        view.updateConfiguration(
            layoutMode: layoutMode,
            page: page,
            shift: shift,
            needsInputModeSwitchKey: needsInputModeSwitchKey
        )
    }
}
