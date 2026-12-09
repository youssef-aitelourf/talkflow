import Foundation

/// Tracks system clipboard paste offers using `UIPasteboard.general.changeCount` without EVER reading `.string`
/// automatically (zero iOS paste banner).
///
/// Matches Apple/Gboard ephemeral paste UX:
/// - Only offers "Coller" when a genuinely NEW copy (`changeCount` changed) has been observed.
/// - Expires automatically after `ttlSeconds` (default: 120 s / 2 minutes).
/// - Once pasted or dismissed, never re-offers that `changeCount` again until another copy occurs.
/// - On first launch with no prior baseline, records the existing `changeCount` as already seen so an
///   hours-old clipboard item doesn't linger in the top bar.
public final class ClipboardOfferTracker {
    private struct PersistedState: Codable, Equatable {
        var lastObservedChangeCount: Int
        var firstObservedAt: TimeInterval
        var dismissedChangeCount: Int?
    }

    private static let storageKey = "talkflow.keyboard.clipboardOfferState.v1"

    private let defaults: UserDefaults
    public let ttlSeconds: TimeInterval
    private var state: PersistedState?
    private var hiddenForCurrentSession = false

    public init(
        defaults: UserDefaults = KeyboardVocabularyStore.defaultSharedDefaults(),
        ttlSeconds: TimeInterval = 120
    ) {
        self.defaults = defaults
        self.ttlSeconds = max(10, ttlSeconds)
        self.state = Self.loadState(from: defaults)
    }

    /// Evaluates whether the ephemeral "Coller" pill should be shown for the current clipboard state.
    /// Does NOT read clipboard text content.
    public func shouldOfferPaste(
        changeCount: Int,
        hasStrings: Bool,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> Bool {
        guard hasStrings else {
            return false
        }

        // First launch ever (no persisted baseline): record current changeCount as already seen
        // so a stale clipboard from hours ago isn't surfaced immediately.
        guard var current = state else {
            let baseline = PersistedState(
                lastObservedChangeCount: changeCount,
                firstObservedAt: now,
                dismissedChangeCount: changeCount
            )
            state = baseline
            saveState(baseline)
            return false
        }

        // A genuinely new copy happened in any app -> fresh 2-minute window!
        if changeCount != current.lastObservedChangeCount {
            current = PersistedState(
                lastObservedChangeCount: changeCount,
                firstObservedAt: now,
                dismissedChangeCount: nil
            )
            hiddenForCurrentSession = false
            state = current
            saveState(current)
            return true
        }

        // User already pasted, explicitly dismissed, or started typing in this field
        if hiddenForCurrentSession || current.dismissedChangeCount == changeCount {
            return false
        }

        // Auto-expire after TTL (default 2 minutes)
        if now - current.firstObservedAt > ttlSeconds {
            current.dismissedChangeCount = changeCount
            state = current
            saveState(current)
            return false
        }

        return true
    }

    /// Marks the current clipboard `changeCount` as consumed (pasted) or explicitly dismissed (`×`).
    /// The pill will not reappear until the user copies something new.
    public func markConsumedOrDismissed(
        changeCount: Int,
        now: TimeInterval = Date().timeIntervalSince1970
    ) {
        let updated = PersistedState(
            lastObservedChangeCount: changeCount,
            firstObservedAt: state?.firstObservedAt ?? now,
            dismissedChangeCount: changeCount
        )
        hiddenForCurrentSession = true
        state = updated
        saveState(updated)
    }

    /// Temporarily hides the pill once the user starts typing in the current field, without permanently
    /// discarding a still-fresh copy if they switch to another field within the TTL window.
    public func hideForCurrentTypingSession() {
        hiddenForCurrentSession = true
    }

    /// Resets the per-field typing hide flag when focusing a new field/session.
    public func beginNewFieldSession() {
        hiddenForCurrentSession = false
    }

    private func saveState(_ state: PersistedState) {
        if let data = try? JSONEncoder().encode(state) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }

    private static func loadState(from defaults: UserDefaults) -> PersistedState? {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(PersistedState.self, from: data) else {
            return nil
        }
        return decoded
    }
}
