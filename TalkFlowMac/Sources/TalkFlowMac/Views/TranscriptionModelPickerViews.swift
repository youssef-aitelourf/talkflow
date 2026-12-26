import SwiftUI
import TalkFlowCore

struct MacServerCatalogModelPicker: View {
    @Bindable var viewModel: MacDictationViewModel

    @State private var models: [ServerModel] = []
    @State private var selectedModelID: String = ""
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var isSaving = false

    var body: some View {
        Group {
            if isLoading && models.isEmpty {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Chargement des modèles…")
                        .font(.caption)
                }
            } else if let loadError, models.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(loadError)
                        .font(.caption)
                        .foregroundStyle(.red)
                    Button("Réessayer") {
                        Task { await loadCatalog() }
                    }
                    .controlSize(.small)
                }
            } else if models.count == 1, let single = models.first {
                LabeledContent("Modèle audio", value: single.label)

                if let loadError {
                    Text(loadError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            } else {
                Picker("Modèle audio", selection: $selectedModelID) {
                    ForEach(models) { model in
                        Text(rowTitle(model)).tag(model.id)
                    }
                }
                .disabled(isSaving || models.isEmpty || !viewModel.isServerLoggedIn)
                .onChange(of: selectedModelID) { _, newValue in
                    guard newValue != viewModel.settings.activeModel else { return }
                    Task { await saveSelection(newValue) }
                }

                if let loadError {
                    Text(loadError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            if isSaving {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Enregistrement…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .task(id: viewModel.isServerLoggedIn) {
            await loadCatalog()
        }
        .onChange(of: viewModel.settings.resolvedTalkflowServerBaseURL) { _, _ in
            Task { await loadCatalog() }
        }
    }

    private func rowTitle(_ model: ServerModel) -> String {
        if model.costPerMinCents > 0 {
            return "\(model.label) — \(model.pickerDetailLine)"
        }
        return model.label
    }

    private func loadCatalog() async {
        guard viewModel.isServerLoggedIn else {
            models = []
            selectedModelID = viewModel.settings.activeModel
            return
        }
        isLoading = true
        loadError = nil
        defer { isLoading = false }

        do {
            let fetched = try await viewModel.fetchServerModelCatalog()
            let normalized = TranscriptionProvider.talkflowServer.normalizedServerModelList(
                catalog: fetched,
                savedModel: viewModel.settings.activeModel
            )
            models = normalized.models
            let newSelection = normalized.selectedID
            if selectedModelID != newSelection {
                selectedModelID = newSelection
            }
            if viewModel.settings.activeModel != newSelection {
                viewModel.settings.setModel(newSelection, for: .talkflowServer)
            }
        } catch {
            loadError = error.localizedDescription
            let fallback = TranscriptionProvider.talkflowServer.defaultModel
            let saved = viewModel.settings.activeModel.trimmingCharacters(in: .whitespacesAndNewlines)
            let id = (TranscriptionProvider.allowSecondaryModels && !saved.isEmpty) ? saved : fallback
            models = [
                ServerModel(
                    id: id,
                    label: id,
                    provider: "local",
                    description: "",
                    speed: "moyen",
                    costPerMinCents: 0
                ),
            ]
            selectedModelID = id
            if viewModel.settings.activeModel != id {
                viewModel.settings.setModel(id, for: .talkflowServer)
            }
        }
    }

    private func saveSelection(_ id: String) async {
        guard viewModel.isServerLoggedIn else { return }
        isSaving = true
        loadError = nil
        defer { isSaving = false }
        do {
            try await viewModel.selectServerTranscriptionModel(id: id)
        } catch {
            loadError = error.localizedDescription
            selectedModelID = viewModel.settings.activeModel
        }
    }
}