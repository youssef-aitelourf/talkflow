import SwiftUI
import TalkFlowCore

struct LocalDirectModelPickerSection: View {
    @Bindable var viewModel: DictationViewModel

    var body: some View {
        Section {
            Picker(
                "Modèle audio",
                selection: Binding(
                    get: { viewModel.settings.activeModel },
                    set: { viewModel.settings.setModel($0, for: viewModel.settings.provider) }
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
        } header: {
            Text("Modèle audio")
        } footer: {
            Text("Liste des modèles recommandés pour \(viewModel.settings.provider.displayName). Un modèle hors liste déjà enregistré reste sélectionnable.")
        }
    }
}

struct ServerCatalogModelPickerSection: View {
    @Bindable var viewModel: DictationViewModel

    @State private var models: [ServerModel] = []
    @State private var selectedModelID: String = ""
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var isSaving = false

    var body: some View {
        Section {
            if isLoading && models.isEmpty {
                HStack {
                    ProgressView()
                    Text("Chargement des modèles…")
                }
            } else if let loadError, models.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(loadError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                    Button("Réessayer") {
                        Task { await loadCatalog(force: true) }
                    }
                }
            } else if models.count == 1, let single = models.first {
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent("Modèle audio", value: single.label)
                    let desc = single.description.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !desc.isEmpty {
                        Text(desc)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let loadError {
                    Text(loadError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            } else {
                Picker(
                    "Modèle audio",
                    selection: $selectedModelID
                ) {
                    ForEach(models) { model in
                        Text(modelRowTitle(model)).tag(model.id)
                    }
                }
                .disabled(isSaving || models.isEmpty || !viewModel.isServerLoggedIn)
                .onChange(of: selectedModelID) { _, newValue in
                    guard newValue != viewModel.settings.activeModel else { return }
                    Task { await saveSelection(newValue) }
                }

                if let loadError {
                    Text(loadError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            if isSaving {
                HStack {
                    ProgressView()
                    Text("Enregistrement…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Modèle audio")
        } footer: {
            Text("Le modèle est enregistré sur le serveur et partagé avec le clavier via le pont chiffré.")
        }
        .task(id: viewModel.isServerLoggedIn) {
            await loadCatalog()
        }
        .onChange(of: viewModel.settings.resolvedTalkflowServerBaseURL) { _, _ in
            Task { await loadCatalog(force: true) }
        }
        // Stays in sync when the model is switched from the Dicter tab pill.
        .onChange(of: viewModel.settings.activeModel) { _, newValue in
            if selectedModelID != newValue, models.contains(where: { $0.id == newValue }) {
                selectedModelID = newValue
            }
        }
    }

    private func modelRowTitle(_ model: ServerModel) -> String {
        if model.costPerMinCents > 0 {
            return "\(model.label) — \(model.pickerDetailLine)"
        }
        return model.label
    }

    private func loadCatalog(force: Bool = false) async {
        guard viewModel.isServerLoggedIn else {
            models = []
            selectedModelID = viewModel.settings.activeModel
            return
        }
        isLoading = true
        loadError = nil
        defer { isLoading = false }

        do {
            let fetched = try await viewModel.fetchServerModelCatalog(force: force)
            applyCatalog(fetched)
        } catch {
            loadError = error.localizedDescription
            applyFallbackModelID(nil)
        }
    }

    private func applyCatalog(_ fetched: ServerModelsListResponse) {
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
    }

    private func applyFallbackModelID(_ defaultFromServer: String? = nil) {
        let trimmedDefault = defaultFromServer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fallback = trimmedDefault.isEmpty
            ? TranscriptionProvider.talkflowServer.defaultModel
            : trimmedDefault
        let saved = viewModel.settings.activeModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = (TranscriptionProvider.allowSecondaryModels && !saved.isEmpty) ? saved : fallback
        models = [
            ServerModel(
                id: id,
                label: id,
                provider: "local",
                description: "Catalogue indisponible — modèle local ou défaut serveur.",
                speed: "moyen",
                costPerMinCents: 0
            ),
        ]
        selectedModelID = id
        if viewModel.settings.activeModel != id {
            viewModel.settings.setModel(id, for: .talkflowServer)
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