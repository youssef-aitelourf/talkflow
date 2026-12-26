import CoreTransferable
import SwiftUI
import TalkFlowCore
import UniformTypeIdentifiers

/// JSON export of the history. The file is only serialised when the user actually shares it
/// (`FileRepresentation`), never while rendering the view.
struct HistoryExportDocument: Transferable {
    let records: [TranscriptionRecord]

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { document in
            let data = try TranscriptionHistoryExporter.exportJSONData(records: document.records)
            let dateStr = ISO8601DateFormatter.string(
                from: Date(),
                timeZone: .current,
                formatOptions: [.withFullDate]
            )
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("TalkFlowHistoryExports", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("talkflow-historique-\(dateStr).json")
            try data.write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}

struct HistoryView: View {
    @Bindable var viewModel: DictationViewModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showClearConfirmation = false
    @State private var searchText = ""

    /// Instant local filter over text, style and model.
    private var filteredHistory: [TranscriptionRecord] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return viewModel.history }
        return viewModel.history.filter { record in
            record.text.localizedCaseInsensitiveContains(query)
                || (record.style?.displayName.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Saved local recordings (7-day vault) not already attached to a visible history row.
    private var unattachedSavedLocalAudios: [PendingAudioRecord] {
        let attachedIDs = Set(viewModel.history.compactMap { viewModel.localAudioRecord(for: $0)?.id })
        return viewModel.savedLocalAudios.filter { !attachedIDs.contains($0.id) }
    }

    private var recoveryCount: Int {
        viewModel.failedPendingAudios.count + viewModel.serverAudioBackups.count
    }

    private var hasAnyContent: Bool {
        !viewModel.history.isEmpty
            || !viewModel.pendingAudios.isEmpty
            || !viewModel.serverAudioBackups.isEmpty
    }

    var body: some View {
        NavigationStack {
            Group {
                if !hasAnyContent {
                    // ScrollView so pull-to-refresh also works on the empty / error state.
                    ScrollView {
                        ContentUnavailableView {
                            Label(
                                viewModel.historyErrorMessage == nil ? "Aucune dictée" : "Historique indisponible",
                                systemImage: viewModel.historyErrorMessage == nil ? "waveform" : "wifi.slash"
                            )
                        } description: {
                            Text(viewModel.historyErrorMessage ?? "Tes transcriptions et tes enregistrements en attente apparaîtront ici.")
                        } actions: {
                            if viewModel.isServerLoggedIn {
                                Button("Réessayer") {
                                    Task { await viewModel.refreshAllHistory() }
                                }
                                .buttonStyle(.bordered)
                                .disabled(viewModel.isRefreshingHistory)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                    }
                } else {
                    List {
                        if let message = viewModel.historyErrorMessage {
                            Section {
                                HStack {
                                    Label(message, systemImage: "exclamationmark.triangle.fill")
                                        .font(.footnote)
                                        .foregroundStyle(.orange)
                                    Spacer(minLength: 8)
                                    Button("Réessayer") {
                                        Task { await viewModel.refreshAllHistory() }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                    .disabled(viewModel.isRefreshingHistory)
                                }
                            }
                        }

                        if recoveryCount > 0 {
                            Section("Audios à récupérer (\(recoveryCount))") {
                                ForEach(viewModel.failedPendingAudios) { pending in
                                    localRecoveryRow(pending)
                                        .swipeActions(edge: .trailing) {
                                            Button(role: .destructive) {
                                                viewModel.deletePendingAudio(id: pending.id)
                                            } label: {
                                                Label("Supprimer", systemImage: "trash")
                                            }
                                        }
                                }

                                ForEach(viewModel.serverAudioBackups) { backup in
                                    serverBackupRow(backup)
                                        .swipeActions(edge: .trailing) {
                                            Button(role: .destructive) {
                                                Task { await viewModel.deleteServerAudioBackup(backup) }
                                            } label: {
                                                Label("Supprimer", systemImage: "trash")
                                            }
                                        }
                                }
                            }
                        }

                        if !viewModel.history.isEmpty {
                            Section {
                                Toggle("Supprimer après 7 jours", isOn: $viewModel.settings.historyAutoDeleteAfterWeek)
                            } footer: {
                                Text("Nettoie uniquement le cache local sur cet iPhone. Les dictées gardées (épingle) ne sont jamais supprimées automatiquement.")
                            }

                            Section("Dictées récentes") {
                                if isSearching && filteredHistory.isEmpty {
                                    ContentUnavailableView.search(text: searchText)
                                        .listRowBackground(Color.clear)
                                }
                                ForEach(filteredHistory) { record in
                                    historyRow(record)
                                }
                            }
                        }

                        if !unattachedSavedLocalAudios.isEmpty {
                            Section {
                                ForEach(unattachedSavedLocalAudios) { pending in
                                    savedLocalAudioRow(pending)
                                        .swipeActions(edge: .trailing) {
                                            Button(role: .destructive) {
                                                viewModel.deletePendingAudio(id: pending.id)
                                            } label: {
                                                Label("Supprimer", systemImage: "trash")
                                            }
                                        }
                                }
                            } header: {
                                Text("Audios sauvegardés (7 j)")
                            } footer: {
                                Text("Enregistrements locaux conservés temporairement (ex. dictées clavier hors ligne ou avant synchro).")
                            }
                        }
                    }
                }
            }
            .navigationTitle("Historique")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "Rechercher dans les dictées")
            .refreshable {
                await viewModel.refreshAllHistory()
            }
            .onAppear {
                viewModel.syncKeyboardHistory()
                if viewModel.isServerLoggedIn && viewModel.availableServerModels.isEmpty {
                    Task { _ = try? await viewModel.fetchServerModelCatalog() }
                }
            }
            .onDisappear {
                viewModel.stopAudioPlayback()
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    viewModel.syncKeyboardHistory()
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
            .confirmationDialog("Vider l'historique ?", isPresented: $showClearConfirmation, titleVisibility: .visible) {
                Button("Vider", role: .destructive) {
                    viewModel.clearHistory()
                }
                Button("Annuler", role: .cancel) {}
            } message: {
                Text("Toutes tes dictées seront aussi supprimées sur le serveur TalkFlow, pour tous tes appareils. Les dictées gardées (épingle) restent sur cet iPhone.")
            }
            .toolbar {
                if !viewModel.history.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        ShareLink(
                            item: HistoryExportDocument(records: viewModel.history),
                            preview: SharePreview("Historique TalkFlow (JSON)")
                        ) {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .accessibilityLabel("Exporter en JSON")
                    }

                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Vider", role: .destructive) {
                            showClearConfirmation = true
                        }
                    }
                }
            }
        }
    }

    // MARK: - Rows

    @ViewBuilder
    private func localRecoveryRow(_ pending: PendingAudioRecord) -> some View {
        let playbackKey = pending.id.uuidString
        let isBusy = viewModel.retryingPendingID == pending.id

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(pending.sourceWasKeyboard ? "Clavier" : "App")
                            .fontWeight(.semibold)
                        Text("·")
                        Text("\(Int(round(pending.durationSeconds)))s")
                        Text("·")
                        Text(pending.style.displayName)
                    }
                    .font(.subheadline)

                    Text(pending.createdAt, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                playbackButton(key: playbackKey) {
                    viewModel.togglePlayback(forLocal: pending)
                }

                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button("Réessayer") {
                        Task { await viewModel.retryPendingAudio(pending) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)

                    if viewModel.availableServerModels.count > 1 {
                        modelRetryMenu(title: "Réessayer avec un autre modèle") { modelID in
                            Task { await viewModel.retryPendingAudio(pending, model: modelID) }
                        }
                    }
                }
            }

            if !pending.lastError.isEmpty {
                Text(pending.lastError)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func serverBackupRow(_ backup: ServerAudioBackup) -> some View {
        let playbackKey = backup.id
        let isBusy = viewModel.retryingServerBackupID == backup.id
        let sourceLabel = backup.device.lowercased() == "keyboard" ? "Serveur · Clavier" : "Serveur"

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "icloud.and.arrow.down.fill")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(sourceLabel)
                            .fontWeight(.semibold)
                        Text("·")
                        Text("\(Int(round(backup.durationSeconds)))s")
                        Text("·")
                        Text(backup.parsedStyle.displayName)
                    }
                    .font(.subheadline)

                    Text(backup.parsedCreatedAt, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                playbackButton(key: playbackKey) {
                    viewModel.togglePlayback(forServerBackup: backup)
                }

                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button("Réessayer") {
                        Task { await viewModel.retryServerAudioBackup(backup) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)

                    if viewModel.availableServerModels.count > 1 {
                        modelRetryMenu(title: "Réessayer avec un autre modèle") { modelID in
                            Task { await viewModel.retryServerAudioBackup(backup, model: modelID) }
                        }
                    }
                }
            }

            if !backup.lastError.isEmpty {
                Text(backup.lastError)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func historyRow(_ record: TranscriptionRecord) -> some View {
        let canAccessAudio = record.hasAudio || viewModel.localAudioRecord(for: record) != nil
        let isRetranscribing = viewModel.retranscribingRecordID == record.id

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                Text(record.text)
                    .font(.body)
                    .lineLimit(4)
                Spacer(minLength: 8)
                Button {
                    viewModel.toggleKeepHistoryRecord(record)
                } label: {
                    Image(systemName: record.isKept ? "pin.fill" : "pin")
                        .foregroundStyle(record.isKept ? Color.orange : Color.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(record.isKept ? "Ne plus garder" : "Garder")
            }

            HStack(spacing: 6) {
                Text(record.createdAt, style: .relative)
                Text("•")
                Text("\(Int(round(record.durationSeconds)))s")
                if let style = record.style {
                    Text("•")
                    Text(style.displayName)
                }
                Spacer(minLength: 4)

                if canAccessAudio {
                    playbackButton(key: record.id.uuidString) {
                        viewModel.togglePlayback(forHistory: record)
                    }

                    if isRetranscribing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        retranscribeMenu(
                            activeAction: {
                                Task { await viewModel.retranscribeHistoryRecord(record) }
                            },
                            modelAction: { modelID in
                                Task { await viewModel.retranscribeHistoryRecord(record, model: modelID) }
                            }
                        )
                    }
                }

                Button {
                    viewModel.copyText(record.text)
                } label: {
                    Label("Copier", systemImage: "doc.on.doc")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            viewModel.selectHistoryRecord(record)
        }
        .swipeActions(edge: .leading) {
            Button {
                viewModel.toggleKeepHistoryRecord(record)
            } label: {
                Label(record.isKept ? "Ne plus garder" : "Garder", systemImage: record.isKept ? "pin.slash" : "pin")
            }
            .tint(.orange)
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                viewModel.deleteHistoryRecord(id: record.id)
            } label: {
                Label("Supprimer", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func savedLocalAudioRow(_ pending: PendingAudioRecord) -> some View {
        let isBusy = viewModel.retryingPendingID == pending.id

        VStack(alignment: .leading, spacing: 6) {
            if let text = pending.transcriptionText, !text.isEmpty {
                Text(text)
                    .font(.subheadline)
                    .lineLimit(2)
            }

            HStack(spacing: 6) {
                Text(pending.sourceWasKeyboard ? "Clavier" : "App")
                    .fontWeight(.medium)
                Text("•")
                Text(pending.createdAt, style: .relative)
                Text("•")
                Text("\(Int(round(pending.durationSeconds)))s")
                Text("•")
                Text(pending.style.displayName)
                Spacer(minLength: 4)

                playbackButton(key: pending.id.uuidString) {
                    viewModel.togglePlayback(forLocal: pending)
                }

                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    retranscribeMenu(
                        activeAction: {
                            Task { await viewModel.retryPendingAudio(pending) }
                        },
                        modelAction: { modelID in
                            Task { await viewModel.retryPendingAudio(pending, model: modelID) }
                        }
                    )
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    // MARK: - Reusable Controls

    @ViewBuilder
    private func playbackButton(key: String, action: @escaping () -> Void) -> some View {
        let isLoading = viewModel.loadingAudioKey == key
        let isPlaying = viewModel.playingAudioKey == key

        Button(action: action) {
            if isLoading {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.caption.weight(.semibold))
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
        .disabled(isLoading)
        .accessibilityLabel(isPlaying ? "Mettre en pause l'audio" : "Écouter l'audio")
    }

    @ViewBuilder
    private func modelRetryMenu(title: String, onSelect: @escaping (String) -> Void) -> some View {
        Menu {
            Section(title) {
                ForEach(viewModel.availableServerModels) { model in
                    Button {
                        onSelect(model.id)
                    } label: {
                        Text(model.label)
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.caption.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
        .accessibilityLabel(title)
    }

    @ViewBuilder
    private func retranscribeMenu(
        activeAction: @escaping () -> Void,
        modelAction: @escaping (String) -> Void
    ) -> some View {
        if viewModel.availableServerModels.count <= 1 {
            Button(action: activeAction) {
                Image(systemName: "arrow.clockwise")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .accessibilityLabel("Retranscrire")
        } else {
            Menu {
                Button {
                    activeAction()
                } label: {
                    Label("Retranscrire (\(viewModel.activeModelDisplay))", systemImage: "arrow.clockwise")
                }

                Section("Choisir un modèle") {
                    ForEach(viewModel.availableServerModels) { model in
                        Button {
                            modelAction(model.id)
                        } label: {
                            if model.id == viewModel.settings.activeModel {
                                Label(model.label, systemImage: "checkmark")
                            } else {
                                Text(model.label)
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .accessibilityLabel("Retranscrire")
        }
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
