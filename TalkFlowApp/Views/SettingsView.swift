import SwiftUI
import TalkFlowCore
import UIKit

struct SettingsView: View {
    @Bindable var viewModel: DictationViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var apiKeyDraft: String = ""
    @State private var serverURLDraft: String = ""
    @State private var showServerURLField: Bool = false
    @State private var serverEmailDraft: String = ""
    @State private var serverPasswordDraft: String = ""
    @State private var serverNewPasswordDraft: String = ""
    @State private var serverConfirmPasswordDraft: String = ""
    @State private var serverAuthBusy: Bool = false
    @State private var serverAuthFeedback: String?
    @State private var modelDraft: String = ""
    @State private var newWordDraft: String = ""
    @State private var newSnippetTrigger: String = ""
    @State private var newSnippetExpansion: String = ""
    @State private var keychainFeedback: String?
    @State private var showResetCorrectorAlert: Bool = false
    @State private var correctorResetFeedback: String?

    var body: some View {
        NavigationStack {
            Form {
                keyboardSetupSection
                providerSection
                if viewModel.settings.provider == .talkflowServer {
                    serverAccountSection
                } else {
                    apiKeySection
                }
                if viewModel.settings.provider != .talkflowServer {
                    modelSection
                }
                styleSection
                dictionarySection
                learnedWordsSection
                snippetsSection
                behaviorSection
            }
            .scrollDismissesKeyboard(.interactively)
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
                viewModel.refreshLearnedKeyboardWords()
            }
            .onChange(of: viewModel.settings.provider) { _, _ in
                syncDraftsForCurrentProvider()
                viewModel.connectionTestState = .idle
                keychainFeedback = nil
            }
            .alert("Réinitialiser le correcteur ?", isPresented: $showResetCorrectorAlert) {
                Button("Annuler", role: .cancel) {}
                Button("Réinitialiser", role: .destructive) {
                    viewModel.resetKeyboardCorrectorDictionary()
                    correctorResetFeedback = "Dictionnaire du correcteur réinitialisé."
                }
            } message: {
                Text("Tous les mots et prédictions appris automatiquement par le clavier seront effacés (ton dictionnaire personnel et tes snippets sont conservés).")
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

            if viewModel.settings.keyboardHapticsEnabled {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Intensité")
                        Spacer()
                        Text(Self.hapticIntensityLabel(viewModel.settings.keyboardHapticsIntensity))
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: $viewModel.settings.keyboardHapticsIntensity,
                        in: TranscriptionSettings.keyboardHapticsIntensityRange,
                        step: 0.04
                    ) {
                        Text("Intensité des vibrations")
                    } minimumValueLabel: {
                        Text("Léger")
                            .font(.caption2)
                    } maximumValueLabel: {
                        Text("Fort")
                            .font(.caption2)
                    }
                    .onChange(of: viewModel.settings.keyboardHapticsIntensity) { _, intensity in
                        // Same mapping as the keyboard, so the preview feels like typing.
                        let feedback = KeyboardHapticFeedback(sliderValue: intensity)
                        let style: UIImpactFeedbackGenerator.FeedbackStyle
                        switch feedback.weight {
                        case .light: style = .light
                        case .medium: style = .medium
                        case .heavy: style = .heavy
                        }
                        UIImpactFeedbackGenerator(style: style).impactOccurred(intensity: feedback.intensity)
                    }
                }
            }

            Picker("Mode une main", selection: $viewModel.settings.keyboardOneHandedMode) {
                ForEach(KeyboardOneHandedMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            Toggle("Espace insécable avant ? ! : ; (FR)", isOn: $viewModel.settings.frenchSpaceBeforePunctuation)

            NavigationLink {
                MyInfoSettingsView(viewModel: viewModel)
            } label: {
                HStack {
                    Label("Mes infos (AutoFill clavier)", systemImage: "person.text.rectangle")
                    Spacer()
                    if !viewModel.userProfile.isEmpty {
                        Text("Configuré")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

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

            if viewModel.settings.provider == .talkflowServer {
                DisclosureGroup("Serveur (avancé)", isExpanded: $showServerURLField) {
                    TextField("URL de base HTTPS", text: $serverURLDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.footnote.monospaced())
                        .onSubmit { commitServerURL() }
                    Button("Enregistrer l'URL") {
                        commitServerURL()
                    }
                    .disabled(serverURLDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        } header: {
            Text("Service de transcription")
        }
    }

    private var serverAccountSection: some View {
        Section {
            if viewModel.isServerLoggedIn, let user = viewModel.serverUser {
                LabeledContent("Connecté") {
                    Text(user.email)
                        .font(.footnote.monospaced())
                }
                if !user.displayName.isEmpty {
                    LabeledContent("Nom") {
                        Text(user.displayName)
                    }
                }

                Button("Déconnexion", role: .destructive) {
                    Task {
                        serverAuthBusy = true
                        defer { serverAuthBusy = false }
                        await viewModel.logoutFromServer()
                        serverPasswordDraft = ""
                        serverAuthFeedback = nil
                    }
                }
                .disabled(serverAuthBusy)

                NavigationLink {
                    ServerChangePasswordView(viewModel: viewModel)
                } label: {
                    Label("Changer le mot de passe", systemImage: "key.horizontal")
                }

                if user.isAdmin {
                    NavigationLink {
                        ServerAccountsView(viewModel: viewModel)
                    } label: {
                        Label("Comptes", systemImage: "person.2.fill")
                    }
                }

                Button {
                    commitDrafts()
                    Task {
                        serverAuthBusy = true
                        defer { serverAuthBusy = false }
                        await viewModel.testActiveConnection()
                    }
                } label: {
                    HStack {
                        Text("Tester la connexion")
                        Spacer()
                        connectionTestBadge
                    }
                }
                .disabled(serverAuthBusy || viewModel.connectionTestState == .testing)
            } else {
                TextField("Email", text: $serverEmailDraft)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)
                    .autocorrectionDisabled()
                SecureField("Mot de passe", text: $serverPasswordDraft)
                Button {
                    Task { await loginToServer() }
                } label: {
                    HStack {
                        if serverAuthBusy {
                            ProgressView()
                        }
                        Text("Se connecter")
                    }
                }
                .disabled(
                    serverAuthBusy
                        || serverEmailDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || serverPasswordDraft.isEmpty
                )
            }

            if let serverAuthFeedback {
                Text(serverAuthFeedback)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if case .failure(let message) = viewModel.connectionTestState {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Serveur TalkFlow")
        } footer: {
            Text("Le jeton de session est stocké dans le Keychain et partagé avec le clavier via le pont chiffré.")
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

    private var learnedWordsSection: some View {
        Section {
            if viewModel.learnedKeyboardWords.isEmpty {
                Text("Aucun mot appris automatiquement par le clavier.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(viewModel.learnedKeyboardWords, id: \.display) { entry in
                    HStack {
                        Text(entry.display)
                        Spacer()
                        if let lang = entry.language {
                            Text(lang.uppercased())
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.16), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            viewModel.removeLearnedKeyboardWord(entry.display)
                        } label: {
                            Label("Oublier", systemImage: "trash")
                        }
                    }
                }
            }

            Button(role: .destructive) {
                showResetCorrectorAlert = true
            } label: {
                Label("Réinitialiser le dictionnaire du correcteur", systemImage: "arrow.counterclockwise")
            }

            if let correctorResetFeedback {
                Text(correctorResetFeedback)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Mots appris par le clavier")
        } footer: {
            Text("Glisse vers la gauche pour oublier un mot, ou réinitialise tout l’apprentissage du clavier (supprimé aussi du correcteur système iOS).")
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
                in: 60...1500,
                step: 60
            ) {
                Text("Durée max : \(viewModel.settings.maxRecordingSeconds / 60) min")
            }
        } header: {
            Text("Comportement")
        } footer: {
            Text("WAV 16 kHz mono (~1,9 Mo/min). Bascule auto sur Gemini Files API au-delà de 10 Mo (jusqu'à 25 min / 50 Mo).")
        }
    }

    private func syncDraftsForCurrentProvider() {
        apiKeyDraft = ""
        serverURLDraft = viewModel.settings.resolvedTalkflowServerBaseURL
        serverAuthFeedback = nil
        modelDraft = viewModel.settings.activeModel
    }

    private func commitDrafts() {
        viewModel.settings.setModel(modelDraft, for: viewModel.settings.provider)
        commitServerURL()
    }

    private func commitServerURL() {
        let trimmed = serverURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        viewModel.settings.talkflowServerBaseURL = trimmed.isEmpty
            ? TranscriptionSettings.defaultTalkflowServerBaseURL
            : trimmed
    }

    private func loginToServer() async {
        serverAuthBusy = true
        serverAuthFeedback = nil
        defer { serverAuthBusy = false }
        do {
            commitServerURL()
            try await viewModel.loginToServer(email: serverEmailDraft, password: serverPasswordDraft)
            serverPasswordDraft = ""
            serverEmailDraft = ""
            serverAuthFeedback = "Connecté."
            await viewModel.testActiveConnection()
        } catch {
            serverAuthFeedback = error.localizedDescription
        }
    }

    private func addWord() {
        viewModel.addDictionaryWord(newWordDraft)
        newWordDraft = ""
        dismissKeyboard()
    }

    private func addSnippet() {
        viewModel.addSnippet(trigger: newSnippetTrigger, expansion: newSnippetExpansion)
        newSnippetTrigger = ""
        newSnippetExpansion = ""
        dismissKeyboard()
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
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

    private static func hapticIntensityLabel(_ intensity: Double) -> String {
        switch intensity {
        case ..<0.52: "Léger"
        case ..<0.64: "Moyen"
        case ..<0.80: "Marqué"
        default: "Fort"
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
