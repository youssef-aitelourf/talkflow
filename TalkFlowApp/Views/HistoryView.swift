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
                        description: Text("Tes 50 dernières transcriptions apparaîtront ici.")
                    )
                } else {
                    List {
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
}
