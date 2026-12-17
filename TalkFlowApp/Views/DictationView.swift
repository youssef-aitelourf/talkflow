import SwiftUI
import TalkFlowCore

struct DictationView: View {
    @Bindable var viewModel: DictationViewModel
    @Bindable var meetingViewModel: IOSMeetingViewModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                providerStatusBar

                styleSelectorBar

                if !viewModel.isServerLoggedIn {
                    loginCallToAction
                }

                if !viewModel.setupStatus.isCoreSetupComplete {
                    incompleteSetupBanner
                }

                if viewModel.showKeyboardReadyBanner {
                    keyboardReadyBanner
                }

                if let errorMessage = viewModel.errorMessage {
                    errorBanner(errorMessage)
                }

                transcriptCard

                Spacer(minLength: 4)

                recordingDock
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 20)
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("TalkFlow")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        viewModel.syncKeyboardHistory()
                        viewModel.showHistorySheet = true
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "clock.arrow.circlepath")
                            if !viewModel.pendingAudios.isEmpty {
                                Circle()
                                    .fill(Color.orange)
                                    .frame(width: 8, height: 8)
                                    .offset(x: 3, y: -2)
                            }
                        }
                    }
                    .accessibilityLabel("Historique")
                }

                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        viewModel.showStatsSheet = true
                    } label: {
                        Image(systemName: "chart.bar.xaxis")
                    }
                    .accessibilityLabel("Statistiques")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        viewModel.showMeetingsSheet = true
                    } label: {
                        Image(systemName: "person.2.wave.2")
                    }
                    .accessibilityLabel("Réunions")
                    .accessibilityIdentifier("meetingsButton")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        viewModel.showSettingsSheet = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Réglages")
                }
            }
            .overlay(alignment: .top) {
                if viewModel.showCopiedBanner {
                    copiedToast
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: viewModel.showCopiedBanner)
            .animation(.snappy, value: viewModel.showKeyboardReadyBanner)
            .animation(.snappy, value: viewModel.state)
            .sheet(isPresented: $viewModel.showSettingsSheet) {
                SettingsView(viewModel: viewModel)
            }
            .sheet(isPresented: $viewModel.showHistorySheet) {
                HistoryView(viewModel: viewModel)
            }
            .sheet(isPresented: $viewModel.showStatsSheet) {
                StatsView(viewModel: viewModel)
            }
            .sheet(isPresented: $viewModel.showMeetingsSheet) {
                MeetingsView(viewModel: meetingViewModel, dictationViewModel: viewModel)
            }
            .sheet(isPresented: $viewModel.showOnboardingSheet) {
                OnboardingView(viewModel: viewModel)
            }
            .task {
                viewModel.activateBackgroundBridge()
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    viewModel.refreshSetupStatus()
                    viewModel.activateBackgroundBridge(forceRestart: viewModel.state == .idle)
                }
            }
        }
    }

    private var providerStatusBar: some View {
        HStack(spacing: 8) {
            Button {
                viewModel.showSettingsSheet = true
            } label: {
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
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.thinMaterial, in: Capsule())
            }
            .buttonStyle(.plain)

            if viewModel.isBackgroundSessionActive && viewModel.state == .idle {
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
                viewModel.showSettingsSheet = true
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(14)
        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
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
                        Text("\(formatDuration(viewModel.audioRecorder.elapsedSeconds)) / \(formatDuration(TimeInterval(viewModel.settings.maxRecordingSeconds)))")
                            .font(.footnote.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.red)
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
        .padding(.top, 4)
    }

    private var recordButton: some View {
        let isRecording = viewModel.state == .recording
        let pulseScale = isRecording ? 1.0 + CGFloat(viewModel.audioRecorder.normalizedPower) * 0.35 : 1.0

        return Button {
            viewModel.toggleRecording()
        } label: {
            ZStack {
                if isRecording {
                    Circle()
                        .fill(Color.red.opacity(0.22))
                        .frame(width: 92, height: 92)
                        .scaleEffect(pulseScale)
                        .animation(.easeOut(duration: 0.09), value: viewModel.audioRecorder.normalizedPower)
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

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let minutes = total / 60
        let remaining = total % 60
        return String(format: "%02d:%02d", minutes, remaining)
    }
}
