import AppKit
import SwiftUI

/// Non-activating borderless floating panel (Wispr Flow style pill at the bottom-center of the active screen).
/// Never steals keyboard focus from the user's current editor, browser, or terminal.
private final class NonActivatingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class FloatingHUDController {
    private let panel: NonActivatingHUDPanel
    private let hostingView: NSHostingView<FloatingHUDView>
    private var isShowing = false

    init(viewModel: MacDictationViewModel) {
        let hudView = FloatingHUDView(viewModel: viewModel)
        hostingView = NSHostingView(rootView: hudView)

        panel = NonActivatingHUDPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 54),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = false
        panel.contentView = hostingView
    }

    func show() {
        isShowing = true
        repositionOnActiveScreen()
        // Re-measure after SwiftUI finishes laying out updated @Observable content (e.g. Mains libres badge / Nettoyage)
        Task { @MainActor [weak self] in
            guard let self, self.isShowing else { return }
            self.repositionOnActiveScreen()
        }
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            panel.animator().alphaValue = 1
        }
    }

    func hide() {
        isShowing = false
        guard panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.14
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isShowing else { return }
                self.panel.orderOut(nil)
            }
        })
    }

    private func repositionOnActiveScreen() {
        let mouseLocation = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen = targetScreen else { return }

        hostingView.layoutSubtreeIfNeeded()
        let fitting = hostingView.fittingSize
        let width = max(220, min(460, fitting.width + 12))
        let height = max(48, fitting.height + 4)

        let visible = screen.visibleFrame
        let x = visible.midX - width / 2.0
        let y = visible.minY + 26.0
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }
}

private struct FloatingHUDView: View {
    @Bindable var viewModel: MacDictationViewModel

    var body: some View {
        Group {
            switch viewModel.state {
            case .recording(let handsFree):
                recordingPill(handsFree: handsFree)
                    .fixedSize()
            case .transcribing:
                transcribingPill
                    .fixedSize()
            case .idle, .starting:
                if let toast = viewModel.hudToastMessage {
                    toastPill(message: toast, isError: viewModel.hudToastIsError)
                } else {
                    EmptyView()
                }
            }
        }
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
