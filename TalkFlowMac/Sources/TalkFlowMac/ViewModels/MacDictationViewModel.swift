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
    private let accountStore: CloudAccountStore

    private static let hotkeyPresetKey = "talkflow.mac.hotkeyPreset.v1"
    private static let autoStopSilenceKey = "talkflow.mac.autoStopSilence.v1"

    var settings: TranscriptionSettings {
        didSet {
            settingsStore.save(settings)
            if oldValue.provider != settings.provider {
                refreshAPIKeyStatuses()
            }
            if !isApplyingCloudProfile && isSignedIn {
                let profileChanged = oldValue.style != settings.style
                    || oldValue.activeModel != settings.activeModel
                    || oldValue.customDictionary != settings.customDictionary
                    || oldValue.snippets != settings.snippets
                    || oldValue.customInstructions != settings.customInstructions
                if profileChanged {
                    scheduleProfileCloudPush()
                }
            }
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
    private(set) var apiKeyConfiguredByProvider: [TranscriptionProvider: Bool] = [:]
    private(set) var hasMicrophonePermission: Bool = false
    private(set) var hasAccessibilityPermission: Bool = false
    private(set) var isEventTapActive: Bool = false
    var connectionTestState: MacConnectionTestState = .idle
    var dictionaryImportBanner: String?
    private(set) var currentUser: CloudUser?
    private(set) var isAuthenticating: Bool = false
    private(set) var isSyncingCloud: Bool = false
    var authErrorMessage: String?

    private var toastClearTask: Task<Void, Never>?
    private var permissionPollTask: Task<Void, Never>?
    private var profilePushTask: Task<Void, Never>?
    private var isApplyingCloudProfile: Bool = false
    private var hudController: FloatingHUDController?
    private var cachedAPIKeys: [TranscriptionProvider: String] = [:]

    init(
        secretStore: any SecretStoring = KeychainSecretStore(service: "com.youssef.talkflow.mac"),
        client: TranscriptionClient = TranscriptionClient(),
        historyStore: TranscriptionHistoryStore = TranscriptionHistoryStore(),
        pendingAudioStore: PendingAudioStore = PendingAudioStore(),
        settingsStore: TranscriptionSettingsStore = TranscriptionSettingsStore(),
        accountStore: CloudAccountStore = CloudAccountStore()
    ) {
        self.secretStore = secretStore
        self.client = client
        self.historyStore = historyStore
        self.pendingAudioStore = pendingAudioStore
        self.settingsStore = settingsStore
        self.accountStore = accountStore
        self.settings = settingsStore.load()
        self.history = historyStore.load()
        self.pendingAudios = pendingAudioStore.load()
        self.currentUser = accountStore.loadUser()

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

        var loadedSettings = self.settings
        MacLocalBootstrap.syncHostedURLFromLocalEnvIfNeeded(settings: &loadedSettings)
        loadedSettings.provider = .hostedAPI
        if loadedSettings != self.settings {
            self.settings = loadedSettings
            settingsStore.save(loadedSettings)
        }
        refreshAPIKeyStatuses()
        refreshPermissions()
        configureHotkeys()
    }

    var isSignedIn: Bool {
        hasActiveAPIKey && currentUser != nil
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
        Task { @MainActor [weak self] in
            await self?.syncFromCloud()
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

    var hasActiveAPIKey: Bool {
        apiKeyConfiguredByProvider[settings.provider] == true
    }

    var stats: DictationStats {
        DictationStats(records: history)
    }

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

        guard isSignedIn else {
            hotkeyMonitor.notifyExternalStop()
            showToast("Connecte-toi à ton compte dans Réglages", isError: true)
            return
        }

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

        let provider = TranscriptionProvider.hostedAPI
        let model = settings.activeModel
        let style = settings.style
        let prompt = settings.effectiveSystemPrompt
        let baseURL = settings.hostedAPIBaseURL
        let dictionary = settings.customDictionary
        let snippets = settings.snippets
        let instructions = settings.customInstructions

        Task { @MainActor [weak self] in
            guard let self else { return }
            let apiKey = self.cachedAPIKey(for: provider)
            do {
                let text = try await self.client.transcribe(
                    audioData: audio.data,
                    audioFormat: "wav",
                    provider: provider,
                    model: model,
                    apiKey: apiKey,
                    systemPrompt: prompt,
                    baseURL: baseURL,
                    style: style,
                    customDictionary: dictionary,
                    snippets: snippets,
                    customInstructions: instructions,
                    device: "macos",
                    durationSeconds: audio.durationSeconds
                )
                self.currentText = text
                let record = TranscriptionRecord(
                    text: text,
                    durationSeconds: audio.durationSeconds,
                    provider: provider,
                    model: model,
                    style: style,
                    device: "macos"
                )
                self.history = self.historyStore.append(record)
                self.state = .idle
                Task { await self.syncCloudHistoryOnly() }

                let injection = self.textInjector.inject(text)
                switch injection {
                case .insertedDirectly, .pastedDirectly:
                    self.syncHUDVisibility()
                case .copiedToClipboardOnly:
                    self.showToast("Copié — fais ⌘V (active Accessibilité pour coller auto)", isError: false)
                }
            } catch {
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

    // MARK: - API Keys, Dictionary, Snippets, History

    private func cachedAPIKey(for provider: TranscriptionProvider) -> String {
        if let cached = cachedAPIKeys[provider] {
            return cached
        }
        let key = (try? secretStore.readSecret(for: provider.keychainAccount)) ?? ""
        cachedAPIKeys[provider] = key
        return key
    }

    func refreshAPIKeyStatuses() {
        var map: [TranscriptionProvider: Bool] = [:]
        for provider in TranscriptionProvider.allCases {
            let key = cachedAPIKey(for: provider)
            map[provider] = !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        apiKeyConfiguredByProvider = map
    }

    func maskedAPIKey(for provider: TranscriptionProvider) -> String {
        let key = cachedAPIKey(for: provider)
        guard !key.isEmpty else {
            return ""
        }
        if key.count <= 8 {
            return String(repeating: "•", count: key.count)
        }
        return "\(key.prefix(4))••••\(key.suffix(4))"
    }

    func saveAPIKey(_ rawKey: String, for provider: TranscriptionProvider) {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try? secretStore.deleteSecret(for: provider.keychainAccount)
            cachedAPIKeys[provider] = ""
        } else {
            try? secretStore.saveSecret(trimmed, for: provider.keychainAccount)
            cachedAPIKeys[provider] = trimmed
        }
        refreshAPIKeyStatuses()
        connectionTestState = .idle
    }

    func testConnection() async {
        connectionTestState = .testing
        let provider = TranscriptionProvider.hostedAPI
        let model = settings.activeModel
        let key = cachedAPIKey(for: provider)
        do {
            try await client.testConnection(
                provider: provider,
                model: model,
                apiKey: key,
                baseURL: settings.hostedAPIBaseURL
            )
            connectionTestState = .success
        } catch {
            connectionTestState = .failure(error.localizedDescription)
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

    func deleteHistoryRecord(id: UUID) {
        history = historyStore.delete(id: id)
        let token = cachedAPIKey(for: .hostedAPI)
        if !token.isEmpty {
            let baseURL = settings.hostedAPIBaseURL
            let client = self.client
            Task {
                try? await client.deleteHistoryRecord(baseURL: baseURL, token: token, recordID: id)
            }
        }
    }

    func clearHistory() {
        historyStore.clear()
        history = []
        let token = cachedAPIKey(for: .hostedAPI)
        if !token.isEmpty {
            let baseURL = settings.hostedAPIBaseURL
            let client = self.client
            Task {
                try? await client.clearHistory(baseURL: baseURL, token: token)
            }
        }
    }

    // MARK: - Cloud Account Auth & Sync

    @discardableResult
    func login(email: String, password: String) async -> Bool {
        authErrorMessage = nil
        isAuthenticating = true
        defer { isAuthenticating = false }

        do {
            let deviceName = Host.current().localizedName ?? "Mac"
            let session = try await client.login(
                baseURL: settings.hostedAPIBaseURL,
                email: email,
                password: password,
                deviceName: deviceName
            )
            applyAuthenticatedSession(session)
            await syncCloudHistoryOnly()
            return true
        } catch {
            authErrorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func register(email: String, password: String, displayName: String, inviteCode: String) async -> Bool {
        authErrorMessage = nil
        isAuthenticating = true
        defer { isAuthenticating = false }

        do {
            let deviceName = Host.current().localizedName ?? "Mac"
            let session = try await client.register(
                baseURL: settings.hostedAPIBaseURL,
                email: email,
                password: password,
                displayName: displayName,
                inviteCode: inviteCode,
                deviceName: deviceName
            )
            applyAuthenticatedSession(session)
            await syncCloudHistoryOnly()
            return true
        } catch {
            authErrorMessage = error.localizedDescription
            return false
        }
    }

    func logout() async {
        let token = cachedAPIKey(for: .hostedAPI)
        if !token.isEmpty {
            try? await client.logout(baseURL: settings.hostedAPIBaseURL, token: token)
        }
        clearLocalSessionState()
    }

    private func applyAuthenticatedSession(_ session: CloudAuthSession) {
        saveAPIKey(session.accessToken, for: .hostedAPI)
        accountStore.saveUser(session.user)
        currentUser = session.user
        isApplyingCloudProfile = true
        session.profile.apply(to: &settings)
        isApplyingCloudProfile = false
        settingsStore.save(settings)
        connectionTestState = .success
    }

    private func clearLocalSessionState() {
        profilePushTask?.cancel()
        profilePushTask = nil
        saveAPIKey("", for: .hostedAPI)
        accountStore.clear()
        currentUser = nil
        connectionTestState = .idle
    }

    func syncFromCloud() async {
        let token = cachedAPIKey(for: .hostedAPI)
        guard !token.isEmpty, !isSyncingCloud else { return }
        isSyncingCloud = true
        defer { isSyncingCloud = false }

        do {
            let me = try await client.fetchMe(baseURL: settings.hostedAPIBaseURL, token: token)
            accountStore.saveUser(me.user)
            currentUser = me.user
            isApplyingCloudProfile = true
            me.profile.apply(to: &settings)
            isApplyingCloudProfile = false
            settingsStore.save(settings)

            let remoteHistory = try await client.fetchHistory(baseURL: settings.hostedAPIBaseURL, token: token)
            history = historyStore.replaceAll(remoteHistory)
        } catch TranscriptionError.invalidAPIKey {
            clearLocalSessionState()
        } catch {
            // Keep cached local data when offline
        }
    }

    func syncCloudHistoryOnly() async {
        let token = cachedAPIKey(for: .hostedAPI)
        guard !token.isEmpty else { return }
        if let remoteHistory = try? await client.fetchHistory(baseURL: settings.hostedAPIBaseURL, token: token) {
            history = historyStore.replaceAll(remoteHistory)
        }
    }

    private func scheduleProfileCloudPush() {
        profilePushTask?.cancel()
        let profile = CloudUserProfile(from: settings)
        let baseURL = settings.hostedAPIBaseURL
        profilePushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self else { return }
            let token = self.cachedAPIKey(for: .hostedAPI)
            guard !token.isEmpty else { return }
            _ = try? await self.client.updateProfile(baseURL: baseURL, token: token, profile: profile)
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

        let provider = TranscriptionProvider.hostedAPI
        let model = settings.activeModel
        let prompt = pending.style.buildSystemPrompt(
            customDictionary: settings.customDictionary,
            snippets: settings.snippets,
            customInstructions: settings.customInstructions
        )
        let apiKey = cachedAPIKey(for: provider)

        do {
            let text = try await client.transcribe(
                audioData: audioData,
                audioFormat: pending.audioFormat,
                provider: provider,
                model: model,
                apiKey: apiKey,
                systemPrompt: prompt,
                baseURL: settings.hostedAPIBaseURL,
                style: pending.style,
                customDictionary: settings.customDictionary,
                snippets: settings.snippets,
                customInstructions: settings.customInstructions,
                device: "macos",
                durationSeconds: pending.durationSeconds
            )
            currentText = text
            let record = TranscriptionRecord(
                text: text,
                durationSeconds: pending.durationSeconds,
                provider: provider,
                model: model,
                style: pending.style
            )
            history = historyStore.append(record)
            pendingAudios = pendingAudioStore.delete(id: pending.id)
            copyToClipboard(text)
            showToast("Dictée récupérée et copiée", isError: false)
        } catch {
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
