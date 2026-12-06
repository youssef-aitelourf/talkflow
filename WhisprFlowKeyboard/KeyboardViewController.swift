import SwiftUI
import UIKit
import WhisprCore

final class KeyboardViewController: UIInputViewController {
    private var hostingController: UIHostingController<KeyboardView>?
    private let state = KeyboardState()
    private let bridge = SharedTranscriptionBridge()

    override func viewDidLoad() {
        super.viewDidLoad()

        if let savedStyle = bridge.readPreferredStyle() {
            state.selectedStyle = savedStyle
        }
        state.hasFullAccess = hasFullAccess
        state.needsInputModeSwitchKey = needsInputModeSwitchKey

        let rootView = KeyboardView(
            state: state,
            onDictate: { [weak self] in self?.launchDictation() },
            onInsertText: { [weak self] text in self?.insertDictatedText(text) },
            onSelectStyle: { [weak self] style in
                self?.state.selectedStyle = style
                self?.bridge.savePreferredStyle(style)
            },
            onNextKeyboard: { [weak self] in self?.advanceToNextInputMode() },
            onSpace: { [weak self] in self?.textDocumentProxy.insertText(" ") },
            onBackspace: { [weak self] in self?.textDocumentProxy.deleteBackward() },
            onDeleteWord: { [weak self] in self?.deleteLastWord() },
            onReturn: { [weak self] in self?.textDocumentProxy.insertText("\n") }
        )

        let hosting = UIHostingController(rootView: rootView)
        hosting.view.backgroundColor = .clear
        hosting.view.translatesAutoresizingMaskIntoConstraints = false

        addChild(hosting)
        view.addSubview(hosting.view)
        hosting.didMove(toParent: self)

        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            hosting.view.heightAnchor.constraint(equalToConstant: 252),
        ])

        hostingController = hosting
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        state.hasFullAccess = hasFullAccess
        state.needsInputModeSwitchKey = needsInputModeSwitchKey
        refreshAvailableText(autoInsertIfFreshFromAppGroup: true)
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        state.hasFullAccess = hasFullAccess
    }

    private func refreshAvailableText(autoInsertIfFreshFromAppGroup: Bool) {
        // 1. Prefer App Group payload when provisioned (supports true auto-insert once per dictation)
        if let pending = bridge.readPendingPayload() {
            state.availableText = pending.text
            state.availableSourceLabel = "Dernière dictée"
            if autoInsertIfFreshFromAppGroup {
                insertDictatedText(pending.text, markBridgeID: pending.id)
            }
            return
        }

        if let latest = bridge.readLatestPayload() {
            state.availableText = latest.text
            state.availableSourceLabel = "Dernière dictée"
            return
        }

        // 2. Rock-solid fallback for free Apple accounts without App Group: UIPasteboard (requires Full Access)
        if hasFullAccess,
           let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
           !clip.isEmpty {
            state.availableText = clip
            state.availableSourceLabel = "Prêt à insérer (presse-papier)"
        } else {
            state.availableText = nil
            state.availableSourceLabel = nil
        }
    }

    private func insertDictatedText(_ text: String, markBridgeID: UUID? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // Add leading space if cursor immediately follows a non-whitespace character
        if let before = textDocumentProxy.documentContextBeforeInput,
           let lastChar = before.last,
           !lastChar.isWhitespace && !lastChar.isNewline && lastChar != "(" && lastChar != "\"" {
            textDocumentProxy.insertText(" " + trimmed)
        } else {
            textDocumentProxy.insertText(trimmed)
        }

        if let markBridgeID {
            bridge.markInserted(id: markBridgeID)
        }

        state.flashStatus("Inséré ✓")
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)
    }

    private func deleteLastWord() {
        guard let before = textDocumentProxy.documentContextBeforeInput, !before.isEmpty else {
            textDocumentProxy.deleteBackward()
            return
        }

        var count = 0
        var index = before.endIndex
        while index > before.startIndex {
            let prev = before.index(before: index)
            if !before[prev].isWhitespace {
                break
            }
            index = prev
            count += 1
        }
        while index > before.startIndex {
            let prev = before.index(before: index)
            if before[prev].isWhitespace || before[prev].isNewline {
                break
            }
            index = prev
            count += 1
        }

        for _ in 0..<max(1, count) {
            textDocumentProxy.deleteBackward()
        }
    }

    private func launchDictation() {
        guard hasFullAccess else {
            state.flashStatus("Active « Accès complet » dans Réglages")
            return
        }

        let style = state.selectedStyle.rawValue
        guard let url = URL(string: "whisprflow://dictate?source=keyboard&style=\(style)") else {
            return
        }

        if let extensionContext {
            extensionContext.open(url) { [weak self] success in
                guard !success else { return }
                Task { @MainActor [weak self] in
                    if self?.openContainingAppViaResponder(with: url) != true {
                        self?.state.flashStatus("Impossible d'ouvrir WhisprFlow")
                    }
                }
            }
        } else if !openContainingAppViaResponder(with: url) {
            state.flashStatus("Impossible d'ouvrir WhisprFlow")
        }
    }

    @discardableResult
    private func openContainingAppViaResponder(with url: URL) -> Bool {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder {
            if current.responds(to: selector),
               let imp = current.method(for: selector) {
                typealias OpenURLFunc = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
                let openURL = unsafeBitCast(imp, to: OpenURLFunc.self)
                openURL(current, selector, url as NSURL, [:], nil)
                return true
            }
            responder = current.next
        }
        return false
    }
}
