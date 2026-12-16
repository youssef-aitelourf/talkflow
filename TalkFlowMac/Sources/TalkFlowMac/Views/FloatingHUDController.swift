import AppKit
import SwiftUI

/// Layout constants shared between the floating panel sizing and SwiftUI shadow padding.
private enum HUDLayout {
    static let horizontalShadowPadding: CGFloat = 24
    static let topShadowPadding: CGFloat = 14
    static let bottomShadowPadding: CGFloat = 26
    static let bottomScreenMargin: CGFloat = 26
    static let minPillWidth: CGFloat = 220
    static let maxPillWidth: CGFloat = 460
    static let minPillHeight: CGFloat = 48
}

/// Non-activating borderless floating panel (Wispr Flow style pill at the bottom-center of each screen).
/// Never steals keyboard focus from the user's current editor, browser, or terminal.
private final class NonActivatingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class FloatingHUDController {
    private struct HUDPanelEntry {
        let screenID: CGDirectDisplayID?
        let panel: NonActivatingHUDPanel
        let hostingView: NSHostingView<FloatingHUDView>
    }

    private let viewModel: MacDictationViewModel
    private var entries: [HUDPanelEntry] = []
    private var isShowing = false
    private var visibilityGeneration: UInt64 = 0
    private nonisolated(unsafe) var screenObserver: NSObjectProtocol?

    init(viewModel: MacDictationViewModel) {
        self.viewModel = viewModel
        syncPanelsWithScreens()

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleScreenParametersChanged()
            }
        }
    }

    deinit {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
    }

    func show() {
        isShowing = true
        visibilityGeneration &+= 1
        let expectedGeneration = visibilityGeneration

        syncPanelsWithScreens()
        repositionAllPanels()

        // Re-measure after SwiftUI finishes laying out updated @Observable content (e.g. Mains libres badge / Nettoyage)
        Task { @MainActor [weak self] in
            guard let self, self.isShowing, self.visibilityGeneration == expectedGeneration else { return }
            self.repositionAllPanels()
        }

        for entry in entries {
            if !entry.panel.isVisible {
                entry.panel.alphaValue = 0
            }
            entry.panel.orderFrontRegardless()
        }

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            for entry in entries {
                entry.panel.animator().alphaValue = 1
            }
        }
    }

    func hide() {
        isShowing = false
        visibilityGeneration &+= 1
        let expectedGeneration = visibilityGeneration

        let visibleEntries = entries.filter { $0.panel.isVisible }
        guard !visibleEntries.isEmpty else { return }

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.14
            for entry in visibleEntries {
                entry.panel.animator().alphaValue = 0
            }
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isShowing, self.visibilityGeneration == expectedGeneration else { return }
                for entry in self.entries {
                    entry.panel.orderOut(nil)
                }
            }
        })
    }

    private func handleScreenParametersChanged() {
        syncPanelsWithScreens()
        guard isShowing else { return }

        let screens = NSScreen.screens
        for (entry, screen) in zip(entries, screens) {
            reposition(entry: entry, on: screen)
            entry.panel.alphaValue = 1
            entry.panel.orderFrontRegardless()
        }
    }

    private func syncPanelsWithScreens() {
        let screens = NSScreen.screens
        let currentIDs = entries.map(\.screenID)
        let targetIDs = screens.map { Self.screenID(for: $0) }
        if !currentIDs.contains(where: { $0 == nil }), currentIDs == targetIDs {
            return
        }

        var remainingByID: [CGDirectDisplayID: HUDPanelEntry] = [:]
        var unmatchedEntries: [HUDPanelEntry] = []
        for entry in entries {
            if let id = entry.screenID, remainingByID[id] == nil {
                remainingByID[id] = entry
            } else {
                unmatchedEntries.append(entry)
            }
        }

        var updatedEntries: [HUDPanelEntry] = []
        updatedEntries.reserveCapacity(screens.count)
        for screen in screens {
            if let id = Self.screenID(for: screen), let existing = remainingByID.removeValue(forKey: id) {
                updatedEntries.append(existing)
            } else {
                updatedEntries.append(makePanelEntry(for: screen))
            }
        }

        for unused in remainingByID.values {
            unused.panel.orderOut(nil)
            unused.panel.close()
        }
        for unused in unmatchedEntries {
            unused.panel.orderOut(nil)
            unused.panel.close()
        }

        entries = updatedEntries
    }

    private func makePanelEntry(for screen: NSScreen) -> HUDPanelEntry {
        let hudView = FloatingHUDView(viewModel: viewModel)
        let hostingView = NSHostingView(rootView: hudView)
        Self.configureTransparentLayer(on: hostingView)

        let panel = NonActivatingHUDPanel(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: HUDLayout.minPillWidth + HUDLayout.horizontalShadowPadding * 2,
                height: HUDLayout.minPillHeight + HUDLayout.topShadowPadding + HUDLayout.bottomShadowPadding
            ),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = false
        panel.contentView = hostingView
        Self.configureTransparentLayer(on: hostingView)

        return HUDPanelEntry(
            screenID: Self.screenID(for: screen),
            panel: panel,
            hostingView: hostingView
        )
    }

    private static func configureTransparentLayer(on hostingView: NSHostingView<FloatingHUDView>) {
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        hostingView.layer?.isOpaque = false
    }

    private static func screenID(for screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private func repositionAllPanels() {
        let screens = NSScreen.screens
        for (entry, screen) in zip(entries, screens) {
            reposition(entry: entry, on: screen)
        }
    }

    private func reposition(entry: HUDPanelEntry, on screen: NSScreen) {
        entry.hostingView.layoutSubtreeIfNeeded()
        let fitting = entry.hostingView.fittingSize
        let horizontalMargin = HUDLayout.horizontalShadowPadding * 2
        let verticalMargin = HUDLayout.topShadowPadding + HUDLayout.bottomShadowPadding
        let width = max(
            HUDLayout.minPillWidth + horizontalMargin,
            min(HUDLayout.maxPillWidth + horizontalMargin, ceil(fitting.width))
        )
        let height = max(
            HUDLayout.minPillHeight + verticalMargin,
            ceil(fitting.height)
        )

        let visible = screen.visibleFrame
        let x = visible.midX - width / 2.0
        let y = visible.minY + max(0, HUDLayout.bottomScreenMargin - HUDLayout.bottomShadowPadding)
        entry.panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }
}

private struct FloatingHUDView: View {
    @Bindable var viewModel: MacDictationViewModel

    var body: some View {
        Group {
            switch viewModel.state {
            case .recording(let handsFree):
                pillContainer {
                    recordingPill(handsFree: handsFree)
                        .fixedSize()
                }
            case .transcribing:
                pillContainer {
                    transcribingPill
                        .fixedSize()
                }
            case .idle, .starting:
                if let toast = viewModel.hudToastMessage {
                    pillContainer {
                        toastPill(message: toast, isError: viewModel.hudToastIsError)
                    }
                } else {
                    EmptyView()
                }
            }
        }
    }

    private func pillContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color(nsColor: NSColor(calibratedWhite: 0.10, alpha: 0.94)))
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                    )
            )
            .shadow(color: .black.opacity(0.35), radius: 14, x: 0, y: 6)
            .padding(.horizontal, HUDLayout.horizontalShadowPadding)
            .padding(.top, HUDLayout.topShadowPadding)
            .padding(.bottom, HUDLayout.bottomShadowPadding)
    }

    private func recordingPill(handsFree: Bool) -> some View {
        HStack(spacing: 12) {
            Button {
                viewModel.cancelRecording()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.white.opacity(0.12)))
            }
            .buttonStyle(.plain)
            .help("Annuler (Échap)")

            Circle()
                .fill(Color.red)
                .frame(width: 8, height: 8)

            // Live 9-bar voice waveform
            HStack(spacing: 3) {
                ForEach(Array(viewModel.recorder.recentPowers.enumerated()), id: \.offset) { _, power in
                    Capsule()
                        .fill(Color.white)
                        .frame(width: 3, height: max(5, CGFloat(power) * 24))
                        .animation(.easeOut(duration: 0.08), value: power)
                }
            }
            .frame(height: 24)

            Text(formattedDuration(viewModel.recorder.elapsedSeconds))
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.88))

            if handsFree {
                Text("Mains libres")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.indigo.opacity(0.95))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.indigo.opacity(0.22)))
            }

            Button {
                viewModel.stopAndTranscribe()
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.red))
            }
            .buttonStyle(.plain)
            .help("Arrêter et coller")
        }
    }

    private var transcribingPill: some View {
        HStack(spacing: 10) {
            Button {
                viewModel.cancelTranscription()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.white.opacity(0.12)))
            }
            .buttonStyle(.plain)
            .help("Annuler la transcription (Échap)")

            ProgressView()
                .controlSize(.small)
                .colorScheme(.dark)
            Text("Nettoyage (\(viewModel.settings.style.displayName))…")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 6)
    }

    private func toastPill(message: String, isError: Bool) -> some View {
        HStack(alignment: isError ? .top : .center, spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isError ? .orange : .green)
                .padding(.top, isError ? 1 : 0)
            Text(message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(isError ? 2 : 1)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: !isError, vertical: true)
        }
        .frame(maxWidth: isError ? 410 : nil, alignment: .leading)
        .padding(.horizontal, 4)
    }

    private func formattedDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
