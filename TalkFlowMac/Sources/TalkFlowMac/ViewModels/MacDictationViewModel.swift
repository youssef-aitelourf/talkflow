import AppKit
import AVFoundation
import Foundation
import Observation
import ServiceManagement
import TalkFlowCore
import UniformTypeIdentifiers

enum MacDictationState: Equatable {
    case idle
    case recording(handsFree: Bool)
    case transcribing

    var isRecording: Bool {
        if case .recording = self { return true }
        return false
    }

    var isHandsFree: Bool {
        if case .recording(let handsFree) = self { return handsFree }
        return false
    }
}

enum MacConnectionTestState: Equatable {
    case idle
    case testing
    case success
    case failure(String)
}

@MainActor
@Observable
final class MacDictationViewModel {
    let recorder = MacAudioRecorder()
    let hotkeyMonitor = GlobalHotkeyMonitor()
    private let textInjector = TextInjector()
    private let secretStore: any SecretStoring
    private let client: TranscriptionClient
    private let historyStore: TranscriptionHistoryStore
    private let pendingAudioStore: PendingAudioStore
    private let settingsStore: TranscriptionSettingsStore
    private let serverAccountStore: ServerAccountSnapshotStore
    private let statsCacheStore: ServerStatsCacheStore

    private static let hotkeyPresetKey = "talkflow.mac.hotkeyPreset.v1"
    private static let serverAccountDefaultsKey = "talkflow.mac.serverAccount.user.v1"
    private static let autoStopSilenceKey = "talkflow.mac.autoStopSilence.v1"
    private static let apiKeysPurgedKey = "talkflow.mac.serverOnlyAPIKeysPurged.v1"

    var settings: TranscriptionSettings {
        didSet {
            settingsStore.save(settings)
        }
    }

    var hotkeyPreset: MacHotkeyPreset {
        didSet {
            UserDefaults.standard.set(hotkeyPreset.rawValue, forKey: Self.hotkeyPresetKey)
            hotkeyMonitor.preset = hotkeyPreset
        }
    }

    var autoStopOnSilenceInHandsFree: Bool {
        didSet {
            UserDefaults.standard.set(autoStopOnSilenceInHandsFree, forKey: Self.autoStopSilenceKey)
        }
    }

    private(set) var state: MacDictationState = .idle
    private(set) var history: [TranscriptionRecord]
    private(set) var pendingAudios: [PendingAudioRecord]
    private(set) var retryingPendingID: UUID?
    private(set) var currentText: String = ""
    private(set) var hudToastMessage: String?
    private(set) var hudToastIsError: Bool = false
    private(set) var isServerLoggedIn: Bool = false
    private(set) var serverUser: ServerUser?
    private(set) var serverStats: ServerStats?
    private(set) var isLoadingStats: Bool = false
    private(set) var statsErrorMessage: String?
    /// Tab the main window should show (set by the menu bar "Se connecter" entry).
    var requestedTab: MacSidebarTab?
    private(set) var hasMicrophonePermission: Bool = false
    private(set) var hasAccessibilityPermission: Bool = false
    private(set) var isEventTapActive: Bool = false
    var connectionTestState: MacConnectionTestState = .idle
    var dictionaryImportBanner: String?

    private var toastClearTask: Task<Void, Never>?
    private var permissionPollTask: Task<Void, Never>?
    private var hudController: FloatingHUDController?
    private var cachedServerToken: String?
    /// Localized name of the frontmost app when the current dictation started.
    private var dictationTargetApp: String?

    init(
        secretStore: any SecretStoring = KeychainSecretStore(service: "com.youssef.talkflow.mac"),
        client: TranscriptionClient = TranscriptionClient(),
        historyStore: TranscriptionHistoryStore = TranscriptionHistoryStore(),
        pendingAudioStore: PendingAudioStore = PendingAudioStore(),
        settingsStore: TranscriptionSettingsStore = TranscriptionSettingsStore(),
        serverAccountStore: ServerAccountSnapshotStore = ServerAccountSnapshotStore(
            userKey: MacDictationViewModel.serverAccountDefaultsKey
        ),
        statsCacheStore: ServerStatsCacheStore = ServerStatsCacheStore(key: "talkflow.mac.serverStats.cache.v1")
    ) {
        self.statsCacheStore = statsCacheStore
        self.secretStore = secretStore
        self.serverAccountStore = serverAccountStore
        self.client = client
        self.historyStore = historyStore
        self.pendingAudioStore = pendingAudioStore
        self.settingsStore = settingsStore
        var loadedSettings = settingsStore.load()
        Self.applyAccountOnlyMode(
            settings: &loadedSettings,
            settingsStore: settingsStore,
            secretStore: secretStore
        )
        self.settings = loadedSettings
        self.history = historyStore.load()
        self.pendingAudios = pendingAudioStore.load()

        if let rawPreset = UserDefaults.standard.string(forKey: Self.hotkeyPresetKey),
           let savedPreset = MacHotkeyPreset(rawValue: rawPreset) {
            self.hotkeyPreset = savedPreset
        } else {
            self.hotkeyPreset = .fnGlobe
        }

        if UserDefaults.standard.object(forKey: Self.autoStopSilenceKey) != nil {
            self.autoStopOnSilenceInHandsFree = UserDefaults.standard.bool(forKey: Self.autoStopSilenceKey)
        } else {
            self.autoStopOnSilenceInHandsFree = true
        }

        serverUser = serverAccountStore.loadUser()
        serverStats = statsCacheStore.load()
        refreshLoginState()
        refreshPermissions()
        configureHotkeys()
    }

    func attachHUD(_ controller: FloatingHUDController) {
        self.hudController = controller
        syncHUDVisibility()
    }

    func startServices() {
        refreshPermissions()
        hotkeyMonitor.preset = hotkeyPreset
        hotkeyMonitor.start()
        isEventTapActive = hotkeyMonitor.isUsingEventTap
        startPermissionWatcherIfNeeded()
        Task {
            await refreshServerAccount()
            await refreshServerHistory()
        }
    }

    func stopServices() {
        permissionPollTask?.cancel()
        permissionPollTask = nil
        hotkeyMonitor.stop()
        if state.isRecording {
            recorder.cancelRecording()
            state = .idle
        }
    }

    // MARK: - Computed Helpers

    var launchAtLoginEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            showToast("Lancement au démarrage indisponible (installe dans /Applications)", isError: true)
        }
    }

    // MARK: - Permissions

    func refreshPermissions() {
        hasMicrophonePermission = (MacAudioRecorder.authorizationStatus == .authorized)
        let trusted = TextInjector.isAccessibilityTrusted
        let accessibilityJustGranted = trusted && !hasAccessibilityPermission
        hasAccessibilityPermission = trusted

        if accessibilityJustGranted && !hotkeyMonitor.isUsingEventTap {
            hotkeyMonitor.start()
        }
        isEventTapActive = hotkeyMonitor.isUsingEventTap
    }

    func requestMicrophonePermission() async {
        _ = await recorder.requestPermission()
        refreshPermissions()
    }

    func requestAccessibilityPermission() {
        TextInjector.requestAccessibilityPrompt()
        openAccessibilitySettings()
        startPermissionWatcherIfNeeded()
    }

    func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func openKeyboardSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    private func startPermissionWatcherIfNeeded() {
        permissionPollTask?.cancel()
        guard !hasAccessibilityPermission || !hasMicrophonePermission else { return }
        permissionPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self else { break }
                self.refreshPermissions()
                if self.hasAccessibilityPermission && self.hasMicrophonePermission {
                    break
                }
            }
        }
    }

    // MARK: - Hotkey Wiring

    private func configureHotkeys() {
        hotkeyMonitor.preset = hotkeyPreset
        hotkeyMonitor.onStartRecording = { [weak self] handsFree in
            guard let self else { return }
            Task { @MainActor in
                await self.startRecording(handsFree: handsFree)
            }
        }
        hotkeyMonitor.onPromoteToHandsFree = { [weak self] in
            guard let self, self.state.isRecording else { return }
            self.state = .recording(handsFree: true)
            if self.autoStopOnSilenceInHandsFree {
                self.recorder.enableSilenceAutoStop()
            }
            self.syncHUDVisibility()
        }
        hotkeyMonitor.onStopAndTranscribe = { [weak self] in
            self?.stopAndTranscribe()
        }
        hotkeyMonitor.onCancelRecording = { [weak self] in
            self?.cancelRecording()
        }
    }

    // MARK: - Dictation Lifecycle

    func toggleManualRecording() {
        switch state {
        case .idle:
            Task { @MainActor in
                await startRecording(handsFree: true)
            }
        case .recording:
            hotkeyMonitor.notifyExternalStop()
            stopAndTranscribe()
        case .transcribing:
            break
        }
    }

    func startRecording(handsFree: Bool) async {
        guard state == .idle else {
            hotkeyMonitor.notifyExternalStop()
            return
        }
        clearToast()

        guard isServerLoggedIn else {
            hotkeyMonitor.notifyExternalStop()
            showToast("Se connecter — ouvre TalkFlow › Réglages › Compte", isError: true)
            return
        }
        dictationTargetApp = NSWorkspace.shared.frontmostApplication?.localizedName

        let granted = await recorder.requestPermission()
        refreshPermissions()
        guard granted else {
            hotkeyMonitor.notifyExternalStop()
            showToast("Autorise le micro dans Réglages Système", isError: true)
            return
        }

        do {
            try recorder.startRecording(
                maxDurationSeconds: settings.maxRecordingSeconds,
                autoStopOnSilence: handsFree && autoStopOnSilenceInHandsFree
            ) { [weak self] reason in
                guard let self else { return }
                self.hotkeyMonitor.notifyExternalStop()
                if reason == .initialSilence {
                    self.cancelRecording(toast: "Aucune voix détectée")
                } else {
                    self.stopAndTranscribe()
                }
            }
            state = .recording(handsFree: handsFree)
            syncHUDVisibility()
        } catch {
            hotkeyMonitor.notifyExternalStop()
            showToast(error.localizedDescription, isError: true)
        }
    }

    func stopAndTranscribe() {
        guard state.isRecording else { return }
        hotkeyMonitor.notifyExternalStop()

        let audio: MacRecordedAudio
        do {
            audio = try recorder.stopRecording()
        } catch {
            state = .idle
            syncHUDVisibility()
            if case MacAudioRecorderError.emptyAudio = error {
                showToast("Audio trop court", isError: false)
            } else {
                showToast(error.localizedDescription, isError: true)
            }
            return
        }

        state = .transcribing
        syncHUDVisibility()

        let provider = TranscriptionProvider.talkflowServer
        let model = settings.activeModel
        let style = settings.style
        let prompt = settings.effectiveSystemPrompt
        let targetApp = dictationTargetApp

        Task { @MainActor [weak self] in
            guard let self else { return }
            let apiKey = self.serverToken()
            do {
                let output = try await self.client.transcribeDetailed(
                    audioData: audio.data,
                    audioFormat: "wav",
                    provider: provider,
                    model: model,
                    apiKey: apiKey,
                    systemPrompt: prompt,
                    baseURL: self.settings.resolvedTalkflowServerBaseURL,
                    style: style,
                    device: "macos",
                    durationSeconds: audio.durationSeconds,
                    app: targetApp
                )
                let text = output.text
                self.currentText = text
                let record = TranscriptionRecord(
                    id: output.serverRecordID.map(ServerHistoryMapper.uuid(from:)) ?? UUID(),
                    text: text,
                    durationSeconds: audio.durationSeconds,
                    provider: provider,
                    model: model,
                    style: style,
                    serverID: output.serverRecordID
                )
                self.history = self.historyStore.append(record)
                self.state = .idle
                Task { await self.refreshServerHistory() }

                let injection = self.textInjector.inject(text)
                switch injection {
                case .insertedDirectly, .pastedDirectly:
                    self.syncHUDVisibility()
                case .copiedToClipboardOnly:
                    self.showToast("Copié — fais ⌘V (active Accessibilité pour coller auto)", isError: false)
                }
            } catch {
                self.handleServerSessionError(error)
                self.pendingAudioStore.save(
                    audioData: audio.data,
                    durationSeconds: audio.durationSeconds,
                    style: style,
                    audioFormat: "wav",
                    lastError: error.localizedDescription,
                    sourceWasKeyboard: false
                )
                self.pendingAudios = self.pendingAudioStore.load()
                self.state = .idle
                self.showToast("Audio sauvé (Réessayer dans Historique)", isError: true)
            }
        }
    }

    func cancelRecording(toast: String? = nil) {
        if state.isRecording {
            recorder.cancelRecording()
        }
        hotkeyMonitor.notifyExternalStop()
        state = .idle
        if let toast {
            showToast(toast, isError: false)
        } else {
            syncHUDVisibility()
        }
    }

    // MARK: - Account, Dictionary, Snippets, History

    private static func applyAccountOnlyMode(
        settings: inout TranscriptionSettings,
        settingsStore: TranscriptionSettingsStore,
        secretStore: any SecretStoring
    ) {
        var needsSave = false
        if settings.provider != .talkflowServer {
            settings.provider = .talkflowServer
            needsSave = true
        }
        if !UserDefaults.standard.bool(forKey: apiKeysPurgedKey) {
            for provider in [TranscriptionProvider.googleAIStudio, .openRouter] {
                try? secretStore.deleteSecret(for: provider.keychainAccount)
            }
            UserDefaults.standard.set(true, forKey: apiKeysPurgedKey)
        }
        if needsSave {
            settingsStore.save(settings)
        }
    }

    /// Session token of the TalkFlow account (Keychain account `apiKey.talkflowServer`).
    private func serverToken() -> String {
        if let cachedServerToken {
            return cachedServerToken
        }
        let token = (try? secretStore.readSecret(for: TranscriptionProvider.talkflowServer.keychainAccount)) ?? ""
        cachedServerToken = token
        return token
    }

    func refreshLoginState() {
        isServerLoggedIn = !serverToken().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func testConnection() async {
        connectionTestState = .testing
        do {
            try await client.testConnection(
                provider: .talkflowServer,
                model: settings.activeModel,
                apiKey: serverToken(),
                baseURL: settings.resolvedTalkflowServerBaseURL
            )
            connectionTestState = .success
        } catch {
            handleServerSessionError(error)
            connectionTestState = .failure(error.localizedDescription)
        }
    }

    /// Reloads the account (`/v1/auth/me`) so Settings shows it even without a cached snapshot.
    func refreshServerAccount() async {
        guard let token = try? requireServerToken() else { return }
        do {
            let me = try await client.talkFlowServerAPI.fetchMe(
                baseURL: settings.resolvedTalkflowServerBaseURL,
                token: token
            )
            serverUser = me.user
            serverAccountStore.saveUser(me.user)
            applyServerProfileModel(me.profile)
        } catch {
            handleServerSessionError(error)
        }
    }

    func loginToServer(email: String, password: String) async throws {
        let deviceName = Host.current().localizedName ?? "Mac TalkFlow"
        let session = try await client.talkFlowServerAPI.login(
            baseURL: settings.resolvedTalkflowServerBaseURL,
            email: email,
            password: password,
            deviceName: deviceName
        )
        try applyServerSession(session)
    }

    func logoutFromServer() async {
        let token = serverToken()
        if !token.isEmpty {
            try? await client.talkFlowServerAPI.logout(
                baseURL: settings.resolvedTalkflowServerBaseURL,
                token: token
            )
        }
        clearServerSession()
    }

    func changeServerPassword(current: String, new: String) async throws {
        let baseURL = settings.resolvedTalkflowServerBaseURL
        try await withServerToken { token in
            try await self.client.talkFlowServerAPI.changePassword(
                baseURL: baseURL,
                token: token,
                currentPassword: current,
                newPassword: new
            )
        }
    }

    func fetchServerModelCatalog() async throws -> ServerModelsListResponse {
        let baseURL = settings.resolvedTalkflowServerBaseURL
        return try await withServerToken { token in
            try await self.client.talkFlowServerAPI.listModels(baseURL: baseURL, token: token)
        }
    }

    func selectServerTranscriptionModel(id: String) async throws {
        let baseURL = settings.resolvedTalkflowServerBaseURL
        let profile = try await withServerToken { token in
            try await self.client.talkFlowServerAPI.updateProfileModel(baseURL: baseURL, token: token, model: id)
        }
        applyServerProfileModel(profile)
        if settings.model(for: .talkflowServer) != id {
            settings.setModel(id, for: .talkflowServer)
        }
    }

    private func applyServerSession(_ session: ServerSession) throws {
        try secretStore.saveSecret(session.accessToken, for: TranscriptionProvider.talkflowServer.keychainAccount)
        cachedServerToken = session.accessToken
        serverUser = session.user
        serverAccountStore.saveUser(session.user)
        applyServerProfileModel(session.profile)
        refreshLoginState()
        connectionTestState = .idle
        Task {
            await refreshServerHistory()
            await refreshServerStats()
        }
    }

    private func applyServerProfileModel(_ profile: ServerUserProfile) {
        guard let model = profile.model?.trimmingCharacters(in: .whitespacesAndNewlines),
              !model.isEmpty
        else {
            return
        }
        settings.setModel(model, for: .talkflowServer)
    }

    private func clearServerSession() {
        try? secretStore.deleteSecret(for: TranscriptionProvider.talkflowServer.keychainAccount)
        cachedServerToken = ""
        serverUser = nil
        serverAccountStore.clear()
        statsCacheStore.clear()
        serverStats = nil
        statsErrorMessage = nil
        historyStore.removeAll()
        history = []
        currentText = ""
        refreshLoginState()
        connectionTestState = .idle
    }

    /// Runs an authenticated server call; a 401 clears the session before rethrowing.
    private func withServerToken<T>(_ operation: (String) async throws -> T) async throws -> T {
        let token = try requireServerToken()
        do {
            return try await operation(token)
        } catch {
            handleServerSessionError(error)
            throw error
        }
    }

    private func requireServerToken() throws -> String {
        let trimmed = serverToken().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TranscriptionError.missingAPIKey(.talkflowServer)
        }
        return trimmed
    }

    private func handleServerSessionError(_ error: Error) {
        if case TranscriptionError.sessionExpired(.talkflowServer) = error {
            clearServerSession()
        }
    }

    func addDictionaryWord(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !settings.customDictionary.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            settings.customDictionary.append(trimmed)
        }
    }

    func removeDictionaryWord(_ word: String) {
        settings.customDictionary.removeAll { $0 == word }
    }

    func importMacOSLocalDictionary() {
        let words = MacLocalBootstrap.readMacOSLocalDictionaryWords()
        guard !words.isEmpty else {
            dictionaryImportBanner = "Aucun mot trouvé dans ~/Library/Spelling/LocalDictionary."
            return
        }
        var added = 0
        for word in words {
            if !settings.customDictionary.contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) {
                settings.customDictionary.append(word)
                added += 1
            }
        }
        dictionaryImportBanner = added > 0
            ? "\(added) mot(s) importé(s) depuis ton dictionnaire macOS."
            : "Tous les mots de ton dictionnaire macOS (\(words.count)) sont déjà présents."
    }

    func addSnippet(trigger: String, expansion: String) {
        let t = trigger.trimmingCharacters(in: .whitespacesAndNewlines)
        let e = expansion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !e.isEmpty else { return }
        settings.snippets.append(VoiceSnippet(trigger: t, expansion: e))
    }

    func deleteSnippet(id: UUID) {
        settings.snippets.removeAll { $0.id == id }
    }

    func copyToClipboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    func refreshServerHistory() async {
        guard isServerLoggedIn else { return }
        let token = serverToken()
        do {
            let response = try await client.talkFlowServerAPI.listHistory(
                baseURL: settings.resolvedTalkflowServerBaseURL,
                token: token,
                limit: 200,
                offset: 0
            )
            let records = response.items.compactMap { ServerHistoryMapper.transcriptionRecord(from: $0) }
            history = historyStore.mergeWithServer(records)
        } catch {
            handleServerSessionError(error)
        }
    }

    func deleteHistoryRecord(id: UUID) {
        guard let record = history.first(where: { $0.id == id }) else { return }
        guard let serverID = record.serverID else {
            history = historyStore.delete(id: id)
            return
        }
        let baseURL = settings.resolvedTalkflowServerBaseURL
        Task { @MainActor in
            do {
                try await withServerToken { token in
                    try await self.client.talkFlowServerAPI.deleteHistoryItem(baseURL: baseURL, token: token, id: serverID)
                }
                history = historyStore.delete(id: id)
            } catch TranscriptionError.serverError(statusCode: 404, _) {
                history = historyStore.delete(id: id)
            } catch {
                showToast("Suppression impossible : \(error.localizedDescription)", isError: true)
            }
        }
    }

    /// Deletes the whole history on the server, then locally. Kept rows stay on this Mac only.
    func clearHistory() {
        let baseURL = settings.resolvedTalkflowServerBaseURL
        Task { @MainActor in
            do {
                if isServerLoggedIn {
                    try await withServerToken { token in
                        try await self.client.talkFlowServerAPI.clearHistory(baseURL: baseURL, token: token)
                    }
                }
                history = historyStore.clear()
            } catch {
                showToast("Impossible de vider l'historique : \(error.localizedDescription)", isError: true)
            }
        }
    }

    /// Fetches `/v1/stats` for the current account; keeps the cached response when offline.
    func refreshServerStats() async {
        guard isServerLoggedIn else {
            serverStats = nil
            statsErrorMessage = nil
            return
        }
        guard !isLoadingStats else { return }
        isLoadingStats = true
        defer { isLoadingStats = false }
        do {
            let fresh = try await client.talkFlowServerAPI.fetchStats(
                baseURL: settings.resolvedTalkflowServerBaseURL,
                token: serverToken(),
                timeZone: .current,
                days: 30
            )
            serverStats = fresh
            statsCacheStore.save(fresh)
            statsErrorMessage = nil
        } catch {
            handleServerSessionError(error)
            statsErrorMessage = error.localizedDescription
        }
    }

    func listAdminUsers() async throws -> [AdminUserSummary] {
        let baseURL = settings.resolvedTalkflowServerBaseURL
        return try await withServerToken { token in
            try await self.client.talkFlowServerAPI.listAdminUsers(baseURL: baseURL, token: token)
        }
    }

    func createAdminUser(email: String, displayName: String) async throws -> AdminCreateUserResponse {
        let baseURL = settings.resolvedTalkflowServerBaseURL
        return try await withServerToken { token in
            try await self.client.talkFlowServerAPI.createAdminUser(
                baseURL: baseURL,
                token: token,
                email: email,
                displayName: displayName
            )
        }
    }

    func patchAdminUser(id: String, disabled: Bool? = nil, resetPassword: Bool? = nil) async throws -> AdminPatchUserResponse {
        let baseURL = settings.resolvedTalkflowServerBaseURL
        return try await withServerToken { token in
            try await self.client.talkFlowServerAPI.patchAdminUser(
                baseURL: baseURL,
                token: token,
                userID: id,
                disabled: disabled,
                resetPassword: resetPassword
            )
        }
    }

    func retryPendingAudio(_ pending: PendingAudioRecord) async {
        guard retryingPendingID == nil else { return }
        guard let audioData = pendingAudioStore.readAudioData(for: pending.id) else {
            pendingAudios = pendingAudioStore.delete(id: pending.id)
            return
        }

        retryingPendingID = pending.id
        defer { retryingPendingID = nil }

        let provider = TranscriptionProvider.talkflowServer
        let model = settings.activeModel
        let prompt = pending.style.buildSystemPrompt(
            customDictionary: settings.customDictionary,
            snippets: settings.snippets,
            customInstructions: settings.customInstructions
        )
        let apiKey = serverToken()

        do {
            let output = try await client.transcribeDetailed(
                audioData: audioData,
                audioFormat: pending.audioFormat,
                provider: provider,
                model: model,
                apiKey: apiKey,
                systemPrompt: prompt,
                baseURL: settings.resolvedTalkflowServerBaseURL,
                style: pending.style,
                device: "macos",
                durationSeconds: pending.durationSeconds
            )
            let text = output.text
            currentText = text
            let record = TranscriptionRecord(
                id: output.serverRecordID.map(ServerHistoryMapper.uuid(from:)) ?? UUID(),
                text: text,
                durationSeconds: pending.durationSeconds,
                provider: provider,
                model: model,
                style: pending.style,
                serverID: output.serverRecordID
            )
            history = historyStore.append(record)
            Task { await refreshServerHistory() }
            pendingAudios = pendingAudioStore.delete(id: pending.id)
            copyToClipboard(text)
            showToast("Dictée récupérée et copiée", isError: false)
        } catch {
            handleServerSessionError(error)
            pendingAudios = pendingAudioStore.updateError(id: pending.id, message: error.localizedDescription)
            showToast(error.localizedDescription, isError: true)
        }
    }

    func deletePendingAudio(id: UUID) {
        pendingAudios = pendingAudioStore.delete(id: id)
    }

    func exportHistoryJSON() {
        guard let data = try? TranscriptionHistoryExporter.exportJSONData(records: history) else {
            showToast("Erreur lors de la génération du JSON", isError: true)
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        let dateStr = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        panel.nameFieldStringValue = "talkflow-historique-\(dateStr).json"

        if panel.runModal() == .OK, let url = panel.url {
            do {
                try data.write(to: url, options: .atomic)
                showToast("Historique exporté en JSON", isError: false)
            } catch {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    // MARK: - HUD Helpers

    private func showToast(_ message: String, isError: Bool) {
        hudToastMessage = message
        hudToastIsError = isError
        syncHUDVisibility()

        toastClearTask?.cancel()
        toastClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled, let self else { return }
            self.hudToastMessage = nil
            self.syncHUDVisibility()
        }
    }

    private func clearToast() {
        toastClearTask?.cancel()
        toastClearTask = nil
        hudToastMessage = nil
        hudToastIsError = false
    }

    private func syncHUDVisibility() {
        let shouldShow = (state != .idle) || (hudToastMessage != nil)
        if shouldShow {
            hudController?.show()
        } else {
            hudController?.hide()
        }
    }
}
