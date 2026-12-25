import SwiftUI
import TalkFlowCore

/// Root of the iPhone app: four native tabs (Dicter, Historique, Réunions, Réglages).
struct RootTabView: View {
    @Bindable var viewModel: DictationViewModel
    @Bindable var meetingViewModel: IOSMeetingViewModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView(selection: $viewModel.selectedTab) {
            DictationView(viewModel: viewModel)
                .tabItem {
                    Label("Dicter", systemImage: "mic.fill")
                        .accessibilityIdentifier("tabDictation")
                }
                .tag(AppTab.dictation)

            HistoryView(viewModel: viewModel)
                .tabItem {
                    Label("Historique", systemImage: "clock.arrow.circlepath")
                        .accessibilityIdentifier("tabHistory")
                }
                .badge(viewModel.failedPendingAudios.count + viewModel.serverAudioBackups.count)
                .tag(AppTab.history)

            MeetingsView(viewModel: meetingViewModel, dictationViewModel: viewModel)
                .tabItem {
                    Label("Réunions", systemImage: "person.2.wave.2")
                        .accessibilityIdentifier("meetingsButton")
                }
                .tag(AppTab.meetings)

            SettingsView(viewModel: viewModel)
                .tabItem {
                    Label("Réglages", systemImage: "gearshape")
                        .accessibilityIdentifier("tabSettings")
                }
                .tag(AppTab.settings)
        }
        .fullScreenCover(isPresented: $viewModel.showOnboardingSheet) {
            OnboardingView(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.showKeyboardPairingSheet) {
            KeyboardPairingSheet(viewModel: viewModel)
        }
        .task {
            viewModel.activateBackgroundBridge()
            viewModel.promptKeyboardPairingIfNeeded()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                viewModel.refreshSetupStatus()
                // `FlowSessionServer` is only restarted when it is no longer running.
                viewModel.activateBackgroundBridge()
                viewModel.promptKeyboardPairingIfNeeded()
            }
        }
    }
}

/// "Dicter" tab.
struct DictationView: View {
    @Bindable var viewModel: DictationViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isEditorFocused: Bool
    @State private var isSwitchingModel = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    providerStatusBar
                        .dynamicTypeSize(...DynamicTypeSize.accessibility2)

                    styleSelectorBar
                        .dynamicTypeSize(...DynamicTypeSize.accessibility2)

                    if !viewModel.isServerLoggedIn {
                        loginCallToAction
                            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    }

                    if viewModel.needsKeyboardPairingPrompt {
                        keyboardPairingCallToAction
                            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    }

                    if !viewModel.setupStatus.isCoreSetupComplete {
                        incompleteSetupBanner
                            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    }

                    if viewModel.showKeyboardReadyBanner {
                        keyboardReadyBanner
                            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    }

                    if let errorMessage = viewModel.errorMessage {
                        errorBanner(errorMessage)
                            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    }

                    transcriptCard
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 20)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // Full width in the page color: a material hugging the content shows as a gray box behind the button.
                // Hidden while the keyboard is up, otherwise it covers the text being typed.
                if !isEditorFocused || viewModel.state != .idle {
                    recordingDock
                        .padding(.horizontal, 20)
                        .padding(.top, 6)
                        .padding(.bottom, 8)
                        .frame(maxWidth: .infinity)
                        .background(Color(.systemGroupedBackground), ignoresSafeAreaEdges: .bottom)
                }
            }
            .navigationTitle("TalkFlow")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        viewModel.showStatsSheet = true
                    } label: {
                        Image(systemName: "chart.bar.xaxis")
                    }
                    .accessibilityLabel("Statistiques")
                }

                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Terminé") {
                        isEditorFocused = false
                    }
                    .fontWeight(.semibold)
                }
            }
            .overlay(alignment: .top) {
                if viewModel.showCopiedBanner {
                    copiedToast
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .snappy, value: viewModel.showCopiedBanner)
            .animation(reduceMotion ? nil : .snappy, value: viewModel.showKeyboardReadyBanner)
            .animation(reduceMotion ? nil : .snappy, value: viewModel.state)
            .sensoryFeedback(.selection, trigger: viewModel.settings.style)
            .sensoryFeedback(.selection, trigger: viewModel.settings.activeModel)
            .sheet(isPresented: $viewModel.showStatsSheet) {
                StatsView(viewModel: viewModel)
            }
            .task(id: viewModel.isServerLoggedIn) {
                // Cached 45 s + deduplicated: switching tabs back and forth never re-fires the request.
                if viewModel.isServerLoggedIn {
                    _ = try? await viewModel.fetchServerModelCatalog()
                }
            }
        }
    }

    private var providerStatusBar: some View {
        HStack(spacing: 8) {
            modelPill

            if viewModel.isBackgroundSessionActive && viewModel.state == .idle && !viewModel.settings.keepMusicPlaying {
                Button {
                    viewModel.stopBackgroundAudioEngine()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "mic.slash.fill")
                            .font(.caption2.weight(.semibold))
                        Text("Couper micro")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.orange.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// 1-tap model switcher: readable model name, synchronised with the account profile.
    @ViewBuilder
    private var modelPill: some View {
        if viewModel.isServerLoggedIn {
            Menu {
                if viewModel.availableServerModels.isEmpty {
                    Text("Chargement des modèles…")
                } else {
                    Picker("Modèle audio", selection: modelSelection) {
                        ForEach(viewModel.availableServerModels) { model in
                            Text(model.label).tag(model.id)
                        }
                    }
                }
                Divider()
                Button {
                    viewModel.selectedTab = .settings
                } label: {
                    Label("Tous les réglages", systemImage: "gearshape")
                }
            } label: {
                modelPillLabel(showsChevron: true)
            }
            .disabled(isSwitchingModel)
            .accessibilityLabel("Modèle audio : \(viewModel.activeModelDisplay)")
            .accessibilityHint("Touche pour changer de modèle")
        } else {
            Button {
                viewModel.selectedTab = .settings
            } label: {
                modelPillLabel(showsChevron: false)
            }
            .buttonStyle(.plain)
        }
    }

    private func modelPillLabel(showsChevron: Bool) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(viewModel.hasActiveAPIKey ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
            Text("TalkFlow")
                .font(.caption.weight(.semibold))
            Text("•")
                .foregroundStyle(.secondary)
            Text(viewModel.activeModelDisplay)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if isSwitchingModel {
                ProgressView()
                    .controlSize(.mini)
            } else if showsChevron {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.thinMaterial, in: Capsule())
    }

    private var modelSelection: Binding<String> {
        Binding(
            get: { viewModel.settings.activeModel },
            set: { newID in
                guard newID != viewModel.settings.activeModel, !isSwitchingModel else { return }
                isSwitchingModel = true
                Task {
                    defer { isSwitchingModel = false }
                    do {
                        try await viewModel.selectServerTranscriptionModel(id: newID)
                    } catch {
                        viewModel.errorMessage = error.localizedDescription
                    }
                }
            }
        )
    }

    private var styleSelectorBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(DictationStyle.allCases) { style in
                    let selected = viewModel.settings.style == style
                    Button {
                        viewModel.settings.style = style
                    } label: {
                        Label(style.displayName, systemImage: style.systemImage)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                selected ? Color.accentColor : Color(.secondarySystemGroupedBackground),
                                in: Capsule()
                            )
                            .foregroundStyle(selected ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 2)
        }
    }

    private var keyboardReadyBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.uturn.backward.circle.fill")
                .font(.title3)
                .foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 2) {
                Text("Dictée prête pour ton clavier !")
                    .font(.subheadline.weight(.semibold))
                Text("Appuie sur la flèche retour en haut à gauche pour revenir sur ton app et insérer le texte.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                viewModel.showKeyboardReadyBanner = false
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
    }

    private var loginCallToAction: some View {
        HStack(spacing: 12) {
            Image(systemName: "person.crop.circle.badge.plus")
                .font(.title2)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 4) {
                Text("Se connecter")
                    .font(.headline)
                Text("Un compte TalkFlow est requis pour dicter et synchroniser l'historique.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Ouvrir") {
                viewModel.selectedTab = .settings
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(14)
        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
    }

    private var keyboardPairingCallToAction: some View {
        let missing = viewModel.missingKeyboardPairingRoles
        let title: String = {
            if missing.contains(.voice) && missing.contains(.full) {
                return "Appairer tes claviers TalkFlow"
            }
            if missing.contains(.voice) {
                return "Appairer TalkFlow Voix"
            }
            return "Appairer le clavier TalkFlow"
        }()
        let subtitle = missing.contains(.voice)
            ? "Ton clavier TalkFlow Voix n'a pas encore reçu ta session TalkFlow."
            : "Ton clavier TalkFlow n'a pas encore reçu ta session TalkFlow."
        return HStack(spacing: 12) {
            Image(systemName: "link.badge.plus")
                .font(.title2)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Appairer") {
                viewModel.openKeyboardPairingSheet()
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(14)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
    }

    private var incompleteSetupBanner: some View {
        let missingLabels = viewModel.setupStatus.missingSteps
            .filter { $0 != .actionButton }
            .map(\.shortLabel)
            .joined(separator: ", ")

        return HStack(spacing: 12) {
            Image(systemName: "wand.and.stars")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Configuration à terminer")
                    .font(.subheadline.weight(.semibold))
                Text("Manquant : \(missingLabels)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Configurer") {
                viewModel.relaunchOnboarding()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func errorBanner(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.primary)
                Spacer()
                Button {
                    viewModel.errorMessage = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }

            if viewModel.canRetryLastAudio {
                Button {
                    viewModel.retryLastAudio()
                } label: {
                    Label("Réessayer avec le dernier audio", systemImage: "arrow.clockwise")
                        .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(14)
        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))
    }

    private var transcriptCard: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                if viewModel.currentText.isEmpty && viewModel.state != .transcribing {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Mode \(viewModel.settings.style.displayName)")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                        Text(viewModel.settings.style.subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.tertiary)
                        Text("Parle naturellement en français, anglais ou franglais — corrige-toi en cours de phrase si tu changes d'avis.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(18)
                    .allowsHitTesting(false)
                }

                TextEditor(text: $viewModel.currentText)
                    .focused($isEditorFocused)
                    .scrollContentBackground(.hidden)
                    .font(.body)
                    .padding(12)
                    .disabled(viewModel.state == .transcribing)

                if viewModel.state == .transcribing {
                    VStack(spacing: 12) {
                        ProgressView()
                            .scaleEffect(1.2)
                        Text("Nettoyage (\(viewModel.settings.style.displayName))…")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.ultraThinMaterial)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 200, maxHeight: .infinity)

            Divider()

            HStack(spacing: 12) {
                Button {
                    viewModel.clearCurrentText()
                } label: {
                    Label("Effacer", systemImage: "trash")
                        .font(.subheadline)
                }
                .disabled(viewModel.currentText.isEmpty || viewModel.state != .idle)
                .foregroundStyle(.secondary)

                Spacer()

                Button {
                    viewModel.copyCurrentText()
                } label: {
                    Label("Copier", systemImage: "doc.on.doc")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(viewModel.currentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }

    private var recordingDock: some View {
        VStack(spacing: 12) {
            Group {
                switch viewModel.state {
                case .idle:
                    Text("Appuie pour démarrer la dictée")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                case .recording:
                    HStack(spacing: 6) {
                        if viewModel.isKeyboardSession {
                            Text("CLAVIER")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.2), in: Capsule())
                        }
                        RecordingTimerLabel(
                            recorder: viewModel.audioRecorder,
                            maxSeconds: viewModel.settings.maxRecordingSeconds
                        )
                    }
                case .transcribing:
                    Text("Envoi vers \(viewModel.settings.provider.shortName)…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 32) {
                if viewModel.state == .recording {
                    Button {
                        viewModel.cancelRecording()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.title3.weight(.semibold))
                            .frame(width: 52, height: 52)
                            .background(Color(.secondarySystemGroupedBackground), in: Circle())
                    }
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Annuler l'enregistrement")
                } else {
                    Color.clear.frame(width: 52, height: 52)
                }

                recordButton

                Color.clear.frame(width: 52, height: 52)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .padding(.top, 4)
    }

    private var recordButton: some View {
        let isRecording = viewModel.state == .recording

        return Button {
            viewModel.toggleRecording()
        } label: {
            ZStack {
                if isRecording {
                    RecordingHalo(recorder: viewModel.audioRecorder)
                }

                Circle()
                    .fill(isRecording ? Color.red : Color.accentColor)
                    .frame(width: 78, height: 78)
                    .shadow(color: (isRecording ? Color.red : Color.accentColor).opacity(0.3), radius: 10, y: 4)

                if viewModel.state == .transcribing {
                    ProgressView()
                        .tint(.white)
                } else {
                    Image(systemName: isRecording ? "stop.fill" : "mic.fill")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .disabled(viewModel.state == .transcribing)
        .accessibilityLabel(isRecording ? "Arrêter la dictée" : "Démarrer la dictée")
    }

    private var copiedToast: some View {
        Label("Copié dans le presse-papier", systemImage: "checkmark.circle.fill")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.green, in: Capsule())
            .shadow(radius: 4, y: 2)
    }
}

private func formatRecordingDuration(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(seconds))
    return String(format: "%02d:%02d", total / 60, total % 60)
}

/// Elapsed / max timer. Isolated so only this label re-renders as the recorder ticks.
private struct RecordingTimerLabel: View {
    let recorder: AudioRecorderService
    let maxSeconds: Int

    var body: some View {
        Text("\(formatRecordingDuration(recorder.elapsedSeconds)) / \(formatRecordingDuration(TimeInterval(maxSeconds)))")
            .font(.footnote.monospacedDigit().weight(.semibold))
            .foregroundStyle(.red)
    }
}

/// Input-level halo around the record button. Isolated (reads `normalizedPower` itself) so the ~12 Hz
/// level updates never invalidate `DictationView`; static when Reduce Motion is on.
private struct RecordingHalo: View {
    let recorder: AudioRecorderService
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let power = CGFloat(recorder.normalizedPower)
        Circle()
            .fill(Color.red.opacity(reduceMotion ? 0.18 + 0.2 * Double(power) : 0.22))
            .frame(width: 92, height: 92)
            .scaleEffect(reduceMotion ? 1.0 : 1.0 + power * 0.35)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: recorder.normalizedPower)
    }
}
