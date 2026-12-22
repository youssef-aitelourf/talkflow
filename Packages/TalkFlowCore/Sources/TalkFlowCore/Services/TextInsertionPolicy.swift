import Foundation

/// Pure decision logic for how dictated text should be inserted into the focused app on macOS.
/// Kept free of AppKit / Accessibility imports so it can be unit-tested.
public enum TextInsertionPolicy {
    /// Minimal observable state of the focused text element.
    public struct FieldSnapshot: Equatable, Sendable {
        public var value: String?
        public var selectionLocation: Int?
        public var selectionLength: Int?

        public init(value: String?, selectionLocation: Int?, selectionLength: Int?) {
            self.value = value
            self.selectionLocation = selectionLocation
            self.selectionLength = selectionLength
        }
    }

    private static let bundleHints = [
        "chrome", "chromium", "brave", "arc", "firefox", "edge", "opera", "vivaldi",
        "safari", "webkit", "orion",
        "electron", "vscode", "cursor", "slack", "discord", "notion", "linear",
        "jetbrains", "intellij", "pycharm", "webstorm", "clion", "goland", "phpstorm",
        "rider", "rubymine", "datagrip", "android.studio",
        "terminal", "iterm", "warp", "ghostty", "alacritty", "kitty", "zed",
        "claude", "openai", "opencode", "t3code", "teams",
    ]

    private static let frameworkHints = ["electron framework", "chromium", "webview2", "libcef"]

    /// True when the app is likely a web/Electron/terminal surface where Accessibility
    /// insertion may report success without inserting, so `⌘V` should be used directly.
    public static func prefersPaste(
        bundleID: String?,
        frameworkNames: [String],
        ancestorRoles: [String]
    ) -> Bool {
        if let lowered = bundleID?.lowercased(), bundleHints.contains(where: { lowered.contains($0) }) {
            return true
        }
        for name in frameworkNames {
            let lowered = name.lowercased()
            if frameworkHints.contains(where: { lowered.contains($0) }) { return true }
        }
        return ancestorRoles.contains("AXWebArea")
    }

    /// False only when both snapshots are readable and prove nothing changed.
    /// Unreadable values return true to avoid a double insertion.
    public static func insertionConfirmed(
        before: FieldSnapshot,
        after: FieldSnapshot,
        insertedText: String
    ) -> Bool {
        if insertedText.isEmpty { return true }
        guard let valueBefore = before.value, let valueAfter = after.value else { return true }
        let unchanged = valueBefore == valueAfter
            && before.selectionLocation == after.selectionLocation
            && before.selectionLength == after.selectionLength
        return !unchanged
    }
}
