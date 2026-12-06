import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

/// Two-tier Wispr-Flow-style text injector for macOS:
/// 1. Direct Accessibility insertion (`kAXSelectedTextAttribute`) for native macOS text fields
///    (inserts straight at the cursor without touching the clipboard at all).
/// 2. Automatic synthetic `⌘V` fallback (posted via `.cghidEventTap`) for web/Electron/Terminal apps
///    (Chrome, Cursor, VS Code, Slack, Notion…), saving & restoring the previous clipboard cleanly.
@MainActor
final class TextInjector {
    enum InjectionResult: Equatable {
        case insertedDirectly
        case pastedDirectly
        case copiedToClipboardOnly
    }

    private static let maxClipboardSnapshotBytes = 4 * 1024 * 1024 // Cap snapshot at 4 MB to avoid RAM spikes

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

        // Tier 1: Direct Accessibility insertion on native macOS text inputs (zero clipboard touch)
        if tryDirectAccessibilityInsertion(text) {
            return .insertedDirectly
        }

        // Tier 2: Automatic Cmd+V with bounded clipboard snapshot & restore
        let savedItems = snapshotPasteboard(pasteboard)

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let injectedChangeCount = pasteboard.changeCount

        postCommandV()

        if !savedItems.isEmpty {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                if pasteboard.changeCount == injectedChangeCount {
                    restorePasteboard(pasteboard, items: savedItems)
                }
            }
        }

        return .pastedDirectly
    }

    private func tryDirectAccessibilityInsertion(_ text: String) -> Bool {
        // Skip Chromium/Electron/WebKit apps where AXSelectedText may report success without updating the DOM
        if let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier?.lowercased() {
            let webOrTerminalHints = [
                "chrome", "chromium", "brave", "arc", "firefox", "edge", "opera", "vivaldi",
                "electron", "vscode", "cursor", "slack", "discord", "notion", "linear",
                "terminal", "iterm", "warp", "ghostty", "alacritty", "kitty", "zed",
            ]
            if webOrTerminalHints.contains(where: { bundleID.contains($0) }) {
                return false
            }
        }

        let systemWide = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focusedRef,
              CFGetTypeID(focusedRef) == AXUIElementGetTypeID()
        else {
            return false
        }
        let element = unsafeDowncast(focusedRef, to: AXUIElement.self)

        // Confirm it's a native text input role
        var roleRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef) == .success,
              let role = roleRef as? String,
              role == (kAXTextFieldRole as String) || role == (kAXTextAreaRole as String) || role == (kAXComboBoxRole as String)
        else {
            return false
        }

        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
              settable.boolValue
        else {
            return false
        }

        return AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFTypeRef) == .success
    }

    private func postCommandV() {
        let source = CGEventSource(stateID: .hidSystemState)
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true)
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
        keyDown?.flags = .maskCommand
        keyUp?.flags = .maskCommand
        keyDown?.post(tap: .cghidEventTap)
        keyUp?.post(tap: .cghidEventTap)
    }

    private func snapshotPasteboard(_ pasteboard: NSPasteboard) -> [[(NSPasteboard.PasteboardType, Data)]] {
        guard let items = pasteboard.pasteboardItems else { return [] }
        var totalBytes = 0
        var snapshot: [[(NSPasteboard.PasteboardType, Data)]] = []
        for item in items {
            var reps: [(NSPasteboard.PasteboardType, Data)] = []
            for type in item.types {
                guard let data = item.data(forType: type) else { continue }
                if totalBytes + data.count > Self.maxClipboardSnapshotBytes {
                    return []
                }
                totalBytes += data.count
                reps.append((type, data))
            }
            if !reps.isEmpty {
                snapshot.append(reps)
            }
        }
        return snapshot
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
