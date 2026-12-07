import SwiftUI
import TalkFlowCore

struct SettingsView: View {
    @Bindable var viewModel: DictationViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var serverURLDraft: String = ""
    @State private var apiKeyDraft: String = ""
    @State private var modelDraft: String = ""
    @State private var newWordDraft: String = ""
    @State private var newSnippetTrigger: String = ""
    @State private var newSnippetExpansion: String = ""
    @State private var keychainFeedback: String?

    var body: some View {
        NavigationStack {
            Form {
                keyboardSetupSection
                apiKeySection
                modelSection
                styleSection
                dictionarySection
                snippetsSection
                behaviorSection
            }
            .navigationTitle("Réglages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fermer") {
                        commitDrafts()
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

    private var keyboardSetupSection: some View {
        Section {
            Picker("Disposition du clavier", selection: $viewModel.settings.keyboardLayout) {
                ForEach(KeyboardLayoutMode.allCases) { layout in
                    Text(layout.displayName).tag(layout)
                }
            }
            .pickerStyle(.segmented)

            Toggle("Vibrations du clavier", isOn: $viewModel.settings.keyboardHapticsEnabled)

            VStack(alignment: .leading, spacing: 8) {
                Text("Session micro (façon Flow)")
                    .font(.subheadline.weight(.medium))
                Picker("Session micro", selection: $viewModel.settings.backgroundSessionDuration) {
                    ForEach(BackgroundSessionDuration.allCases) { duration in
                        Text(duration.shortLabel).tag(duration)
                    }
                }
                .pickerStyle(.segmented)
                Text(viewModel.settings.backgroundSessionDuration.helperDescription)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 6) {
                Text("1. Ouvre Réglages iOS → Général → Clavier → Claviers → Ajouter un clavier → TalkFlow.")
                Text("2. Appuie sur TalkFlow puis active « Autoriser l'accès complet » (indispensable pour lancer la dictée et insérer le texte).")
                Text("3. Bonus iPhone 17 Pro : dans Réglages → Bouton Action → Raccourci, choisis « Dicter avec TalkFlow ».")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)

            Button {
                viewModel.openSystemSettings()
            } label: {
                Label("Ouvrir les Réglages iOS", systemImage: "keyboard")
            }

            Button {
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    viewModel.relaunchOnboarding()
                }
            } label: {
                Label("Relancer l'assistant de configuration", systemImage: "wand.and.stars")
            }
        } header: {
            Text("Clavier iOS & Bouton Action")
        }
    }

    private var apiKeySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("URL du serveur VPS")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField(TranscriptionSettings.defaultHostedAPIBaseURL, text: $serverURLDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .font(.body.monospaced())
                    .onSubmit {
                        commitDrafts()
                    }
                    .onChange(of: serverURLDraft) { _, newValue in
                        viewModel.settings.hostedAPIBaseURL = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
            }

            if let masked = viewModel.maskedAPIKey(for: .hostedAPI) {
                HStack {
                    Label("Token stocké dans le Keychain", systemImage: "lock.shield.fill")
                        .font(.footnote)
                        .foregroundStyle(.green)
                    Spacer()
                    Text(masked)
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
                }
            } else {
                Label("Aucun token TalkFlow API enregistré", systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }

            SecureField(TranscriptionProvider.hostedAPI.apiKeyPlaceholder, text: $apiKeyDraft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.body.monospaced())

            HStack {
                Button("Enregistrer dans le Keychain") {
                    saveKey()
                }
                .disabled(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Spacer()

                if viewModel.hasAPIKey(for: .hostedAPI) {
                    Button("Supprimer", role: .destructive) {
                        deleteKey()
                    }
                }
            }

            Button {
                commitDrafts()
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
            Text("Serveur TalkFlow API (VPS)")
        } footer: {
            Text("Tes clés Google/OpenRouter restent uniquement sur ton VPS Contabo. Le token Bearer est chiffré dans le Keychain iOS.")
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
                    commitDrafts()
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
            Text("gemini-3.8-flash : meilleur équilibre qualité/prix (~0,0013 $/paragraphe). gemini-3.5-flash-lite : ultra-rapide (~1,4 s).")
        }
    }

    private var styleSection: some View {
        Section {
            Picker("Style par défaut", selection: $viewModel.settings.style) {
                ForEach(DictationStyle.allCases) { style in
                    Text(style.displayName).tag(style)
                }
            }

            Text(viewModel.settings.style.subtitle)
                .font(.footnote)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                Text("Règles supplémentaires (optionnel)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("Ex. Toujours tutoyer, pas de point final sur les messages courts…", text: $viewModel.settings.customInstructions, axis: .vertical)
                    .lineLimit(2...5)
                    .font(.footnote)
            }
        } header: {
            Text("Templates façon Wispr Flow")
        } footer: {
            Text("Gère nativement français, anglais, franglais sans traduction et auto-corrections (« mardi… plutôt lundi »).")
        }
    }

    private var dictionarySection: some View {
        Section {
            HStack(spacing: 8) {
                TextField("Ajouter un mot (ex. SideStore, Youssef…)", text: $newWordDraft)
                    .autocorrectionDisabled()
                    .onSubmit {
                        addWord()
                    }
                Button("Ajouter") {
                    addWord()
                }
                .disabled(newWordDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if viewModel.settings.customDictionary.isEmpty {
                Text("Aucun mot personnalisé pour l'instant.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(viewModel.settings.customDictionary, id: \.self) { word in
                    Text(word)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                viewModel.removeDictionaryWord(word)
                            } label: {
                                Label("Supprimer", systemImage: "trash")
                            }
                        }
                }
            }
        } header: {
            Text("Dictionnaire personnel")
        } footer: {
            Text("Garantit l'orthographe exacte de tes prénoms, acronymes et outils tech.")
        }
    }

    private var snippetsSection: some View {
        Section {
            VStack(spacing: 8) {
                TextField("Déclencheur vocal (ex. mon mail)", text: $newSnippetTrigger)
                    .font(.subheadline)
                TextField("Texte inséré (ex. youssef@icloud.com)", text: $newSnippetExpansion, axis: .vertical)
                    .lineLimit(1...3)
                    .font(.subheadline)
                Button {
                    addSnippet()
                } label: {
                    Label("Ajouter le snippet", systemImage: "plus.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(
                    newSnippetTrigger.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || newSnippetExpansion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
            .padding(.vertical, 4)

            if viewModel.settings.snippets.isEmpty {
                Text("Ex. dis « mon mail » → insère automatiquement ton adresse email.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(viewModel.settings.snippets) { snippet in
                    VStack(alignment: .leading, spacing: 3) {
                        Text("« \(snippet.trigger) »")
                            .font(.subheadline.weight(.semibold))
                        Text(snippet.expansion)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            viewModel.deleteSnippet(id: snippet.id)
                        } label: {
                            Label("Supprimer", systemImage: "trash")
                        }
                    }
                }
            }
        } header: {
            Text("Snippets vocaux (raccourcis)")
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
        serverURLDraft = viewModel.settings.hostedAPIBaseURL
        apiKeyDraft = ""
        modelDraft = viewModel.settings.activeModel
    }

    private func commitDrafts() {
        let trimmedURL = serverURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        viewModel.settings.hostedAPIBaseURL = trimmedURL.isEmpty
            ? TranscriptionSettings.defaultHostedAPIBaseURL
            : trimmedURL
        viewModel.settings.provider = .hostedAPI
        viewModel.settings.setModel(modelDraft, for: .hostedAPI)
    }

    private func addWord() {
        viewModel.addDictionaryWord(newWordDraft)
        newWordDraft = ""
    }

    private func addSnippet() {
        viewModel.addSnippet(trigger: newSnippetTrigger, expansion: newSnippetExpansion)
        newSnippetTrigger = ""
        newSnippetExpansion = ""
    }

    private func saveKey() {
        commitDrafts()
        do {
            try viewModel.saveAPIKey(apiKeyDraft, for: .hostedAPI)
            apiKeyDraft = ""
            keychainFeedback = "Token enregistré dans le Keychain."
        } catch {
            keychainFeedback = error.localizedDescription
        }
    }

    private func deleteKey() {
        do {
            try viewModel.deleteAPIKey(for: .hostedAPI)
            apiKeyDraft = ""
            keychainFeedback = "Token supprimé du Keychain."
        } catch {
            keychainFeedback = error.localizedDescription
        }
    }
}
