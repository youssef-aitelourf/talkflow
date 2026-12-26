import AVFoundation
import Foundation
import Observation
import TalkFlowCore
import UIKit

/// Result of the last keyboard-triggered recording start in music-standby mode. `failure` is the NSError domain/code.
struct MusicStartOutcome: Codable, Equatable {
    var failure: String?
    var date: Date
    var inBackground: Bool

    private static let defaultsKey = "talkflow.keepMusic.lastStartOutcome"

    static func load() -> MusicStartOutcome? {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return nil }
        return try? JSONDecoder().decode(MusicStartOutcome.self, from: data)
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}

enum DictationState: Equatable {
    case idle
    case recording
    case transcribing
}

/// Root tabs of the iPhone app.
enum AppTab: String, Hashable, CaseIterable {
    case dictation
    case history
    case meetings
    case settings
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
            guard oldValue != settings else { return }
            applySettingsChange(from: oldValue)
        }
    }

    private(set) var state: DictationState = .idle
    private(set) var history: [TranscriptionRecord]
    private(set) var pendingAudios: [PendingAudioRecord]
    private(set) var serverAudioBackups: [ServerAudioBackup] = []
    private(set) var learnedKeyboardWords: [KeyboardVocabularyStore.Entry] = []
    private(set) var userProfile: UserProfileInfo = UserProfileInfo()
    private(set) var retryingPendingID: UUID?
    private(set) var retryingServerBackupID: String?
    private(set) var retranscribingRecordID: UUID?
    private(set) var playingAudioKey: String?
    private(set) var loadingAudioKey: String?
    var currentText: String = ""
    var errorMessage: String?
    var showCopiedBanner: Bool = false
    var showKeyboardReadyBanner: Bool = false
    var isKeyboardSession: Bool = false
    /// Active root tab (`TabView`). Replaces the former stack of settings / history / meetings sheets.
    var selectedTab: AppTab = .dictation
    var showStatsSheet: Bool = false
    private(set) var serverStats: ServerStats?
    private(set) var isLoadingStats: Bool = false
    private(set) var statsErrorMessage: String?
    private(set) var historyErrorMessage: String?
    private(set) var isRefreshingHistory: Bool = false
    var showOnboardingSheet: Bool = false
    var showKeyboardPairingSheet: Bool = false
    var connectionTestState: ConnectionTestState = .idle
    private(set) var setupStatus: SetupStatus = SetupStatus()
    private(set) var pairedKeyboardRoles: Set<KeyboardPairingRole> = []
    private(set) var isBackgroundSessionActive: Bool = false
    /// Outcome of the last keyboard start in "Garder ma musique" mode (no dictated text), shown in Settings.
    private(set) var lastMusicStartOutcome: MusicStartOutcome? = MusicStartOutcome.load()
    private var didAutoPromptKeyboardPairing = false

    private static let onboardingDismissedKey = "talkflow.onboardingDismissed.v1"
    private static let iosAPIKeysPurgedKey = "talkflow.ios.serverOnlyAPIKeysPurged.v1"

    private var flowServer: FlowSessionServer?
    private var idleShutdownTask: Task<Void, Never>?
    private var lastRemoteResult: (id: UUID, text: String, completedAt: Date)?
    private var remoteTranscriptionTask: Task<FlowActionResponse, Never>?
    var onClearServerSession: (() -> Void)?

    private(set) var lastRecordedAudio: RecordedAudio?
    private(set) var apiKeyConfiguredByProvider: [TranscriptionProvider: Bool] = [:]
    private(set) var serverUser: ServerUser?
    private(set) var availableServerModels: [ServerModel] = []

    private let secretStore: any SecretStoring
    private let serverAccountStore: ServerAccountSnapshotStore
    private let client: TranscriptionClient
    private let historyStore: TranscriptionHistoryStore
    /// Serialises every `PendingAudioStore` access off the MainActor.
    private let pendingAudioPersistence: PendingAudioPersistence
    private let settingsStore: TranscriptionSettingsStore
    private let sharedBridge: SharedTranscriptionBridge
    private let keyboardVocabularyStore: KeyboardVocabularyStore
    private let statsCacheStore: ServerStatsCacheStore
    private var copiedBannerTask: Task<Void, Never>?
    private var audioPlayer: AVAudioPlayer?
    private var audioPlayerDelegate: AudioPlaybackDelegate?
    private var audioPlaybackTask: Task<Void, Never>?

    /// In-flight request dedup + TTL for network bursts triggered by tab switches / foregrounding.
    private static let networkRefreshTTL: TimeInterval = 45
    private var historyRefreshTask: Task<Void, Never>?
    private var lastHistoryRefreshAt: Date?
    private var modelCatalogTask: Task<ServerModelsListResponse, Error>?
    private var lastModelCatalog: (response: ServerModelsListResponse, baseURL: String, fetchedAt: Date)?
    /// Write-ahead pending file of the last recording, reused by `retryLastAudio()`.
    private var lastWriteAheadPendingID: UUID?
    private var isApplyingServerProfile = false
    private var profileSyncTask: Task<Void, Never>?

    init(
        audioRecorder: AudioRecorderService = AudioRecorderService(),
        secretStore: any SecretStoring = KeychainSecretStore(),
        client: TranscriptionClient = TranscriptionClient(),
        historyStore: TranscriptionHistoryStore = TranscriptionHistoryStore(),
        pendingAudioDirectoryURL: URL? = nil,
        settingsStore: TranscriptionSettingsStore = TranscriptionSettingsStore(),
        sharedBridge: SharedTranscriptionBridge = SharedTranscriptionBridge(),
        keyboardVocabularyStore: KeyboardVocabularyStore = KeyboardVocabularyStore(),
        serverAccountStore: ServerAccountSnapshotStore = ServerAccountSnapshotStore(),
        statsCacheStore: ServerStatsCacheStore = ServerStatsCacheStore()
    ) {
        self.statsCacheStore = statsCacheStore
        self.serverStats = statsCacheStore.load()
        self.audioRecorder = audioRecorder
        self.secretStore = secretStore
        self.serverAccountStore = serverAccountStore
        self.client = client
        self.historyStore = historyStore
        self.pendingAudioPersistence = PendingAudioPersistence(directoryURL: pendingAudioDirectoryURL)
        self.settingsStore = settingsStore
        self.sharedBridge = sharedBridge
        self.keyboardVocabularyStore = keyboardVocabularyStore
        var loadedSettings = settingsStore.load()
        Self.applyIOSAccountOnlyMode(
            settings: &loadedSettings,
            settingsStore: settingsStore,
            secretStore: secretStore
        )
        self.settings = loadedSettings
        self.history = historyStore.load()
        self.pendingAudios = PendingAudioStore(directoryURL: pendingAudioDirectoryURL).load()
        self.learnedKeyboardWords = keyboardVocabularyStore.allLearnedEntries()
        self.userProfile = sharedBridge.readUserProfile()
        serverUser = serverAccountStore.loadUser()
        refreshAPIKeyStatuses()
        refreshSetupStatus()
        pairedKeyboardRoles = sharedBridge.pairedKeyboardRoles()
        isKeyboardPaired = !pairedKeyboardRoles.isEmpty
        evaluateInitialOnboarding()
        syncKeyboardTranscriptionConfig()
        syncKeyboardHistory()
    }

    /// Applies a `settings` mutation: persists it and pushes only the changed fields to the keyboard bridge
    /// (no Keychain / App Group write when an unrelated field changed).
    private func applySettingsChange(from oldValue: TranscriptionSettings) {
        settingsStore.save(settings)
        if oldValue.style != settings.style {
            sharedBridge.savePreferredStyle(settings.style)
        }
        if oldValue.keyboardLayout != settings.keyboardLayout {
            sharedBridge.savePreferredLayout(settings.keyboardLayout)
        }
        if oldValue.keyboardHapticsEnabled != settings.keyboardHapticsEnabled {
            sharedBridge.saveKeyboardHapticsEnabled(settings.keyboardHapticsEnabled)
        }
        if oldValue.keyboardHapticsIntensity != settings.keyboardHapticsIntensity {
            sharedBridge.saveKeyboardHapticsIntensity(settings.keyboardHapticsIntensity)
        }
        if oldValue.frenchSpaceBeforePunctuation != settings.frenchSpaceBeforePunctuation {
            sharedBridge.saveFrenchSpaceBeforePunctuation(settings.frenchSpaceBeforePunctuation)
        }
        if oldValue.keyboardOneHandedMode != settings.keyboardOneHandedMode {
            sharedBridge.saveOneHandedMode(settings.keyboardOneHandedMode)
        }

        let keyboardConfigChanged = oldValue.provider != settings.provider
            || oldValue.talkflowServerBaseURL != settings.talkflowServerBaseURL
            || oldValue.activeModel != settings.activeModel
            || oldValue.style != settings.style
            || oldValue.customDictionary != settings.customDictionary
            || oldValue.snippets != settings.snippets
            || oldValue.customInstructions != settings.customInstructions
        if keyboardConfigChanged {
            syncKeyboardTranscriptionConfig()
        }
        let serverProfileFieldsChanged = oldValue.style != settings.style
            || oldValue.customDictionary != settings.customDictionary
            || oldValue.snippets != settings.snippets
            || oldValue.customInstructions != settings.customInstructions
        if serverProfileFieldsChanged
            && !isApplyingServerProfile
            && settings.provider == .talkflowServer
            && isServerLoggedIn {
            scheduleServerProfileSync()
        }
        if oldValue.provider != settings.provider {
            refreshSetupStatus()
        }
        if oldValue.talkflowServerBaseURL != settings.talkflowServerBaseURL {
            lastModelCatalog = nil
            lastHistoryRefreshAt = nil
        }
        if settings.historyAutoDeleteAfterWeek && !oldValue.historyAutoDeleteAfterWeek {
            history = historyStore.purgeExpired()
            Task { await refreshServerHistory(force: true) }
        }
        if oldValue.keepMusicPlaying != settings.keepMusicPlaying {
            if settings.keepMusicPlaying {
                activateBackgroundBridge()
            } else if state != .recording {
                // Stops the standby first, then the existing session logic applies.
                stopBackgroundAudioEngine()
                if settings.backgroundSessionDuration.keepsSessionWarm {
                    activateBackgroundBridge()
                }
            }
        } else if oldValue.backgroundSessionDuration != settings.backgroundSessionDuration, !settings.keepMusicPlaying {
            if settings.backgroundSessionDuration.keepsSessionWarm {
                activateBackgroundBridge()
            } else if state != .recording {
                stopBackgroundAudioEngine()
            }
        }
    }

    /// Imports keyboard/App Group cache, then refreshes history from the TalkFlow account when logged in
    /// (deduplicated in flight, 45 s TTL).
    func syncKeyboardHistory() {
        importLocalKeyboardHistory()
        Task { await refreshServerHistory() }
    }

    /// Pull-to-refresh / explicit retry: bypasses the TTL.
    func refreshAllHistory() async {
        importLocalKeyboardHistory()
        await refreshServerHistory(force: true)
    }

    private func importLocalKeyboardHistory() {
        history = settings.historyAutoDeleteAfterWeek ? historyStore.purgeExpired() : historyStore.load()
        let imported = sharedBridge.drainKeyboardHistoryRecords()
        if !imported.isEmpty {
            let existingIDs = Set(history.map(\.id))
            for record in imported where !existingIDs.contains(record.id) {
                history = historyStore.append(record)
            }
            if currentText.isEmpty, let newest = imported.last {
                currentText = newest.text
            }
        }
        reloadPendingAudios()
    }

    /// Reloads the pending-audio index off the MainActor.
    func reloadPendingAudios() {
        Task { [weak self] in
            guard let self else { return }
            let loaded = await self.pendingAudioPersistence.load()
            if loaded != self.pendingAudios {
                self.pendingAudios = loaded
            }
        }
    }

    /// Failed or un-transcribed recordings waiting in the local audio vault.
    var failedPendingAudios: [PendingAudioRecord] {
        pendingAudios.filter { $0.status == .pending }
    }

    /// Successfully transcribed recordings kept locally in the 7-day audio vault.
    var savedLocalAudios: [PendingAudioRecord] {
        pendingAudios.filter { $0.status == .transcribed }
    }

    /// Finds the local vault audio matching a history entry (by server record id, record id, or time + text).
    func localAudioRecord(for record: TranscriptionRecord) -> PendingAudioRecord? {
        if let serverID = record.serverID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !serverID.isEmpty,
           let matchedByServerID = pendingAudios.first(where: { $0.serverRecordID == serverID }) {
            return matchedByServerID
        }
        if let matchedByID = pendingAudios.first(where: { $0.id == record.id }) {
            return matchedByID
        }
        let normalizedText = record.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedText.isEmpty else { return nil }
        return pendingAudios.first { candidate in
            candidate.status == .transcribed
                && abs(candidate.createdAt.timeIntervalSince(record.createdAt)) <= 120
                && candidate.transcriptionText?.trimmingCharacters(in: .whitespacesAndNewlines) == normalizedText
        }
    }

    /// Stores an audio backup pushed by `TalkFlowKeyboard` over the loopback bridge.
    func handleIncomingKeyboardAudioBackup(_ payload: FlowAudioBackupPayload) async -> FlowActionResponse {
        let saved = await pendingAudioPersistence.upsertBackup(payload)
        pendingAudios = await pendingAudioPersistence.load()
        return FlowActionResponse(ok: saved != nil, error: saved == nil ? "Sauvegarde audio échouée" : nil)
    }

    /// Low-priority launch cleanup of expired pending audio (> 7 days).
    func purgeExpiredPendingAudios() async {
        pendingAudios = await pendingAudioPersistence.purgeExpired()
    }

    func refreshServerHistory(force: Bool = false) async {
        guard isServerLoggedIn else { return }
        if let inFlight = historyRefreshTask {
            await inFlight.value
            return
        }
        if !force, let last = lastHistoryRefreshAt,
           Date().timeIntervalSince(last) < Self.networkRefreshTTL {
            return
        }
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            await self.performServerHistoryRefresh()
        }
        historyRefreshTask = task
        await task.value
        historyRefreshTask = nil
    }

    private func performServerHistoryRefresh() async {
        guard isServerLoggedIn, let token = try? requireServerToken() else { return }
        isRefreshingHistory = true
        defer { isRefreshingHistory = false }
        do {
            let response = try await client.talkFlowServerAPI.listHistory(
                baseURL: settings.resolvedTalkflowServerBaseURL,
                token: token,
                limit: 200,
                offset: 0
            )
            let records = response.items.compactMap { ServerHistoryMapper.transcriptionRecord(from: $0) }
            history = historyStore.mergeWithServer(records)
            historyErrorMessage = nil
            lastHistoryRefreshAt = Date()
        } catch {
            // Keep local cache when the network fails; drop everything when the session expired.
            handleServerSessionError(error)
            historyErrorMessage = error.localizedDescription
        }
        await refreshServerAudioBackups(token: token)
    }

    private func refreshServerAudioBackups(token: String) async {
        do {
            serverAudioBackups = try await client.talkFlowServerAPI.listAudioBackups(
                baseURL: settings.resolvedTalkflowServerBaseURL,
                token: token
            )
        } catch TranscriptionError.serverError(statusCode: 404, _) {
            // Transition compatibility: ignore missing route without breaking history.
        } catch {
            handleServerSessionError(error)
        }
    }

    func currentKeyboardConfig() -> SharedKeyboardTranscriptionConfig? {
        let provider: TranscriptionProvider = .talkflowServer
        let apiKey = (try? secretStore.readSecret(for: provider.keychainAccount)) ?? ""
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let serverURL = settings.resolvedTalkflowServerBaseURL
        return SharedKeyboardTranscriptionConfig(
            provider: provider,
            model: settings.activeModel,
            apiKey: apiKey,
            serverBaseURL: serverURL,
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

    /// Cached (the Keychain is read once at launch and on pairing, never from `body`).
    private(set) var isKeyboardPaired: Bool = false

    var isMainKeyboardPaired: Bool {
        pairedKeyboardRoles.contains(.full)
    }

    var isVoiceKeyboardPaired: Bool {
        pairedKeyboardRoles.contains(.voice)
    }

    /// Enabled keyboards that still need a 1-tap pairing because this install has no App Group.
    var missingKeyboardPairingRoles: [KeyboardPairingRole] {
        guard !isAppGroupActive else { return [] }
        var missing: [KeyboardPairingRole] = []
        if setupStatus.isMainKeyboardEnabled && !pairedKeyboardRoles.contains(.full) {
            missing.append(.full)
        }
        if setupStatus.isVoiceKeyboardEnabled && !pairedKeyboardRoles.contains(.voice) {
            missing.append(.voice)
        }
        return missing
    }

    var needsKeyboardPairingPrompt: Bool {
        isServerLoggedIn && !missingKeyboardPairingRoles.isEmpty
    }

    func completeKeyboardPairing(bridgeToken: String, role: KeyboardPairingRole = .full) {
        guard sharedBridge.savePairedBridgeToken(bridgeToken, role: role) else { return }
        pairedKeyboardRoles = sharedBridge.pairedKeyboardRoles()
        isKeyboardPaired = !pairedKeyboardRoles.isEmpty
        syncKeyboardTranscriptionConfig()
        restartFlowServer(authToken: bridgeToken)
        if missingKeyboardPairingRoles.isEmpty {
            showKeyboardPairingSheet = false
        }
    }

    /// When the user opens TalkFlow because a keyboard asked them to, immediately offer the missing pairing step.
    func promptKeyboardPairingIfNeeded() {
        refreshSetupStatus()
        guard !didAutoPromptKeyboardPairing,
              !showOnboardingSheet,
              needsKeyboardPairingPrompt
        else { return }
        didAutoPromptKeyboardPairing = true
        showKeyboardPairingSheet = true
    }

    func openKeyboardPairingSheet() {
        refreshSetupStatus()
        showKeyboardPairingSheet = true
    }

    /// Warms the keyboard bridge. `FlowSessionServer` is only (re)started when it is not already running,
    /// so foregrounding the app never tears down a healthy listener.
    func activateBackgroundBridge() {
        syncKeyboardTranscriptionConfig()
        syncKeyboardHistory()
        ensureFlowServerRunning()
        if settings.keepMusicPlaying, AudioRecorderService.consumeInterruptedStandbyStart() {
            // Turning the setting off re-runs the regular session logic (see `settings.didSet`).
            recordMusicStartOutcome(failure: "l'audio a bloqué, option désactivée")
            settings.keepMusicPlaying = false
            return
        }
        if settings.keepMusicPlaying {
            idleShutdownTask?.cancel()
            idleShutdownTask = nil
            if audioRecorder.isEngineWarm && state != .recording {
                audioRecorder.shutdownBackgroundEngine()
            }
            let standbyReady = audioRecorder.ensureMusicStandby()
            isBackgroundSessionActive = flowServer?.isRunning == true && standbyReady
            return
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

    private func ensureFlowServerRunning() {
        if flowServer?.isRunning != true {
            let token = sharedBridge.loadOrCreateFlowBridgeToken()
            restartFlowServer(authToken: token)
        }
    }

    private func restartFlowServer(authToken: String) {
        flowServer?.stop()
        let handler = FlowSessionBridgeHandler(viewModel: self)
        let additionalTokens = sharedBridge.readPairedBridgeTokens().filter { $0 != authToken }
        let server = FlowSessionServer(authToken: authToken, additionalAuthTokens: additionalTokens, handler: handler)
        try? server.start()
        flowServer = server
        if settings.keepMusicPlaying {
            isBackgroundSessionActive = server.isRunning && audioRecorder.isMusicStandbyActive
        } else if settings.backgroundSessionDuration.keepsSessionWarm && audioRecorder.isEngineWarm {
            isBackgroundSessionActive = server.isRunning
        }
    }

    /// The audio session stays up between dictations: "Garder ma musique" (standby) or a timed warm session.
    private var keepsAudioWarm: Bool {
        settings.keepMusicPlaying || settings.backgroundSessionDuration.keepsSessionWarm
    }

    private func recordMusicStartOutcome(failure: String?) {
        let outcome = MusicStartOutcome(
            failure: failure,
            date: Date(),
            inBackground: UIApplication.shared.applicationState != .active
        )
        outcome.save()
        lastMusicStartOutcome = outcome
    }

    func stopBackgroundAudioEngine() {
        idleShutdownTask?.cancel()
        idleShutdownTask = nil
        audioRecorder.shutdownBackgroundEngine()
        isBackgroundSessionActive = false
    }

    func stopFlowServer() {
        flowServer?.stop()
        flowServer = nil
    }

    func deactivateBackgroundBridge() {
        stopBackgroundAudioEngine()
    }

    private func resetIdleShutdownTimer() {
        idleShutdownTask?.cancel()
        idleShutdownTask = nil
        guard !settings.keepMusicPlaying, let timeout = settings.backgroundSessionDuration.timeoutSeconds else {
            return
        }
        idleShutdownTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled, let self, self.state == .idle else { return }
            self.stopBackgroundAudioEngine()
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
        guard hasActiveAPIKey else {
            return FlowActionResponse(ok: false, error: "Connecte-toi dans l'app TalkFlow", needsForeground: true)
        }
        guard AVAudioApplication.shared.recordPermission == .granted else {
            return FlowActionResponse(ok: false, error: "Permission micro requise", needsForeground: true)
        }

        lastRemoteResult = nil
        stopAudioPlayback()
        prewarmServerConnection()
        do {
            try audioRecorder.startRecording(
                maxDurationSeconds: settings.maxRecordingSeconds,
                allowBackgroundWithoutWarmStart: true,
                mixWithOthers: settings.backgroundSessionDuration.keepsSessionWarm,
                musicStandby: settings.keepMusicPlaying
            ) { [weak self] reason in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if reason == .initialSilence {
                        if self.settings.keepMusicPlaying {
                            self.recordMusicStartOutcome(failure: "aucune voix reçue")
                        }
                        self.handleRemoteCancel()
                    } else {
                        _ = await self.handleRemoteStopAndTranscribe()
                    }
                }
            }
            state = .recording
            resetIdleShutdownTimer()
            if settings.keepMusicPlaying { recordMusicStartOutcome(failure: nil) }
            return FlowActionResponse(ok: true)
        } catch {
            if settings.keepMusicPlaying {
                // The standby stays up; only the capture failed.
                isBackgroundSessionActive = flowServer?.isRunning == true && audioRecorder.isMusicStandbyActive
                if case AudioRecorderError.failedToStartRecording(let details) = error {
                    recordMusicStartOutcome(failure: details)
                } else {
                    recordMusicStartOutcome(failure: error.localizedDescription)
                }
            } else {
                isBackgroundSessionActive = false
            }
            return FlowActionResponse(ok: false, error: error.localizedDescription, needsForeground: true)
        }
    }

    func handleRemoteStopAndTranscribe() async -> FlowActionResponse {
        if state == .transcribing, let existingTask = remoteTranscriptionTask {
            return await existingTask.value
        }
        if state == .idle,
           let res = lastRemoteResult,
           Date().timeIntervalSince(res.completedAt) < 60 {
            return FlowActionResponse(ok: true, text: res.text, payloadID: res.id.uuidString)
        }
        guard state == .recording else {
            return FlowActionResponse(ok: false, error: "Aucun enregistrement actif")
        }

        let keepWarm = keepsAudioWarm
        let captured: CapturedAudio
        do {
            captured = try audioRecorder.stopRecording(keepEngineWarm: keepWarm)
        } catch {
            state = .idle
            if !keepWarm { stopBackgroundAudioEngine() }
            // iOS can accept the start and still deliver no samples to a background app.
            if settings.keepMusicPlaying { recordMusicStartOutcome(failure: "aucun son reçu") }
            return FlowActionResponse(ok: false, error: error.localizedDescription)
        }
        if !keepWarm {
            isBackgroundSessionActive = false
        }
        state = .transcribing
        errorMessage = nil

        let task = Task<FlowActionResponse, Never> { @MainActor in
            let provider = settings.provider
            let model = settings.activeModel
            let style = settings.style
            let prompt = settings.effectiveSystemPrompt

            // WAV / M4A encoding runs off the MainActor.
            let audio: RecordedAudio
            do {
                audio = try await DictationAudioEncoder.encode(captured)
            } catch {
                state = .idle
                errorMessage = error.localizedDescription
                resetIdleShutdownTimer()
                return FlowActionResponse(ok: false, error: error.localizedDescription)
            }
            lastRecordedAudio = audio

            let apiKey = (try? secretStore.readSecret(for: provider.keychainAccount)) ?? ""
            // Write-ahead save (in parallel with the upload) so an iOS kill or background suspend
            // mid-inference NEVER loses this recording.
            let writeAheadTask = startWriteAhead(audio: audio, style: style, sourceWasKeyboard: true)

            do {
                let output = try await transcribeWithCurrentSettings(
                    audio: audio,
                    provider: provider,
                    model: model,
                    style: style,
                    apiKey: apiKey,
                    systemPrompt: prompt,
                    device: "keyboard"
                )
                if TranscriptionClient.looksLikePromptLeak(output.text) {
                    throw TranscriptionError.serverError(
                        statusCode: 502,
                        message: "Réponse invalide du modèle — audio sauvegardé"
                    )
                }
                let text = output.text
                let writeAheadRecord = await writeAheadTask.value
                if let savedID = writeAheadRecord?.id {
                    pendingAudios = await pendingAudioPersistence.markTranscribed(
                        id: savedID,
                        text: text,
                        serverRecordID: output.serverRecordID
                    )
                }
                lastWriteAheadPendingID = nil
                currentText = text
                lastRecordedAudio = nil
                state = .idle

                let record = Self.makeRecord(
                    text: text,
                    serverRecordID: output.serverRecordID,
                    hasAudio: output.hasAudio,
                    durationSeconds: audio.durationSeconds,
                    provider: provider,
                    model: model,
                    style: style
                )
                history = historyStore.append(record)
                let payload = SharedDictationPayload(text: text, style: style, sourceWasKeyboard: true)
                sharedBridge.publish(payload)
                lastRemoteResult = (id: payload.id, text: text, completedAt: Date())
                resetIdleShutdownTimer()
                return FlowActionResponse(ok: true, text: text, payloadID: payload.id.uuidString)
            } catch {
                handleServerSessionError(error)
                let writeAheadRecord = await writeAheadTask.value
                await recordFailedTranscription(
                    audio: audio,
                    style: style,
                    sourceWasKeyboard: true,
                    writeAheadRecord: writeAheadRecord,
                    message: error.localizedDescription
                )
                state = .idle
                errorMessage = error.localizedDescription
                resetIdleShutdownTimer()
                return FlowActionResponse(ok: false, error: error.localizedDescription)
            }
        }
        remoteTranscriptionTask = task
        let response = await task.value
        remoteTranscriptionTask = nil
        return response
    }

    func handleRemoteCancel() {
        let keepWarm = keepsAudioWarm
        if state == .recording {
            audioRecorder.cancelRecording(keepEngineWarm: keepWarm)
            state = .idle
        }
        if keepWarm {
            resetIdleShutdownTimer()
        } else {
            stopBackgroundAudioEngine()
        }
    }

    func refreshSetupStatus() {
        refreshAPIKeyStatuses()
        let keyboards = SetupStatus.detectEnabledKeyboards()
        setupStatus = SetupStatus(
            microphonePermission: AVAudioApplication.shared.recordPermission,
            hasAPIKey: hasActiveAPIKey,
            isKeyboardEnabled: keyboards.main || keyboards.voice,
            isMainKeyboardEnabled: keyboards.main,
            isVoiceKeyboardEnabled: keyboards.voice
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

    /// Human-readable name of the active model (server catalog label, raw id until the catalog is loaded).
    var activeModelDisplay: String {
        let id = settings.activeModel
        return availableServerModels.first(where: { $0.id == id })?.label ?? id
    }

    var canRetryLastAudio: Bool {
        lastRecordedAudio != nil && state == .idle
    }

    var isAppGroupActive: Bool {
        sharedBridge.isAppGroupAvailable
    }

    /// Fetches `/v1/stats` for the current account; keeps the cached response when offline.
    func refreshServerStats() async {
        guard isServerLoggedIn, let token = try? requireServerToken() else {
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
                token: token,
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

    func refreshLearnedKeyboardWords() {
        keyboardVocabularyStore.reload()
        learnedKeyboardWords = keyboardVocabularyStore.allLearnedEntries()
    }

    func removeLearnedKeyboardWord(_ word: String) {
        keyboardVocabularyStore.removeLearnedWord(word)
        UITextChecker.unlearnWord(word)
        learnedKeyboardWords = keyboardVocabularyStore.allLearnedEntries()
    }

    func resetKeyboardCorrectorDictionary() {
        let removedWords = keyboardVocabularyStore.resetAllLearnedData()
        for word in removedWords {
            UITextChecker.unlearnWord(word)
        }
        learnedKeyboardWords = []
    }

    func saveUserProfile(_ profile: UserProfileInfo) {
        userProfile = profile
        sharedBridge.saveUserProfile(profile)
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
            selectedTab = .settings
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

        guard hasActiveAPIKey else {
            errorMessage = TranscriptionError.missingAPIKey(settings.provider).localizedDescription
            selectedTab = .settings
            return
        }

        let granted = await audioRecorder.requestPermission()
        guard granted else {
            errorMessage = AudioRecorderError.microphonePermissionDenied.localizedDescription
            triggerErrorHaptic()
            return
        }

        // Fire-and-forget: opens the TLS connection to the server while the user is still talking.
        stopAudioPlayback()
        prewarmServerConnection()

        do {
            try audioRecorder.startRecording(
                maxDurationSeconds: settings.maxRecordingSeconds,
                allowBackgroundWithoutWarmStart: false,
                mixWithOthers: settings.backgroundSessionDuration.keepsSessionWarm,
                musicStandby: settings.keepMusicPlaying
            ) { [weak self] reason in
                guard let self else { return }
                if reason == .initialSilence {
                    self.cancelRecording()
                    self.errorMessage = "Aucune voix détectée."
                } else {
                    self.stopAndTranscribe()
                }
            }
            isBackgroundSessionActive = flowServer?.isRunning == true
                && (settings.keepMusicPlaying
                    ? audioRecorder.isMusicStandbyActive
                    : settings.backgroundSessionDuration.keepsSessionWarm && audioRecorder.isEngineWarm)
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
        let keepWarm = keepsAudioWarm
        audioRecorder.cancelRecording(keepEngineWarm: keepWarm)
        if !keepWarm {
            stopBackgroundAudioEngine()
        }
        state = .idle
        isKeyboardSession = false
        triggerImpactHaptic(style: .light)
    }

    func stopAndTranscribe() {
        guard state == .recording else { return }
        let keepWarm = keepsAudioWarm

        do {
            let captured = try audioRecorder.stopRecording(keepEngineWarm: keepWarm)
            if !keepWarm {
                stopBackgroundAudioEngine()
            }
            triggerImpactHaptic(style: .light)
            state = .transcribing
            errorMessage = nil
            Task {
                await encodeAndTranscribe(captured)
            }
        } catch {
            if !keepWarm {
                stopBackgroundAudioEngine()
            }
            state = .idle
            errorMessage = error.localizedDescription
            triggerErrorHaptic()
        }
    }

    /// Encodes the captured PCM (WAV, or M4A/AAC 32 kbps from 2 s) off the MainActor, then uploads it.
    private func encodeAndTranscribe(_ captured: CapturedAudio) async {
        do {
            let audio = try await DictationAudioEncoder.encode(captured)
            lastRecordedAudio = audio
            await transcribe(audio: audio)
        } catch {
            state = .idle
            errorMessage = error.localizedDescription
            triggerErrorHaptic()
        }
    }

    func retryLastAudio() {
        guard state == .idle, let audio = lastRecordedAudio else { return }
        errorMessage = nil
        let existingPendingID = lastWriteAheadPendingID
        Task {
            await transcribe(audio: audio, existingPendingID: existingPendingID)
        }
    }

    private func transcribe(audio: RecordedAudio, existingPendingID: UUID? = nil) async {
        state = .transcribing
        errorMessage = nil

        let provider = settings.provider
        let model = settings.activeModel
        let style = settings.style
        let prompt = settings.effectiveSystemPrompt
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

        // Write-ahead save runs in parallel with the upload (off the MainActor) so even an app kill or lock
        // mid-inference never loses the audio. A retry of the last recording reuses its existing pending file.
        let writeAheadTask = startWriteAhead(
            audio: audio,
            style: style,
            sourceWasKeyboard: fromKeyboard,
            existingPendingID: existingPendingID
        )

        do {
            let output = try await transcribeWithCurrentSettings(
                audio: audio,
                provider: provider,
                model: model,
                style: style,
                apiKey: apiKey,
                systemPrompt: prompt,
                device: fromKeyboard ? "keyboard" : "iphone"
            )
            if TranscriptionClient.looksLikePromptLeak(output.text) {
                throw TranscriptionError.serverError(
                    statusCode: 502,
                    message: "Réponse invalide du modèle — audio sauvegardé"
                )
            }
            let text = output.text

            let writeAheadRecord = await writeAheadTask.value
            if let savedID = writeAheadRecord?.id {
                pendingAudios = await pendingAudioPersistence.markTranscribed(
                    id: savedID,
                    text: text,
                    serverRecordID: output.serverRecordID
                )
            }
            lastWriteAheadPendingID = nil
            currentText = text
            lastRecordedAudio = nil
            state = .idle

            let record = Self.makeRecord(
                text: text,
                serverRecordID: output.serverRecordID,
                hasAudio: output.hasAudio,
                durationSeconds: audio.durationSeconds,
                provider: provider,
                model: model,
                style: style
            )
            history = historyStore.append(record)
            Task { await refreshServerHistory() }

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
            handleServerSessionError(error)
            let writeAheadRecord = await writeAheadTask.value
            await recordFailedTranscription(
                audio: audio,
                style: style,
                sourceWasKeyboard: fromKeyboard,
                writeAheadRecord: writeAheadRecord,
                message: error.localizedDescription
            )
            state = .idle
            errorMessage = "\(error.localizedDescription) (Audio sauvegardé dans Historique)"
            triggerErrorHaptic()
        }
    }

    /// Starts the write-ahead pending save without blocking the upload. Resolves to the pending record
    /// (an existing one when retrying), or `nil` when the disk write failed.
    private func startWriteAhead(
        audio: RecordedAudio,
        style: DictationStyle,
        sourceWasKeyboard: Bool,
        existingPendingID: UUID? = nil
    ) -> Task<PendingAudioRecord?, Never> {
        if let existingPendingID,
           let existing = pendingAudios.first(where: { $0.id == existingPendingID }) {
            lastWriteAheadPendingID = existing.id
            return Task { existing }
        }
        let persistence = pendingAudioPersistence
        return Task<PendingAudioRecord?, Never> {
            await persistence.save(
                audioData: audio.data,
                durationSeconds: audio.durationSeconds,
                style: style,
                audioFormat: audio.format,
                lastError: "Transcription interrompue, appuie sur Réessayer",
                sourceWasKeyboard: sourceWasKeyboard
            )
        }
    }

    /// Marks the write-ahead file as failed (or saves the audio when the write-ahead itself failed).
    private func recordFailedTranscription(
        audio: RecordedAudio,
        style: DictationStyle,
        sourceWasKeyboard: Bool,
        writeAheadRecord: PendingAudioRecord?,
        message: String
    ) async {
        if let savedID = writeAheadRecord?.id {
            lastWriteAheadPendingID = savedID
            pendingAudios = await pendingAudioPersistence.updateError(id: savedID, message: message)
        } else {
            let saved = await pendingAudioPersistence.save(
                audioData: audio.data,
                durationSeconds: audio.durationSeconds,
                style: style,
                audioFormat: audio.format,
                lastError: message,
                sourceWasKeyboard: sourceWasKeyboard
            )
            lastWriteAheadPendingID = saved?.id
            pendingAudios = await pendingAudioPersistence.load()
        }
    }

    /// Opens the TLS connection to the TalkFlow server (`GET /health`) while the user is dictating,
    /// so the final upload skips the handshake. Fire-and-forget: failures are ignored.
    private func prewarmServerConnection() {
        guard isServerLoggedIn else { return }
        let base = settings.resolvedTalkflowServerBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBase = base.hasSuffix("/") ? String(base.dropLast()) : base
        guard let url = URL(string: trimmedBase + "/health") else { return }
        Task.detached(priority: .utility) {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 5
            request.cachePolicy = .reloadIgnoringLocalCacheData
            _ = try? await URLSession.shared.data(for: request)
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
        selectedTab = .dictation
    }

    func toggleKeepHistoryRecord(_ record: TranscriptionRecord) {
        history = historyStore.setKept(id: record.id, !record.isKept)
    }

    func deleteHistoryRecord(id: UUID) {
        guard let record = history.first(where: { $0.id == id }) else { return }
        guard let serverID = record.serverID else {
            // Local-only row (never confirmed by the server).
            history = historyStore.delete(id: id)
            return
        }
        let baseURL = settings.resolvedTalkflowServerBaseURL
        Task { @MainActor in
            do {
                let token = try requireServerToken()
                try await client.talkFlowServerAPI.deleteHistoryItem(baseURL: baseURL, token: token, id: serverID)
                history = historyStore.delete(id: id)
                historyErrorMessage = nil
            } catch TranscriptionError.serverError(statusCode: 404, _) {
                history = historyStore.delete(id: id)
            } catch {
                handleServerSessionError(error)
                historyErrorMessage = "Suppression impossible : \(error.localizedDescription)"
            }
        }
    }

    func retryPendingAudio(_ pending: PendingAudioRecord, model overrideModel: String? = nil) async {
        guard retryingPendingID == nil else { return }
        // Claim the slot before any await so a double tap cannot upload twice.
        retryingPendingID = pending.id
        defer { retryingPendingID = nil }
        historyErrorMessage = nil

        guard let audioData = await pendingAudioPersistence.readAudioData(for: pending.id) else {
            pendingAudios = await pendingAudioPersistence.delete(id: pending.id)
            return
        }

        let provider = settings.provider
        let trimmedOverride = overrideModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (trimmedOverride?.isEmpty == false) ? trimmedOverride! : settings.activeModel
        let prompt = pending.style.buildSystemPrompt(
            customDictionary: settings.customDictionary,
            snippets: settings.snippets,
            customInstructions: settings.customInstructions
        )
        let apiKey = (try? secretStore.readSecret(for: provider.keychainAccount)) ?? ""

        do {
            let output = try await transcribeWithCurrentSettings(
                audio: RecordedAudio(
                    data: audioData,
                    format: pending.audioFormat,
                    durationSeconds: pending.durationSeconds
                ),
                provider: provider,
                model: model,
                style: pending.style,
                apiKey: apiKey,
                systemPrompt: prompt,
                device: pending.sourceWasKeyboard ? "keyboard" : "iphone"
            )
            if TranscriptionClient.looksLikePromptLeak(output.text) {
                throw TranscriptionError.serverError(
                    statusCode: 502,
                    message: "Réponse invalide du modèle — audio sauvegardé"
                )
            }
            let text = output.text
            currentText = text
            if lastWriteAheadPendingID == pending.id {
                lastWriteAheadPendingID = nil
                lastRecordedAudio = nil
            }
            let record = Self.makeRecord(
                text: text,
                serverRecordID: output.serverRecordID,
                hasAudio: output.hasAudio,
                durationSeconds: pending.durationSeconds,
                provider: provider,
                model: model,
                style: pending.style
            )
            history = historyStore.append(record)
            pendingAudios = await pendingAudioPersistence.markTranscribed(
                id: pending.id,
                text: text,
                serverRecordID: output.serverRecordID
            )
            copyText(text)
        } catch {
            handleServerSessionError(error)
            if pending.status == .pending {
                pendingAudios = await pendingAudioPersistence.updateError(id: pending.id, message: error.localizedDescription)
            }
            errorMessage = error.localizedDescription
            historyErrorMessage = error.localizedDescription
            triggerErrorHaptic()
        }
    }

    func deletePendingAudio(id: UUID) {
        if playingAudioKey == id.uuidString {
            stopAudioPlayback()
        }
        pendingAudios.removeAll { $0.id == id }
        if lastWriteAheadPendingID == id {
            lastWriteAheadPendingID = nil
        }
        let persistence = pendingAudioPersistence
        Task { [weak self] in
            let remaining = await persistence.delete(id: id)
            self?.pendingAudios = remaining
        }
    }

    // MARK: - Server Audio Backups & Retranscription

    func retryServerAudioBackup(_ backup: ServerAudioBackup, model overrideModel: String? = nil) async {
        guard retryingServerBackupID == nil else { return }
        retryingServerBackupID = backup.id
        defer { retryingServerBackupID = nil }
        historyErrorMessage = nil

        let trimmedOverride = overrideModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (trimmedOverride?.isEmpty == false) ? trimmedOverride! : settings.activeModel

        do {
            let token = try requireServerToken()
            let result = try await client.talkFlowServerAPI.transcribeAudioBackup(
                baseURL: settings.resolvedTalkflowServerBaseURL,
                token: token,
                backupID: backup.id,
                model: model,
                style: backup.parsedStyle
            )
            if TranscriptionClient.looksLikePromptLeak(result.text) {
                throw TranscriptionError.serverError(
                    statusCode: 502,
                    message: "Réponse invalide du modèle — audio sauvegardé"
                )
            }
            let record = Self.makeRecord(
                text: result.text,
                serverRecordID: result.id,
                hasAudio: result.hasAudio,
                durationSeconds: backup.durationSeconds,
                provider: .talkflowServer,
                model: model,
                style: backup.parsedStyle
            )
            history = historyStore.append(record)
            currentText = result.text
            serverAudioBackups.removeAll { $0.id == backup.id }
            await refreshServerAudioBackups(token: token)
            copyText(result.text)
        } catch {
            handleServerSessionError(error)
            errorMessage = error.localizedDescription
            historyErrorMessage = error.localizedDescription
            triggerErrorHaptic()
        }
    }

    func deleteServerAudioBackup(_ backup: ServerAudioBackup) async {
        if playingAudioKey == backup.id {
            stopAudioPlayback()
        }
        do {
            let token = try requireServerToken()
            try await client.talkFlowServerAPI.deleteAudioBackup(
                baseURL: settings.resolvedTalkflowServerBaseURL,
                token: token,
                backupID: backup.id
            )
            serverAudioBackups.removeAll { $0.id == backup.id }
            historyErrorMessage = nil
        } catch TranscriptionError.serverError(statusCode: 404, _) {
            serverAudioBackups.removeAll { $0.id == backup.id }
        } catch {
            handleServerSessionError(error)
            historyErrorMessage = "Suppression impossible : \(error.localizedDescription)"
            triggerErrorHaptic()
        }
    }

    func retranscribeHistoryRecord(_ record: TranscriptionRecord, model overrideModel: String? = nil) async {
        guard retranscribingRecordID == nil else { return }
        retranscribingRecordID = record.id
        defer { retranscribingRecordID = nil }
        historyErrorMessage = nil

        let trimmedOverride = overrideModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveModel = (trimmedOverride?.isEmpty == false) ? trimmedOverride! : settings.activeModel
        let effectiveStyle = record.style ?? settings.style
        let localMatch = localAudioRecord(for: record)

        do {
            var updatedRecord: TranscriptionRecord?

            if let serverID = record.serverID?.trimmingCharacters(in: .whitespacesAndNewlines),
               !serverID.isEmpty,
               record.hasAudio {
                do {
                    let token = try requireServerToken()
                    let item = try await client.talkFlowServerAPI.retranscribeHistoryRecord(
                        baseURL: settings.resolvedTalkflowServerBaseURL,
                        token: token,
                        recordID: serverID,
                        model: effectiveModel,
                        style: effectiveStyle
                    )
                    if TranscriptionClient.looksLikePromptLeak(item.text) {
                        throw TranscriptionError.serverError(
                            statusCode: 502,
                            message: "Réponse invalide du modèle — texte inchangé"
                        )
                    }
                    guard var mapped = ServerHistoryMapper.transcriptionRecord(from: item) else {
                        throw TranscriptionError.invalidResponse
                    }
                    mapped.isKept = record.isKept
                    updatedRecord = mapped
                } catch {
                    if case TranscriptionError.sessionExpired = error {
                        throw error
                    }
                    if case TranscriptionError.serverError(statusCode: 502, let message) = error,
                       message.contains("Réponse invalide") {
                        throw error
                    }
                    // Fallback to local vault audio if server retranscription failed and local audio exists.
                    guard let localMatch else { throw error }
                    updatedRecord = try await retranscribeRecordUsingLocalAudio(
                        record: record,
                        local: localMatch,
                        model: effectiveModel,
                        style: effectiveStyle
                    )
                }
            } else if let localMatch {
                updatedRecord = try await retranscribeRecordUsingLocalAudio(
                    record: record,
                    local: localMatch,
                    model: effectiveModel,
                    style: effectiveStyle
                )
            } else {
                throw TranscriptionError.serverError(statusCode: 404, message: "Audio original indisponible")
            }

            guard let finalRecord = updatedRecord else { return }
            applyUpdatedHistoryRecord(finalRecord, replacing: record)
            currentText = finalRecord.text
            copyText(finalRecord.text)
        } catch {
            handleServerSessionError(error)
            errorMessage = error.localizedDescription
            historyErrorMessage = error.localizedDescription
            triggerErrorHaptic()
        }
    }

    private func retranscribeRecordUsingLocalAudio(
        record: TranscriptionRecord,
        local: PendingAudioRecord,
        model: String,
        style: DictationStyle
    ) async throws -> TranscriptionRecord {
        guard let audioData = await pendingAudioPersistence.readAudioData(for: local.id) else {
            throw TranscriptionError.serverError(statusCode: 404, message: "Fichier audio local introuvable")
        }
        let provider = settings.provider
        let prompt = style.buildSystemPrompt(
            customDictionary: settings.customDictionary,
            snippets: settings.snippets,
            customInstructions: settings.customInstructions
        )
        let apiKey = (try? secretStore.readSecret(for: provider.keychainAccount)) ?? ""
        let output = try await transcribeWithCurrentSettings(
            audio: RecordedAudio(
                data: audioData,
                format: local.audioFormat,
                durationSeconds: local.durationSeconds
            ),
            provider: provider,
            model: model,
            style: style,
            apiKey: apiKey,
            systemPrompt: prompt,
            device: local.sourceWasKeyboard ? "keyboard" : "iphone"
        )
        if TranscriptionClient.looksLikePromptLeak(output.text) {
            throw TranscriptionError.serverError(
                statusCode: 502,
                message: "Réponse invalide du modèle — audio sauvegardé"
            )
        }
        let resolvedServerID = output.serverRecordID ?? record.serverID
        pendingAudios = await pendingAudioPersistence.markTranscribed(
            id: local.id,
            text: output.text,
            serverRecordID: resolvedServerID
        )
        return TranscriptionRecord(
            id: record.id,
            createdAt: record.createdAt,
            text: output.text,
            durationSeconds: record.durationSeconds,
            provider: provider,
            model: model,
            style: style,
            isKept: record.isKept,
            serverID: resolvedServerID,
            hasAudio: record.hasAudio || output.hasAudio
        )
    }

    private func applyUpdatedHistoryRecord(_ updated: TranscriptionRecord, replacing previous: TranscriptionRecord) {
        if let idx = history.firstIndex(where: { $0.id == previous.id }) {
            history[idx] = updated
        } else {
            history.insert(updated, at: 0)
        }
        if updated.serverID != nil {
            if updated.id != previous.id {
                historyStore.delete(id: previous.id)
            }
            let serverRows = history.filter { $0.serverID != nil }
            history = historyStore.mergeWithServer(serverRows)
        } else {
            historyStore.delete(id: previous.id)
            history = historyStore.append(updated).sorted { $0.createdAt > $1.createdAt }
        }
    }

    // MARK: - Audio Playback & Export

    func togglePlayback(forLocal pending: PendingAudioRecord) {
        let key = pending.id.uuidString
        if playingAudioKey == key {
            stopAudioPlayback()
            return
        }
        stopAudioPlayback()
        loadingAudioKey = key

        audioPlaybackTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.loadingAudioKey == key {
                    self.loadingAudioKey = nil
                }
            }
            guard let url = await self.pendingAudioPersistence.audioFileURL(for: pending.id) else {
                self.historyErrorMessage = "Fichier audio local introuvable."
                self.triggerErrorHaptic()
                return
            }
            guard !Task.isCancelled, self.loadingAudioKey == key else { return }
            self.startPlayback(from: url, key: key)
        }
    }

    func togglePlayback(forServerBackup backup: ServerAudioBackup) {
        let key = backup.id
        if playingAudioKey == key {
            stopAudioPlayback()
            return
        }
        stopAudioPlayback()
        loadingAudioKey = key

        audioPlaybackTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.loadingAudioKey == key {
                    self.loadingAudioKey = nil
                }
            }
            do {
                let url = try await self.cachedAudioURL(cachePrefix: "backup-\(backup.id)") { token in
                    try await self.client.talkFlowServerAPI.fetchAudioBackupAudio(
                        baseURL: self.settings.resolvedTalkflowServerBaseURL,
                        token: token,
                        backupID: backup.id
                    )
                }
                guard !Task.isCancelled, self.loadingAudioKey == key else { return }
                self.startPlayback(from: url, key: key)
            } catch is CancellationError {
                return
            } catch {
                self.handleServerSessionError(error)
                self.historyErrorMessage = "Lecture audio impossible : \(error.localizedDescription)"
                self.triggerErrorHaptic()
            }
        }
    }

    func togglePlayback(forHistory record: TranscriptionRecord) {
        let key = record.id.uuidString
        if playingAudioKey == key {
            stopAudioPlayback()
            return
        }
        stopAudioPlayback()
        loadingAudioKey = key

        audioPlaybackTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.loadingAudioKey == key {
                    self.loadingAudioKey = nil
                }
            }
            if let local = self.localAudioRecord(for: record),
               let localURL = await self.pendingAudioPersistence.audioFileURL(for: local.id) {
                guard !Task.isCancelled, self.loadingAudioKey == key else { return }
                self.startPlayback(from: localURL, key: key)
                return
            }
            guard let serverID = record.serverID?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !serverID.isEmpty,
                  record.hasAudio else {
                self.historyErrorMessage = "Audio indisponible pour cette dictée."
                self.triggerErrorHaptic()
                return
            }
            do {
                let url = try await self.cachedAudioURL(cachePrefix: "history-\(serverID)") { token in
                    try await self.client.talkFlowServerAPI.fetchHistoryAudio(
                        baseURL: self.settings.resolvedTalkflowServerBaseURL,
                        token: token,
                        recordID: serverID
                    )
                }
                guard !Task.isCancelled, self.loadingAudioKey == key else { return }
                self.startPlayback(from: url, key: key)
            } catch is CancellationError {
                return
            } catch {
                self.handleServerSessionError(error)
                self.historyErrorMessage = "Lecture audio impossible : \(error.localizedDescription)"
                self.triggerErrorHaptic()
            }
        }
    }

    func stopAudioPlayback() {
        audioPlaybackTask?.cancel()
        audioPlaybackTask = nil
        loadingAudioKey = nil
        let hadPlayer = audioPlayer != nil || playingAudioKey != nil
        audioPlayer?.stop()
        audioPlayer = nil
        audioPlayerDelegate = nil
        playingAudioKey = nil
        if hadPlayer && !keepsAudioWarm {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    func audioExportURL(forLocal pending: PendingAudioRecord) async -> URL? {
        await pendingAudioPersistence.audioFileURL(for: pending.id)
    }

    func audioExportData(forLocal pending: PendingAudioRecord) async -> Data? {
        await pendingAudioPersistence.readAudioData(for: pending.id)
    }

    private static var playbackCacheDirectoryURL: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("TalkFlowAudioPlaybackCache", isDirectory: true)
    }

    private func cachedAudioURL(
        cachePrefix: String,
        fetcher: (String) async throws -> (data: Data, audioFormat: String)
    ) async throws -> URL {
        let safePrefix = cachePrefix.replacingOccurrences(of: "/", with: "_")
        let cacheDir = Self.playbackCacheDirectoryURL
        let fileManager = FileManager.default
        if let existing = try? fileManager.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil)
            .first(where: { $0.deletingPathExtension().lastPathComponent == safePrefix }) {
            return existing
        }
        let token = try requireServerToken()
        let result = try await fetcher(token)
        let ext = result.audioFormat.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let fileExt = ext.isEmpty ? "m4a" : ext
        try fileManager.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let fileURL = cacheDir.appendingPathComponent("\(safePrefix).\(fileExt)")
        try result.data.write(to: fileURL, options: .atomic)
        return fileURL
    }

    private func startPlayback(from url: URL, key: String) {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)

            let player = try AVAudioPlayer(contentsOf: url)
            let delegate = AudioPlaybackDelegate { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.playingAudioKey == key else { return }
                    self.stopAudioPlayback()
                }
            }
            player.delegate = delegate
            guard player.prepareToPlay(), player.play() else {
                throw TranscriptionError.invalidResponse
            }
            audioPlayer = player
            audioPlayerDelegate = delegate
            playingAudioKey = key
        } catch {
            stopAudioPlayback()
            historyErrorMessage = "Lecture audio impossible : \(error.localizedDescription)"
            triggerErrorHaptic()
        }
    }

    /// Deletes the whole history on the server, then locally. Kept rows stay on this device only.
    func clearHistory() {
        let baseURL = settings.resolvedTalkflowServerBaseURL
        Task { @MainActor in
            do {
                if let token = try? requireServerToken() {
                    try await client.talkFlowServerAPI.clearHistory(baseURL: baseURL, token: token)
                }
                history = historyStore.clear()
                historyErrorMessage = nil
            } catch {
                handleServerSessionError(error)
                historyErrorMessage = "Impossible de vider l'historique : \(error.localizedDescription)"
            }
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
        let provider = settings.provider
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
                baseURL: settings.resolvedTalkflowServerBaseURL
            )
            connectionTestState = .success
            triggerSuccessHaptic()
        } catch {
            if overrideKey == nil {
                handleServerSessionError(error)
            }
            connectionTestState = .failure(error.localizedDescription)
            triggerErrorHaptic()
        }
    }

    func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: - Serveur TalkFlow

    var isServerLoggedIn: Bool {
        hasAPIKey(for: .talkflowServer)
    }

    func loginToServer(email: String, password: String) async throws {
        let session = try await client.talkFlowServerAPI.login(
            baseURL: settings.resolvedTalkflowServerBaseURL,
            email: email,
            password: password,
            deviceName: UIDevice.current.name
        )
        try applyServerSession(session)
    }

    func logoutFromServer() async {
        let token = (try? secretStore.readSecret(for: TranscriptionProvider.talkflowServer.keychainAccount)) ?? ""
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

    func refreshServerAccount() async {
        guard let token = try? requireServerToken() else { return }
        do {
            let me = try await client.talkFlowServerAPI.fetchMe(
                baseURL: settings.resolvedTalkflowServerBaseURL,
                token: token
            )
            serverUser = me.user
            serverAccountStore.saveUser(me.user)
            applyServerProfile(me.profile)
        } catch {
            handleServerSessionError(error)
        }
    }

    func credential(for provider: TranscriptionProvider) -> String {
        (try? secretStore.readSecret(for: provider.keychainAccount)) ?? ""
    }

    func handleAuxiliaryServerError(_ error: Error) {
        handleServerSessionError(error)
    }

    /// Loads the model catalog. Deduplicated in flight and cached for 45 s (per server URL);
    /// `force` bypasses the cache (explicit retry, URL change).
    func fetchServerModelCatalog(force: Bool = false) async throws -> ServerModelsListResponse {
        let baseURL = settings.resolvedTalkflowServerBaseURL
        if !force, let cached = lastModelCatalog,
           cached.baseURL == baseURL,
           Date().timeIntervalSince(cached.fetchedAt) < Self.networkRefreshTTL {
            return cached.response
        }
        if let inFlight = modelCatalogTask {
            return try await inFlight.value
        }
        let task = Task { @MainActor [weak self] () throws -> ServerModelsListResponse in
            guard let self else { throw CancellationError() }
            return try await self.withServerToken { token in
                try await self.client.talkFlowServerAPI.listModels(baseURL: baseURL, token: token)
            }
        }
        modelCatalogTask = task
        defer { modelCatalogTask = nil }
        let response = try await task.value
        availableServerModels = response.models
        lastModelCatalog = (response, baseURL, Date())
        if !TranscriptionProvider.allowSecondaryModels {
            let normalized = TranscriptionProvider.talkflowServer.normalizedServerModelList(
                catalog: response,
                savedModel: settings.model(for: .talkflowServer)
            )
            if settings.model(for: .talkflowServer) != normalized.selectedID {
                settings.setModel(normalized.selectedID, for: .talkflowServer)
            }
        }
        return response
    }

    func selectServerTranscriptionModel(id: String) async throws {
        let baseURL = settings.resolvedTalkflowServerBaseURL
        let profile = try await withServerToken { token in
            try await self.client.talkFlowServerAPI.updateProfileModel(baseURL: baseURL, token: token, model: id)
        }
        applyServerProfile(profile)
        if settings.model(for: .talkflowServer) != id {
            settings.setModel(id, for: .talkflowServer)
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

    /// Runs an authenticated server call; a 401 clears the session everywhere before rethrowing.
    private func withServerToken<T>(_ operation: (String) async throws -> T) async throws -> T {
        let token = try requireServerToken()
        do {
            return try await operation(token)
        } catch {
            handleServerSessionError(error)
            throw error
        }
    }

    private func applyServerSession(_ session: ServerSession) throws {
        try secretStore.saveSecret(session.accessToken, for: TranscriptionProvider.talkflowServer.keychainAccount)
        serverUser = session.user
        serverAccountStore.saveUser(session.user)
        refreshAPIKeyStatuses()
        applyServerProfile(session.profile)
        refreshSetupStatus()
        syncKeyboardTranscriptionConfig()
        connectionTestState = .idle
        errorMessage = nil
        Task { await refreshServerHistory(force: true) }
    }

    private func applyServerProfile(_ profile: ServerUserProfile) {
        isApplyingServerProfile = true
        defer { isApplyingServerProfile = false }

        if let model = profile.model?.trimmingCharacters(in: .whitespacesAndNewlines),
           !model.isEmpty {
            if TranscriptionProvider.allowSecondaryModels {
                settings.setModel(model, for: .talkflowServer)
            } else {
                let allowedIDs = Set(availableServerModels.map(\.id))
                let resolvedModel: String
                if !allowedIDs.isEmpty {
                    resolvedModel = allowedIDs.contains(model)
                        ? model
                        : (availableServerModels.first?.id ?? TranscriptionProvider.talkflowServer.defaultModel)
                } else {
                    resolvedModel = (model == TranscriptionProvider.talkflowServer.defaultModel)
                        ? model
                        : TranscriptionProvider.talkflowServer.defaultModel
                }
                settings.setModel(resolvedModel, for: .talkflowServer)
            }
        }

        if settings.customDictionary.isEmpty, let remoteDictionary = profile.customDictionary {
            let cleaned = remoteDictionary
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !cleaned.isEmpty {
                settings.customDictionary = cleaned
            }
        }

        if settings.snippets.isEmpty, let remoteSnippets = profile.snippets {
            let cleaned = remoteSnippets.compactMap { snippet -> VoiceSnippet? in
                let trigger = snippet.trigger.trimmingCharacters(in: .whitespacesAndNewlines)
                let expansion = snippet.expansion.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trigger.isEmpty, !expansion.isEmpty else { return nil }
                return VoiceSnippet(id: snippet.id, trigger: trigger, expansion: expansion)
            }
            if !cleaned.isEmpty {
                settings.snippets = cleaned
            }
        }

        if settings.customInstructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let remoteInstructions = profile.customInstructions?.trimmingCharacters(in: .whitespacesAndNewlines),
           !remoteInstructions.isEmpty {
            settings.customInstructions = remoteInstructions
        }
    }

    private func scheduleServerProfileSync() {
        profileSyncTask?.cancel()
        profileSyncTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.0))
            guard !Task.isCancelled, let self else { return }
            await self.pushProfileToServerBestEffort()
        }
    }

    private func pushProfileToServerBestEffort() async {
        guard settings.provider == .talkflowServer,
              isServerLoggedIn,
              let token = try? requireServerToken()
        else { return }
        let snapshot = settings
        do {
            _ = try await client.talkFlowServerAPI.updateProfile(
                baseURL: snapshot.resolvedTalkflowServerBaseURL,
                token: token,
                style: snapshot.style,
                customDictionary: snapshot.customDictionary,
                snippets: snapshot.snippets,
                customInstructions: snapshot.customInstructions
            )
        } catch {
            handleServerSessionError(error)
        }
    }

    private func clearServerSession() {
        profileSyncTask?.cancel()
        profileSyncTask = nil
        try? secretStore.deleteSecret(for: TranscriptionProvider.talkflowServer.keychainAccount)
        serverUser = nil
        serverAccountStore.clear()
        availableServerModels = []
        lastModelCatalog = nil
        lastHistoryRefreshAt = nil
        statsCacheStore.clear()
        serverStats = nil
        statsErrorMessage = nil
        historyStore.removeAll()
        history = []
        historyErrorMessage = nil
        serverAudioBackups = []
        retryingServerBackupID = nil
        retranscribingRecordID = nil
        stopAudioPlayback()
        try? FileManager.default.removeItem(at: Self.playbackCacheDirectoryURL)
        currentText = ""
        lastRecordedAudio = nil
        lastWriteAheadPendingID = nil
        lastRemoteResult = nil
        stopBackgroundAudioEngine()
        stopFlowServer()
        MeetingRecordStore().clearAll()
        onClearServerSession?()
        refreshAPIKeyStatuses()
        refreshSetupStatus()
        sharedBridge.clearKeyboardConfig()
        connectionTestState = .idle
    }

    private func requireServerToken() throws -> String {
        let token = (try? secretStore.readSecret(for: TranscriptionProvider.talkflowServer.keychainAccount)) ?? ""
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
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

    private static func applyIOSAccountOnlyMode(
        settings: inout TranscriptionSettings,
        settingsStore: TranscriptionSettingsStore,
        secretStore: any SecretStoring
    ) {
        var needsSave = false
        if settings.provider != .talkflowServer {
            settings.provider = .talkflowServer
            needsSave = true
        }
        if !TranscriptionProvider.allowSecondaryModels {
            for provider in TranscriptionProvider.allCases {
                if settings.model(for: provider) != provider.defaultModel {
                    settings.setModel(provider.defaultModel, for: provider)
                    needsSave = true
                }
            }
        }
        if !UserDefaults.standard.bool(forKey: iosAPIKeysPurgedKey) {
            for provider in [TranscriptionProvider.googleAIStudio, .openRouter] {
                try? secretStore.deleteSecret(for: provider.keychainAccount)
            }
            UserDefaults.standard.set(true, forKey: iosAPIKeysPurgedKey)
        }
        if needsSave {
            settingsStore.save(settings)
        }
    }

    private func transcribeWithCurrentSettings(
        audio: RecordedAudio,
        provider: TranscriptionProvider,
        model: String,
        style: DictationStyle,
        apiKey: String,
        systemPrompt: String,
        device: String
    ) async throws -> TranscriptionClient.Output {
        try await client.transcribeDetailed(
            audioData: audio.data,
            audioFormat: audio.format,
            provider: provider,
            model: model,
            apiKey: apiKey,
            systemPrompt: systemPrompt,
            baseURL: settings.resolvedTalkflowServerBaseURL,
            style: style,
            device: device,
            durationSeconds: audio.durationSeconds
        )
    }

    /// Local copy of a dictation: uses the server history id when the server returned one, so the next sync
    /// recognises the row instead of duplicating it.
    private static func makeRecord(
        text: String,
        serverRecordID: String?,
        hasAudio: Bool = false,
        durationSeconds: TimeInterval,
        provider: TranscriptionProvider,
        model: String,
        style: DictationStyle
    ) -> TranscriptionRecord {
        TranscriptionRecord(
            id: serverRecordID.map(ServerHistoryMapper.uuid(from:)) ?? UUID(),
            text: text,
            durationSeconds: durationSeconds,
            provider: provider,
            model: model,
            style: style,
            serverID: serverRecordID,
            hasAudio: hasAudio
        )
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

/// Bridges `AVAudioPlayerDelegate` completion/error callbacks to `@MainActor`.
private final class AudioPlaybackDelegate: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
    private let onFinish: @Sendable () -> Void

    init(onFinish: @escaping @Sendable () -> Void) {
        self.onFinish = onFinish
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        onFinish()
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        onFinish()
    }
}

/// Serialises every `PendingAudioStore` access (file I/O + index read-modify-write) off the MainActor.
actor PendingAudioPersistence {
    private let store: PendingAudioStore

    init(directoryURL: URL? = nil) {
        store = PendingAudioStore(directoryURL: directoryURL)
    }

    func load() -> [PendingAudioRecord] {
        store.load()
    }

    func audioFileURL(for id: UUID) -> URL? {
        store.audioFileURL(for: id)
    }

    func save(
        audioData: Data,
        durationSeconds: TimeInterval,
        style: DictationStyle,
        audioFormat: String,
        lastError: String,
        sourceWasKeyboard: Bool
    ) -> PendingAudioRecord? {
        store.save(
            audioData: audioData,
            durationSeconds: durationSeconds,
            style: style,
            audioFormat: audioFormat,
            lastError: lastError,
            sourceWasKeyboard: sourceWasKeyboard
        )
    }

    func readAudioData(for id: UUID) -> Data? {
        store.readAudioData(for: id)
    }

    func markTranscribed(id: UUID, text: String, serverRecordID: String?) -> [PendingAudioRecord] {
        store.markTranscribed(id: id, text: text, serverRecordID: serverRecordID)
    }

    func upsertBackup(_ payload: FlowAudioBackupPayload) -> PendingAudioRecord? {
        store.upsertBackup(
            id: payload.id,
            audioData: payload.audioData,
            durationSeconds: payload.durationSeconds,
            style: payload.style,
            audioFormat: payload.audioFormat,
            status: payload.status,
            lastError: payload.lastError,
            transcriptionText: payload.transcriptionText,
            serverRecordID: payload.serverRecordID,
            sourceWasKeyboard: true,
            syncedToHostApp: true
        )
    }

    func updateError(id: UUID, message: String) -> [PendingAudioRecord] {
        store.updateError(id: id, message: message)
    }

    func delete(id: UUID) -> [PendingAudioRecord] {
        store.delete(id: id)
    }

    func purgeExpired(maxAgeSeconds: TimeInterval = 7 * 86_400) -> [PendingAudioRecord] {
        store.purgeExpired(maxAgeSeconds: maxAgeSeconds)
    }
}
