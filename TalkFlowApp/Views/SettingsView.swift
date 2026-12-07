import SwiftUI
import TalkFlowCore

struct SettingsView: View {
    @Bindable var viewModel: DictationViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var serverURLDraft: String = ""
    @State private var authMode: Int = 0 // 0 = Connexion, 1 = Inscription
    @State private var emailDraft: String = ""
    @State private var passwordDraft: String = ""
    @State private var displayNameDraft: String = ""
    @State private var inviteCodeDraft: String = ""
    @State private var showServerURLField: Bool = false
    @State private var modelDraft: String = ""
    @State private var newWordDraft: String = ""
    @State private var newSnippetTrigger: String = ""
    @State private var newSnippetExpansion: String = ""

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
            if let user = viewModel.currentUser, viewModel.hasActiveAPIKey {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(Color.accentColor.opacity(0.16))
                            .frame(width: 42, height: 42)
                        Text(user.initials)
                            .font(.subheadline.bold())
                            .foregroundStyle(Color.accentColor)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(user.displayName)
                            .font(.headline)
                        Text(user.email)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                }
                .padding(.vertical, 2)

                Button {
                    Task { await viewModel.syncFromCloud() }
                } label: {
                    HStack {
                        Label("Synchroniser historique & réglages", systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        if viewModel.isSyncingCloud {
                            ProgressView()
                        }
                    }
                }
                .disabled(viewModel.isSyncingCloud)

                Button(role: .destructive) {
                    Task { await viewModel.logout() }
                } label: {
                    Label("Se déconnecter", systemImage: "rectangle.portrait.and.arrow.right")
                }
            } else {
                Picker("Mode", selection: $authMode) {
                    Text("Connexion").tag(0)
                    Text("Créer un compte").tag(1)
                }
                .pickerStyle(.segmented)

                if authMode == 1 {
                    TextField("Prénom / Nom", text: $displayNameDraft)
                        .textContentType(.name)
                }

                TextField("Email", text: $emailDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)

                SecureField("Mot de passe (8 caractères min.)", text: $passwordDraft)
                    .textContentType(authMode == 1 ? .newPassword : .password)

                if authMode == 1 {
                    TextField("Code d'invitation (ex. TF-XXXX-XXXX)", text: $inviteCodeDraft)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                }

                Button {
                    commitDrafts()
                    Task {
                        let ok: Bool
                        if authMode == 0 {
                            ok = await viewModel.login(email: emailDraft, password: passwordDraft)
                        } else {
                            ok = await viewModel.register(
                                email: emailDraft,
                                password: passwordDraft,
                                displayName: displayNameDraft,
                                inviteCode: inviteCodeDraft
                            )
                        }
                        if ok {
                            passwordDraft = ""
                            inviteCodeDraft = ""
                            syncDraftsForCurrentProvider()
                        }
                    }
                } label: {
                    HStack {
                        Spacer()
                        if viewModel.isAuthenticating {
                            ProgressView()
                        } else {
                            Text(authMode == 0 ? "Se connecter" : "Créer mon compte")
                                .fontWeight(.semibold)
                        }
                        Spacer()
                    }
                }
                .disabled(
                    viewModel.isAuthenticating
                        || emailDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || passwordDraft.count < 8
                        || (authMode == 1 && inviteCodeDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                )

                if let authError = viewModel.authErrorMessage {
                    Text(authError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            DisclosureGroup("Serveur VPS", isExpanded: $showServerURLField) {
                TextField(TranscriptionSettings.defaultHostedAPIBaseURL, text: $serverURLDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .font(.footnote.monospaced())
                    .onSubmit {
                        commitDrafts()
                    }
                    .onChange(of: serverURLDraft) { _, newValue in
                        viewModel.settings.hostedAPIBaseURL = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
            }
            .font(.footnote)
        } header: {
            Text("Compte TalkFlow & Synchro Cloud")
        } footer: {
            Text("Ton historique, ton dictionnaire personnel, tes snippets et ton style sont synchronisés automatiquement entre ton iPhone et ton Mac.")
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
}
