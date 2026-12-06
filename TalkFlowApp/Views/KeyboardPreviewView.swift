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

    private let textChecker = UITextChecker()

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
        guard let word = KeyboardLayoutEngine.currentWordBeforeCursor(contextBeforeInput: text),
              word.count >= 2 else {
            state.suggestions = []
            return
        }
        let languages = preferredLanguages()
        computeSuggestions(for: word, languages: languages)
    }

    private func computeSuggestions(for word: String, languages: [String]) {
        let correction = findAutoCorrection(for: word, languages: languages)
        var alternatives: [String] = []
        let (prefix, stem) = KeyboardLayoutEngine.splitFrenchElision(word) ?? ("", word)
        let nsRange = NSRange(location: 0, length: stem.utf16.count)

        for lang in languages {
            let misspelled = textChecker.rangeOfMisspelledWord(in: stem, range: nsRange, startingAt: 0, wrap: false, language: lang)
            if misspelled.location != NSNotFound,
               let guesses = textChecker.guesses(forWordRange: misspelled, in: stem, language: lang) {
                for guess in guesses.prefix(4) {
                    alternatives.append(prefix + matchCasing(of: guess, to: stem))
                }
            }
            if alternatives.count >= 4 { break }
        }
        if alternatives.count < 4 {
            for lang in languages {
                if let completions = textChecker.completions(forPartialWordRange: nsRange, in: stem, language: lang) {
                    for completion in completions.prefix(4) {
                        alternatives.append(prefix + matchCasing(of: completion, to: stem))
                    }
                }
                if alternatives.count >= 4 { break }
            }
        }
        state.suggestions = KeyboardLayoutEngine.buildSuggestionBar(
            typedWord: word,
            autoCorrection: correction,
            alternatives: alternatives,
            ignoredWords: ignoredWords
        )
    }

    private func findAutoCorrection(for word: String, languages: [String]) -> String? {
        guard word.count >= 2 else { return nil }
        if ignoredWords.contains(word.lowercased()) { return nil }
        if word == word.uppercased() && word.count >= 2 { return nil }
        if word.contains(where: \.isNumber) { return nil }

        let nsRange = NSRange(location: 0, length: word.utf16.count)
        for lang in languages {
            if textChecker.rangeOfMisspelledWord(in: word, range: nsRange, startingAt: 0, wrap: false, language: lang).location == NSNotFound {
                return nil
            }
        }
        for lang in languages {
            let misspelled = textChecker.rangeOfMisspelledWord(in: word, range: nsRange, startingAt: 0, wrap: false, language: lang)
            if misspelled.location != NSNotFound,
               let best = textChecker.guesses(forWordRange: misspelled, in: word, language: lang)?.first,
               best.caseInsensitiveCompare(word) != .orderedSame {
                return matchCasing(of: best, to: word)
            }
        }
        return nil
    }

    private func applyAutoCorrectionIfNeeded(suffix: String) -> Bool {
        guard let word = KeyboardLayoutEngine.currentWordBeforeCursor(contextBeforeInput: text),
              let corrected = findAutoCorrection(for: word, languages: preferredLanguages()) else {
            lastAutoCorrection = nil
            return false
        }
        text.removeLast(word.count)
        text.append(corrected)
        lastAutoCorrection = (original: word, corrected: corrected, suffix: suffix)
        return true
    }

    private func applySuggestion(_ suggestion: KeyboardSuggestion) {
        if suggestion.isKeepOriginal {
            ignoredWords.insert(suggestion.replacementText.lowercased())
            text.append(" ")
        } else {
            if let word = KeyboardLayoutEngine.currentWordBeforeCursor(contextBeforeInput: text) {
                text.removeLast(word.count)
            }
            text.append(suggestion.replacementText + " ")
        }
        lastAutoCorrection = nil
        state.suggestions = []
        syncAutoCapitalization()
    }

    private func preferredLanguages() -> [String] {
        let available = Set(UITextChecker.availableLanguages)
        let candidates = ["fr_FR", "fr", "en_US", "en_GB", "en"]
        let matched = candidates.filter { available.contains($0) }
        return matched.isEmpty ? (UITextChecker.availableLanguages.first.map { [$0] } ?? ["fr_FR"]) : matched
    }

    private func matchCasing(of suggestion: String, to typed: String) -> String {
        guard let first = typed.first else { return suggestion }
        if typed == typed.uppercased() && typed.count > 1 { return suggestion.uppercased() }
        if first.isUppercase { return suggestion.prefix(1).uppercased() + suggestion.dropFirst() }
        return suggestion
    }
}
