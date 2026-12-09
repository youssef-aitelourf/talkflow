import SwiftUI
import TalkFlowCore
import UIKit

/// Live sandbox rendering the exact `KeyboardView` & `FastKeyView` used by `TalkFlowKeyboard`,
/// wired to `UITextChecker` FR/EN auto-correction so both users and iOS Simulator UI tests
/// can verify pixel fidelity, 120 Hz typing, QuickType `"original"` keep-word, and voice-only mode.
struct KeyboardPreviewView: View {
    @State private var state = KeyboardState()
    @State private var text: String = ""
    @State private var ignoredWords = Set<String>()
    @State private var lastAutoCorrection: (original: String, corrected: String, suffix: String)?
    @State private var lastSpaceTapDate: Date = .distantPast
    @State private var lastShiftTapDate: Date = .distantPast
    @State private var suggestionTask: Task<Void, Never>?

    private let textCheckerBacking = PreviewTextCheckerBacking()
    private let correctionEngine = BilingualCorrectionEngine()

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Aperçu Clavier TalkFlow")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Spacer()
                    Button("Effacer") {
                        text = ""
                        ignoredWords.removeAll()
                        lastAutoCorrection = nil
                        state.suggestions = []
                        state.shift = .once
                    }
                    .font(.subheadline.weight(.medium))
                }

                Text(text.isEmpty ? "Tape un mot ici…" : text)
                    .font(.title3)
                    .foregroundStyle(text.isEmpty ? Color.white.opacity(0.45) : Color.white)
                    .frame(maxWidth: .infinity, minHeight: 80, alignment: .topLeading)
                    .padding(14)
                    .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .accessibilityIdentifier("previewTextOutput")
                    .accessibilityLabel(text)
            }
            .padding(16)

            Spacer(minLength: 0)

            // Exact iOS 27 rounded dark liquid-glass keyboard container
            VStack(spacing: 0) {
                KeyboardView(
                    state: state,
                    onCharacterTap: { handleCharacterTap($0) },
                    onAccentReplaceTap: { handleAccentReplaceTap($0) },
                    onShiftTap: { handleShiftTap() },
                    onSpaceTap: { handleSpaceTap() },
                    onBackspaceTap: { handleBackspace() },
                    onBackspaceHoldStart: {},
                    onBackspaceHoldEnd: {},
                    onReturnTap: { handleReturnTap() },
                    onNextKeyboard: {},
                    onSuggestionTap: { applySuggestion($0) },
                    onInsertDictatedText: { text += $0 },
                    onStartInPlaceDictation: { state.dictationMode = .recording },
                    onStopInPlaceDictation: { state.dictationMode = .idle },
                    onCancelInPlaceDictation: { state.dictationMode = .idle },
                    onToggleTypingMode: { state.showLetterKeys.toggle() }
                )
                .frame(height: KeyboardView.totalHeight)

                // Mimic iOS Face ID bottom globe/mic bar height
                HStack {
                    Image(systemName: "globe")
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(Color.white.opacity(0.85))
                    Spacer()
                    Image(systemName: "mic")
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(Color.white.opacity(0.85))
                }
                .padding(.horizontal, 28)
                .padding(.top, 10)
                .padding(.bottom, 18)
            }
            .background(
                UnevenRoundedRectangle(
                    topLeadingRadius: 26,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: 26,
                    style: .continuous
                )
                .fill(Color(white: 0.12))
                .ignoresSafeArea(edges: .bottom)
            )
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear {
            state.hasFullAccess = true
            state.needsInputModeSwitchKey = false
            state.layoutMode = .azerty
            state.shift = .once
        }
    }

    private func handleCharacterTap(_ char: String) {
        state.activeAccents = []
        lastAutoCorrection = nil
        if char == "." || char == "," || char == "!" || char == "?" || char == ";" || char == ":" {
            _ = applyAutoCorrectionIfNeeded(suffix: char)
        }
        text.append(char)
        if state.shift == .once {
            state.shift = .off
        }
        updateSuggestions()
    }

    private func handleAccentReplaceTap(_ accent: String) {
        state.activeAccents = []
        if !text.isEmpty { text.removeLast() }
        text.append(accent)
        if state.shift == .once {
            state.shift = .off
        }
        updateSuggestions()
    }

    private func handleShiftTap() {
        let now = Date()
        let isDouble = now.timeIntervalSince(lastShiftTapDate) < 0.32
        lastShiftTapDate = now
        if isDouble {
            state.shift = (state.shift == .capsLock) ? .off : .capsLock
        } else {
            state.shift = (state.shift == .off) ? .once : .off
        }
    }

    private func handleSpaceTap() {
        state.activeAccents = []
        let now = Date()
        let isDouble = now.timeIntervalSince(lastSpaceTapDate) < 0.32
        lastSpaceTapDate = now
        if isDouble && KeyboardLayoutEngine.shouldInsertPeriodOnDoubleSpace(contextBeforeInput: text) {
            lastAutoCorrection = nil
            text.removeLast()
            text.append(". ")
        } else {
            _ = applyAutoCorrectionIfNeeded(suffix: " ")
            text.append(" ")
        }
        if state.page != .letters { state.page = .letters }
        syncAutoCapitalization()
        updateSuggestions()
    }

    private func handleBackspace() {
        state.activeAccents = []
        if let pending = lastAutoCorrection, text.hasSuffix(pending.corrected + pending.suffix) {
            text.removeLast(pending.corrected.count + pending.suffix.count)
            text.append(pending.original)
            ignoredWords.insert(pending.original.lowercased())
            lastAutoCorrection = nil
            syncAutoCapitalization()
            updateSuggestions()
            return
        }
        lastAutoCorrection = nil
        if !text.isEmpty { text.removeLast() }
        syncAutoCapitalization()
        updateSuggestions()
    }

    private func handleReturnTap() {
        state.activeAccents = []
        _ = applyAutoCorrectionIfNeeded(suffix: "\n")
        lastAutoCorrection = nil
        text.append("\n")
        state.page = .letters
        syncAutoCapitalization()
        updateSuggestions()
    }

    private func syncAutoCapitalization() {
        guard state.shift != .capsLock else { return }
        if KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: text) {
            state.shift = .once
        }
    }

    private func updateSuggestions() {
        suggestionTask?.cancel()
        let result = correctionEngine.computeSuggestionBar(
            contextBeforeInput: text,
            layoutMode: state.layoutMode,
            ignoredWords: ignoredWords,
            backing: textCheckerBacking
        )
        state.suggestions = result.bar
    }

    private func applyAutoCorrectionIfNeeded(suffix: String) -> Bool {
        guard let word = KeyboardLayoutEngine.currentWordBeforeCursor(contextBeforeInput: text),
              let found = correctionEngine.findAutoCorrection(
                contextBeforeInput: text,
                layoutMode: state.layoutMode,
                ignoredWords: ignoredWords,
                backing: textCheckerBacking
              ) else {
            lastAutoCorrection = nil
            return false
        }
        let deleteLen = found.replaceCount ?? word.count
        let original = String(text.suffix(min(text.count, deleteLen)))
        text.removeLast(min(text.count, deleteLen))
        text.append(found.replacement)
        lastAutoCorrection = (original: original, corrected: found.replacement, suffix: suffix)
        return true
    }

    private func applySuggestion(_ suggestion: KeyboardSuggestion) {
        if suggestion.isKeepOriginal {
            ignoredWords.insert(suggestion.replacementText.lowercased())
            text.append(" ")
        } else if let explicitCount = suggestion.replaceCharacterCount {
            if explicitCount > 0 {
                text.removeLast(min(text.count, explicitCount))
            }
            text.append(suggestion.replacementText + " ")
        } else {
            if let word = KeyboardLayoutEngine.currentWordBeforeCursor(contextBeforeInput: text) {
                text.removeLast(word.count)
            }
            text.append(suggestion.replacementText + " ")
        }
        lastAutoCorrection = nil
        state.suggestions = []
        syncAutoCapitalization()
        updateSuggestions()
    }
}

@MainActor
private final class PreviewTextCheckerBacking: SpellCheckerBacking {
    private let checker = UITextChecker()
    private let frenchLanguages: [String]
    private let englishLanguages: [String]

    init() {
        let available = Set(UITextChecker.availableLanguages)
        self.frenchLanguages = ["fr_FR", "fr"].filter { available.contains($0) }
        self.englishLanguages = ["en_US", "en_GB", "en"].filter { available.contains($0) }
    }

    private func codes(for language: BilingualLanguage) -> [String] {
        language == .french ? frenchLanguages : englishLanguages
    }

    func isValidWord(_ word: String, language: BilingualLanguage) -> Bool {
        let nsRange = NSRange(location: 0, length: word.utf16.count)
        return codes(for: language).contains {
            checker.rangeOfMisspelledWord(in: word, range: nsRange, startingAt: 0, wrap: false, language: $0).location == NSNotFound
        }
    }

    func guesses(for word: String, language: BilingualLanguage) -> [String] {
        let nsRange = NSRange(location: 0, length: word.utf16.count)
        for code in codes(for: language) {
            let r = checker.rangeOfMisspelledWord(in: word, range: nsRange, startingAt: 0, wrap: false, language: code)
            if r.location != NSNotFound, let g = checker.guesses(forWordRange: r, in: word, language: code) {
                return Array(g.prefix(6))
            }
        }
        return []
    }

    func completions(for prefix: String, language: BilingualLanguage) -> [String] {
        let nsRange = NSRange(location: 0, length: prefix.utf16.count)
        for code in codes(for: language) {
            if let c = checker.completions(forPartialWordRange: nsRange, in: prefix, language: code), !c.isEmpty {
                return Array(c.prefix(6))
            }
        }
        return []
    }

    func hasLearnedWord(_ word: String) -> Bool {
        UITextChecker.hasLearnedWord(word)
    }
}
