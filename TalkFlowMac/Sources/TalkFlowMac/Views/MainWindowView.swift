import SwiftUI
import TalkFlowCore

enum MacSidebarTab: String, CaseIterable, Identifiable {
    case home = "Accueil"
    case history = "Historique"
    case dictionary = "Dictionnaire"
    case settings = "Réglages"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .home: "waveform"
        case .history: "clock"
        case .dictionary: "text.book.closed"
        case .settings: "gearshape"
        }
    }
}

struct MainWindowView: View {
    @Bindable var viewModel: MacDictationViewModel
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
            case .history:
                MacHistoryTabView(viewModel: viewModel)
            case .dictionary:
                MacDictionaryTabView(viewModel: viewModel)
            case .settings:
                MacSettingsTabView(viewModel: viewModel)
            }
        }
        .frame(minWidth: 740, minHeight: 520)
        .onAppear {
            viewModel.refreshPermissions()
        }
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
                statsRow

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
                        .fill(viewModel.isSignedIn ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(
                        viewModel.isSignedIn
                            ? "\(viewModel.currentUser?.email ?? "Connecté") · \(viewModel.settings.activeModel)"
                            : "Non connecté — ouvre Réglages pour te connecter"
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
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
            .disabled(viewModel.state == .transcribing)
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

    private var statsRow: some View {
        HStack(spacing: 14) {
            statTile(label: "Dictées", value: "\(viewModel.stats.totalDictations)")
            statTile(label: "Mots", value: "\(viewModel.stats.totalWords)")
            statTile(label: "Temps gagné", value: "\(viewModel.stats.estimatedSavedMinutes) min")
        }
    }

    private func statTile(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title2.bold())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.quaternary.opacity(0.35)))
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

    private var filtered: [TranscriptionRecord] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return viewModel.history }
        return viewModel.history.filter { $0.text.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Rechercher dans l'historique unifié…", text: $query)
                    .textFieldStyle(.roundedBorder)
                Button {
                    Task { await viewModel.syncFromCloud() }
                } label: {
                    if viewModel.isSyncingCloud {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Synchroniser", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(!viewModel.isSignedIn || viewModel.isSyncingCloud)

                if !viewModel.history.isEmpty {
                    Button {
                        viewModel.exportHistoryJSON()
                    } label: {
                        Label("Exporter JSON", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)

                    Button("Tout effacer", role: .destructive) {
                        viewModel.clearHistory()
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
                                    if let device = record.deviceDisplayName {
                                        Text("·")
                                        Text(device)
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
        .navigationTitle("Historique synchronisé")
        .onAppear {
            Task { await viewModel.syncCloudHistoryOnly() }
        }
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
    @State private var authMode = 0 // 0 = Connexion, 1 = Créer un compte
    @State private var emailInput = ""
    @State private var passwordInput = ""
    @State private var displayNameInput = ""
    @State private var inviteCodeInput = ""
    @State private var launchAtLogin = false

    var body: some View {
        Form {
            Section("Raccourcis clavier (Wispr Flow)") {
                Picker("Raccourci principal", selection: $viewModel.hotkeyPreset) {
                    ForEach(MacHotkeyPreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }

                Toggle("Arrêt automatique après 5 s de silence (mode Mains libres)", isOn: $viewModel.autoStopOnSilenceInHandsFree)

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

            Section("Compte TalkFlow & Synchro Cloud") {
                if let user = viewModel.currentUser, viewModel.isSignedIn {
                    HStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(Color.indigo.opacity(0.18))
                                .frame(width: 40, height: 40)
                            Text(user.initials)
                                .font(.subheadline.bold())
                                .foregroundStyle(.indigo)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(user.displayName)
                                .font(.headline)
                            Text(user.email)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Label("Synchronisé", systemImage: "checkmark.seal.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                    }
                    .padding(.vertical, 4)

                    HStack {
                        Button {
                            Task { await viewModel.syncFromCloud() }
                        } label: {
                            Label("Synchroniser maintenant", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .disabled(viewModel.isSyncingCloud)

                        if viewModel.isSyncingCloud {
                            ProgressView().controlSize(.small)
                        }

                        Spacer()

                        Button("Se déconnecter", role: .destructive) {
                            Task { await viewModel.logout() }
                        }
                    }
                } else {
                    Picker("Action", selection: $authMode) {
                        Text("Connexion").tag(0)
                        Text("Créer un compte").tag(1)
                    }
                    .pickerStyle(.segmented)

                    if authMode == 1 {
                        TextField("Prénom / Nom", text: $displayNameInput)
                    }

                    TextField("Email", text: $emailInput)
                    SecureField("Mot de passe (8 car. min.)", text: $passwordInput)

                    if authMode == 1 {
                        TextField("Code d'invitation (ex. TF-XXXX-XXXX)", text: $inviteCodeInput)
                    }

                    HStack {
                        Button(authMode == 0 ? "Se connecter" : "Créer mon compte") {
                            Task {
                                let ok: Bool
                                if authMode == 0 {
                                    ok = await viewModel.login(email: emailInput, password: passwordInput)
                                } else {
                                    ok = await viewModel.register(
                                        email: emailInput,
                                        password: passwordInput,
                                        displayName: displayNameInput,
                                        inviteCode: inviteCodeInput
                                    )
                                }
                                if ok {
                                    passwordInput = ""
                                    inviteCodeInput = ""
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(
                            viewModel.isAuthenticating
                                || emailInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || passwordInput.count < 8
                                || (authMode == 1 && inviteCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        )

                        if viewModel.isAuthenticating {
                            ProgressView().controlSize(.small)
                        }
                    }

                    if let authError = viewModel.authErrorMessage {
                        Text(authError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                TextField("URL du serveur VPS", text: $viewModel.settings.hostedAPIBaseURL)

                TextField(
                    "Modèle IA",
                    text: Binding(
                        get: { viewModel.settings.activeModel },
                        set: { viewModel.settings.setModel($0, for: .hostedAPI) }
                    )
                )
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
                        viewModel.setLaunchAtLogin(newValue)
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
        .navigationTitle("Réglages")
        .onAppear {
            launchAtLogin = viewModel.launchAtLoginEnabled
            viewModel.refreshPermissions()
        }
    }
}
