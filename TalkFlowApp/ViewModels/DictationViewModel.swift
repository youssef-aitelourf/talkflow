import AVFoundation
import Foundation
import Observation
import TalkFlowCore
import UIKit

enum DictationState: Equatable {
    case idle
    case recording
    case transcribing
}

enum ConnectionTestState: Equatable {
    case idle
    case testing
    case success
    case failure(String)
}

@MainActor
@Observable
final class DictationViewModel {
    let audioRecorder: AudioRecorderService

    var settings: TranscriptionSettings {
        didSet {
            settingsStore.save(settings)
            sharedBridge.savePreferredStyle(settings.style)
            sharedBridge.savePreferredLayout(settings.keyboardLayout)
            sharedBridge.saveKeyboardHapticsEnabled(settings.keyboardHapticsEnabled)
            syncKeyboardTranscriptionConfig()
            if oldValue.provider != settings.provider {
                refreshSetupStatus()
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
            if oldValue.backgroundSessionDuration != settings.backgroundSessionDuration {
                if settings.backgroundSessionDuration.keepsSessionWarm {
                    activateBackgroundBridge()
                } else if state != .recording {
                    deactivateBackgroundBridge()
                }
            }
        }
    }

    private(set) var state: DictationState = .idle
    private(set) var history: [TranscriptionRecord]
    private(set) var pendingAudios: [PendingAudioRecord]
    private(set) var retryingPendingID: UUID?
    var currentText: String = ""
    var errorMessage: String?
    var showCopiedBanner: Bool = false
    var showKeyboardReadyBanner: Bool = false
    var isKeyboardSession: Bool = false
    var showSettingsSheet: Bool = false
    var showHistorySheet: Bool = false
    var showOnboardingSheet: Bool = false
    var connectionTestState: ConnectionTestState = .idle
    private(set) var currentUser: CloudUser?
    private(set) var isAuthenticating: Bool = false
    private(set) var isSyncingCloud: Bool = false
    var authErrorMessage: String?
    private(set) var setupStatus: SetupStatus = SetupStatus()
    private(set) var isBackgroundSessionActive: Bool = false

    private static let onboardingDismissedKey = "talkflow.onboardingDismissed.v1"

    private var flowServer: FlowSessionServer?
    private var idleShutdownTask: Task<Void, Never>?

    private(set) var lastRecordedAudio: RecordedAudio?
    private(set) var apiKeyConfiguredByProvider: [TranscriptionProvider: Bool] = [:]

    private let secretStore: any SecretStoring
    private let client: TranscriptionClient
    private let historyStore: TranscriptionHistoryStore
    private let pendingAudioStore: PendingAudioStore
    private let settingsStore: TranscriptionSettingsStore
    private let sharedBridge: SharedTranscriptionBridge
    private let accountStore: CloudAccountStore
    private var copiedBannerTask: Task<Void, Never>?
    private var profilePushTask: Task<Void, Never>?
    private var isApplyingCloudProfile: Bool = false

    init(
        audioRecorder: AudioRecorderService = AudioRecorderService(),
        secretStore: any SecretStoring = KeychainSecretStore(),
        client: TranscriptionClient = TranscriptionClient(),
        historyStore: TranscriptionHistoryStore = TranscriptionHistoryStore(),
        pendingAudioStore: PendingAudioStore = PendingAudioStore(),
        settingsStore: TranscriptionSettingsStore = TranscriptionSettingsStore(),
        sharedBridge: SharedTranscriptionBridge = SharedTranscriptionBridge(),
        accountStore: CloudAccountStore = CloudAccountStore()
    ) {
        self.audioRecorder = audioRecorder
        self.secretStore = secretStore
        self.client = client
        self.historyStore = historyStore
        self.pendingAudioStore = pendingAudioStore
        self.settingsStore = settingsStore
        self.sharedBridge = sharedBridge
        self.accountStore = accountStore
        self.settings = settingsStore.load()
        self.history = historyStore.load()
        self.pendingAudios = pendingAudioStore.load()
        self.currentUser = accountStore.loadUser()
        refreshAPIKeyStatuses()
        refreshSetupStatus()
        evaluateInitialOnboarding()
        syncKeyboardTranscriptionConfig()
        syncKeyboardHistory()
    }

    var isSignedIn: Bool {
        hasActiveAPIKey && currentUser != nil
    }

    /// Imports dictations completed directly in the keyboard extension into TalkFlow's History & Stats.
    func syncKeyboardHistory() {
        let imported = sharedBridge.drainKeyboardHistoryRecords()
        if !imported.isEmpty {
            for record in imported {
                history = historyStore.append(record)
            }
        }
        pendingAudios = pendingAudioStore.load()
    }

    func currentKeyboardConfig() -> SharedKeyboardTranscriptionConfig? {
        let provider = TranscriptionProvider.hostedAPI
        let apiKey = (try? secretStore.readSecret(for: provider.keychainAccount)) ?? ""
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return SharedKeyboardTranscriptionConfig(
            provider: provider,
            hostedAPIBaseURL: settings.hostedAPIBaseURL,
            model: settings.activeModel,
            apiKey: apiKey,
            systemPrompt: settings.effectiveSystemPrompt,
            customDictionary: settings.customDictionary,
            snippets: settings.snippets,
            customInstructions: settings.customInstructions
        )
    }

    func syncKeyboardTranscriptionConfig() {
        if let config = currentKeyboardConfig() {
            sharedBridge.saveKeyboardConfig(config)
        }
    }

    func activateBackgroundBridge() {
        syncKeyboardTranscriptionConfig()
        syncKeyboardHistory()
        if flowServer == nil {
            let handler = FlowSessionBridgeHandler(viewModel: self)
            let token = sharedBridge.loadOrCreateFlowBridgeToken()
            let server = FlowSessionServer(authToken: token, handler: handler)
            try? server.start()
            flowServer = server
        }
        guard settings.backgroundSessionDuration.keepsSessionWarm else {
            if state != .recording {
                audioRecorder.shutdownBackgroundEngine()
                isBackgroundSessionActive = false
            }
            return
        }
        let engineReady = audioRecorder.ensureBackgroundEngineWarm()
        isBackgroundSessionActive = flowServer?.isRunning == true && engineReady
        resetIdleShutdownTimer()
    }

    func deactivateBackgroundBridge() {
        idleShutdownTask?.cancel()
        idleShutdownTask = nil
        flowServer?.stop()
        flowServer = nil
        audioRecorder.shutdownBackgroundEngine()
        isBackgroundSessionActive = false
    }

    private func resetIdleShutdownTimer() {
        idleShutdownTask?.cancel()
        idleShutdownTask = nil
        guard let timeout = settings.backgroundSessionDuration.timeoutSeconds else {
            return
        }
        idleShutdownTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled, let self, self.state == .idle else { return }
            self.deactivateBackgroundBridge()
        }
    }

    // MARK: - Remote Keyboard Dictation Handlers (127.0.0.1)

    func handleRemoteStart(style: DictationStyle?) -> FlowActionResponse {
        if let style {
            settings.style = style
        }
        guard state == .idle else {
            return FlowActionResponse(ok: false, error: "Dictée déjà en cours")
        }
        guard isSignedIn else {
            return FlowActionResponse(ok: false, error: "Compte non connecté", needsForeground: true)
        }
        guard AVAudioApplication.shared.recordPermission == .granted else {
            return FlowActionResponse(ok: false, error: "Permission micro requise", needsForeground: true)
        }

        do {
            try audioRecorder.startRecording(
                maxDurationSeconds: settings.maxRecordingSeconds,
                allowBackgroundWithoutWarmStart: true,
                mixWithOthers: settings.backgroundSessionDuration.keepsSessionWarm
            ) { [weak self] reason in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if reason == .initialSilence {
                        self.handleRemoteCancel()
                    } else {
                        _ = await self.handleRemoteStopAndTranscribe()
                    }
                }
            }
            state = .recording
            resetIdleShutdownTimer()
            return FlowActionResponse(ok: true)
        } catch {
            isBackgroundSessionActive = false
            return FlowActionResponse(ok: false, error: error.localizedDescription, needsForeground: true)
        }
    }

    func handleRemoteStopAndTranscribe() async -> FlowActionResponse {
        guard state == .recording else {
            return FlowActionResponse(ok: false, error: "Aucun enregistrement actif")
        }

        let keepWarm = settings.backgroundSessionDuration.keepsSessionWarm
        let audio: RecordedAudio
        do {
            audio = try audioRecorder.stopRecording(keepEngineWarm: keepWarm)
        } catch {
            state = .idle
            if !keepWarm { deactivateBackgroundBridge() }
            return FlowActionResponse(ok: false, error: error.localizedDescription)
        }
        if !keepWarm {
            isBackgroundSessionActive = false
        }
        lastRecordedAudio = audio
        state = .transcribing
        errorMessage = nil

        let provider = TranscriptionProvider.hostedAPI
        let model = settings.activeModel
        let style = settings.style
        let prompt = settings.effectiveSystemPrompt
        let baseURL = settings.hostedAPIBaseURL
        let dictionary = settings.customDictionary
        let snippets = settings.snippets
        let instructions = settings.customInstructions

        let apiKey = (try? secretStore.readSecret(for: provider.keychainAccount)) ?? ""
        do {
            let text = try await client.transcribe(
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
                device: "ios-keyboard",
                durationSeconds: audio.durationSeconds
            )
            currentText = text
            lastRecordedAudio = nil
            state = .idle

            let record = TranscriptionRecord(
                text: text,
                durationSeconds: audio.durationSeconds,
                provider: provider,
                model: model,
                style: style,
                device: "ios-keyboard"
            )
            history = historyStore.append(record)
            Task { await self.syncCloudHistoryOnly() }
            sharedBridge.publish(
                SharedDictationPayload(text: text, style: style, sourceWasKeyboard: true)
            )
            resetIdleShutdownTimer()
            return FlowActionResponse(ok: true, text: text)
        } catch {
            pendingAudioStore.save(
                audioData: audio.data,
                durationSeconds: audio.durationSeconds,
                style: style,
                audioFormat: "wav",
                lastError: error.localizedDescription,
                sourceWasKeyboard: true
            )
            pendingAudios = pendingAudioStore.load()
            state = .idle
            errorMessage = error.localizedDescription
            resetIdleShutdownTimer()
            return FlowActionResponse(ok: false, error: error.localizedDescription)
        }
    }

    func handleRemoteCancel() {
        let keepWarm = settings.backgroundSessionDuration.keepsSessionWarm
        if state == .recording {
            audioRecorder.cancelRecording(keepEngineWarm: keepWarm)
            state = .idle
        }
        if keepWarm {
            resetIdleShutdownTimer()
        } else {
            deactivateBackgroundBridge()
        }
    }

    func refreshSetupStatus() {
        refreshAPIKeyStatuses()
        setupStatus = SetupStatus(
            microphonePermission: AVAudioApplication.shared.recordPermission,
            hasAPIKey: isSignedIn,
            isKeyboardEnabled: SetupStatus.detectKeyboardEnabled()
        )
    }

    func evaluateInitialOnboarding() {
        let dismissed = UserDefaults.standard.bool(forKey: Self.onboardingDismissedKey)
        if !dismissed && !setupStatus.isCoreSetupComplete {
            showOnboardingSheet = true
        }
    }

    func completeOrSkipOnboarding() {
        UserDefaults.standard.set(true, forKey: Self.onboardingDismissedKey)
        showOnboardingSheet = false
        refreshSetupStatus()
    }

    func relaunchOnboarding() {
        refreshSetupStatus()
        showSettingsSheet = false
        showOnboardingSheet = true
    }

    func requestMicrophoneForOnboarding() async -> Bool {
        let granted = await audioRecorder.requestPermission()
        refreshSetupStatus()
        return granted
    }

    var hasActiveAPIKey: Bool {
        apiKeyConfiguredByProvider[settings.provider] == true
    }

    var activeModelDisplay: String {
        settings.activeModel
    }

    var canRetryLastAudio: Bool {
        lastRecordedAudio != nil && state == .idle
    }

    var isAppGroupActive: Bool {
        sharedBridge.isAppGroupAvailable
    }

    var stats: DictationStats {
        DictationStats(records: history)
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

    func addSnippet(trigger: String, expansion: String) {
        let cleanTrigger = trigger.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanExpansion = expansion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTrigger.isEmpty, !cleanExpansion.isEmpty else { return }
        settings.snippets.append(VoiceSnippet(trigger: cleanTrigger, expansion: cleanExpansion))
    }

    func deleteSnippet(id: UUID) {
        settings.snippets.removeAll { $0.id == id }
    }

    // MARK: - Deep links (Keyboard Extension & Action Button / Shortcuts)

    func handleIncomingURL(_ url: URL) {
        guard url.scheme?.lowercased() == "talkflow" else { return }
        let host = url.host?.lowercased() ?? ""
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let queryItems = components?.queryItems ?? []

        if let styleParam = queryItems.first(where: { $0.name == "style" })?.value,
           let parsedStyle = DictationStyle(rawValue: styleParam) {
            settings.style = parsedStyle
        }

        let fromKeyboard = queryItems.first(where: { $0.name == "source" })?.value == "keyboard"

        if host == "start-session" {
            activateBackgroundBridge()
            isKeyboardSession = fromKeyboard
            showKeyboardReadyBanner = true
            return
        }

        if host == "dictate" || host == "record" {
            activateBackgroundBridge()
            isKeyboardSession = fromKeyboard
            showKeyboardReadyBanner = false
            if state == .idle {
                Task {
                    await startRecording()
                }
            }
        } else if host == "settings" {
            showSettingsSheet = true
        }
    }

    func handleShortcutTrigger() {
        isKeyboardSession = false
        showKeyboardReadyBanner = false
        if state == .idle {
            Task {
                await startRecording()
            }
        } else if state == .recording {
            stopAndTranscribe()
        }
    }

    // MARK: - Recording & Transcription

    func toggleRecording() {
        switch state {
        case .idle:
            showKeyboardReadyBanner = false
            Task {
                await startRecording()
            }
        case .recording:
            stopAndTranscribe()
        case .transcribing:
            break
        }
    }

    func startRecording() async {
        guard state == .idle else { return }
        errorMessage = nil
        showKeyboardReadyBanner = false

        guard isSignedIn else {
            errorMessage = TranscriptionError.missingAPIKey(.hostedAPI).localizedDescription
            showSettingsSheet = true
            return
        }

        let granted = await audioRecorder.requestPermission()
        guard granted else {
            errorMessage = AudioRecorderError.microphonePermissionDenied.localizedDescription
            triggerErrorHaptic()
            return
        }

        do {
            try audioRecorder.startRecording(
                maxDurationSeconds: settings.maxRecordingSeconds,
                allowBackgroundWithoutWarmStart: false,
                mixWithOthers: settings.backgroundSessionDuration.keepsSessionWarm
            ) { [weak self] reason in
                guard let self else { return }
                if reason == .initialSilence {
                    self.cancelRecording()
                    self.errorMessage = "Aucune voix détectée."
                } else {
                    self.stopAndTranscribe()
                }
            }
            isBackgroundSessionActive = settings.backgroundSessionDuration.keepsSessionWarm
                && flowServer?.isRunning == true
                && audioRecorder.isEngineWarm
            state = .recording
            resetIdleShutdownTimer()
            triggerImpactHaptic(style: .medium)
        } catch {
            errorMessage = error.localizedDescription
            triggerErrorHaptic()
        }
    }

    func cancelRecording() {
        guard state == .recording else { return }
        let keepWarm = settings.backgroundSessionDuration.keepsSessionWarm
        audioRecorder.cancelRecording(keepEngineWarm: keepWarm)
        if !keepWarm {
            deactivateBackgroundBridge()
        }
        state = .idle
        isKeyboardSession = false
        triggerImpactHaptic(style: .light)
    }

    func stopAndTranscribe() {
        guard state == .recording else { return }
        let keepWarm = settings.backgroundSessionDuration.keepsSessionWarm

        do {
            let audio = try audioRecorder.stopRecording(keepEngineWarm: keepWarm)
            if !keepWarm {
                deactivateBackgroundBridge()
            }
            lastRecordedAudio = audio
            triggerImpactHaptic(style: .light)
            Task {
                await transcribe(audio: audio)
            }
        } catch {
            if !keepWarm {
                deactivateBackgroundBridge()
            }
            state = .idle
            errorMessage = error.localizedDescription
            triggerErrorHaptic()
        }
    }

    func retryLastAudio() {
        guard state == .idle, let audio = lastRecordedAudio else { return }
        errorMessage = nil
        Task {
            await transcribe(audio: audio)
        }
    }

    private func transcribe(audio: RecordedAudio) async {
        state = .transcribing
        errorMessage = nil

        let provider = TranscriptionProvider.hostedAPI
        let model = settings.activeModel
        let style = settings.style
        let prompt = settings.effectiveSystemPrompt
        let baseURL = settings.hostedAPIBaseURL
        let dictionary = settings.customDictionary
        let snippets = settings.snippets
        let instructions = settings.customInstructions
        let fromKeyboard = isKeyboardSession

        let apiKey: String
        do {
            apiKey = try secretStore.readSecret(for: provider.keychainAccount) ?? ""
        } catch {
            state = .idle
            errorMessage = error.localizedDescription
            triggerErrorHaptic()
            return
        }

        do {
            let text = try await client.transcribe(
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
                device: fromKeyboard ? "ios-keyboard" : "ios",
                durationSeconds: audio.durationSeconds
            )

            currentText = text
            lastRecordedAudio = nil
            state = .idle

            let record = TranscriptionRecord(
                text: text,
                durationSeconds: audio.durationSeconds,
                provider: provider,
                model: model,
                style: style,
                device: fromKeyboard ? "ios-keyboard" : "ios"
            )
            history = historyStore.append(record)
            Task { await self.syncCloudHistoryOnly() }

            // Publish to App Group bridge (if available) + always copy to clipboard when from keyboard or autoCopy enabled
            sharedBridge.publish(
                SharedDictationPayload(
                    text: text,
                    style: style,
                    sourceWasKeyboard: fromKeyboard
                )
            )

            if fromKeyboard || settings.autoCopyToClipboard {
                copyText(text)
            } else {
                triggerSuccessHaptic()
            }

            if fromKeyboard {
                showKeyboardReadyBanner = true
                isKeyboardSession = false
            }
        } catch {
            pendingAudioStore.save(
                audioData: audio.data,
                durationSeconds: audio.durationSeconds,
                style: style,
                audioFormat: "wav",
                lastError: error.localizedDescription,
                sourceWasKeyboard: fromKeyboard
            )
            pendingAudios = pendingAudioStore.load()
            state = .idle
            errorMessage = "\(error.localizedDescription) (Audio sauvegardé dans Historique)"
            triggerErrorHaptic()
        }
    }

    // MARK: - Clipboard & History

    func copyCurrentText() {
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        copyText(trimmed)
    }

    func copyText(_ text: String) {
        UIPasteboard.general.string = text
        triggerSuccessHaptic()
        showCopiedBanner = true
        copiedBannerTask?.cancel()
        copiedBannerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            self?.showCopiedBanner = false
        }
    }

    func clearCurrentText() {
        currentText = ""
        errorMessage = nil
        showKeyboardReadyBanner = false
    }

    func selectHistoryRecord(_ record: TranscriptionRecord) {
        currentText = record.text
        showHistorySheet = false
    }

    func deleteHistoryRecord(id: UUID) {
        history = historyStore.delete(id: id)
        if let token = activeSessionToken() {
            let baseURL = settings.hostedAPIBaseURL
            let client = self.client
            Task {
                try? await client.deleteHistoryRecord(baseURL: baseURL, token: token, recordID: id)
            }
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
        let apiKey = (try? secretStore.readSecret(for: provider.keychainAccount)) ?? ""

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
                device: pending.sourceWasKeyboard ? "ios-keyboard" : "ios",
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
            copyText(text)
        } catch {
            pendingAudios = pendingAudioStore.updateError(id: pending.id, message: error.localizedDescription)
            errorMessage = error.localizedDescription
            triggerErrorHaptic()
        }
    }

    func deletePendingAudio(id: UUID) {
        pendingAudios = pendingAudioStore.delete(id: id)
    }

    func historyJSONExportURL() -> URL? {
        guard let data = try? TranscriptionHistoryExporter.exportJSONData(records: history) else {
            return nil
        }
        let dateStr = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("talkflow-historique-\(dateStr).json")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    func clearHistory() {
        historyStore.clear()
        history = []
        if let token = activeSessionToken() {
            let baseURL = settings.hostedAPIBaseURL
            let client = self.client
            Task {
                try? await client.clearHistory(baseURL: baseURL, token: token)
            }
        }
    }

    // MARK: - Cloud Account Auth & Sync

    private func activeSessionToken() -> String? {
        let token = (try? secretStore.readSecret(for: TranscriptionProvider.hostedAPI.keychainAccount)) ?? ""
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    @discardableResult
    func login(email: String, password: String) async -> Bool {
        authErrorMessage = nil
        isAuthenticating = true
        defer { isAuthenticating = false }

        do {
            let session = try await client.login(
                baseURL: settings.hostedAPIBaseURL,
                email: email,
                password: password,
                deviceName: UIDevice.current.name
            )
            try applyAuthenticatedSession(session)
            await syncCloudHistoryOnly()
            triggerSuccessHaptic()
            return true
        } catch {
            authErrorMessage = error.localizedDescription
            triggerErrorHaptic()
            return false
        }
    }

    @discardableResult
    func register(email: String, password: String, displayName: String, inviteCode: String) async -> Bool {
        authErrorMessage = nil
        isAuthenticating = true
        defer { isAuthenticating = false }

        do {
            let session = try await client.register(
                baseURL: settings.hostedAPIBaseURL,
                email: email,
                password: password,
                displayName: displayName,
                inviteCode: inviteCode,
                deviceName: UIDevice.current.name
            )
            try applyAuthenticatedSession(session)
            await syncCloudHistoryOnly()
            triggerSuccessHaptic()
            return true
        } catch {
            authErrorMessage = error.localizedDescription
            triggerErrorHaptic()
            return false
        }
    }

    func logout() async {
        if let token = activeSessionToken() {
            try? await client.logout(baseURL: settings.hostedAPIBaseURL, token: token)
        }
        clearLocalSessionState()
    }

    private func applyAuthenticatedSession(_ session: CloudAuthSession) throws {
        try secretStore.saveSecret(session.accessToken, for: TranscriptionProvider.hostedAPI.keychainAccount)
        accountStore.saveUser(session.user)
        currentUser = session.user
        isApplyingCloudProfile = true
        session.profile.apply(to: &settings)
        isApplyingCloudProfile = false
        settingsStore.save(settings)
        refreshSetupStatus()
        syncKeyboardTranscriptionConfig()
        connectionTestState = .success
        errorMessage = nil
    }

    private func clearLocalSessionState() {
        profilePushTask?.cancel()
        profilePushTask = nil
        try? secretStore.deleteSecret(for: TranscriptionProvider.hostedAPI.keychainAccount)
        accountStore.clear()
        currentUser = nil
        sharedBridge.clearKeyboardConfig()
        refreshSetupStatus()
        connectionTestState = .idle
    }

    func syncFromCloud() async {
        guard let token = activeSessionToken(), !isSyncingCloud else { return }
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
            syncKeyboardTranscriptionConfig()
            refreshSetupStatus()

            let remoteHistory = try await client.fetchHistory(baseURL: settings.hostedAPIBaseURL, token: token)
            history = historyStore.replaceAll(remoteHistory)
        } catch TranscriptionError.invalidAPIKey {
            clearLocalSessionState()
        } catch {
            // Keep cached local data when offline
        }
    }

    func syncCloudHistoryOnly() async {
        guard let token = activeSessionToken() else { return }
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
            guard !Task.isCancelled, let self, let token = self.activeSessionToken() else { return }
            _ = try? await self.client.updateProfile(baseURL: baseURL, token: token, profile: profile)
        }
    }

    // MARK: - Keychain & Settings

    func refreshAPIKeyStatuses() {
        var statuses: [TranscriptionProvider: Bool] = [:]
        for provider in TranscriptionProvider.allCases {
            let value = (try? secretStore.readSecret(for: provider.keychainAccount)) ?? ""
            statuses[provider] = !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        apiKeyConfiguredByProvider = statuses
    }

    func hasAPIKey(for provider: TranscriptionProvider) -> Bool {
        apiKeyConfiguredByProvider[provider] == true
    }

    func maskedAPIKey(for provider: TranscriptionProvider) -> String? {
        guard let raw = try? secretStore.readSecret(for: provider.keychainAccount),
              !raw.isEmpty
        else {
            return nil
        }
        if raw.count <= 8 {
            return String(repeating: "•", count: raw.count)
        }
        return "\(raw.prefix(4))••••••\(raw.suffix(4))"
    }

    func saveAPIKey(_ value: String, for provider: TranscriptionProvider) throws {
        try secretStore.saveSecret(value, for: provider.keychainAccount)
        refreshSetupStatus()
        syncKeyboardTranscriptionConfig()
        connectionTestState = .idle
        errorMessage = nil
    }

    func deleteAPIKey(for provider: TranscriptionProvider) throws {
        try secretStore.deleteSecret(for: provider.keychainAccount)
        refreshSetupStatus()
        connectionTestState = .idle
    }

    func testActiveConnection(overrideKey: String? = nil) async {
        connectionTestState = .testing
        let provider = TranscriptionProvider.hostedAPI
        let model = settings.activeModel

        let keyToTest: String
        if let overrideKey, !overrideKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            keyToTest = overrideKey
        } else {
            keyToTest = (try? secretStore.readSecret(for: provider.keychainAccount)) ?? ""
        }

        do {
            try await client.testConnection(
                provider: provider,
                model: model,
                apiKey: keyToTest,
                baseURL: settings.hostedAPIBaseURL
            )
            connectionTestState = .success
            triggerSuccessHaptic()
        } catch {
            connectionTestState = .failure(error.localizedDescription)
            triggerErrorHaptic()
        }
    }

    func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: - Haptics

    private func triggerImpactHaptic(style: UIImpactFeedbackGenerator.FeedbackStyle) {
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.impactOccurred()
    }

    private func triggerSuccessHaptic() {
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)
    }

    private func triggerErrorHaptic() {
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.error)
    }
}
