import SwiftUI
import TalkFlowCore
import UIKit

/// Keyboard pairing (`TFPAIR:<64 hex>`) for builds without App Group (SideStore): the user taps this field
/// with the TalkFlow keyboard, which types its secret; the app stores it and restarts `FlowSessionServer`.
/// Shared by `SettingsView` and the onboarding pairing step.
struct KeyboardPairingField: View {
    @Bindable var viewModel: DictationViewModel
    var autoFocus: Bool = false
    var onPaired: (() -> Void)?

    @State private var probeText: String = ""
    @State private var pairingSucceeded: Bool = false
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Touche ici avec le clavier TalkFlow…", text: $probeText)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($isFocused)
                .simultaneousGesture(
                    TapGesture().onEnded {
                        prepareProbe()
                    }
                )
                .onChange(of: isFocused) { _, focused in
                    if focused {
                        prepareProbe()
                    }
                }
                .onChange(of: probeText) { _, newValue in
                    if let token = SharedTranscriptionBridge.extractPairingToken(from: newValue) {
                        let role = SharedTranscriptionBridge.extractPairingRole(from: newValue)
                        viewModel.completeKeyboardPairing(bridgeToken: token, role: role)
                        probeText = ""
                        pairingSucceeded = true
                        isFocused = false
                        onPaired?()
                    }
                }
                .sensoryFeedback(.success, trigger: pairingSucceeded) { _, newValue in newValue }

            if pairingSucceeded || viewModel.isKeyboardPaired {
                Label("✓ Clavier appairé", systemImage: "checkmark.circle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.green)
            }

            Text("Sous SideStore sans App Group, touche ce champ avec le clavier TalkFlow (ou TalkFlow Voix) pour lui transmettre ta session en 1 seconde.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .onAppear {
            guard autoFocus else { return }
            prepareProbe()
            DispatchQueue.main.async {
                isFocused = true
            }
        }
    }

    private func prepareProbe() {
        viewModel.activateBackgroundBridge()
        if !probeText.hasPrefix("TFPAIR:") {
            probeText = "TFPAIR:"
        }
    }
}

/// Modal pairing step shown when a keyboard enabled in iOS Settings is not paired yet
/// (for example right after updating to `TalkFlow Voix`).
struct KeyboardPairingSheet: View {
    @Bindable var viewModel: DictationViewModel
    @Environment(\.dismiss) private var dismiss

    private var instructions: String {
        let missing = viewModel.missingKeyboardPairingRoles
        if missing.contains(.voice) && missing.contains(.full) {
            return "Appaire chaque clavier TalkFlow que tu utilises (TalkFlow et TalkFlow Voix) : touche le champ ci-dessous avec chacun d'eux."
        }
        if missing.contains(.voice) {
            return "Ton clavier TalkFlow Voix n'a pas encore reçu ta session. Touche le champ ci-dessous avec TalkFlow Voix : il se connecte en 1 seconde."
        }
        return "Ton clavier TalkFlow n'a pas encore reçu ta session. Touche le champ ci-dessous avec TalkFlow : il se connecte en 1 seconde."
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(instructions)
                        .font(.subheadline)
                    KeyboardPairingField(viewModel: viewModel, autoFocus: true) {
                        if viewModel.missingKeyboardPairingRoles.isEmpty {
                            dismiss()
                        }
                    }
                } header: {
                    Text("Appairage du clavier")
                } footer: {
                    Text("Ton compte est déjà connecté : cette étape transmet seulement la session au clavier.")
                }

                Section {
                    Button("Fermer") {
                        dismiss()
                    }
                }
            }
            .navigationTitle("Appairer le clavier")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fermer") {
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct SettingsView: View {
    @Bindable var viewModel: DictationViewModel

    private enum LoginField: Hashable {
        case email
        case password
    }

    @State private var serverURLDraft: String = ""
    @State private var showServerURLField: Bool = false
    @State private var serverEmailDraft: String = ""
    @State private var serverPasswordDraft: String = ""
    @State private var serverNewPasswordDraft: String = ""
    @State private var serverConfirmPasswordDraft: String = ""
    @State private var serverAuthBusy: Bool = false
    @State private var serverAuthFeedback: String?
    @State private var serverAuthSucceeded = false
    @State private var newWordDraft: String = ""
    @State private var newSnippetTrigger: String = ""
    @State private var newSnippetExpansion: String = ""
    @State private var showResetCorrectorAlert: Bool = false
    @State private var correctorResetFeedback: String?
    @State private var hapticIntensityDraft: Double = TranscriptionSettings.defaultKeyboardHapticsIntensity
    @FocusState private var focusedLoginField: LoginField?

    var body: some View {
        NavigationStack {
            Form {
                serverAccountSection
                ServerCatalogModelPickerSection(viewModel: viewModel)
                appGroupDiagnosticSection
                keyboardSetupSection
                styleSection
                dictionarySection
                learnedWordsSection
                snippetsSection
                behaviorSection
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Réglages")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                syncDraftsForCurrentProvider()
                hapticIntensityDraft = viewModel.settings.keyboardHapticsIntensity
                viewModel.refreshLearnedKeyboardWords()
                if viewModel.isServerLoggedIn {
                    viewModel.activateBackgroundBridge()
                }
            }
            .onDisappear {
                commitDrafts()
            }
            .task {
                if viewModel.isServerLoggedIn {
                    await viewModel.refreshServerAccount()
                }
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

    private static func musicOutcomeText(_ outcome: MusicStartOutcome) -> String {
        let result = outcome.failure.map { "échec (\($0))" } ?? "micro démarré par TalkFlow"
        return "Dernière dictée au clavier : \(result)"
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
                        Text(Self.hapticIntensityLabel(hapticIntensityDraft))
                            .foregroundStyle(.secondary)
                    }
                    // The slider edits a local draft; settings, App Group and Keychain are written only
                    // once the finger is lifted (`onEditingChanged == false`).
                    Slider(
                        value: $hapticIntensityDraft,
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
                    } onEditingChanged: { isEditing in
                        if !isEditing {
                            viewModel.settings.keyboardHapticsIntensity = hapticIntensityDraft
                        }
                    }
                    .onChange(of: hapticIntensityDraft) { _, intensity in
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

            VStack(alignment: .leading, spacing: 6) {
                Toggle("Garder ma musique", isOn: $viewModel.settings.keepMusicPlaying)
                    .disabled(viewModel.state == .recording)
                    .accessibilityIdentifier("keepMusicToggle")
                Text("Ta musique continue pendant la dictée, avec le micro de l'iPhone. Le micro s'éteint dès que tu as fini. Garde TalkFlow ouvert en arrière-plan : si tu le fermes, la musique se remettra en pause pendant la dictée.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let outcome = viewModel.lastMusicStartOutcome, viewModel.settings.keepMusicPlaying || outcome.failure != nil {
                    Text(Self.musicOutcomeText(outcome))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 8) {
                Text("Session micro (façon Flow)")
                    .font(.subheadline.weight(.medium))
                Picker("Session micro", selection: $viewModel.settings.backgroundSessionDuration) {
                    ForEach(BackgroundSessionDuration.allCases) { duration in
                        Text(duration.shortLabel).tag(duration)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(viewModel.settings.keepMusicPlaying)
                Text(viewModel.settings.backgroundSessionDuration.helperDescription)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 6) {
                Text("1. Ouvre Réglages iOS → Général → Clavier → Claviers → Ajouter un clavier → TalkFlow.")
                Text("2. Appuie sur TalkFlow puis active « Autoriser l'accès complet » (indispensable pour lancer la dictée et insérer le texte).")
                Text("3. Bonus iPhone 17 Pro : dans Réglages → Bouton Action → Raccourci, choisis « Dicter avec TalkFlow ».")
                Text("Option : ajoute aussi « TalkFlow Voix », un clavier avec uniquement le bouton d’enregistrement (appaire-le aussi avec le champ ci-dessus si besoin).")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)

            Button {
                viewModel.openSystemSettings()
            } label: {
                Label("Ouvrir les Réglages iOS", systemImage: "keyboard")
            }

            Button {
                viewModel.relaunchOnboarding()
            } label: {
                Label("Relancer l'assistant de configuration", systemImage: "wand.and.stars")
            }
        } header: {
            Text("Clavier iOS & Bouton Action")
        }
    }

    private var appGroupDiagnosticSection: some View {
        Section {
            LabeledContent("Partage app ↔ clavier") {
                Text(viewModel.isAppGroupActive ? "OK" : "Indisponible")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(viewModel.isAppGroupActive ? .green : .orange)
            }

            if !viewModel.isAppGroupActive && viewModel.isServerLoggedIn {
                if viewModel.setupStatus.isMainKeyboardEnabled || viewModel.isMainKeyboardPaired {
                    LabeledContent("Clavier TalkFlow") {
                        Text(viewModel.isMainKeyboardPaired ? "Appairé" : "À appairer")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(viewModel.isMainKeyboardPaired ? .green : .orange)
                    }
                }
                if viewModel.setupStatus.isVoiceKeyboardEnabled || viewModel.isVoiceKeyboardPaired {
                    LabeledContent("TalkFlow Voix") {
                        Text(viewModel.isVoiceKeyboardPaired ? "Appairé" : "À appairer")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(viewModel.isVoiceKeyboardPaired ? .green : .orange)
                    }
                }
                KeyboardPairingField(viewModel: viewModel)
            }
        } footer: {
            Text("Sous SideStore, ce pont peut être indisponible : l'historique et les stats viennent alors uniquement de ton compte TalkFlow. Chaque clavier activé (TalkFlow et TalkFlow Voix) s'appaire une fois avec le champ ci-dessus, même si ton compte est déjà connecté.")
        }
    }

    private var serverAccountSection: some View {
        Section {
            if viewModel.isServerLoggedIn {
                if let user = viewModel.serverUser {
                    LabeledContent("Connecté") {
                        Text(user.email)
                            .font(.footnote.monospaced())
                    }
                    if !user.displayName.isEmpty {
                        LabeledContent("Nom") {
                            Text(user.displayName)
                        }
                    }
                } else {
                    LabeledContent("Connecté") {
                        ProgressView()
                    }
                }

                Button("Déconnexion", role: .destructive) {
                    Task {
                        serverAuthBusy = true
                        defer { serverAuthBusy = false }
                        await viewModel.logoutFromServer()
                        serverPasswordDraft = ""
                        serverAuthFeedback = nil
                        serverAuthSucceeded = false
                    }
                }
                .disabled(serverAuthBusy)

                NavigationLink {
                    ServerChangePasswordView(viewModel: viewModel)
                } label: {
                    Label("Changer le mot de passe", systemImage: "key.horizontal")
                }

                if viewModel.serverUser?.isAdmin == true {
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
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .focused($focusedLoginField, equals: .email)
                    .onSubmit { focusedLoginField = .password }
                SecureField("Mot de passe", text: $serverPasswordDraft)
                    .textContentType(.password)
                    .submitLabel(.go)
                    .focused($focusedLoginField, equals: .password)
                    .onSubmit {
                        let ready = !serverAuthBusy
                            && !serverEmailDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            && !serverPasswordDraft.isEmpty
                        if ready { Task { await loginToServer() } }
                    }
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
                    .foregroundStyle(serverAuthSucceeded ? .green : .red)
            }

            if case .failure(let message) = viewModel.connectionTestState {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }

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
        } header: {
            Text("Compte TalkFlow")
        } footer: {
            Text("Connexion obligatoire sur iPhone. Le jeton est stocké dans le Keychain et partagé avec le clavier (App Group chiffré, cache clavier ou session locale).")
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
            Text("M4A AAC 32 kbps mono (~0,24 Mo/min) dès 2 s de dictée, WAV 16 kHz sinon, envoyé à ton compte TalkFlow. Jusqu'à 25 min / 50 Mo par dictée.")
        }
    }

    private func syncDraftsForCurrentProvider() {
        serverURLDraft = viewModel.settings.resolvedTalkflowServerBaseURL
        serverAuthFeedback = nil
        serverAuthSucceeded = false
    }

    private func commitDrafts() {
        commitServerURL()
    }

    private func commitServerURL() {
        let trimmed = serverURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = trimmed.isEmpty ? TranscriptionSettings.defaultTalkflowServerBaseURL : trimmed
        guard viewModel.settings.talkflowServerBaseURL != resolved else { return }
        viewModel.settings.talkflowServerBaseURL = resolved
    }

    private func loginToServer() async {
        serverAuthBusy = true
        serverAuthFeedback = nil
        serverAuthSucceeded = false
        defer { serverAuthBusy = false }
        do {
            commitServerURL()
            try await viewModel.loginToServer(email: serverEmailDraft, password: serverPasswordDraft)
            serverPasswordDraft = ""
            serverEmailDraft = ""
            serverAuthSucceeded = true
            serverAuthFeedback = "Connecté."
        } catch {
            serverAuthSucceeded = false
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

    private static func hapticIntensityLabel(_ intensity: Double) -> String {
        switch intensity {
        case ..<0.52: "Léger"
        case ..<0.64: "Moyen"
        case ..<0.80: "Marqué"
        default: "Fort"
        }
    }

}
