import Foundation
import Testing
@testable import TalkFlowCore

@Suite("Accent key")
struct AccentKeyTests {
    private func cycle(from start: String) -> [String] {
        var text = start
        var seen = [String(text.last!)]
        for _ in 0..<6 {
            guard case .replacePrevious(let next) = AccentKeyLogic.outcome(contextBefore: text) else { break }
            text = String(text.dropLast()) + next
            seen.append(next)
        }
        return seen
    }

    @Test("Accent cycles wrap around to the base letter")
    func cycles() {
        #expect(cycle(from: "bie").prefix(6) == ["e", "é", "è", "ê", "ë", "e"])
        #expect(cycle(from: "ba").prefix(5) == ["a", "à", "â", "ä", "a"])
        #expect(cycle(from: "bu").prefix(5) == ["u", "ù", "û", "ü", "u"])
        #expect(cycle(from: "bi").prefix(4) == ["i", "î", "ï", "i"])
        #expect(cycle(from: "bo").prefix(4) == ["o", "ô", "ö", "o"])
        #expect(cycle(from: "ac").prefix(3) == ["c", "ç", "c"])
    }

    @Test("Accent cycle preserves case")
    func preservesCase() {
        #expect(AccentKeyLogic.outcome(contextBefore: "Be") == .replacePrevious("é"))
        #expect(AccentKeyLogic.outcome(contextBefore: "bE") == .replacePrevious("É"))
        #expect(AccentKeyLogic.outcome(contextBefore: "bÉ") == .replacePrevious("È"))
    }

    @Test("Elisions and non-accentable context type an apostrophe")
    func apostrophe() {
        #expect(AccentKeyLogic.outcome(contextBefore: "c") == .insertApostrophe)
        #expect(AccentKeyLogic.outcome(contextBefore: "Il dit qu") == .insertApostrophe)
        #expect(AccentKeyLogic.outcome(contextBefore: "Qu") == .insertApostrophe)
        #expect(AccentKeyLogic.outcome(contextBefore: "l") == .insertApostrophe)
        #expect(AccentKeyLogic.outcome(contextBefore: "bonjour ") == .insertApostrophe)
        #expect(AccentKeyLogic.outcome(contextBefore: "") == .insertApostrophe)
        #expect(AccentKeyLogic.outcome(contextBefore: nil) == .insertApostrophe)
        #expect(AccentKeyLogic.outcome(contextBefore: "chat") == .insertApostrophe)
        #expect(AccentKeyLogic.outcome(contextBefore: "l'") == .insertApostrophe)
        // A single `a` is not an elision: it becomes `à`.
        #expect(AccentKeyLogic.outcome(contextBefore: "a") == .replacePrevious("à"))
    }

    @Test("Key label shows the acute accent or the apostrophe")
    func label() {
        #expect(AccentKeyLogic.showsAcuteLabel(contextBefore: nil))
        #expect(AccentKeyLogic.showsAcuteLabel(contextBefore: ""))
        #expect(AccentKeyLogic.showsAcuteLabel(contextBefore: "salut "))
        #expect(AccentKeyLogic.showsAcuteLabel(contextBefore: "bonjou"))
        #expect(AccentKeyLogic.showsAcuteLabel(contextBefore: "ba"))
        #expect(AccentKeyLogic.showsAcuteLabel(contextBefore: "ab") == false)
        #expect(AccentKeyLogic.showsAcuteLabel(contextBefore: "c") == false)
        #expect(AccentKeyLogic.showsAcuteLabel(contextBefore: "1") == false)
    }

    @Test("Long press offers the apostrophe and the accents of the previous letter")
    func longPress() {
        #expect(AccentKeyLogic.longPressOptions(contextBefore: "be") == ["'", "é", "è", "ê", "ë"])
        #expect(AccentKeyLogic.longPressOptions(contextBefore: "bé") == ["'", "e", "è", "ê", "ë"])
        #expect(AccentKeyLogic.longPressOptions(contextBefore: "bE") == ["'", "É", "È", "Ê", "Ë"])
        #expect(AccentKeyLogic.longPressOptions(contextBefore: "bn") == ["'"])
        #expect(AccentKeyLogic.longPressOptions(contextBefore: nil) == ["'"])
    }

    @Test("Letters long press and AZERTY accent key availability")
    func callouts() {
        #expect(KeyboardLayoutEngine.longPressVariants(for: "e", page: .letters, shift: .off)
            == ["é", "è", "ê", "ë", "ę", "ė", "ē"])
        #expect(KeyboardLayoutEngine.longPressVariants(for: "e", page: .letters, shift: .once).first == "É")
        #expect(KeyboardLayoutEngine.hasAccentKey(page: .letters, layout: .azerty))
        #expect(!KeyboardLayoutEngine.hasAccentKey(page: .letters, layout: .qwerty))
        #expect(!KeyboardLayoutEngine.hasAccentKey(page: .numbers, layout: .azerty))
    }
}
