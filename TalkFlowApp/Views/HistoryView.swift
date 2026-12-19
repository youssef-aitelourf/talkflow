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

    var body: some View {
        NavigationStack {
            Group {
                if viewModel.history.isEmpty && viewModel.pendingAudios.isEmpty {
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

                        if !viewModel.pendingAudios.isEmpty {
                            Section("Enregistrements en attente (\(viewModel.pendingAudios.count))") {
                                ForEach(viewModel.pendingAudios) { pending in
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack {
                                            Image(systemName: "exclamationmark.triangle.fill")
                                                .foregroundStyle(.orange)
                                            Text("Audio · \(Int(round(pending.durationSeconds)))s · \(pending.style.displayName)")
                                                .font(.subheadline.weight(.semibold))
                                            Spacer()
                                            if viewModel.retryingPendingID == pending.id {
                                                ProgressView()
                                                    .controlSize(.small)
                                            } else {
                                                Button("Réessayer") {
                                                    Task { await viewModel.retryPendingAudio(pending) }
                                                }
                                                .buttonStyle(.borderedProminent)
                                                .controlSize(.mini)
                                            }
                                        }
                                        Text(pending.lastError)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                    .padding(.vertical, 2)
                                    .swipeActions(edge: .trailing) {
                                        Button(role: .destructive) {
                                            viewModel.deletePendingAudio(id: pending.id)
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

                                        HStack {
                                            Text(record.createdAt, style: .relative)
                                            Text("•")
                                            Text("\(Int(round(record.durationSeconds)))s")
                                            if let style = record.style {
                                                Text("•")
                                                Text(style.displayName)
                                            }
                                            Spacer()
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
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    viewModel.syncKeyboardHistory()
                }
            }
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
}
