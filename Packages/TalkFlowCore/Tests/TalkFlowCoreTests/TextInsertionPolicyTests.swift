import Testing
@testable import TalkFlowCore

@Suite("TextInsertionPolicy")
struct TextInsertionPolicyTests {
    typealias Snapshot = TextInsertionPolicy.FieldSnapshot

    @Test("Claude desktop is detected by bundle ID")
    func claudeDesktop() {
        #expect(TextInsertionPolicy.prefersPaste(bundleID: "com.anthropic.claudefordesktop", frameworkNames: [], ancestorRoles: []))
    }

    @Test("Other known hints by bundle ID")
    func otherHints() {
        for id in ["com.openai.chat", "ai.opencode.desktop", "com.t3tools.t3code", "com.microsoft.teams2", "com.google.Chrome"] {
            #expect(TextInsertionPolicy.prefersPaste(bundleID: id, frameworkNames: [], ancestorRoles: []))
        }
    }

    @Test("Unknown bundle with Electron framework")
    func electronFramework() {
        #expect(TextInsertionPolicy.prefersPaste(
            bundleID: "com.example.unknown",
            frameworkNames: ["Electron Framework.framework", "Squirrel.framework"],
            ancestorRoles: []
        ))
        #expect(TextInsertionPolicy.prefersPaste(bundleID: nil, frameworkNames: ["libcef.dylib"], ancestorRoles: []))
    }

    @Test("Unknown bundle with AXWebArea ancestor")
    func webArea() {
        #expect(TextInsertionPolicy.prefersPaste(
            bundleID: "com.example.unknown",
            frameworkNames: [],
            ancestorRoles: ["AXTextArea", "AXGroup", "AXWebArea", "AXWindow"]
        ))
    }

    @Test("Native app keeps direct insertion")
    func nativeApp() {
        #expect(!TextInsertionPolicy.prefersPaste(
            bundleID: "com.apple.Notes",
            frameworkNames: ["Sparkle.framework"],
            ancestorRoles: ["AXTextArea", "AXScrollArea", "AXWindow"]
        ))
        #expect(!TextInsertionPolicy.prefersPaste(bundleID: nil, frameworkNames: [], ancestorRoles: []))
    }

    @Test("Confirmed when the value changed")
    func confirmedValueChanged() {
        let before = Snapshot(value: "Hello", selectionLocation: 5, selectionLength: 0)
        let after = Snapshot(value: "Hello world", selectionLocation: 11, selectionLength: 0)
        #expect(TextInsertionPolicy.insertionConfirmed(before: before, after: after, insertedText: " world"))
    }

    @Test("Confirmed when only the selection changed")
    func confirmedSelectionChanged() {
        let before = Snapshot(value: "Hello", selectionLocation: 5, selectionLength: 0)
        let after = Snapshot(value: "Hello", selectionLocation: 3, selectionLength: 0)
        #expect(TextInsertionPolicy.insertionConfirmed(before: before, after: after, insertedText: "x"))
    }

    @Test("Unconfirmed when nothing changed")
    func unconfirmed() {
        let snap = Snapshot(value: "Hello", selectionLocation: 5, selectionLength: 0)
        #expect(!TextInsertionPolicy.insertionConfirmed(before: snap, after: snap, insertedText: "x"))
    }

    @Test("Unreadable value is treated as confirmed")
    func unreadable() {
        let readable = Snapshot(value: "Hello", selectionLocation: 5, selectionLength: 0)
        let unreadable = Snapshot(value: nil, selectionLocation: 5, selectionLength: 0)
        #expect(TextInsertionPolicy.insertionConfirmed(before: unreadable, after: readable, insertedText: "x"))
        #expect(TextInsertionPolicy.insertionConfirmed(before: readable, after: unreadable, insertedText: "x"))
        #expect(TextInsertionPolicy.insertionConfirmed(before: unreadable, after: unreadable, insertedText: "x"))
    }

    @Test("Empty inserted text is confirmed")
    func emptyText() {
        let snap = Snapshot(value: "Hello", selectionLocation: 5, selectionLength: 0)
        #expect(TextInsertionPolicy.insertionConfirmed(before: snap, after: snap, insertedText: ""))
    }
}
