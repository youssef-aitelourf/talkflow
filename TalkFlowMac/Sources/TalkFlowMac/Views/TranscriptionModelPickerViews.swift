import SwiftUI
import TalkFlowCore

struct MacLocalDirectModelPicker: View {
    @Bindable var viewModel: MacDictationViewModel

    var body: some View {
        Picker(
            "Modèle",
            selection: Binding(
                get: { viewModel.settings.activeModel },
                set: { viewModel.settings.activeModel = $0 }
            )
        ) {
            ForEach(
                viewModel.settings.provider.modelPickerChoices(
                    savedModel: viewModel.settings.activeModel
                ),
                id: \.self
            ) { model in
                Text(model).tag(model)
            }
        }
    }
}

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
            let saved = viewModel.settings.activeModel
            if saved.isEmpty || !models.contains(where: { $0.id == saved }) {
                let fallbackRaw = fetched.defaultModelID.trimmingCharacters(in: .whitespacesAndNewlines)
                let resolved = fallbackRaw.isEmpty ? TranscriptionProvider.talkflowServer.defaultModel : fallbackRaw
                if viewModel.settings.activeModel != resolved {
                    viewModel.settings.activeModel = resolved
                }
            }
        } catch {
            loadError = error.localizedDescription
            let fallback = TranscriptionProvider.talkflowServer.defaultModel
            let saved = viewModel.settings.activeModel.trimmingCharacters(in: .whitespacesAndNewlines)
            let id = saved.isEmpty ? fallback : saved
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
            if saved.isEmpty {
                viewModel.settings.activeModel = fallback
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