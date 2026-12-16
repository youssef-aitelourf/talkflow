import SwiftUI
import TalkFlowCore

struct HistoryView: View {
    @Bindable var viewModel: DictationViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            Group {
                if viewModel.history.isEmpty && viewModel.pendingAudios.isEmpty {
                    ContentUnavailableView(
                        "Aucune dictée",
                        systemImage: "waveform",
                        description: Text("Tes transcriptions, tes enregistrements en attente et tes statistiques apparaîtront ici.")
                    )
                } else {
                    List {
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
                                statsCard
                            }

                            Section {
                                Toggle("Supprimer après 7 jours", isOn: $viewModel.settings.historyAutoDeleteAfterWeek)
                            } footer: {
                                Text("Nettoie uniquement le cache local sur cet iPhone. Les dictées gardées (épingle) ne sont jamais supprimées automatiquement.")
                            }

                            Section("Dictées récentes") {
                                ForEach(viewModel.history) { record in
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
            .toolbar {
                if !viewModel.history.isEmpty {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        if let exportURL = viewModel.historyJSONExportURL() {
                            ShareLink(item: exportURL) {
                                Image(systemName: "square.and.arrow.up")
                            }
                            .accessibilityLabel("Exporter en JSON")
                        }

                        Button("Vider", role: .destructive) {
                            viewModel.clearHistory()
                        }
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Fermer") {
                        dismiss()
                    }
                }
            }
        }
    }

    private var statsCard: some View {
        let stats = viewModel.stats
        return HStack(spacing: 12) {
            statTile(value: "\(stats.totalDictations)", label: "Dictées")
            Divider()
            statTile(value: "\(stats.totalWords)", label: "Mots")
            Divider()
            statTile(value: String(format: "%.1f min", stats.estimatedSavedMinutes), label: "Gagnées")
        }
        .padding(.vertical, 6)
    }

    private func statTile(value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.headline.monospacedDigit())
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}
