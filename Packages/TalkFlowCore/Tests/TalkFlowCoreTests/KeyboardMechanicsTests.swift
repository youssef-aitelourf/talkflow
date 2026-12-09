import Foundation
import Testing
@testable import TalkFlowCore

@Suite("Keyboard Mechanics (K2–K5)")
struct KeyboardMechanicsTests {
    @Test("K2: Auto-capitalization respects .none, .words, .sentences, and .allCharacters")
    func autoCapitalizationModes() {
        // .none (e.g. email / URL fields): never capitalizes
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: nil, mode: .none) == false)
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "", mode: .none) == false)
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "Bonjour. ", mode: .none) == false)

        // .allCharacters: always capitalizes
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "abc", mode: .allCharacters) == true)

        // .words: capitalizes at start and after any whitespace/punctuation, not mid-word
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "", mode: .words) == true)
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "Jean ", mode: .words) == true)
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "Jean-", mode: .words) == true)
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "Jean", mode: .words) == false)

        // .sentences: capitalizes at start, newline, and after sentence punctuation + space
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "Salut. ", mode: .sentences) == true)
        #expect(KeyboardLayoutEngine.shouldAutoCapitalize(contextBeforeInput: "Salut ", mode: .sentences) == false)
    }

    @Test("K2: Return key styles map to localized French titles and prominence")
    func returnKeyStyles() {
        #expect(KeyboardReturnKeyStyle.default.localizedTitle == nil)
        #expect(KeyboardReturnKeyStyle.go.localizedTitle == "Aller")
        #expect(KeyboardReturnKeyStyle.search.localizedTitle == "Rechercher")
        #expect(KeyboardReturnKeyStyle.send.localizedTitle == "Envoyer")
        #expect(KeyboardReturnKeyStyle.done.localizedTitle == "OK")
        #expect(KeyboardReturnKeyStyle.next.localizedTitle == "Suivant")

        #expect(KeyboardReturnKeyStyle.go.isProminentAction == true)
        #expect(KeyboardReturnKeyStyle.send.isProminentAction == true)
        #expect(KeyboardReturnKeyStyle.search.isProminentAction == true)
        #expect(KeyboardReturnKeyStyle.next.isProminentAction == true)
        #expect(KeyboardReturnKeyStyle.default.isProminentAction == false)
    }

    @Test("K2: Input profiles provide specialized bottom-row keys and numeric keypad layouts")
    func inputProfilesAndNumericPad() {
        #expect(KeyboardInputProfile.email.bottomRowAccessoryKeys == ["@", "."])
        #expect(KeyboardInputProfile.url.bottomRowAccessoryKeys == ["/", "."])
        #expect(KeyboardInputProfile.webSearch.bottomRowAccessoryKeys == ["."])
        #expect(KeyboardInputProfile.twitter.bottomRowAccessoryKeys == ["@", "#"])
        #expect(KeyboardInputProfile.standard.bottomRowAccessoryKeys.isEmpty)

        #expect(KeyboardInputProfile.numberPad.isNumericPad == true)
        #expect(KeyboardInputProfile.decimalPad.isNumericPad == true)
        #expect(KeyboardInputProfile.phonePad.isNumericPad == true)
        #expect(KeyboardInputProfile.email.isNumericPad == false)

        let decRowsFR = KeyboardLayoutEngine.numericPadRows(for: .decimalPad, locale: Locale(identifier: "fr_FR"))
        #expect(decRowsFR.count == 4)
        #expect(decRowsFR[0] == ["1", "2", "3"])
        #expect(decRowsFR[3] == [",", "0"])

        let decRowsUS = KeyboardLayoutEngine.numericPadRows(for: .decimalPad, locale: Locale(identifier: "en_US"))
        #expect(decRowsUS[3] == [".", "0"])

        let phoneRows = KeyboardLayoutEngine.numericPadRows(for: .phonePad)
        #expect(phoneRows[3] == ["+", "0"])

        let emailTraits = KeyboardFieldTraits(
            autocorrectionDisabled: false,
            isNonProseKeyboardType: true,
            autocapitalization: .none,
            inputProfile: .email
        )
        #expect(emailTraits.shouldSuppressAutoCorrection == true)
        #expect(emailTraits.autocapitalization == .none)

        let numpadTraits = KeyboardFieldTraits(isNonProseKeyboardType: true, inputProfile: .numberPad)
        #expect(numpadTraits.shouldSuppressSuggestions == true)
    }

    @Test("K3: KeyboardTimings defaults match calmer iOS backspace timings and are configurable")
    func keyboardTimingsDefaults() {
        let timings = KeyboardTimings.default
        #expect(timings.backspaceHoldDelay >= 0.45 && timings.backspaceHoldDelay <= 0.60)
        #expect(timings.backspaceCharRepeatInterval >= 0.09 && timings.backspaceCharRepeatInterval <= 0.12)
        #expect(timings.backspaceEscalationSeconds >= 1.5 && timings.backspaceEscalationSeconds <= 2.3)
        #expect(timings.accentLongPressDelay == 0.32)

        var custom = KeyboardTimings.default
        custom.backspaceHoldDelay = 0.55
        #expect(custom != timings)
    }

    @Test("K4: ContextSyncTracker filters local edit echoes without swallowing external paste or cursor jumps")
    func contextSyncTrackerEchoVsExternal() {
        var tracker = ContextSyncTracker()

        // Local tap inserts "a" after "bonj" -> host echoes "bonja"
        tracker.recordLocalEdit(expectedContextBeforeInput: "bonja")
        #expect(tracker.consumeIfExpectedEcho(actualContextBeforeInput: "bonja") == true)
        // Subsequent unexpected host change (e.g. cursor moved) is NOT swallowed
        #expect(tracker.consumeIfExpectedEcho(actualContextBeforeInput: "autre phrase. ") == false)

        // Immediate external paste right after a local edit diverges from expected -> NOT swallowed!
        tracker.recordLocalEdit(expectedContextBeforeInput: "bonja")
        #expect(tracker.consumeIfExpectedEcho(actualContextBeforeInput: "bonjahttps://example.com") == false)
    }

    @Test("K5: CharacterBigramModel favors probable next letters weighted by language and apostrophe returns to letters")
    func dynamicHitTargetsAndApostropheReturn() {
        let frProbs = LanguageProbabilities(french: 0.92)
        let enProbs = LanguageProbabilities(french: 0.08)

        // After "q", "u" should strongly outrank "x" in both languages
        let qToU = CharacterBigramModel.hitTargetBiasPoints(candidate: "u", after: "q", languageProbabilities: frProbs)
        let qToX = CharacterBigramModel.hitTargetBiasPoints(candidate: "x", after: "q", languageProbabilities: frProbs)
        #expect(qToU > qToX)
        #expect(qToU <= 5.5)

        // After "t", "h" is top follower in EN (higher bias in EN than FR)
        let tToH_EN = CharacterBigramModel.hitTargetBiasPoints(candidate: "h", after: "t", languageProbabilities: enProbs)
        let tToH_FR = CharacterBigramModel.hitTargetBiasPoints(candidate: "h", after: "t", languageProbabilities: frProbs)
        #expect(tToH_EN > tToH_FR)

        // Typing apostrophe on numbers/symbols page returns to letters; digits stay on numbers
        #expect(KeyboardLayoutEngine.shouldReturnToLettersAfterTyping("'", currentPage: .numbers) == true)
        #expect(KeyboardLayoutEngine.shouldReturnToLettersAfterTyping("’", currentPage: .symbols) == true)
        #expect(KeyboardLayoutEngine.shouldReturnToLettersAfterTyping("5", currentPage: .numbers) == false)
        #expect(KeyboardLayoutEngine.shouldReturnToLettersAfterTyping("'", currentPage: .letters) == false)
    }
}
