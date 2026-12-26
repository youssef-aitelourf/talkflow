import AppKit
import SwiftUI
import TalkFlowCore

enum MacSidebarTab: String, CaseIterable, Identifiable {
    case home = "Accueil"
    case meetings = "Réunions"
    case history = "Historique"
    case dictionary = "Dictionnaire"
    case stats = "Stats"
    case settings = "Réglages"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .home: "waveform"
        case .meetings: "person.2.wave.2"
        case .history: "clock"
        case .dictionary: "text.book.closed"
        case .stats: "chart.bar.xaxis"
        case .settings: "gearshape"
        }
    }

    static let primaryTabs: [MacSidebarTab] = [.home, .meetings, .history, .dictionary, .stats]
    /// Order used by the ⌘1–⌘6 shortcuts.
    static let orderedTabs: [MacSidebarTab] = primaryTabs + [.settings]
}

struct MainWindowView: View {
    @Bindable var viewModel: MacDictationViewModel
    @Bindable var meetingViewModel: MacMeetingViewModel
    let updater: MacUpdater
    /// Reports the real hosting `NSWindow` (close observation, Dock policy, full screen).
    var onWindowResolved: ((NSWindow) -> Void)?
    @State private var selectedTab: MacSidebarTab = .home
    @State private var hostingWindow: NSWindow?

    var body: some View {
        NavigationSplitView {
            sidebarContent
                .navigationSplitViewColumnWidth(min: 205, ideal: 225, max: 255)
        } detail: {
            switch selectedTab {
            case .home:
                MacHomeTabView(viewModel: viewModel) {
                    selectedTab = .history
                }
            case .meetings:
                MacMeetingsTabView(viewModel: meetingViewModel, dictationViewModel: viewModel)
            case .history:
                MacHistoryTabView(viewModel: viewModel)
            case .stats:
                MacStatsTabView(viewModel: viewModel)
            case .dictionary:
                MacDictionaryTabView(viewModel: viewModel)
            case .settings:
                MacSettingsTabView(viewModel: viewModel, updater: updater)
            }
        }
        .background(
            HubWindowAccessor { window in
                hostingWindow = window
                onWindowResolved?(window)
            }
        )
        .frame(minWidth: 920, minHeight: 620)
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button {
                    hostingWindow?.close()
                } label: {
                    Label("Masquer dans la barre des menus", systemImage: "menubar.arrow.up.rectangle")
                }
                .help("Masquer dans la barre des menus (TalkFlow continue de tourner)")
            }
        }
        .onAppear {
            viewModel.activeTab = selectedTab
            viewModel.refreshPermissions()
            consumeRequestedTab()
        }
        .onChange(of: selectedTab) { _, newValue in
            viewModel.activeTab = newValue
        }
        .onChange(of: viewModel.requestedTab) { _, _ in
            consumeRequestedTab()
        }
    }

    private var sidebarSelection: Binding<MacSidebarTab?> {
        Binding(
            get: { selectedTab },
            set: { newValue in
                if let newValue { selectedTab = newValue }
            }
        )
    }

    /// Native `List(selection:)` sidebar: arrow-key navigation, system accent color and vibrancy.
    private var sidebarContent: some View {
        List(selection: sidebarSelection) {
            Section {
                ForEach(MacSidebarTab.primaryTabs) { tab in
                    Label(tab.rawValue, systemImage: tab.icon)
                        .badge(tab == .meetings ? meetingViewModel.records.count : (tab == .history ? viewModel.pendingRecoveryCount : 0))
                        .tag(tab)
                }
            }
            Section {
                Label(MacSidebarTab.settings.rawValue, systemImage: MacSidebarTab.settings.icon)
                    .tag(MacSidebarTab.settings)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) {
            sidebarHeader
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            sidebarFooterSummary
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
        }
    }

    private var sidebarHeader: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.indigo, Color.purple.opacity(0.88)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 28, height: 28)
                Image(systemName: "waveform")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text("TalkFlow")
                    .font(.system(size: 14, weight: .semibold))
                HStack(spacing: 5) {
                    Circle()
                        .fill(viewModel.isServerLoggedIn ? Color.green : Color.orange)
                        .frame(width: 6, height: 6)
                    Text(viewModel.isServerLoggedIn ? "Connecté" : "Hors ligne")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 6)
    }

    private var sidebarFooterSummary: some View {
        let totalWords = viewModel.totalWordCount
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.indigo)
                Text(viewModel.settings.activeModel)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Text("\(viewModel.history.count) dictée\(viewModel.history.count > 1 ? "s" : "") · \(totalWords) mots")
                .font(.system(size: 10.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
                )
        )
    }

    private func consumeRequestedTab() {
        guard let tab = viewModel.requestedTab else { return }
        selectedTab = tab
        viewModel.requestedTab = nil
    }
}

// MARK: - Home Tab

private struct MacHomeTabView: View {
    @Bindable var viewModel: MacDictationViewModel
    let onOpenHistory: () -> Void

    @State private var copiedRecordID: UUID?
    @State private var copyFeedbackTask: Task<Void, Never>?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                homeHeader

                if !viewModel.hasMicrophonePermission || !viewModel.hasAccessibilityPermission {
                    permissionsCard
                }

                kpiGrid

                recentDictationsCard
            }
            .frame(maxWidth: 940, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle("TalkFlow")
    }

    private var homeHeader: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(viewModel.isServerLoggedIn ? "Bonjour" : "TalkFlow")
                        .font(.system(size: 28, weight: .bold))

                    if let email = viewModel.serverUser?.email, viewModel.isServerLoggedIn {
                        Text(email)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "keyboard")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.indigo)
                        Text("\(viewModel.hotkeyPreset.pushToTalkLabel) · \(viewModel.hotkeyPreset.handsFreeLabel) Mains libres")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary.opacity(0.85))
                        Circle()
                            .fill(viewModel.isEventTapActive ? Color.green : Color.orange)
                            .frame(width: 6, height: 6)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule()
                            .fill(Color(nsColor: .controlBackgroundColor))
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                            )
                    )
                    .help(viewModel.isEventTapActive ? "Raccourci global EventTap actif" : "Mode secours actif")
                }
            }

            Spacer()

            if viewModel.isServerLoggedIn {
                Button {
                    viewModel.toggleManualRecording()
                } label: {
                    Label(
                        viewModel.state.isRecording ? "Arrêter la dictée" : "Démarrer la dictée",
                        systemImage: viewModel.state.isRecording ? "stop.fill" : "mic.fill"
                    )
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .tint(viewModel.state.isRecording ? .red : .indigo)
                .controlSize(.large)
                .disabled(viewModel.state == .transcribing || viewModel.state.isStarting)
            } else {
                Button {
                    viewModel.requestedTab = .settings
                } label: {
                    Label("Se connecter", systemImage: "person.crop.circle")
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
            }
        }
    }

    private var permissionsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Permissions macOS requises", systemImage: "lock.shield")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)

            if !viewModel.hasMicrophonePermission {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Microphone")
                            .font(.subheadline.weight(.semibold))
                        Text("Indispensable pour capter ta voix.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Autoriser") {
                        Task { await viewModel.requestMicrophonePermission() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            if !viewModel.hasAccessibilityPermission {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Accessibilité")
                            .font(.subheadline.weight(.semibold))
                        Text("Permet le raccourci global Fn et le collage automatique (⌘V) dans toutes les apps.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Ouvrir Réglages") {
                        viewModel.requestAccessibilityPermission()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.orange.opacity(0.09))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.32), lineWidth: 0.5)
                )
        )
    }

    private var kpiGrid: some View {
        let totalWords = viewModel.totalWordCount
        let lastStyleName = viewModel.history.first?.style?.displayName ?? viewModel.settings.style.displayName

        return Grid(horizontalSpacing: 14, verticalSpacing: 14) {
            GridRow {
                // 1. Dictées récentes
                VStack(alignment: .leading, spacing: 10) {
                    Label("Dictées récentes", systemImage: "waveform")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(viewModel.history.count)")
                            .font(.system(size: 28, weight: .bold).monospacedDigit())
                        Text("\(totalWords) mots")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 0)

                    HStack(spacing: 6) {
                        Text("Dernier style :")
                            .foregroundStyle(.secondary)
                        Text(lastStyleName)
                            .fontWeight(.medium)
                        if viewModel.pendingRecoveryCount > 0 {
                            Spacer()
                            Text("\(viewModel.pendingRecoveryCount) en attente")
                                .foregroundStyle(.orange)
                        }
                    }
                    .font(.caption)
                }
                .homeKPICard()

                // 2. Style actif
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Style actif", systemImage: "wand.and.stars")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(viewModel.settings.style.displayName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.indigo)
                    }

                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)],
                        spacing: 6
                    ) {
                        ForEach(DictationStyle.allCases) { style in
                            let isSelected = viewModel.settings.style == style
                            Button {
                                viewModel.settings.style = style
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: style.systemImage)
                                        .font(.system(size: 11))
                                    Text(style.displayName)
                                        .font(.caption.weight(isSelected ? .semibold : .medium))
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isSelected ? Color.indigo.opacity(0.16) : Color.primary.opacity(0.05))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .strokeBorder(isSelected ? Color.indigo.opacity(0.6) : Color.clear, lineWidth: 1)
                                        )
                                )
                                .foregroundStyle(isSelected ? Color.indigo : Color.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Text(viewModel.settings.style.subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .homeKPICard()

                // 3. Moteur IA
                VStack(alignment: .leading, spacing: 10) {
                    Label("Moteur IA", systemImage: "cpu")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    Text(viewModel.settings.activeModel)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(2)
                        .truncationMode(.middle)

                    Spacer(minLength: 0)

                    HStack(spacing: 6) {
                        Circle()
                            .fill(viewModel.isServerLoggedIn ? Color.green : Color.orange)
                            .frame(width: 6, height: 6)
                        Text(viewModel.settings.provider.displayName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .homeKPICard()
            }
        }
    }

    private var recentDictationsCard: some View {
        let recent = Array(viewModel.history.prefix(5))

        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("DERNIÈRES DICTÉES")
                    .font(.caption.weight(.semibold))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
                Spacer()
                if !viewModel.history.isEmpty {
                    Button {
                        onOpenHistory()
                    } label: {
                        HStack(spacing: 3) {
                            Text("Voir tout")
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.indigo)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)

            if recent.isEmpty && viewModel.currentText.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "waveform")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Aucune dictée récente")
                            .font(.subheadline.weight(.medium))
                        Text("Maintiens \(viewModel.hotkeyPreset.pushToTalkLabel) n'importe où sur ton Mac pour commencer.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            } else if recent.isEmpty {
                recentDictationRow(
                    id: UUID(),
                    date: Date(),
                    text: viewModel.currentText,
                    style: viewModel.settings.style
                )
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(recent.enumerated()), id: \.element.id) { index, record in
                        recentDictationRow(
                            id: record.id,
                            date: record.createdAt,
                            text: record.text,
                            style: record.style
                        )

                        if index < recent.count - 1 {
                            Rectangle()
                                .fill(Color.primary.opacity(0.06))
                                .frame(height: 0.5)
                                .padding(.leading, 76)
                        }
                    }
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )
        )
    }

    private func recentDictationRow(id: UUID, date: Date, text: String, style: DictationStyle?) -> some View {
        let isCopied = copiedRecordID == id
        return HStack(alignment: .top, spacing: 14) {
            Text(date, format: .dateTime.hour().minute())
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 46, alignment: .leading)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 6) {
                Text(text)
                    .font(.body)
                    .lineLimit(2)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let style {
                    Text(style.displayName)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                        .foregroundStyle(.secondary)
                }
            }

            Button {
                viewModel.copyToClipboard(text)
                copiedRecordID = id
                copyFeedbackTask?.cancel()
                copyFeedbackTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.5))
                    if copiedRecordID == id {
                        copiedRecordID = nil
                    }
                }
            } label: {
                Label(
                    isCopied ? "Copié" : "Copier",
                    systemImage: isCopied ? "checkmark" : "doc.on.doc"
                )
                .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

private extension View {
    func homeKPICard() -> some View {
        self
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
            )
    }
}

// MARK: - History Tab

private struct MacHistoryTabView: View {
    @Bindable var viewModel: MacDictationViewModel
    @State private var query = ""
    @State private var showClearConfirmation = false

    private var filtered: [TranscriptionRecord] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return viewModel.history }
        return viewModel.history.filter { $0.text.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button {
                    Task { await viewModel.refreshServerHistory(force: true) }
                } label: {
                    Label("Actualiser", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .disabled(!viewModel.isServerLoggedIn || viewModel.isLoadingHistory)
                if !viewModel.history.isEmpty {
                    Button {
                        viewModel.exportHistoryJSON()
                    } label: {
                        Label("Exporter JSON", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)

                    Button("Tout effacer", role: .destructive) {
                        showClearConfirmation = true
                    }
                    .confirmationDialog(
                        "Vider l'historique ?",
                        isPresented: $showClearConfirmation
                    ) {
                        Button("Vider", role: .destructive) {
                            viewModel.clearHistory()
                        }
                        Button("Annuler", role: .cancel) {}
                    } message: {
                        Text("Toutes les dictées seront aussi supprimées sur le serveur TalkFlow (tous tes appareils). Les dictées gardées restent sur ce Mac.")
                    }
                }
            }
            .padding(16)

            Divider()

            if filtered.isEmpty && viewModel.failedPendingAudios.isEmpty && viewModel.serverAudioBackups.isEmpty {
                ContentUnavailableView(
                    "Aucune dictée",
                    systemImage: "waveform",
                    description: Text("Maintiens Fn (🌐) n'importe où sur ton Mac pour commencer.")
                )
            } else {
                List {
                    if !viewModel.failedPendingAudios.isEmpty || !viewModel.serverAudioBackups.isEmpty {
                        Section("Audios à récupérer (\(viewModel.pendingRecoveryCount))") {
                            ForEach(viewModel.failedPendingAudios) { pending in
                                MacRecoveryLocalRow(viewModel: viewModel, pending: pending)
                            }
                            ForEach(viewModel.serverAudioBackups) { backup in
                                MacRecoveryBackupRow(viewModel: viewModel, backup: backup)
                            }
                        }
                    }

                    Section("Transcriptions (\(filtered.count))") {
                        ForEach(filtered) { record in
                            MacHistoryRecordRow(viewModel: viewModel, record: record)
                        }
                    }
                }
            }
        }
        .navigationTitle("Historique")
        .searchable(text: $query, prompt: "Rechercher dans l'historique")
        .task {
            await viewModel.refreshServerHistory()
            if viewModel.isServerLoggedIn && viewModel.availableServerModels.isEmpty {
                _ = try? await viewModel.fetchServerModelCatalog()
            }
        }
        .onDisappear {
            viewModel.stopAudioPlayback()
        }
    }
}

private struct MacAudioPlayButton: View {
    let isPlaying: Bool
    let isLoading: Bool
    let compact: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if isLoading {
                ProgressView()
                    .controlSize(.small)
            } else {
                Label(isPlaying ? "Pause" : "Écouter", systemImage: isPlaying ? "pause.fill" : "play.fill")
                    .font(.caption.weight(.medium))
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help(isPlaying ? "Mettre en pause" : "Écouter l'audio")
    }
}

private struct MacModelActionButton: View {
    let title: String
    let systemImage: String
    let currentModelID: String
    let models: [ServerModel]
    let isBusy: Bool
    let isProminent: Bool
    let isDisabled: Bool
    let action: (String?) -> Void

    var body: some View {
        if isBusy {
            ProgressView()
                .controlSize(.small)
        } else if models.count <= 1 {
            if isProminent {
                Button {
                    action(models.first?.id)
                } label: {
                    Label(title, systemImage: systemImage)
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isDisabled)
            } else {
                Button {
                    action(models.first?.id)
                } label: {
                    Label(title, systemImage: systemImage)
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isDisabled)
            }
        } else {
            Menu {
                ForEach(models) { model in
                    Button {
                        action(model.id)
                    } label: {
                        if model.id == currentModelID {
                            Label("\(model.label) (actuel)", systemImage: "checkmark")
                        } else {
                            Text(model.label)
                        }
                    }
                }
            } label: {
                Label(title, systemImage: systemImage)
                    .font(.caption.weight(.medium))
            } primaryAction: {
                action(nil)
            }
            .menuStyle(.button)
            .controlSize(.small)
            .disabled(isDisabled)
        }
    }
}

private struct MacRecoveryLocalRow: View {
    @Bindable var viewModel: MacDictationViewModel
    let pending: PendingAudioRecord

    private var playbackKey: String {
        MacDictationViewModel.localPlaybackKey(pending.id)
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("Audio local · \(Int(round(pending.durationSeconds)))s · \(pending.style.displayName)")
                        .font(.subheadline.weight(.semibold))
                    Text("·")
                        .foregroundStyle(.secondary)
                    Text(pending.createdAt, style: .relative)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(pending.lastError.isEmpty ? "Transcription échouée" : pending.lastError)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            MacAudioPlayButton(
                isPlaying: viewModel.playingAudioKey == playbackKey,
                isLoading: viewModel.loadingAudioKey == playbackKey,
                compact: false
            ) {
                viewModel.togglePlayback(forLocal: pending)
            }
            MacModelActionButton(
                title: "Réessayer",
                systemImage: "arrow.clockwise",
                currentModelID: viewModel.settings.activeModel,
                models: viewModel.availableServerModels,
                isBusy: viewModel.retryingPendingID == pending.id,
                isProminent: true,
                isDisabled: viewModel.retryingPendingID != nil || !viewModel.isServerLoggedIn
            ) { modelID in
                Task { await viewModel.retryPendingAudio(pending, model: modelID) }
            }
            Button(role: .destructive) {
                viewModel.deletePendingAudio(id: pending.id)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Supprimer l'audio local")
        }
        .padding(.vertical, 4)
    }
}

private struct MacRecoveryBackupRow: View {
    @Bindable var viewModel: MacDictationViewModel
    let backup: ServerAudioBackup

    private var playbackKey: String {
        MacDictationViewModel.serverBackupPlaybackKey(backup.id)
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "icloud.and.arrow.down")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("Sauvegarde serveur · \(Int(round(backup.durationSeconds)))s · \(backup.parsedStyle.displayName)")
                        .font(.subheadline.weight(.semibold))
                    if !backup.device.isEmpty {
                        Text("· \(backup.device)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text("·")
                        .foregroundStyle(.secondary)
                    Text(backup.parsedCreatedAt, style: .relative)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(backup.lastError.isEmpty ? "En attente de récupération sur le serveur" : backup.lastError)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            MacAudioPlayButton(
                isPlaying: viewModel.playingAudioKey == playbackKey,
                isLoading: viewModel.loadingAudioKey == playbackKey,
                compact: false
            ) {
                viewModel.togglePlayback(forServerBackup: backup)
            }
            .disabled(!viewModel.isServerLoggedIn)
            MacModelActionButton(
                title: "Réessayer",
                systemImage: "arrow.clockwise",
                currentModelID: viewModel.settings.activeModel,
                models: viewModel.availableServerModels,
                isBusy: viewModel.retryingServerBackupID == backup.id,
                isProminent: true,
                isDisabled: viewModel.retryingServerBackupID != nil || !viewModel.isServerLoggedIn
            ) { modelID in
                Task { await viewModel.retryServerAudioBackup(backup, model: modelID) }
            }
            if viewModel.deletingServerBackupID == backup.id {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button(role: .destructive) {
                    Task { await viewModel.deleteServerAudioBackup(backup) }
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .disabled(viewModel.deletingServerBackupID != nil || !viewModel.isServerLoggedIn)
                .help("Supprimer la sauvegarde serveur")
            }
        }
        .padding(.vertical, 4)
    }
}

private struct MacHistoryRecordRow: View {
    @Bindable var viewModel: MacDictationViewModel
    let record: TranscriptionRecord

    private var playbackKey: String {
        MacDictationViewModel.historyPlaybackKey(record.id)
    }

    private var hasAudio: Bool {
        record.hasAudio || viewModel.localAudioRecord(for: record) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(record.text)
                .font(.body)
                .textSelection(.enabled)
            HStack(spacing: 8) {
                Text(record.createdAt, style: .relative)
                Text("·")
                Text("\(record.wordCount) mots")
                if let style = record.style {
                    Text("·")
                    Text(style.displayName)
                }
                Text("·")
                Text(record.model)
                Spacer()
                if hasAudio {
                    MacAudioPlayButton(
                        isPlaying: viewModel.playingAudioKey == playbackKey,
                        isLoading: viewModel.loadingAudioKey == playbackKey,
                        compact: true
                    ) {
                        viewModel.togglePlayback(forHistory: record)
                    }
                    MacModelActionButton(
                        title: "Retranscrire",
                        systemImage: "arrow.triangle.2.circlepath",
                        currentModelID: record.model,
                        models: viewModel.availableServerModels,
                        isBusy: viewModel.retranscribingHistoryID == record.id,
                        isProminent: false,
                        isDisabled: viewModel.retranscribingHistoryID != nil || !viewModel.isServerLoggedIn
                    ) { modelID in
                        Task { await viewModel.retranscribeHistoryRecord(record, model: modelID) }
                    }
                }
                Button {
                    viewModel.copyToClipboard(record.text)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help("Copier")
                Button(role: .destructive) {
                    viewModel.deleteHistoryRecord(id: record.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Supprimer")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
    }
}

// MARK: - Dictionary & Snippets Tab

private struct MacDictionaryTabView: View {
    @Bindable var viewModel: MacDictationViewModel
    @State private var newWord = ""
    @State private var newTrigger = ""
    @State private var newExpansion = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                // Personal Dictionary
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Dictionnaire personnel")
                            .font(.headline)
                        Spacer()
                        Button {
                            viewModel.importMacOSLocalDictionary()
                        } label: {
                            Label("Importer mon dictionnaire macOS", systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(.bordered)
                    }

                    if let banner = viewModel.dictionaryImportBanner {
                        Text(banner)
                            .font(.caption)
                            .foregroundStyle(.indigo)
                    }

                    HStack {
                        TextField("Ajouter un mot, nom propre ou terme technique (ex. Nessus, SideStore)…", text: $newWord)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                viewModel.addDictionaryWord(newWord)
                                newWord = ""
                            }
                        Button("Ajouter") {
                            viewModel.addDictionaryWord(newWord)
                            newWord = ""
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(newWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if viewModel.settings.customDictionary.isEmpty {
                        Text("Aucun mot personnalisé pour l'instant.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], alignment: .leading, spacing: 8) {
                            ForEach(viewModel.settings.customDictionary, id: \.self) { word in
                                HStack(spacing: 6) {
                                    Text(word)
                                        .font(.subheadline)
                                        .lineLimit(1)
                                    Button {
                                        viewModel.removeDictionaryWord(word)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(.quaternary))
                            }
                        }
                    }
                }
                .padding(16)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.quaternary.opacity(0.35)))

                // Voice Snippets
                VStack(alignment: .leading, spacing: 10) {
                    Text("Snippets vocaux")
                        .font(.headline)
                    Text("Dis le mot déclencheur pour insérer automatiquement l'expansion complète.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack {
                        TextField("Déclencheur (ex. mon mail)", text: $newTrigger)
                            .textFieldStyle(.roundedBorder)
                        TextField("Texte inséré", text: $newExpansion)
                            .textFieldStyle(.roundedBorder)
                        Button("Ajouter") {
                            viewModel.addSnippet(trigger: newTrigger, expansion: newExpansion)
                            newTrigger = ""
                            newExpansion = ""
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(newTrigger.isEmpty || newExpansion.isEmpty)
                    }

                    ForEach(viewModel.settings.snippets) { snippet in
                        HStack {
                            Text(snippet.trigger)
                                .font(.subheadline.bold())
                            Image(systemName: "arrow.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(snippet.expansion)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button(role: .destructive) {
                                viewModel.deleteSnippet(id: snippet.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.vertical, 4)
                    }
                }
                .padding(16)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.quaternary.opacity(0.35)))
            }
            .padding(24)
        }
        .navigationTitle("Dictionnaire & Snippets")
    }
}

// MARK: - Settings Tab

private struct MacSettingsTabView: View {
    @Bindable var viewModel: MacDictationViewModel
    let updater: MacUpdater
    @State private var launchAtLogin = false
    @State private var serverURLDraft = TranscriptionSettings.defaultTalkflowServerBaseURL
    @State private var serverEmail = ""
    @State private var serverPassword = ""
    @State private var serverBusy = false
    @State private var serverFeedback: String?
    @State private var showChangePassword = false
    @State private var showAdminAccounts = false

    var body: some View {
        Form {
            accountSection

            Section("Raccourcis clavier (Wispr Flow)") {
                Picker("Raccourci principal", selection: $viewModel.hotkeyPreset) {
                    ForEach(MacHotkeyPreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }

                Toggle("Arrêt automatique après 5 s de silence (mode Mains libres)", isOn: $viewModel.autoStopOnSilenceInHandsFree)

                Stepper(
                    value: $viewModel.settings.maxRecordingSeconds,
                    in: 60...1500,
                    step: 60
                ) {
                    Text("Durée max d'enregistrement : \(viewModel.settings.maxRecordingSeconds / 60) min")
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Astuce touche Fn (🌐) sur macOS")
                        .font(.caption.weight(.semibold))
                    Text("Si appuyer sur Fn ouvre les Emojis ou la dictée Apple, règle « Appuyer sur 🌐 pour → Ne rien faire » dans Réglages Système → Clavier.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Ouvrir Réglages Clavier") {
                        viewModel.openKeyboardSettings()
                    }
                    .controlSize(.small)
                }
                .padding(.vertical, 4)
            }

            if viewModel.isServerLoggedIn {
                Section("Modèle audio") {
                    MacServerCatalogModelPicker(viewModel: viewModel)
                }
            }

            Section("Instructions personnalisées") {
                TextField(
                    "Consignes supplémentaires (optionnel)",
                    text: $viewModel.settings.customInstructions,
                    axis: .vertical
                )
                .lineLimit(2...4)
            }

            updatesSection

            Section("Système & Permissions") {
                Toggle("Ouvrir TalkFlow au démarrage du Mac", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, newValue in
                        guard newValue != viewModel.launchAtLoginEnabled else { return }
                        let actual = viewModel.setLaunchAtLogin(newValue)
                        if launchAtLogin != actual {
                            launchAtLogin = actual
                        }
                    }

                HStack {
                    Label(
                        viewModel.hasMicrophonePermission ? "Micro autorisé" : "Micro non autorisé",
                        systemImage: viewModel.hasMicrophonePermission ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(viewModel.hasMicrophonePermission ? .green : .orange)
                    Spacer()
                    Button("Réglages Micro") {
                        viewModel.openMicrophoneSettings()
                    }
                }

                HStack {
                    Label(
                        viewModel.hasAccessibilityPermission ? "Accessibilité autorisée" : "Accessibilité requise",
                        systemImage: viewModel.hasAccessibilityPermission ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(viewModel.hasAccessibilityPermission ? .green : .orange)
                    Spacer()
                    Button("Réglages Accessibilité") {
                        viewModel.requestAccessibilityPermission()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showChangePassword) {
            MacChangePasswordView(viewModel: viewModel)
        }
        .sheet(isPresented: $showAdminAccounts) {
            MacServerAccountsView(viewModel: viewModel)
        }
        .navigationTitle("Réglages")
        .onAppear {
            launchAtLogin = viewModel.launchAtLoginEnabled
            serverURLDraft = viewModel.settings.resolvedTalkflowServerBaseURL
            viewModel.refreshPermissions()
        }
        .task {
            if viewModel.isServerLoggedIn {
                await viewModel.refreshServerAccount()
            }
        }
    }

    private var updatesSection: some View {
        Section("Mises à jour") {
            LabeledContent("Version actuelle", value: updater.currentVersion)
            if updater.isSupported {
                LabeledContent("État") {
                    Text(updater.statusDescription)
                        .foregroundStyle(updateStatusIsError ? Color.orange : Color.secondary)
                        .multilineTextAlignment(.trailing)
                }
                if let manifest = updater.availableManifest {
                    Button("Mettre à jour vers \(manifest.version)…") {
                        Task { await updater.installUpdate() }
                    }
                } else {
                    Button("Rechercher une mise à jour") {
                        Task { await updater.check(userInitiated: true) }
                    }
                    .disabled(updater.isBusy)
                }
            } else {
                Text("Les mises à jour automatiques ne sont disponibles que dans l'app installée.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var updateStatusIsError: Bool {
        if case .failed = updater.state { return true }
        return false
    }

    private var accountSection: some View {
        Section("Compte TalkFlow") {
            if viewModel.isServerLoggedIn {
                if let user = viewModel.serverUser {
                    LabeledContent("Connecté") {
                        Text(user.email)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
                HStack {
                    Button("Changer le mot de passe") {
                        showChangePassword = true
                    }
                    if viewModel.serverUser?.isAdmin == true {
                        Button("Comptes (admin)") {
                            showAdminAccounts = true
                        }
                    }
                    Spacer()
                    Button("Déconnexion", role: .destructive) {
                        Task {
                            serverBusy = true
                            defer { serverBusy = false }
                            await viewModel.logoutFromServer()
                        }
                    }
                    .disabled(serverBusy)
                }
            } else {
                Text("Connecte-toi avec ton compte TalkFlow pour dicter et synchroniser l'historique.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Email", text: $serverEmail)
                SecureField("Mot de passe", text: $serverPassword)
                    .onSubmit { Task { await macLogin() } }
                Button("Se connecter") {
                    Task { await macLogin() }
                }
                .disabled(serverBusy || serverEmail.isEmpty || serverPassword.isEmpty)
            }

            DisclosureGroup("Serveur") {
                TextField("URL du serveur", text: $serverURLDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { commitServerURL() }
                HStack {
                    Button("Tester la connexion") {
                        commitServerURL()
                        Task { await viewModel.testConnection() }
                    }
                    .disabled(!viewModel.isServerLoggedIn || viewModel.connectionTestState == .testing)

                    switch viewModel.connectionTestState {
                    case .idle:
                        EmptyView()
                    case .testing:
                        ProgressView().controlSize(.small)
                    case .success:
                        Label("Connecté", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    case .failure(let message):
                        Label(message, systemImage: "xmark.circle.fill")
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    }
                }
            }

            if let serverFeedback {
                Text(serverFeedback)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func commitServerURL() {
        let trimmed = serverURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        viewModel.settings.talkflowServerBaseURL = trimmed.isEmpty
            ? TranscriptionSettings.defaultTalkflowServerBaseURL
            : trimmed
    }

    private func macLogin() async {
        serverBusy = true
        serverFeedback = nil
        defer { serverBusy = false }
        do {
            commitServerURL()
            try await viewModel.loginToServer(email: serverEmail, password: serverPassword)
            serverPassword = ""
            serverFeedback = "Connecté."
            await viewModel.testConnection()
        } catch {
            serverFeedback = error.localizedDescription
        }
    }
}
