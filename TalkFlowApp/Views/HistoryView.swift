import SwiftUI
import TalkFlowCore

struct HistoryView: View {
    @Bindable var viewModel: DictationViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if viewModel.history.isEmpty {
                    ContentUnavailableView(
                        "Aucune dictée",
                        systemImage: "waveform",
                        description: Text("Tes 50 dernières transcriptions et tes statistiques apparaîtront ici.")
                    )
                } else {
                    List {
                        Section {
                            statsCard
                        }

                        Section("Dictées récentes") {
                            ForEach(viewModel.history) { record in
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(record.text)
                                        .font(.body)
                                        .lineLimit(4)

                                    HStack {
                                        Text(record.createdAt, style: .relative)
                                        Text("•")
                                        Text("\(Int(round(record.durationSeconds)))s")
                                        Text("•")
                                        Text(record.provider.shortName)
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
            .navigationTitle("Historique")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !viewModel.history.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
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
