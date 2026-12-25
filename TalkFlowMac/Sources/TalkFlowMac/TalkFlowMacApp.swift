import AppKit
import SwiftUI
import TalkFlowCore

@MainActor
final class TalkFlowMacAppDelegate: NSObject, NSApplicationDelegate {
    let viewModel = MacDictationViewModel()
    /// Backing store so the update guard can inspect the meeting model without creating it.
    private var createdMeetingViewModel: MacMeetingViewModel?
    var meetingViewModel: MacMeetingViewModel {
        if let createdMeetingViewModel { return createdMeetingViewModel }
        let created = MacMeetingViewModel(dictationViewModel: viewModel)
        createdMeetingViewModel = created
        return created
    }
    let updater = MacUpdater()
    private var hudController: FloatingHUDController?

    /// An update must never interrupt a dictation or a meeting being processed.
    private var isIdleForUpdate: Bool {
        guard viewModel.state == .idle,
              viewModel.retryingPendingID == nil,
              viewModel.retryingServerBackupID == nil,
              viewModel.retranscribingHistoryID == nil
        else { return false }
        if let meeting = createdMeetingViewModel, meeting.isProcessing || meeting.isReconciling {
            return false
        }
        return true
    }

    /// The real Hub `NSWindow`, resolved from the SwiftUI view hierarchy (see `HubWindowAccessor`).
    private weak var hubWindow: NSWindow?
    private var hubCloseObserver: NSObjectProtocol?
    /// Wired by the SwiftUI scene so non-SwiftUI code (Dock reopen, HUD toast) can open the Hub.
    var openHubWindowAction: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Keep TalkFlow lightweight as a menu-bar agent app (no cluttered Dock icon unless window opens)
        NSApp.setActivationPolicy(.accessory)

        viewModel.onOpenHub = { [weak self] tab in
            self?.openHub(tab: tab)
        }

        let hud = FloatingHUDController(viewModel: viewModel)
        hudController = hud
        viewModel.attachHUD(hud)
        viewModel.startServices()

        updater.canInstall = { [weak self] in self?.isIdleForUpdate ?? false }
        updater.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        viewModel.stopServices()
    }

    /// Closing the Hub must never quit the app: only "Quitter TalkFlow" does.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Clicking the Dock icon (or relaunching) while no window is visible reopens the Hub.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            openHub(tab: nil)
        }
        return true
    }

    // MARK: - Hub window lifecycle

    /// Called by `HubWindowAccessor` each time the Hub content is attached to a window.
    func registerHubWindow(_ window: NSWindow) {
        NSApp.setActivationPolicy(.regular)
        guard hubWindow !== window else { return }
        if let hubCloseObserver {
            NotificationCenter.default.removeObserver(hubCloseObserver)
        }
        hubWindow = window
        window.collectionBehavior.insert(.fullScreenPrimary)
        hubCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] notification in
            let closing = notification.object as? NSWindow
            Task { @MainActor [weak self] in
                self?.hubWindowWillClose(closing)
            }
        }
    }

    private func hubWindowWillClose(_ closing: NSWindow?) {
        // Back to a clean menu-bar-only mode (Dock icon disappears) unless another document window is open.
        let hasOtherWindow = NSApp.windows.contains { window in
            window !== closing
                && window.isVisible
                && !(window is NSPanel)
                && window.canBecomeMain
                && window.level == .normal
        }
        if !hasOtherWindow {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    func openHub(tab: MacSidebarTab? = nil) {
        if let tab {
            viewModel.requestedTab = tab
        }
        NSApp.setActivationPolicy(.regular)
        if let window = hubWindow, window.isVisible || window.isMiniaturized {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
        } else {
            openHubWindowAction?()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Explicit "Masquer dans la barre des menus": closes the Hub, TalkFlow keeps running.
    func hideHubToMenuBar() {
        hubWindow?.close()
    }
}

/// Resolves the real `NSWindow` hosting a SwiftUI view (never match windows by title: `.navigationTitle` changes it).
struct HubWindowAccessor: NSViewRepresentable {
    let onResolve: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = AccessorView()
        view.onResolve = onResolve
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? AccessorView)?.onResolve = onResolve
    }

    final class AccessorView: NSView {
        var onResolve: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            let callback = onResolve
            DispatchQueue.main.async {
                callback?(window)
            }
        }
    }
}

@main
struct TalkFlowMacApp: App {
    @NSApplicationDelegateAdaptor(TalkFlowMacAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        MenuBarExtra {
            menuBarContent
        } label: {
            Image(systemName: appDelegate.viewModel.state.isRecording ? "waveform.circle.fill" : "waveform")
                .onAppear { registerOpenWindowAction() }
        }

        Window("TalkFlow", id: "main") {
            MainWindowView(
                viewModel: appDelegate.viewModel,
                meetingViewModel: appDelegate.meetingViewModel,
                updater: appDelegate.updater,
                onWindowResolved: { window in
                    appDelegate.registerHubWindow(window)
                }
            )
            .onAppear {
                registerOpenWindowAction()
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        .defaultSize(width: 1200, height: 800)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            appCommands
        }
    }

    private func registerOpenWindowAction() {
        let action = openWindow
        appDelegate.openHubWindowAction = {
            action(id: "main")
        }
    }

    // MARK: - Standard macOS commands

    @CommandsBuilder
    private var appCommands: some Commands {
        // ⌘, → Réglages
        CommandGroup(replacing: .appSettings) {
            Button("Réglages…") {
                registerOpenWindowAction()
                appDelegate.openHub(tab: .settings)
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        // ⌘1–⌘6 → onglets
        CommandMenu("Aller à") {
            ForEach(Array(MacSidebarTab.orderedTabs.enumerated()), id: \.element) { index, tab in
                Button(tab.rawValue) {
                    registerOpenWindowAction()
                    appDelegate.openHub(tab: tab)
                }
                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
            }
        }

        // ⌘R → rafraîchir l'onglet courant
        CommandGroup(after: .toolbar) {
            Button("Actualiser") {
                appDelegate.refreshCurrentTab()
            }
            .keyboardShortcut("r", modifiers: .command)
        }

        CommandGroup(after: .windowArrangement) {
            Button("Masquer dans la barre des menus") {
                appDelegate.hideHubToMenuBar()
            }
        }
    }

    // MARK: - Menu bar

    @ViewBuilder
    private var menuBarContent: some View {
        let vm = appDelegate.viewModel

        if vm.isServerLoggedIn {
            Button {
                vm.toggleManualRecording()
            } label: {
                Label(
                    vm.state.isRecording ? "Arrêter la dictée" : "Démarrer la dictée (\(vm.hotkeyPreset.handsFreeLabel))",
                    systemImage: vm.state.isRecording ? "stop.fill" : "mic.fill"
                )
            }
            .disabled(vm.state == .transcribing || vm.state.isStarting)
        } else {
            Button {
                registerOpenWindowAction()
                appDelegate.openHub(tab: .settings)
            } label: {
                Label("Se connecter", systemImage: "person.crop.circle")
            }
        }

        if vm.state.isRecording {
            Button("Annuler (Échap)") {
                vm.cancelRecording()
            }
        } else if vm.state == .transcribing {
            Button("Annuler la transcription (Échap)") {
                vm.cancelTranscription()
            }
        }

        let pendingCount = vm.pendingRecoveryCount
        if pendingCount > 0 {
            Divider()
            Section("Dictées en attente (\(pendingCount))") {
                ForEach(vm.failedPendingAudios.prefix(5)) { pending in
                    Button {
                        Task { await vm.retryPendingAudio(pending) }
                    } label: {
                        Label(
                            "Réessayer · \(Int(round(pending.durationSeconds))) s · \(pending.style.displayName)",
                            systemImage: vm.retryingPendingID == pending.id ? "hourglass" : "arrow.clockwise"
                        )
                    }
                    .disabled(vm.retryingPendingID != nil)
                    .help(pending.lastError)
                }
                let remainingSlots = max(0, 5 - vm.failedPendingAudios.count)
                ForEach(vm.serverAudioBackups.prefix(remainingSlots)) { backup in
                    Button {
                        Task { await vm.retryServerAudioBackup(backup) }
                    } label: {
                        Label(
                            "Réessayer (serveur) · \(Int(round(backup.durationSeconds))) s · \(backup.parsedStyle.displayName)",
                            systemImage: vm.retryingServerBackupID == backup.id ? "hourglass" : "icloud.and.arrow.down"
                        )
                    }
                    .disabled(vm.retryingServerBackupID != nil)
                    .help(backup.lastError)
                }
                if pendingCount > 5 {
                    Button("Voir tout dans l'historique…") {
                        registerOpenWindowAction()
                        appDelegate.openHub(tab: .history)
                    }
                }
            }
        }

        Divider()

        Menu("Style : \(vm.settings.style.displayName)") {
            ForEach(DictationStyle.allCases) { style in
                Button {
                    vm.settings.style = style
                } label: {
                    if vm.settings.style == style {
                        Label(style.displayName, systemImage: "checkmark")
                    } else {
                        Text(style.displayName)
                    }
                }
            }
        }

        if !vm.currentText.isEmpty {
            Button("Copier la dernière dictée") {
                vm.copyToClipboard(vm.currentText)
            }
        }

        Divider()

        Button("Ouvrir TalkFlow…") {
            registerOpenWindowAction()
            appDelegate.openHub()
        }

        if !vm.hasAccessibilityPermission {
            Button("Autoriser l'Accessibilité…") {
                vm.requestAccessibilityPermission()
            }
        }

        Divider()

        updateMenuItems

        Button("Quitter TalkFlow") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: .command)
    }
}

extension TalkFlowMacApp {
    @ViewBuilder
    fileprivate var updateMenuItems: some View {
        let updater = appDelegate.updater
        if updater.isSupported {
            switch updater.state {
            case .downloading, .installing, .checking:
                Button(updater.statusDescription) {}
                    .disabled(true)
            case .available(let manifest):
                Button("Mettre à jour vers \(manifest.version)…") {
                    Task { await updater.installUpdate() }
                }
            case .failed(let message):
                Button(message) {}
                    .disabled(true)
                checkForUpdateButton(updater)
            case .idle, .upToDate:
                checkForUpdateButton(updater)
            }
            Divider()
        }
    }

    private func checkForUpdateButton(_ updater: MacUpdater) -> some View {
        Button("Rechercher une mise à jour…") {
            Task { await updater.check(userInitiated: true) }
        }
    }
}

extension TalkFlowMacAppDelegate {
    /// ⌘R: force-refreshes the data of the tab currently shown in the Hub.
    func refreshCurrentTab() {
        let vm = viewModel
        switch vm.activeTab {
        case .home, .history, .dictionary:
            Task {
                await vm.refreshServerHistory(force: true)
                await vm.refreshServerStats(force: true)
            }
        case .stats:
            Task { await vm.refreshServerStats(force: true) }
        case .meetings:
            Task { await meetingViewModel.syncWithServer(force: true) }
        case .settings:
            vm.refreshPermissions()
            Task { await vm.refreshServerAccount() }
        }
    }
}
