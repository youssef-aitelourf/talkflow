import SwiftUI
import TalkFlowCore

enum MacSidebarTab: String, CaseIterable, Identifiable {
    case home = "Accueil"
    case meetings = "Réunions"
    case history = "Historique"
    case stats = "Stats"
    case dictionary = "Dictionnaire"
    case settings = "Réglages"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .home: "waveform"
        case .meetings: "person.2.wave.2"
        case .history: "clock"
        case .stats: "chart.bar.xaxis"
        case .dictionary: "text.book.closed"
        case .settings: "gearshape"
        }
    }
}

struct MainWindowView: View {
    @Bindable var viewModel: MacDictationViewModel
    @Bindable var meetingViewModel: MacMeetingViewModel
    @State private var selectedTab: MacSidebarTab = .home

    var body: some View {
        NavigationSplitView {
            List(MacSidebarTab.allCases, selection: $selectedTab) { tab in
                Label(tab.rawValue, systemImage: tab.icon)
                    .tag(tab)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 220)
            .listStyle(.sidebar)
        } detail: {
            switch selectedTab {
            case .home:
                MacHomeTabView(viewModel: viewModel)
            case .meetings:
                MacMeetingsTabView(viewModel: meetingViewModel, dictationViewModel: viewModel)
            case .history:
                MacHistoryTabView(viewModel: viewModel)
            case .stats:
                MacStatsTabView(viewModel: viewModel)
            case .dictionary:
                MacDictionaryTabView(viewModel: viewModel)
            case .settings:
                MacSettingsTabView(viewModel: viewModel)
            }
        }
        .frame(minWidth: 740, minHeight: 520)
        .onAppear {
            viewModel.refreshPermissions()
            consumeRequestedTab()
        }
        .onChange(of: viewModel.requestedTab) { _, _ in
            consumeRequestedTab()
        }
    }

    private func consumeRequestedTab() {
        guard let tab = viewModel.requestedTab else { return }
        selectedTab = tab
        viewModel.requestedTab = nil
    }
}

// MARK: - Home Tab

private struct MacHomeTabView: View {
    @Bindable var viewModel: MacDictationViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerCard

                if !viewModel.hasMicrophonePermission || !viewModel.hasAccessibilityPermission {
                    permissionsCard
                }

                shortcutsCard
                stylePickerCard

                if !viewModel.currentText.isEmpty {
                    latestTranscriptionCard
                }
            }
            .padding(24)
        }
        .navigationTitle("TalkFlow")
    }

    private var headerCard: some View {
        HStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.indigo, Color.purple.opacity(0.85)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 56, height: 56)
                Image(systemName: "waveform")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("TalkFlow pour macOS")
                    .font(.title2.bold())
                HStack(spacing: 8) {
                    Circle()
                        .fill(viewModel.isServerLoggedIn ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    if viewModel.isServerLoggedIn {
                        Text("\(viewModel.serverUser?.email ?? "Compte TalkFlow") · \(viewModel.settings.activeModel)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        Button("Se connecter") {
                            viewModel.requestedTab = .settings
                        }
                        .buttonStyle(.link)
                    }
                }
            }

            Spacer()

            Button {
                viewModel.toggleManualRecording()
            } label: {
                Label(
                    viewModel.state.isRecording ? "Arrêter" : "Dicter",
                    systemImage: viewModel.state.isRecording ? "stop.fill" : "mic.fill"
                )
                .font(.headline)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)
            .tint(viewModel.state.isRecording ? .red : .indigo)
            .disabled(
                viewModel.state == .transcribing
                    || viewModel.state.isStarting
                    || (!viewModel.state.isRecording && !viewModel.isServerLoggedIn)
            )
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.quaternary.opacity(0.45)))
    }

    private var permissionsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Permissions macOS requises", systemImage: "lock.shield")
                .font(.headline)
                .foregroundStyle(.orange)

            if !viewModel.hasMicrophonePermission {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Microphone")
                            .font(.subheadline.weight(.semibold))
                        Text("Indispensable pour capter ta voix.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Autoriser") {
                        Task { await viewModel.requestMicrophonePermission() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            if !viewModel.hasAccessibilityPermission {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Accessibilité")
                            .font(.subheadline.weight(.semibold))
                        Text("Permet le raccourci global Fn et le collage automatique (⌘V) dans toutes les apps.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Ouvrir Réglages") {
                        viewModel.requestAccessibilityPermission()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.orange.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.3), lineWidth: 1)
                )
        )
    }

    private var shortcutsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Raccourcis Wispr Flow actifs")
                    .font(.headline)
                Spacer()
                Text(viewModel.isEventTapActive ? "EventTap actif" : "Mode secours")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(viewModel.isEventTapActive ? .green : .orange)
            }

            HStack(spacing: 14) {
                shortcutBadge(title: "Push-to-Talk", key: viewModel.hotkeyPreset.pushToTalkLabel, detail: "Maintenir puis relâcher")
                shortcutBadge(title: "Mains libres", key: viewModel.hotkeyPreset.handsFreeLabel, detail: "Appuyer pour démarrer / arrêter")
                shortcutBadge(title: "Annuler", key: "Échap (Esc)", detail: "Coupe sans transcrire")
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.quaternary.opacity(0.35)))
    }

    private func shortcutBadge(title: String, key: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(key)
                .font(.subheadline.bold())
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.background))
    }

    private var stylePickerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Style de nettoyage")
                .font(.headline)

            HStack(spacing: 10) {
                ForEach(DictationStyle.allCases) { style in
                    let isSelected = viewModel.settings.style == style
                    Button {
                        viewModel.settings.style = style
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(style.displayName, systemImage: style.systemImage)
                                .font(.subheadline.weight(.semibold))
                            Text(style.subtitle)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(isSelected ? Color.indigo.opacity(0.16) : Color.secondary.opacity(0.08))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(isSelected ? Color.indigo : .clear, lineWidth: 1.5)
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var latestTranscriptionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Dernière dictée")
                    .font(.headline)
                Spacer()
                Button {
                    viewModel.copyToClipboard(viewModel.currentText)
                } label: {
                    Label("Copier", systemImage: "doc.on.doc")
                }
                .buttonStyle(.bordered)
            }
            Text(viewModel.currentText)
                .font(.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.quaternary.opacity(0.35)))
    }
}

// MARK: - History Tab

private struct MacHistoryTabView: View {
    @Bindable var viewModel: MacDictationViewModel
    @State private var query = ""
    @State private var showClearConfirmation = false

    private var filtered: [TranscriptionRecord] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return viewModel.history }
        return viewModel.history.filter { $0.text.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Rechercher dans l'historique…", text: $query)
                    .textFieldStyle(.roundedBorder)
                Button {
                    Task { await viewModel.refreshServerHistory() }
                } label: {
                    Label("Actualiser", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .disabled(!viewModel.isServerLoggedIn || viewModel.isLoadingHistory)
                if !viewModel.history.isEmpty {
                    Button {
                        viewModel.exportHistoryJSON()
                    } label: {
                        Label("Exporter JSON", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)

                    Button("Tout effacer", role: .destructive) {
                        showClearConfirmation = true
                    }
                    .confirmationDialog(
                        "Vider l'historique ?",
                        isPresented: $showClearConfirmation
                    ) {
                        Button("Vider", role: .destructive) {
                            viewModel.clearHistory()
                        }
                        Button("Annuler", role: .cancel) {}
                    } message: {
                        Text("Toutes les dictées seront aussi supprimées sur le serveur TalkFlow (tous tes appareils). Les dictées gardées restent sur ce Mac.")
                    }
                }
            }
            .padding(16)

            Divider()

            if filtered.isEmpty && viewModel.pendingAudios.isEmpty {
                ContentUnavailableView(
                    "Aucune dictée",
                    systemImage: "waveform",
                    description: Text("Maintiens Fn (🌐) n'importe où sur ton Mac pour commencer.")
                )
            } else {
                List {
                    if !viewModel.pendingAudios.isEmpty {
                        Section("Enregistrements en attente (\(viewModel.pendingAudios.count))") {
                            ForEach(viewModel.pendingAudios) { pending in
                                HStack(spacing: 12) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.orange)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("Audio non transcrit · \(Int(round(pending.durationSeconds)))s · \(pending.style.displayName)")
                                            .font(.subheadline.weight(.semibold))
                                        Text(pending.lastError)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                    Spacer()
                                    if viewModel.retryingPendingID == pending.id {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Button("Réessayer") {
                                            Task { await viewModel.retryPendingAudio(pending) }
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                    }
                                    Button(role: .destructive) {
                                        viewModel.deletePendingAudio(id: pending.id)
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.borderless)
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }

                    Section("Transcriptions (\(filtered.count))") {
                        ForEach(filtered) { record in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(record.text)
                                    .font(.body)
                                    .textSelection(.enabled)
                                HStack {
                                    Text(record.createdAt, style: .relative)
                                    Text("·")
                                    Text("\(record.wordCount) mots")
                                    if let style = record.style {
                                        Text("·")
                                        Text(style.displayName)
                                    }
                                    Text("·")
                                    Text(record.model)
                                    Spacer()
                                    Button {
                                        viewModel.copyToClipboard(record.text)
                                    } label: {
                                        Image(systemName: "doc.on.doc")
                                    }
                                    .buttonStyle(.borderless)
                                    Button(role: .destructive) {
                                        viewModel.deleteHistoryRecord(id: record.id)
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.borderless)
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 6)
                        }
                    }
                }
            }
        }
        .navigationTitle("Historique")
        .task { await viewModel.refreshServerHistory() }
    }
}

// MARK: - Dictionary & Snippets Tab

private struct MacDictionaryTabView: View {
    @Bindable var viewModel: MacDictationViewModel
    @State private var newWord = ""
    @State private var newTrigger = ""
    @State private var newExpansion = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                // Personal Dictionary
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Dictionnaire personnel")
                            .font(.headline)
                        Spacer()
                        Button {
                            viewModel.importMacOSLocalDictionary()
                        } label: {
                            Label("Importer mon dictionnaire macOS", systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(.bordered)
                    }

                    if let banner = viewModel.dictionaryImportBanner {
                        Text(banner)
                            .font(.caption)
                            .foregroundStyle(.indigo)
                    }

                    HStack {
                        TextField("Ajouter un mot, nom propre ou terme technique (ex. Nessus, SideStore)…", text: $newWord)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                viewModel.addDictionaryWord(newWord)
                                newWord = ""
                            }
                        Button("Ajouter") {
                            viewModel.addDictionaryWord(newWord)
                            newWord = ""
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(newWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if viewModel.settings.customDictionary.isEmpty {
                        Text("Aucun mot personnalisé pour l'instant.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], alignment: .leading, spacing: 8) {
                            ForEach(viewModel.settings.customDictionary, id: \.self) { word in
                                HStack(spacing: 6) {
                                    Text(word)
                                        .font(.subheadline)
                                        .lineLimit(1)
                                    Button {
                                        viewModel.removeDictionaryWord(word)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(.quaternary))
                            }
                        }
                    }
                }
                .padding(16)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.quaternary.opacity(0.35)))

                // Voice Snippets
                VStack(alignment: .leading, spacing: 10) {
                    Text("Snippets vocaux")
                        .font(.headline)
                    Text("Dis le mot déclencheur pour insérer automatiquement l'expansion complète.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack {
                        TextField("Déclencheur (ex. mon mail)", text: $newTrigger)
                            .textFieldStyle(.roundedBorder)
                        TextField("Texte inséré", text: $newExpansion)
                            .textFieldStyle(.roundedBorder)
                        Button("Ajouter") {
                            viewModel.addSnippet(trigger: newTrigger, expansion: newExpansion)
                            newTrigger = ""
                            newExpansion = ""
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(newTrigger.isEmpty || newExpansion.isEmpty)
                    }

                    ForEach(viewModel.settings.snippets) { snippet in
                        HStack {
                            Text(snippet.trigger)
                                .font(.subheadline.bold())
                            Image(systemName: "arrow.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(snippet.expansion)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button(role: .destructive) {
                                viewModel.deleteSnippet(id: snippet.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.vertical, 4)
                    }
                }
                .padding(16)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.quaternary.opacity(0.35)))
            }
            .padding(24)
        }
        .navigationTitle("Dictionnaire & Snippets")
    }
}

// MARK: - Settings Tab

private struct MacSettingsTabView: View {
    @Bindable var viewModel: MacDictationViewModel
    @State private var launchAtLogin = false
    @State private var serverURLDraft = TranscriptionSettings.defaultTalkflowServerBaseURL
    @State private var serverEmail = ""
    @State private var serverPassword = ""
    @State private var serverBusy = false
    @State private var serverFeedback: String?
    @State private var showChangePassword = false
    @State private var showAdminAccounts = false

    var body: some View {
        Form {
            accountSection

            Section("Raccourcis clavier (Wispr Flow)") {
                Picker("Raccourci principal", selection: $viewModel.hotkeyPreset) {
                    ForEach(MacHotkeyPreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }

                Toggle("Arrêt automatique après 5 s de silence (mode Mains libres)", isOn: $viewModel.autoStopOnSilenceInHandsFree)

                Stepper(
                    value: $viewModel.settings.maxRecordingSeconds,
                    in: 60...1500,
                    step: 60
                ) {
                    Text("Durée max d'enregistrement : \(viewModel.settings.maxRecordingSeconds / 60) min")
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Astuce touche Fn (🌐) sur macOS")
                        .font(.caption.weight(.semibold))
                    Text("Si appuyer sur Fn ouvre les Emojis ou la dictée Apple, règle « Appuyer sur 🌐 pour → Ne rien faire » dans Réglages Système → Clavier.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Ouvrir Réglages Clavier") {
                        viewModel.openKeyboardSettings()
                    }
                    .controlSize(.small)
                }
                .padding(.vertical, 4)
            }

            if viewModel.isServerLoggedIn {
                Section("Modèle audio") {
                    MacServerCatalogModelPicker(viewModel: viewModel)
                }
            }

            Section("Instructions personnalisées") {
                TextField(
                    "Consignes supplémentaires (optionnel)",
                    text: $viewModel.settings.customInstructions,
                    axis: .vertical
                )
                .lineLimit(2...4)
            }

            Section("Système & Permissions") {
                Toggle("Ouvrir TalkFlow au démarrage du Mac", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, newValue in
                        guard newValue != viewModel.launchAtLoginEnabled else { return }
                        let actual = viewModel.setLaunchAtLogin(newValue)
                        if launchAtLogin != actual {
                            launchAtLogin = actual
                        }
                    }

                HStack {
                    Label(
                        viewModel.hasMicrophonePermission ? "Micro autorisé" : "Micro non autorisé",
                        systemImage: viewModel.hasMicrophonePermission ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(viewModel.hasMicrophonePermission ? .green : .orange)
                    Spacer()
                    Button("Réglages Micro") {
                        viewModel.openMicrophoneSettings()
                    }
                }

                HStack {
                    Label(
                        viewModel.hasAccessibilityPermission ? "Accessibilité autorisée" : "Accessibilité requise",
                        systemImage: viewModel.hasAccessibilityPermission ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(viewModel.hasAccessibilityPermission ? .green : .orange)
                    Spacer()
                    Button("Réglages Accessibilité") {
                        viewModel.requestAccessibilityPermission()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showChangePassword) {
            MacChangePasswordView(viewModel: viewModel)
        }
        .sheet(isPresented: $showAdminAccounts) {
            MacServerAccountsView(viewModel: viewModel)
        }
        .navigationTitle("Réglages")
        .onAppear {
            launchAtLogin = viewModel.launchAtLoginEnabled
            serverURLDraft = viewModel.settings.resolvedTalkflowServerBaseURL
            viewModel.refreshPermissions()
        }
        .task {
            if viewModel.isServerLoggedIn {
                await viewModel.refreshServerAccount()
            }
        }
    }

    private var accountSection: some View {
        Section("Compte TalkFlow") {
            if viewModel.isServerLoggedIn {
                if let user = viewModel.serverUser {
                    LabeledContent("Connecté") {
                        Text(user.email)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
                HStack {
                    Button("Changer le mot de passe") {
                        showChangePassword = true
                    }
                    if viewModel.serverUser?.isAdmin == true {
                        Button("Comptes (admin)") {
                            showAdminAccounts = true
                        }
                    }
                    Spacer()
                    Button("Déconnexion", role: .destructive) {
                        Task {
                            serverBusy = true
                            defer { serverBusy = false }
                            await viewModel.logoutFromServer()
                        }
                    }
                    .disabled(serverBusy)
                }
            } else {
                Text("Connecte-toi avec ton compte TalkFlow pour dicter et synchroniser l'historique.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Email", text: $serverEmail)
                SecureField("Mot de passe", text: $serverPassword)
                    .onSubmit { Task { await macLogin() } }
                Button("Se connecter") {
                    Task { await macLogin() }
                }
                .disabled(serverBusy || serverEmail.isEmpty || serverPassword.isEmpty)
            }

            DisclosureGroup("Serveur") {
                TextField("URL du serveur", text: $serverURLDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { commitServerURL() }
                HStack {
                    Button("Tester la connexion") {
                        commitServerURL()
                        Task { await viewModel.testConnection() }
                    }
                    .disabled(!viewModel.isServerLoggedIn || viewModel.connectionTestState == .testing)

                    switch viewModel.connectionTestState {
                    case .idle:
                        EmptyView()
                    case .testing:
                        ProgressView().controlSize(.small)
                    case .success:
                        Label("Connecté", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    case .failure(let message):
                        Label(message, systemImage: "xmark.circle.fill")
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    }
                }
            }

            if let serverFeedback {
                Text(serverFeedback)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func commitServerURL() {
        let trimmed = serverURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        viewModel.settings.talkflowServerBaseURL = trimmed.isEmpty
            ? TranscriptionSettings.defaultTalkflowServerBaseURL
            : trimmed
    }

    private func macLogin() async {
        serverBusy = true
        serverFeedback = nil
        defer { serverBusy = false }
        do {
            commitServerURL()
            try await viewModel.loginToServer(email: serverEmail, password: serverPassword)
            serverPassword = ""
            serverFeedback = "Connecté."
            await viewModel.testConnection()
        } catch {
            serverFeedback = error.localizedDescription
        }
    }
}
