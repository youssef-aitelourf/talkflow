import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

/// Injects transcribed text directly into the currently focused macOS app (Cursor, Slack, Chrome, Mail, Terminal…)
/// by saving the user's clipboard, writing the text, sending a synthetic `⌘V`, and restoring the original clipboard.
@MainActor
final class TextInjector {
    enum InjectionResult: Equatable {
        case pastedDirectly
        case copiedToClipboardOnly
    }

    static var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    @discardableResult
    static func requestAccessibilityPrompt() -> Bool {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options = [key: kCFBooleanTrue as Any] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    func inject(_ text: String) -> InjectionResult {
        let pasteboard = NSPasteboard.general

        guard Self.isAccessibilityTrusted else {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            return .copiedToClipboardOnly
        }

        // Snapshot every item & representation currently on the clipboard so we don't clobber the user's copy buffer
        let savedItems = snapshotPasteboard(pasteboard)

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let injectedChangeCount = pasteboard.changeCount

        postCommandV()

        // Restore previous clipboard shortly after the target app finishes reading Cmd+V
        if !savedItems.isEmpty {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(280))
                if pasteboard.changeCount == injectedChangeCount {
                    restorePasteboard(pasteboard, items: savedItems)
                }
            }
        }

        return .pastedDirectly
    }

    private func postCommandV() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true)
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
        keyDown?.flags = .maskCommand
        keyUp?.flags = .maskCommand
        keyDown?.post(tap: .cgAnnotatedSessionEventTap)
        keyUp?.post(tap: .cgAnnotatedSessionEventTap)
    }

    private func snapshotPasteboard(_ pasteboard: NSPasteboard) -> [[(NSPasteboard.PasteboardType, Data)]] {
        guard let items = pasteboard.pasteboardItems else { return [] }
        return items.compactMap { item in
            let reps: [(NSPasteboard.PasteboardType, Data)] = item.types.compactMap { type in
                guard let data = item.data(forType: type) else { return nil }
                return (type, data)
            }
            return reps.isEmpty ? nil : reps
        }
    }

    private func restorePasteboard(_ pasteboard: NSPasteboard, items: [[(NSPasteboard.PasteboardType, Data)]]) {
        pasteboard.clearContents()
        let restored: [NSPasteboardItem] = items.map { reps in
            let item = NSPasteboardItem()
            for (type, data) in reps {
                item.setData(data, forType: type)
            }
            return item
        }
        pasteboard.writeObjects(restored)
    }
}
