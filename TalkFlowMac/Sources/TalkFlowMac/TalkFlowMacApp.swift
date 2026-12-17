import AppKit
import SwiftUI
import TalkFlowCore

@MainActor
final class TalkFlowMacAppDelegate: NSObject, NSApplicationDelegate {
    let viewModel = MacDictationViewModel()
    lazy var meetingViewModel = MacMeetingViewModel(dictationViewModel: viewModel)
    private var hudController: FloatingHUDController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Keep TalkFlow lightweight as a menu-bar agent app (no cluttered Dock icon unless window opens)
        NSApp.setActivationPolicy(.accessory)

        let hud = FloatingHUDController(viewModel: viewModel)
        hudController = hud
        viewModel.attachHUD(hud)
        viewModel.startServices()
    }

    func applicationWillTerminate(_ notification: Notification) {
        viewModel.stopServices()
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
        }

        Window("TalkFlow", id: "main") {
            MainWindowView(viewModel: appDelegate.viewModel, meetingViewModel: appDelegate.meetingViewModel)
                .onAppear {
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                    for window in NSApp.windows where !(window is NSPanel) && window.title == "TalkFlow" {
                        window.collectionBehavior.insert(.fullScreenPrimary)
                    }
                }
                .onDisappear {
                    // Return to clean menu-bar-only mode when the main window is closed
                    Task { @MainActor in
                        let hasOtherVisibleWindows = NSApp.windows.contains {
                            $0.isVisible && !($0 is NSPanel) && $0.title == "TalkFlow"
                        }
                        if !hasOtherVisibleWindows {
                            NSApp.setActivationPolicy(.accessory)
                        }
                    }
                }
        }
        .defaultSize(width: 1200, height: 800)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified(showsTitle: false))
    }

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
                vm.requestedTab = .settings
                NSApp.setActivationPolicy(.regular)
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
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
            NSApp.setActivationPolicy(.regular)
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        .keyboardShortcut(",", modifiers: .command)

        if !vm.hasAccessibilityPermission {
            Button("Autoriser l'Accessibilité…") {
                vm.requestAccessibilityPermission()
            }
        }

        Divider()

        Button("Quitter TalkFlow") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: .command)
    }
}
