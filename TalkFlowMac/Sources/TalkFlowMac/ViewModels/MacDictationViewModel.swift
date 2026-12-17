import AppKit
import AVFoundation
import Foundation
import Observation
import ServiceManagement
import TalkFlowCore
import UniformTypeIdentifiers

enum MacDictationState: Equatable {
    case idle
    case starting(handsFree: Bool)
    case recording(handsFree: Bool)
    case transcribing

    var isStarting: Bool {
        if case .starting = self { return true }
        return false
    }

    var isRecording: Bool {
        if case .recording = self { return true }
        return false
    }

    var isHandsFree: Bool {
        switch self {
        case .starting(let handsFree), .recording(let handsFree):
            return handsFree
        case .idle, .transcribing:
            return false
        }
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
    private static let pendingAudioAppsKey = "talkflow.mac.pendingAudioApps.v1"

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
    private(set) var availableServerModels: [ServerModel] = []
    private(set) var serverStats: ServerStats?
    private(set) var isLoadingStats: Bool = false
    private(set) var isLoadingHistory: Bool = false
    private(set) var statsErrorMessage: String?
    /// Tab the main window should show (set by the menu bar "Se connecter" entry).
    var requestedTab: MacSidebarTab?
    private(set) var hasMicrophonePermission: Bool = false
    private(set) var hasAccessibilityPermission: Bool = false
    private(set) var isEventTapActive: Bool = false
    var connectionTestState: MacConnectionTestState = .idle
    var dictionaryImportBanner: String?

    private var toastClearTask: Task<Void, Never>?
    var onClearServerSession: (() -> Void)?
    private var permissionPollTask: Task<Void, Never>?
    private var transcriptionTask: Task<Void, Never>?
    private var startGeneration: UInt64 = 0
    private var transcriptionGeneration: UInt64 = 0
    private var activePendingAudioID: UUID?
    private var hudController: FloatingHUDController?
    private var cachedServerToken: String?
    /// Localized name of the frontmost app when the current dictation started.
    private var dictationTargetApp: String?
    @ObservationIgnored nonisolated(unsafe) private var appActiveObserver: NSObjectProtocol?

    deinit {
        if let appActiveObserver {
            NotificationCenter.default.removeObserver(appActiveObserver)
        }
    }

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
        recorder.prepareIfAuthorized()
        hotkeyMonitor.preset = hotkeyPreset
        hotkeyMonitor.start()
        isEventTapActive = hotkeyMonitor.isUsingEventTap
        installAppActiveObserver()
        startPermissionWatcherIfNeeded()
        Task {
            await refreshServerAccount()
            await refreshServerHistory()
        }
    }

    func stopServices() {
        if let appActiveObserver {
            NotificationCenter.default.removeObserver(appActiveObserver)
            self.appActiveObserver = nil
        }
        permissionPollTask?.cancel()
        permissionPollTask = nil
        startGeneration &+= 1
        transcriptionGeneration &+= 1
        transcriptionTask?.cancel()
        transcriptionTask = nil
        activePendingAudioID = nil
        hotkeyMonitor.stop()
        if state.isRecording {
            recorder.cancelRecording()
        }
        recorder.teardownEngine()
        state = .idle
    }

    // MARK: - Computed Helpers

    var launchAtLoginEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    @discardableResult
    func setLaunchAtLogin(_ enabled: Bool) -> Bool {
        guard enabled != launchAtLoginEnabled else {
            return launchAtLoginEnabled
        }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            showToast("Lancement au démarrage indisponible (installe dans /Applications)", isError: true)
        }
        return launchAtLoginEnabled
    }

    // MARK: - Permissions

    func refreshPermissions() {
        let micAuthorized = (MacAudioRecorder.authorizationStatus == .authorized)
        hasMicrophonePermission = micAuthorized
        if micAuthorized {
            recorder.prepareIfAuthorized()
        }
        let trusted = TextInjector.isAccessibilityTrusted
        let accessibilityJustGranted = trusted && !hasAccessibilityPermission
        hasAccessibilityPermission = trusted

        if accessibilityJustGranted && !hotkeyMonitor.isUsingEventTap {
            hotkeyMonitor.start()
        }
        isEventTapActive = hotkeyMonitor.isUsingEventTap
    }

    func requestMicrophonePermission() async {
        switch MacAudioRecorder.authorizationStatus {
        case .denied, .restricted:
            openMicrophoneSettings()
            startPermissionWatcherIfNeeded()
        case .notDetermined:
            let granted = await recorder.requestPermission()
            refreshPermissions()
            if !granted {
                openMicrophoneSettings()
                startPermissionWatcherIfNeeded()
            }
        case .authorized:
            refreshPermissions()
        @unknown default:
            openMicrophoneSettings()
            startPermissionWatcherIfNeeded()
        }
    }

    private func installAppActiveObserver() {
        if let appActiveObserver {
            NotificationCenter.default.removeObserver(appActiveObserver)
        }
        appActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshPermissions()
            }
        }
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
            self?.beginStartRecording(handsFree: handsFree)
        }
        hotkeyMonitor.onPromoteToHandsFree = { [weak self] in
            guard let self else { return }
            if case .starting(false) = self.state {
                self.state = .starting(handsFree: true)
                return
            }
            guard self.state.isRecording else { return }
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
        hotkeyMonitor.onEscapeWhileIdle = { [weak self] in
            guard let self else { return false }
            if self.state == .transcribing {
                self.cancelTranscription()
                return true
            }
            if self.state.isStarting {
                self.cancelRecording()
                return true
            }
            return false
        }
    }

    // MARK: - Dictation Lifecycle

    func toggleManualRecording() {
        switch state {
        case .idle:
            beginStartRecording(handsFree: true)
        case .starting:
            cancelRecording()
        case .recording:
            hotkeyMonitor.notifyExternalStop()
            stopAndTranscribe()
        case .transcribing:
            break
        }
    }

    private static func resolveDictationTargetApp() -> String? {
        guard let frontmost = NSWorkspace.shared.frontmostApplication else { return nil }
        if let ownBundleID = Bundle.main.bundleIdentifier,
           frontmost.bundleIdentifier == ownBundleID
        {
            return nil
        }
        if frontmost.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            return nil
        }
        return frontmost.localizedName
    }

    func beginStartRecording(handsFree: Bool) {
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
        dictationTargetApp = Self.resolveDictationTargetApp()

        startGeneration &+= 1
        let generation = startGeneration
        state = .starting(handsFree: handsFree)

        switch MacAudioRecorder.authorizationStatus {
        case .authorized:
            finishStartRecording(generation: generation, permissionGranted: true)
        case .denied, .restricted:
            finishStartRecording(generation: generation, permissionGranted: false)
        case .notDetermined:
            Task { @MainActor [weak self] in
                guard let self else { return }
                let granted = await self.recorder.requestPermission()
                self.finishStartRecording(generation: generation, permissionGranted: granted)
            }
        @unknown default:
            finishStartRecording(generation: generation, permissionGranted: false)
        }
    }

    private func finishStartRecording(generation: UInt64, permissionGranted: Bool) {
        refreshPermissions()
        guard generation == startGeneration, case .starting(let handsFree) = state else {
            return
        }
        guard permissionGranted else {
            state = .idle
            hotkeyMonitor.notifyExternalStop()
            syncHUDVisibility()
            showToast("Autorise le micro dans Réglages Système", isError: true)
            return
        }
        // In PTT mode, if the user released the trigger during the permission prompt, do not start an orphan recording
        if !handsFree && !hotkeyMonitor.isTriggerDown {
            state = .idle
            hotkeyMonitor.notifyExternalStop()
            syncHUDVisibility()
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
            state = .idle
            hotkeyMonitor.notifyExternalStop()
            syncHUDVisibility()
            showToast(error.localizedDescription, isError: true)
        }
    }

    func stopAndTranscribe() {
        if state.isStarting {
            startGeneration &+= 1
            hotkeyMonitor.notifyExternalStop()
            state = .idle
            syncHUDVisibility()
            return
        }
        guard state.isRecording else { return }
        hotkeyMonitor.notifyExternalStop()

        state = .transcribing
        syncHUDVisibility()

        let provider = TranscriptionProvider.talkflowServer
        let model = settings.activeModel
        let style = settings.style
        let prompt = settings.effectiveSystemPrompt
        let targetApp = dictationTargetApp

        transcriptionGeneration &+= 1
        let generation = transcriptionGeneration
        transcriptionTask?.cancel()

        transcriptionTask = Task { @MainActor [weak self] in
            guard let self else { return }

            let audio: MacRecordedAudio
            do {
                audio = try await self.recorder.stopRecording()
            } catch {
                guard generation == self.transcriptionGeneration, !Task.isCancelled else { return }
                self.transcriptionTask = nil
                self.state = .idle
                self.syncHUDVisibility()
                if case MacAudioRecorderError.emptyAudio = error {
                    self.showToast("Audio trop court", isError: false)
                } else {
                    self.showToast(error.localizedDescription, isError: true)
                }
                return
            }

            guard generation == self.transcriptionGeneration, !Task.isCancelled else { return }

            // Write-ahead: persist audio on disk before upload so a crash, cancel, or network failure never loses a dictation
            let pendingRecord = self.pendingAudioStore.save(
                audioData: audio.data,
                durationSeconds: audio.durationSeconds,
                style: style,
                audioFormat: "wav",
                lastError: "En attente de transcription…",
                sourceWasKeyboard: false
            )
            if let pendingRecord {
                self.savePendingApp(targetApp, for: pendingRecord.id)
                self.activePendingAudioID = pendingRecord.id
                self.pendingAudios = self.pendingAudioStore.load()
            }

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
                guard generation == self.transcriptionGeneration, !Task.isCancelled else { return }

                let text = output.text
                if let pendingRecord {
                    self.pendingAudios = self.pendingAudioStore.delete(id: pendingRecord.id)
                    self.removePendingApp(for: pendingRecord.id)
                }
                self.activePendingAudioID = nil
                self.transcriptionTask = nil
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
                Task {
                    await self.refreshServerHistory()
                    await self.refreshServerStats()
                }

                let injection = self.textInjector.inject(text)
                switch injection {
                case .insertedDirectly, .pastedDirectly:
                    self.syncHUDVisibility()
                case .copiedToClipboardOnly:
                    self.showToast("Copié — fais ⌘V (active Accessibilité pour coller auto)", isError: false)
                }
            } catch {
                if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                    if generation == self.transcriptionGeneration {
                        if let pendingRecord {
                            self.pendingAudios = self.pendingAudioStore.updateError(
                                id: pendingRecord.id,
                                message: "Transcription annulée"
                            )
                        }
                        self.activePendingAudioID = nil
                        self.transcriptionTask = nil
                        self.state = .idle
                        self.syncHUDVisibility()
                    }
                    return
                }
                guard generation == self.transcriptionGeneration else { return }
                self.handleServerSessionError(error)
                if let pendingRecord {
                    self.pendingAudios = self.pendingAudioStore.updateError(
                        id: pendingRecord.id,
                        message: error.localizedDescription
                    )
                } else {
                    let saved = self.pendingAudioStore.save(
                        audioData: audio.data,
                        durationSeconds: audio.durationSeconds,
                        style: style,
                        audioFormat: "wav",
                        lastError: error.localizedDescription,
                        sourceWasKeyboard: false
                    )
                    if let saved {
                        self.savePendingApp(targetApp, for: saved.id)
                    }
                    self.pendingAudios = self.pendingAudioStore.load()
                }
                self.activePendingAudioID = nil
                self.transcriptionTask = nil
                self.state = .idle
                self.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func cancelRecording(toast: String? = nil) {
        startGeneration &+= 1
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

    func cancelTranscription() {
        guard state == .transcribing else { return }
        transcriptionGeneration &+= 1
        transcriptionTask?.cancel()
        transcriptionTask = nil
        if recorder.isRecording {
            recorder.cancelRecording()
        }
        let hadPendingAudio = (activePendingAudioID != nil)
        if let activeID = activePendingAudioID {
            pendingAudios = pendingAudioStore.updateError(id: activeID, message: "Transcription annulée")
            activePendingAudioID = nil
        }
        hotkeyMonitor.notifyExternalStop()
        state = .idle
        showToast(
            hadPendingAudio ? "Transcription annulée — audio conservé" : "Transcription annulée",
            isError: false
        )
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

    /// Reads the stored session token or direct API key for the requested provider.
    func credential(for provider: TranscriptionProvider) -> String {
        if provider == .talkflowServer {
            return serverToken()
        }
        return (try? secretStore.readSecret(for: provider.keychainAccount)) ?? ""
    }

    /// Saves a direct-provider API key (Google AI Studio / OpenRouter) into the Keychain.
    func saveDirectAPIKey(_ key: String, for provider: TranscriptionProvider) throws {
        guard !provider.usesSessionToken else { return }
        try secretStore.saveSecret(key, for: provider.keychainAccount)
    }

    /// Handles a server session expiration from auxiliary features (e.g., Meetings).
    func handleAuxiliaryServerError(_ error: Error) {
        handleServerSessionError(error)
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
        let response = try await withServerToken { token in
            try await self.client.talkFlowServerAPI.listModels(baseURL: baseURL, token: token)
        }
        availableServerModels = response.models
        return response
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
        availableServerModels = []
        statsCacheStore.clear()
        serverStats = nil
        statsErrorMessage = nil
        historyStore.removeAll()
        history = []
        currentText = ""
        MeetingRecordStore().clearAll()
        onClearServerSession?()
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
        guard isServerLoggedIn, !isLoadingHistory else { return }
        isLoadingHistory = true
        defer { isLoadingHistory = false }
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
            removePendingApp(for: pending.id)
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
        let targetApp = pendingApp(for: pending.id)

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
                durationSeconds: pending.durationSeconds,
                app: targetApp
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
            Task {
                await refreshServerHistory()
                await refreshServerStats()
            }
            pendingAudios = pendingAudioStore.delete(id: pending.id)
            removePendingApp(for: pending.id)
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
        removePendingApp(for: id)
    }

    private func savePendingApp(_ app: String?, for id: UUID) {
        guard let app, !app.isEmpty else { return }
        var map = UserDefaults.standard.dictionary(forKey: Self.pendingAudioAppsKey) as? [String: String] ?? [:]
        map[id.uuidString] = app
        UserDefaults.standard.set(map, forKey: Self.pendingAudioAppsKey)
    }

    private func pendingApp(for id: UUID) -> String? {
        let map = UserDefaults.standard.dictionary(forKey: Self.pendingAudioAppsKey) as? [String: String]
        return map?[id.uuidString]
    }

    private func removePendingApp(for id: UUID) {
        guard var map = UserDefaults.standard.dictionary(forKey: Self.pendingAudioAppsKey) as? [String: String],
              map.removeValue(forKey: id.uuidString) != nil
        else { return }
        UserDefaults.standard.set(map, forKey: Self.pendingAudioAppsKey)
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
        let duration: Duration = isError ? .milliseconds(4500) : .milliseconds(2400)
        toastClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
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
        let shouldShow = state.isRecording || state == .transcribing || hudToastMessage != nil
        if shouldShow {
            hudController?.show()
        } else {
            hudController?.hide()
        }
    }
}
