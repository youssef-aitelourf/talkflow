import SwiftUI
import WhisprCore

struct SettingsView: View {
    @Bindable var viewModel: DictationViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var apiKeyDraft: String = ""
    @State private var modelDraft: String = ""
    @State private var keychainFeedback: String?

    var body: some View {
        NavigationStack {
            Form {
                providerSection
                apiKeySection
                modelSection
                promptSection
                behaviorSection
            }
            .navigationTitle("Réglages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fermer") {
                        commitModelDraft()
                        dismiss()
                    }
                }
            }
            .onAppear {
                syncDraftsForCurrentProvider()
            }
            .onChange(of: viewModel.settings.provider) { _, _ in
                syncDraftsForCurrentProvider()
                viewModel.connectionTestState = .idle
                keychainFeedback = nil
            }
        }
    }

    private var providerSection: some View {
        Section {
            Picker("Provider", selection: $viewModel.settings.provider) {
                ForEach(TranscriptionProvider.allCases) { provider in
                    Text(provider.displayName).tag(provider)
                }
            }
            .pickerStyle(.segmented)

            Text(viewModel.settings.provider.helperDescription)
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text("Service de transcription")
        }
    }

    private var apiKeySection: some View {
        Section {
            if let masked = viewModel.maskedAPIKey(for: viewModel.settings.provider) {
                HStack {
                    Label("Clé stockée dans le Keychain", systemImage: "lock.shield.fill")
                        .font(.footnote)
                        .foregroundStyle(.green)
                    Spacer()
                    Text(masked)
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
                }
            } else {
                Label("Aucune clé enregistrée pour \(viewModel.settings.provider.shortName)", systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }

            SecureField(viewModel.settings.provider.apiKeyPlaceholder, text: $apiKeyDraft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.body.monospaced())

            HStack {
                Button("Enregistrer dans le Keychain") {
                    saveKey()
                }
                .disabled(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Spacer()

                if viewModel.hasAPIKey(for: viewModel.settings.provider) {
                    Button("Supprimer", role: .destructive) {
                        deleteKey()
                    }
                }
            }

            Button {
                commitModelDraft()
                Task {
                    await viewModel.testActiveConnection(overrideKey: apiKeyDraft.isEmpty ? nil : apiKeyDraft)
                }
            } label: {
                HStack {
                    Text("Tester la connexion")
                    Spacer()
                    connectionTestBadge
                }
            }
            .disabled(
                viewModel.connectionTestState == .testing
                    || (apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !viewModel.hasActiveAPIKey)
            )

            if let keychainFeedback {
                Text(keychainFeedback)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if case .failure(let message) = viewModel.connectionTestState {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Clé API (\(viewModel.settings.provider.displayName))")
        } footer: {
            Text("La clé est chiffrée dans le Keychain iOS et n'est jamais enregistrée en clair ni dans le code.")
        }
    }

    @ViewBuilder
    private var connectionTestBadge: some View {
        switch viewModel.connectionTestState {
        case .idle:
            Image(systemName: "bolt.horizontal.circle")
                .foregroundStyle(.secondary)
        case .testing:
            ProgressView()
        case .success:
            Label("OK", systemImage: "checkmark.circle.fill")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.green)
        case .failure:
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
        }
    }

    private var modelSection: some View {
        Section {
            TextField(viewModel.settings.provider.defaultModel, text: $modelDraft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.body.monospaced())
                .onSubmit {
                    commitModelDraft()
                }
                .onChange(of: modelDraft) { _, newValue in
                    viewModel.settings.setModel(newValue, for: viewModel.settings.provider)
                }

            ForEach(viewModel.settings.provider.suggestedModels, id: \.self) { suggested in
                Button {
                    modelDraft = suggested
                    viewModel.settings.setModel(suggested, for: viewModel.settings.provider)
                } label: {
                    HStack {
                        Text(suggested)
                            .font(.footnote.monospaced())
                            .foregroundStyle(.primary)
                        Spacer()
                        if viewModel.settings.activeModel == suggested {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }
            }
        } header: {
            Text("Modèle audio")
        } footer: {
            Text("Choisis un modèle multimodal qui accepte l'audio (ex. Gemini 3.5 Flash ou Flash Lite).")
        }
    }

    private var promptSection: some View {
        Section {
            TextEditor(text: $viewModel.settings.systemPrompt)
                .frame(minHeight: 110)
                .font(.footnote)

            Button("Réinitialiser le prompt bilingue FR/EN") {
                viewModel.resetSystemPrompt()
            }
            .font(.footnote)
        } header: {
            Text("Prompt de nettoyage")
        } footer: {
            Text("Optimisé par défaut pour le français, l'anglais et le franglais sans traduction.")
        }
    }

    private var behaviorSection: some View {
        Section {
            Toggle("Copier automatiquement après transcription", isOn: $viewModel.settings.autoCopyToClipboard)

            Stepper(
                value: $viewModel.settings.maxRecordingSeconds,
                in: 60...300,
                step: 60
            ) {
                Text("Durée max : \(viewModel.settings.maxRecordingSeconds / 60) min")
            }
        } header: {
            Text("Comportement")
        } footer: {
            Text("WAV 16 kHz mono (~1,9 Mo/min). 5 minutes ≈ 9,6 Mo.")
        }
    }

    private func syncDraftsForCurrentProvider() {
        apiKeyDraft = ""
        modelDraft = viewModel.settings.activeModel
    }

    private func commitModelDraft() {
        viewModel.settings.setModel(modelDraft, for: viewModel.settings.provider)
    }

    private func saveKey() {
        do {
            try viewModel.saveAPIKey(apiKeyDraft, for: viewModel.settings.provider)
            apiKeyDraft = ""
            keychainFeedback = "Clé enregistrée dans le Keychain."
        } catch {
            keychainFeedback = error.localizedDescription
        }
    }

    private func deleteKey() {
        do {
            try viewModel.deleteAPIKey(for: viewModel.settings.provider)
            apiKeyDraft = ""
            keychainFeedback = "Clé supprimée du Keychain."
        } catch {
            keychainFeedback = error.localizedDescription
        }
    }
}
