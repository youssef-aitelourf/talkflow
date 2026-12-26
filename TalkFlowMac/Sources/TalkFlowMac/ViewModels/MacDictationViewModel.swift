import AppKit
import AVFoundation
import Foundation
import Observation
import os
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

/// Action triggered when the user clicks a floating HUD toast.
enum MacHUDToastAction: Equatable {
    case openHub(MacSidebarTab?)
    case retryPending(UUID)
}

/// Serializes `PendingAudioStore` disk access on a dedicated queue so the `MainActor`
/// (which also drives the `CGEventTap` hotkeys) never blocks on file I/O.
private final class PendingAudioIO: @unchecked Sendable {
    let store: PendingAudioStore
    private let queue = DispatchQueue(label: "com.youssef.talkflow.mac.pending-audio", qos: .userInitiated)

    init(store: PendingAudioStore) {
        self.store = store
    }

    func run<T: Sendable>(_ work: @escaping @Sendable (PendingAudioStore) -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: work(self.store))
            }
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
    private let pendingIO: PendingAudioIO
    private let settingsStore: TranscriptionSettingsStore
    private let serverAccountStore: ServerAccountSnapshotStore
    private let statsCacheStore: ServerStatsCacheStore

    private static let hotkeyPresetKey = "talkflow.mac.hotkeyPreset.v1"
    private static let serverAccountDefaultsKey = "talkflow.mac.serverAccount.user.v1"
    private static let autoStopSilenceKey = "talkflow.mac.autoStopSilence.v1"
    private static let apiKeysPurgedKey = "talkflow.mac.serverOnlyAPIKeysPurged.v1"
    private static let pendingAudioAppsKey = "talkflow.mac.pendingAudioApps.v1"
    /// Minimum delay between two server refreshes triggered by tab changes.
    private static let syncTTL: TimeInterval = 45
    private static let prewarmMinInterval: TimeInterval = 8

    var settings: TranscriptionSettings {
        didSet {
            guard oldValue != settings else { return }
            settingsStore.save(settings)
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
    private(set) var history: [TranscriptionRecord] {
        didSet {
            totalWordCount = Self.wordCount(of: history)
        }
    }
    /// Cached total of words across `history` (recomputed only when history changes).
    private(set) var totalWordCount: Int = 0
    private(set) var pendingAudios: [PendingAudioRecord]
    private(set) var retryingPendingID: UUID?
    private(set) var currentText: String = ""
    private(set) var hudToastMessage: String?
    private(set) var hudToastIsError: Bool = false
    private(set) var hudToastAction: MacHUDToastAction?
    private(set) var isServerLoggedIn: Bool = false
    private(set) var serverUser: ServerUser?
    private(set) var availableServerModels: [ServerModel] = []
    private(set) var serverStats: ServerStats?
    private(set) var isLoadingStats: Bool = false
    private(set) var isLoadingHistory: Bool = false
    private(set) var statsErrorMessage: String?
    /// Tab the main window should show (set by the menu bar "Se connecter" entry).
    var requestedTab: MacSidebarTab?
    /// Tab currently displayed in the Hub (used by ⌘R). Not observed: no view depends on it.
    @ObservationIgnored var activeTab: MacSidebarTab = .home
    private(set) var hasMicrophonePermission: Bool = false
    private(set) var hasAccessibilityPermission: Bool = false
    private(set) var isEventTapActive: Bool = false
    var connectionTestState: MacConnectionTestState = .idle
    var dictionaryImportBanner: String?

    private var toastClearTask: Task<Void, Never>?
    var onClearServerSession: (() -> Void)?
    /// Opens (or focuses) the Hub window; wired by the app delegate. The tab is optional.
    @ObservationIgnored var onOpenHub: ((MacSidebarTab?) -> Void)?
    private(set) var serverAudioBackups: [ServerAudioBackup] = []
    private(set) var retryingServerBackupID: String?
    private(set) var deletingServerBackupID: String?
    private(set) var retranscribingHistoryID: UUID?
    private(set) var playingAudioKey: String?
    private(set) var loadingAudioKey: String?

    private var permissionPollTask: Task<Void, Never>?
    private var pendingIOSeq: UInt64 = 0
    private var pendingAppliedSeq: UInt64 = 0
    private var lastHistorySync: Date?
    private var lastStatsSync: Date?
    private var lastPrewarm: Date?
    private var transcriptionTask: Task<Void, Never>?
    private var audioLoadTask: Task<Void, Never>?
    private var audioPlaybackGeneration: UInt64 = 0
    private var audioPlayer: AVAudioPlayer?
    private var audioPlayerDelegate: AudioPlayerDelegateBox?
    private var startGeneration: UInt64 = 0
    private var transcriptionGeneration: UInt64 = 0
    private var activePendingAudioID: UUID?
    private var isWriteAheadInFlight: Bool = false
    private var isApplyingServerProfile: Bool = false
    private var profileSyncTask: Task<Void, Never>?
    private var hudController: FloatingHUDController?
    private var cachedServerToken: String?
    /// Localized name of the frontmost app when the current dictation started.
    private var dictationTargetApp: String?
    /// PID of the frontmost app when the current dictation started (paste is skipped if it changed).
    private var dictationTargetPID: pid_t?
    @ObservationIgnored nonisolated(unsafe) private var appActiveObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var accessibilityObserver: NSObjectProtocol?

    deinit {
        if let appActiveObserver {
            NotificationCenter.default.removeObserver(appActiveObserver)
        }
        if let accessibilityObserver {
            DistributedNotificationCenter.default().removeObserver(accessibilityObserver)
        }
    }

    private static func wordCount(of records: [TranscriptionRecord]) -> Int {
        records.reduce(0) { $0 + $1.wordCount }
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
        self.pendingIO = PendingAudioIO(store: pendingAudioStore)
        self.settingsStore = settingsStore
        var loadedSettings = settingsStore.load()
        Self.applyAccountOnlyMode(
            settings: &loadedSettings,
            settingsStore: settingsStore,
            secretStore: secretStore
        )
        self.settings = loadedSettings
        let loadedHistory = historyStore.load()
        self.history = loadedHistory
        self.totalWordCount = Self.wordCount(of: loadedHistory)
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
        installPermissionObservers()
        updatePendingAudios { $0.purgeExpired(maxAgeSeconds: 7 * 86_400) }
        Task {
            await refreshServerAccount()
            await refreshServerHistory()
        }
    }

    func stopServices() {
        stopAudioPlayback()
        if let appActiveObserver {
            NotificationCenter.default.removeObserver(appActiveObserver)
            self.appActiveObserver = nil
        }
        if let accessibilityObserver {
            DistributedNotificationCenter.default().removeObserver(accessibilityObserver)
            self.accessibilityObserver = nil
        }
        permissionPollTask?.cancel()
        permissionPollTask = nil
        profileSyncTask?.cancel()
        profileSyncTask = nil
        startGeneration &+= 1
        transcriptionGeneration &+= 1
        transcriptionTask?.cancel()
        transcriptionTask = nil
        activePendingAudioID = nil
        isWriteAheadInFlight = false
        hotkeyMonitor.stop()
        if state.isRecording {
            recorder.cancelRecording()
        }
        recorder.teardownEngine()
        state = .idle
    }

    // MARK: - Computed Helpers

    var failedPendingAudios: [PendingAudioRecord] {
        pendingAudios.filter { $0.status == .pending }
    }

    var savedLocalAudios: [PendingAudioRecord] {
        pendingAudios.filter { $0.status == .transcribed }
    }

    var pendingRecoveryCount: Int {
        failedPendingAudios.count + serverAudioBackups.count
    }

    func localAudioRecord(for record: TranscriptionRecord) -> PendingAudioRecord? {
        if let serverID = record.serverID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !serverID.isEmpty,
           let matched = pendingAudios.first(where: { $0.serverRecordID == serverID })
        {
            return matched
        }
        let trimmedText = record.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else { return nil }
        return pendingAudios.first { candidate in
            candidate.status == .transcribed
                && candidate.serverRecordID == nil
                && candidate.transcriptionText?.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedText
                && abs(candidate.createdAt.timeIntervalSince(record.createdAt)) < 120
        }
    }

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
        let micJustAuthorized = micAuthorized && !hasMicrophonePermission
        hasMicrophonePermission = micAuthorized
        if micJustAuthorized {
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

    /// Reacts to app activation (user coming back from System Settings) and to the system-wide
    /// Accessibility trust change notification instead of polling forever.
    private func installPermissionObservers() {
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

        if let accessibilityObserver {
            DistributedNotificationCenter.default().removeObserver(accessibilityObserver)
        }
        accessibilityObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.accessibility.api"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                // The trust database is updated slightly after the notification fires.
                try? await Task.sleep(for: .milliseconds(400))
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

    /// Bounded polling (60 s max) started only after the user clicks "Autoriser";
    /// notifications cover the rest of the time.
    private func startPermissionWatcherIfNeeded() {
        permissionPollTask?.cancel()
        guard !hasAccessibilityPermission || !hasMicrophonePermission else { return }
        permissionPollTask = Task { @MainActor [weak self] in
            let deadline = ContinuousClock.now.advanced(by: .seconds(60))
            while !Task.isCancelled, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled else { return }
                self.refreshPermissions()
                if self.hasAccessibilityPermission && self.hasMicrophonePermission {
                    return
                }
            }
        }
    }

    // MARK: - Hotkey Wiring

    private func configureHotkeys() {
        hotkeyMonitor.preset = hotkeyPreset
        hotkeyMonitor.onArming = { [weak self] in
            // Fn is down: re-arm the (possibly torn down) audio engine so the first syllable isn't lost.
            self?.recorder.prepareIfAuthorized()
        }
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

    private static func resolveDictationTarget() -> (name: String?, pid: pid_t?) {
        guard let frontmost = NSWorkspace.shared.frontmostApplication else { return (nil, nil) }
        if let ownBundleID = Bundle.main.bundleIdentifier,
           frontmost.bundleIdentifier == ownBundleID
        {
            return (nil, nil)
        }
        if frontmost.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            return (nil, nil)
        }
        return (frontmost.localizedName, frontmost.processIdentifier)
    }

    /// Fire-and-forget `GET /health` so the TLS handshake / connection is warm before the upload.
    private func prewarmServerConnection() {
        let now = Date()
        if let lastPrewarm, now.timeIntervalSince(lastPrewarm) < Self.prewarmMinInterval { return }
        var base = settings.resolvedTalkflowServerBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/health"),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              scheme == "https" || (scheme == "http" && (host == "127.0.0.1" || host == "localhost"))
        else { return }
        lastPrewarm = now
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 4
        URLSession.shared.dataTask(with: request) { _, _, _ in }.resume()
    }

    func beginStartRecording(handsFree: Bool) {
        guard state == .idle else {
            hotkeyMonitor.notifyExternalStop()
            return
        }
        clearToast()

        guard isServerLoggedIn else {
            hotkeyMonitor.notifyExternalStop()
            showToast(
                "Se connecter — ouvre TalkFlow › Réglages › Compte",
                isError: true,
                action: .openHub(.settings)
            )
            return
        }
        stopAudioPlayback()
        let target = Self.resolveDictationTarget()
        dictationTargetApp = target.name
        dictationTargetPID = target.pid
        prewarmServerConnection()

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
        let targetPID = dictationTargetPID

        transcriptionGeneration &+= 1
        let generation = transcriptionGeneration
        transcriptionTask?.cancel()

        transcriptionTask = Task { @MainActor [weak self] in
            guard let self else { return }

            // PCM -> speech check -> M4A/WAV encoding all happen off the MainActor inside the recorder.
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

            // Parallel write-ahead: persist audio on disk concurrently with network upload so a crash,
            // cancel, or network failure never loses a dictation without delaying the upload.
            let writeAheadTask = self.startWriteAhead(
                audio: audio,
                style: style,
                targetApp: targetApp,
                generation: generation
            )

            let apiKey = self.serverToken()
            do {
                let output = try await self.client.transcribeDetailed(
                    audioData: audio.data,
                    audioFormat: audio.audioFormat,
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
                if TranscriptionClient.looksLikePromptLeak(text) {
                    throw DictationValidationError.promptLeakDetected
                }
                let pendingRecord = await writeAheadTask.value
                guard generation == self.transcriptionGeneration, !Task.isCancelled else { return }
                if let pendingRecord {
                    let id = pendingRecord.id
                    let serverRecordID = output.serverRecordID
                    self.updatePendingAudios { $0.markTranscribed(id: id, text: text, serverRecordID: serverRecordID) }
                    self.removePendingApp(for: id)
                }
                self.activePendingAudioID = nil
                self.isWriteAheadInFlight = false
                self.transcriptionTask = nil
                self.currentText = text
                let record = TranscriptionRecord(
                    id: output.serverRecordID.map(ServerHistoryMapper.uuid(from:)) ?? UUID(),
                    text: text,
                    durationSeconds: audio.durationSeconds,
                    provider: provider,
                    model: model,
                    style: style,
                    serverID: output.serverRecordID,
                    hasAudio: output.hasAudio
                )
                self.history = self.historyStore.append(record)
                self.state = .idle
                // The new record is already in the local history (with its server id): no need to
                // re-download the last 200 items. Stats are only marked stale and refreshed lazily.
                self.lastStatsSync = nil
                if output.serverRecordID == nil {
                    Task { await self.refreshServerHistory(force: true) }
                }

                self.deliver(text, targetPID: targetPID)
            } catch {
                if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                    if generation == self.transcriptionGeneration {
                        let pendingRecord = await writeAheadTask.value
                        if generation == self.transcriptionGeneration {
                            if let pendingRecord {
                                let id = pendingRecord.id
                                self.updatePendingAudios { $0.updateError(id: id, message: "Transcription annulée") }
                            }
                            self.activePendingAudioID = nil
                            self.isWriteAheadInFlight = false
                            self.transcriptionTask = nil
                            self.state = .idle
                            self.syncHUDVisibility()
                        }
                    }
                    return
                }
                let pendingRecord = await writeAheadTask.value
                guard generation == self.transcriptionGeneration else { return }
                self.handleServerSessionError(error)
                let message = error.localizedDescription
                var retryID: UUID?
                if let pendingRecord {
                    let id = pendingRecord.id
                    retryID = id
                    self.updatePendingAudios { $0.updateError(id: id, message: message) }
                } else {
                    let saved = await self.savePendingAudio(audio: audio, style: style, lastError: message)
                    guard generation == self.transcriptionGeneration else { return }
                    if let saved {
                        self.savePendingApp(targetApp, for: saved.id)
                        retryID = saved.id
                    }
                }
                self.activePendingAudioID = nil
                self.isWriteAheadInFlight = false
                self.transcriptionTask = nil
                self.state = .idle
                self.showToast(
                    message,
                    isError: true,
                    action: retryID.map { .retryPending($0) } ?? .openHub(nil)
                )
            }
        }
    }

    /// Inserts the transcription in the app that was frontmost when dictation started.
    /// If the user switched app meanwhile, never paste blindly: copy and tell them.
    private func deliver(_ text: String, targetPID: pid_t?) {
        if let targetPID,
           let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           frontPID != targetPID
        {
            textInjector.copyToClipboardOnly(text)
            Logger(subsystem: "com.youssef.talkflow.mac", category: "TextInjector")
                .notice("path=copied-front-app-changed")
            showToast("Copié — app changée", isError: false)
            return
        }

        switch textInjector.inject(text) {
        case .insertedDirectly, .pastedDirectly:
            syncHUDVisibility()
        case .copiedToClipboardOnly:
            showToast("Copié — fais ⌘V (active Accessibilité pour coller auto)", isError: false)
        case .copiedAppChanged:
            showToast("Copié — app changée", isError: false)
        case .blockedSecureField:
            showToast("Copié — champ sécurisé, collage bloqué", isError: false)
        }
    }

    // MARK: - Pending audio (disk I/O off the MainActor)

    /// Applies a mutation of `PendingAudioStore` on the dedicated I/O queue and publishes the result.
    /// Results are applied in call order thanks to a sequence number.
    private func updatePendingAudios(_ work: @escaping @Sendable (PendingAudioStore) -> [PendingAudioRecord]) {
        pendingIOSeq &+= 1
        let seq = pendingIOSeq
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.pendingIO.run(work)
            if seq >= self.pendingAppliedSeq {
                self.pendingAppliedSeq = seq
                self.pendingAudios = result
            }
        }
    }

    private func savePendingAudio(audio: MacRecordedAudio, style: DictationStyle, lastError: String) async -> PendingAudioRecord? {
        pendingIOSeq &+= 1
        let seq = pendingIOSeq
        let data = audio.data
        let duration = audio.durationSeconds
        let format = audio.audioFormat
        let (record, all) = await pendingIO.run { store in
            let saved = store.save(
                audioData: data,
                durationSeconds: duration,
                style: style,
                audioFormat: format,
                lastError: lastError,
                sourceWasKeyboard: false
            )
            return (saved, store.load())
        }
        if seq >= pendingAppliedSeq {
            pendingAppliedSeq = seq
            pendingAudios = all
        }
        return record
    }

    private func startWriteAhead(
        audio: MacRecordedAudio,
        style: DictationStyle,
        targetApp: String?,
        generation: UInt64
    ) -> Task<PendingAudioRecord?, Never> {
        isWriteAheadInFlight = true
        return Task { @MainActor [weak self] in
            guard let self else { return nil }
            let saved = await self.savePendingAudio(
                audio: audio,
                style: style,
                lastError: "En attente de transcription…"
            )
            if let saved {
                self.savePendingApp(targetApp, for: saved.id)
                if generation == self.transcriptionGeneration && self.state == .transcribing {
                    self.activePendingAudioID = saved.id
                    self.isWriteAheadInFlight = false
                } else {
                    let id = saved.id
                    self.updatePendingAudios { $0.updateError(id: id, message: "Transcription annulée") }
                }
            } else if generation == self.transcriptionGeneration {
                self.isWriteAheadInFlight = false
            }
            return saved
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
        let hadPendingAudio = (activePendingAudioID != nil) || isWriteAheadInFlight
        isWriteAheadInFlight = false
        if let activeID = activePendingAudioID {
            updatePendingAudios { $0.updateError(id: activeID, message: "Transcription annulée") }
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
        if !TranscriptionProvider.allowSecondaryModels {
            for provider in TranscriptionProvider.allCases {
                if settings.model(for: provider) != provider.defaultModel {
                    settings.setModel(provider.defaultModel, for: provider)
                    needsSave = true
                }
            }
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
            applyServerProfile(me.profile)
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

    private func applyServerSession(_ session: ServerSession) throws {
        try secretStore.saveSecret(session.accessToken, for: TranscriptionProvider.talkflowServer.keychainAccount)
        cachedServerToken = session.accessToken
        serverUser = session.user
        serverAccountStore.saveUser(session.user)
        refreshLoginState()
        applyServerProfile(session.profile)
        connectionTestState = .idle
        Task {
            await refreshServerHistory(force: true)
            await refreshServerStats(force: true)
        }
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
        stopAudioPlayback()
        try? secretStore.deleteSecret(for: TranscriptionProvider.talkflowServer.keychainAccount)
        cachedServerToken = ""
        serverUser = nil
        serverAccountStore.clear()
        availableServerModels = []
        serverAudioBackups = []
        statsCacheStore.clear()
        serverStats = nil
        statsErrorMessage = nil
        historyStore.removeAll()
        history = []
        currentText = ""
        lastHistorySync = nil
        lastStatsSync = nil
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

    /// Downloads `/v1/history` (200 items) and best-effort `/v1/audio-backups`.
    /// Tab changes are throttled by a 45 s TTL; pass `force` for explicit user refreshes.
    func refreshServerHistory(force: Bool = false) async {
        guard isServerLoggedIn, !isLoadingHistory else { return }
        if !force, let lastHistorySync, Date().timeIntervalSince(lastHistorySync) < Self.syncTTL {
            return
        }
        isLoadingHistory = true
        defer { isLoadingHistory = false }
        let token = serverToken()
        let baseURL = settings.resolvedTalkflowServerBaseURL

        async let historyTask: ServerHistoryListResponse = client.talkFlowServerAPI.listHistory(
            baseURL: baseURL,
            token: token,
            limit: 200,
            offset: 0
        )
        async let backupsTask: [ServerAudioBackup]? = fetchAudioBackupsBestEffort(baseURL: baseURL, token: token)

        do {
            let response = try await historyTask
            guard isServerLoggedIn else { return }
            let records = response.items.compactMap { ServerHistoryMapper.transcriptionRecord(from: $0) }
            history = historyStore.mergeWithServer(records)
            lastHistorySync = Date()
        } catch {
            handleServerSessionError(error)
        }

        if let backups = await backupsTask, isServerLoggedIn {
            serverAudioBackups = backups
        }
    }

    private func fetchAudioBackupsBestEffort(baseURL: String, token: String) async -> [ServerAudioBackup]? {
        do {
            return try await client.talkFlowServerAPI.listAudioBackups(baseURL: baseURL, token: token)
        } catch TranscriptionError.serverError(statusCode: 404, _) {
            return nil
        } catch {
            handleServerSessionError(error)
            return nil
        }
    }

    func deleteHistoryRecord(id: UUID) {
        guard let record = history.first(where: { $0.id == id }) else { return }
        let playbackKey = Self.historyPlaybackKey(id)
        if playingAudioKey == playbackKey || loadingAudioKey == playbackKey {
            stopAudioPlayback()
        }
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
        stopAudioPlayback()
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
    func refreshServerStats(force: Bool = false) async {
        guard isServerLoggedIn else {
            serverStats = nil
            statsErrorMessage = nil
            return
        }
        guard !isLoadingStats else { return }
        if !force, serverStats != nil, let lastStatsSync, Date().timeIntervalSince(lastStatsSync) < Self.syncTTL {
            return
        }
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
            lastStatsSync = Date()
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

    func retryPendingAudio(_ pending: PendingAudioRecord, model: String? = nil) async {
        guard retryingPendingID == nil else { return }
        retryingPendingID = pending.id
        defer { retryingPendingID = nil }

        let pendingID = pending.id
        let audioData = await pendingIO.run { $0.readAudioData(for: pendingID) }
        guard let audioData else {
            updatePendingAudios { $0.delete(id: pendingID) }
            removePendingApp(for: pending.id)
            return
        }

        let provider = TranscriptionProvider.talkflowServer
        let trimmedModel = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedModel = (trimmedModel?.isEmpty ?? true) ? settings.activeModel : trimmedModel!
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
                model: resolvedModel,
                apiKey: apiKey,
                systemPrompt: prompt,
                baseURL: settings.resolvedTalkflowServerBaseURL,
                style: pending.style,
                device: "macos",
                durationSeconds: pending.durationSeconds,
                app: targetApp
            )
            let text = output.text
            if TranscriptionClient.looksLikePromptLeak(text) {
                throw DictationValidationError.promptLeakDetected
            }
            currentText = text
            let record = TranscriptionRecord(
                id: output.serverRecordID.map(ServerHistoryMapper.uuid(from:)) ?? UUID(),
                text: text,
                durationSeconds: pending.durationSeconds,
                provider: provider,
                model: resolvedModel,
                style: pending.style,
                serverID: output.serverRecordID,
                hasAudio: output.hasAudio
            )
            history = historyStore.append(record)
            lastStatsSync = nil
            if output.serverRecordID == nil {
                Task { await refreshServerHistory(force: true) }
            }
            let serverRecordID = output.serverRecordID
            updatePendingAudios { $0.markTranscribed(id: pendingID, text: text, serverRecordID: serverRecordID) }
            removePendingApp(for: pending.id)
            copyToClipboard(text)
            showToast("Dictée récupérée et copiée", isError: false)
        } catch {
            handleServerSessionError(error)
            let message = error.localizedDescription
            updatePendingAudios { $0.updateError(id: pendingID, message: message) }
            showToast(message, isError: true, action: .retryPending(pendingID))
        }
    }

    func deletePendingAudio(id: UUID) {
        let playbackKey = Self.localPlaybackKey(id)
        if playingAudioKey == playbackKey || loadingAudioKey == playbackKey {
            stopAudioPlayback()
        }
        updatePendingAudios { $0.delete(id: id) }
        removePendingApp(for: id)
    }

    func retryServerAudioBackup(_ backup: ServerAudioBackup, model: String? = nil) async {
        guard retryingServerBackupID == nil else { return }
        retryingServerBackupID = backup.id
        defer { retryingServerBackupID = nil }

        let trimmedModel = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedModel = (trimmedModel?.isEmpty ?? true) ? settings.activeModel : trimmedModel!
        let baseURL = settings.resolvedTalkflowServerBaseURL

        do {
            let result = try await withServerToken { token in
                try await self.client.talkFlowServerAPI.transcribeAudioBackup(
                    baseURL: baseURL,
                    token: token,
                    backupID: backup.id,
                    model: resolvedModel,
                    style: backup.parsedStyle
                )
            }
            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                throw TranscriptionError.emptyResponse
            }
            if TranscriptionClient.looksLikePromptLeak(text) {
                Task { await refreshServerHistory(force: true) }
                throw DictationValidationError.promptLeakDetected
            }

            let playbackKey = Self.serverBackupPlaybackKey(backup.id)
            if playingAudioKey == playbackKey || loadingAudioKey == playbackKey {
                stopAudioPlayback()
            }
            serverAudioBackups.removeAll { $0.id == backup.id }

            currentText = text
            let record = TranscriptionRecord(
                id: result.id.map(ServerHistoryMapper.uuid(from:)) ?? UUID(),
                createdAt: backup.parsedCreatedAt,
                text: text,
                durationSeconds: backup.durationSeconds,
                provider: .talkflowServer,
                model: resolvedModel,
                style: backup.parsedStyle,
                serverID: result.id,
                hasAudio: result.hasAudio
            )
            history = historyStore.append(record)
            lastStatsSync = nil
            if result.id == nil {
                Task { await refreshServerHistory(force: true) }
            }
            copyToClipboard(text)
            showToast("Dictée récupérée et copiée", isError: false)
        } catch TranscriptionError.serverError(statusCode: 404, _) {
            serverAudioBackups.removeAll { $0.id == backup.id }
            showToast("Sauvegarde introuvable sur le serveur", isError: true)
        } catch {
            showToast("Réessai impossible : \(error.localizedDescription)", isError: true)
        }
    }

    func deleteServerAudioBackup(_ backup: ServerAudioBackup) async {
        guard deletingServerBackupID == nil else { return }
        deletingServerBackupID = backup.id
        defer { deletingServerBackupID = nil }

        let playbackKey = Self.serverBackupPlaybackKey(backup.id)
        if playingAudioKey == playbackKey || loadingAudioKey == playbackKey {
            stopAudioPlayback()
        }

        let baseURL = settings.resolvedTalkflowServerBaseURL
        do {
            try await withServerToken { token in
                try await self.client.talkFlowServerAPI.deleteAudioBackup(
                    baseURL: baseURL,
                    token: token,
                    backupID: backup.id
                )
            }
            serverAudioBackups.removeAll { $0.id == backup.id }
        } catch TranscriptionError.serverError(statusCode: 404, _) {
            serverAudioBackups.removeAll { $0.id == backup.id }
        } catch {
            showToast("Suppression impossible : \(error.localizedDescription)", isError: true)
        }
    }

    func retranscribeHistoryRecord(_ record: TranscriptionRecord, model: String? = nil) async {
        guard retranscribingHistoryID == nil else { return }
        retranscribingHistoryID = record.id
        defer { retranscribingHistoryID = nil }

        let trimmedModel = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedModel = (trimmedModel?.isEmpty ?? true) ? settings.activeModel : trimmedModel!
        let baseURL = settings.resolvedTalkflowServerBaseURL

        do {
            if record.hasAudio,
               let serverID = record.serverID?.trimmingCharacters(in: .whitespacesAndNewlines),
               !serverID.isEmpty
            {
                let updatedItem = try await withServerToken { token in
                    try await self.client.talkFlowServerAPI.retranscribeHistoryRecord(
                        baseURL: baseURL,
                        token: token,
                        recordID: serverID,
                        model: resolvedModel,
                        style: record.style
                    )
                }
                guard let mapped = ServerHistoryMapper.transcriptionRecord(from: updatedItem) else {
                    throw TranscriptionError.emptyResponse
                }
                if TranscriptionClient.looksLikePromptLeak(mapped.text) {
                    throw DictationValidationError.promptLeakDetected
                }
                var updatedRecord = mapped
                updatedRecord.isKept = record.isKept
                replaceHistoryRecord(original: record, with: updatedRecord)
                if let local = localAudioRecord(for: record) {
                    let localID = local.id
                    let newText = updatedRecord.text
                    let newServerID = updatedRecord.serverID
                    updatePendingAudios { $0.markTranscribed(id: localID, text: newText, serverRecordID: newServerID) }
                }
                currentText = updatedRecord.text
                lastStatsSync = nil
                copyToClipboard(updatedRecord.text)
                showToast("Dictée retranscrite et copiée", isError: false)
            } else if let local = localAudioRecord(for: record) {
                let localID = local.id
                guard let audioData = await pendingIO.run({ $0.readAudioData(for: localID) }) else {
                    showToast("Fichier audio local introuvable", isError: true)
                    return
                }
                let style = record.style ?? local.style
                let prompt = style.buildSystemPrompt(
                    customDictionary: settings.customDictionary,
                    snippets: settings.snippets,
                    customInstructions: settings.customInstructions
                )
                let output = try await client.transcribeDetailed(
                    audioData: audioData,
                    audioFormat: local.audioFormat,
                    provider: .talkflowServer,
                    model: resolvedModel,
                    apiKey: serverToken(),
                    systemPrompt: prompt,
                    baseURL: baseURL,
                    style: style,
                    device: "macos",
                    durationSeconds: local.durationSeconds,
                    app: pendingApp(for: localID)
                )
                if TranscriptionClient.looksLikePromptLeak(output.text) {
                    throw DictationValidationError.promptLeakDetected
                }
                let newServerID = output.serverRecordID ?? record.serverID
                updatePendingAudios { $0.markTranscribed(id: localID, text: output.text, serverRecordID: newServerID) }
                let updatedRecord = TranscriptionRecord(
                    id: output.serverRecordID.map(ServerHistoryMapper.uuid(from:)) ?? record.id,
                    createdAt: record.createdAt,
                    text: output.text,
                    durationSeconds: record.durationSeconds,
                    provider: .talkflowServer,
                    model: resolvedModel,
                    style: style,
                    isKept: record.isKept,
                    serverID: newServerID,
                    hasAudio: output.hasAudio || record.hasAudio
                )
                replaceHistoryRecord(original: record, with: updatedRecord)
                currentText = updatedRecord.text
                lastStatsSync = nil
                copyToClipboard(updatedRecord.text)
                showToast("Dictée retranscrite et copiée", isError: false)
            } else {
                showToast("Aucun audio disponible pour cette dictée", isError: true)
            }
        } catch {
            handleServerSessionError(error)
            showToast("Retranscription impossible : \(error.localizedDescription)", isError: true)
        }
    }

    private func replaceHistoryRecord(original: TranscriptionRecord, with updated: TranscriptionRecord) {
        if updated.id == original.id,
           let index = history.firstIndex(where: { $0.id == original.id })
        {
            var copy = history
            copy[index] = updated
            history = historyStore.mergeWithServer(copy)
        } else {
            _ = historyStore.delete(id: original.id)
            history = historyStore.append(updated)
        }
    }

    // MARK: - Audio Playback

    static func localPlaybackKey(_ id: UUID) -> String {
        "local:\(id.uuidString)"
    }

    static func serverBackupPlaybackKey(_ id: String) -> String {
        "backup:\(id)"
    }

    static func historyPlaybackKey(_ id: UUID) -> String {
        "history:\(id.uuidString)"
    }

    func togglePlayback(forLocal pending: PendingAudioRecord) {
        let key = Self.localPlaybackKey(pending.id)
        if playingAudioKey == key || loadingAudioKey == key {
            stopAudioPlayback()
            return
        }
        startAudioLoad(key: key) { [weak self] generation in
            guard let self else { return }
            let pendingID = pending.id
            let fileURL = await self.pendingIO.run { $0.audioFileURL(for: pendingID) }
            guard generation == self.audioPlaybackGeneration, !Task.isCancelled else { return }
            guard let fileURL else {
                self.loadingAudioKey = nil
                self.showToast("Fichier audio local introuvable", isError: true)
                return
            }
            do {
                let player = try AVAudioPlayer(contentsOf: fileURL)
                self.beginPlaying(player, key: key, generation: generation)
            } catch {
                self.loadingAudioKey = nil
                self.showToast("Lecture impossible : \(error.localizedDescription)", isError: true)
            }
        }
    }

    func togglePlayback(forServerBackup backup: ServerAudioBackup) {
        let key = Self.serverBackupPlaybackKey(backup.id)
        if playingAudioKey == key || loadingAudioKey == key {
            stopAudioPlayback()
            return
        }
        startAudioLoad(key: key) { [weak self] generation in
            guard let self else { return }
            let baseURL = self.settings.resolvedTalkflowServerBaseURL
            do {
                let downloaded = try await self.withServerToken { token in
                    try await self.client.talkFlowServerAPI.fetchAudioBackupAudio(
                        baseURL: baseURL,
                        token: token,
                        backupID: backup.id
                    )
                }
                guard generation == self.audioPlaybackGeneration, !Task.isCancelled else { return }
                let player = try self.makeAudioPlayer(data: downloaded.data, audioFormat: downloaded.audioFormat)
                self.beginPlaying(player, key: key, generation: generation)
            } catch {
                guard generation == self.audioPlaybackGeneration, !Task.isCancelled else { return }
                self.loadingAudioKey = nil
                self.showToast("Lecture impossible : \(error.localizedDescription)", isError: true)
            }
        }
    }

    func togglePlayback(forHistory record: TranscriptionRecord) {
        let key = Self.historyPlaybackKey(record.id)
        if playingAudioKey == key || loadingAudioKey == key {
            stopAudioPlayback()
            return
        }
        startAudioLoad(key: key) { [weak self] generation in
            guard let self else { return }
            if let local = self.localAudioRecord(for: record) {
                let localID = local.id
                if let fileURL = await self.pendingIO.run({ $0.audioFileURL(for: localID) }) {
                    guard generation == self.audioPlaybackGeneration, !Task.isCancelled else { return }
                    do {
                        let player = try AVAudioPlayer(contentsOf: fileURL)
                        self.beginPlaying(player, key: key, generation: generation)
                        return
                    } catch {
                        // Fall through to server audio if local decode fails and server audio exists.
                        if !record.hasAudio || record.serverID == nil {
                            self.loadingAudioKey = nil
                            self.showToast("Lecture impossible : \(error.localizedDescription)", isError: true)
                            return
                        }
                    }
                }
            }

            guard generation == self.audioPlaybackGeneration, !Task.isCancelled else { return }
            guard record.hasAudio,
                  let serverID = record.serverID?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !serverID.isEmpty
            else {
                self.loadingAudioKey = nil
                self.showToast("Audio introuvable", isError: true)
                return
            }

            let baseURL = self.settings.resolvedTalkflowServerBaseURL
            do {
                let downloaded = try await self.withServerToken { token in
                    try await self.client.talkFlowServerAPI.fetchHistoryAudio(
                        baseURL: baseURL,
                        token: token,
                        recordID: serverID
                    )
                }
                guard generation == self.audioPlaybackGeneration, !Task.isCancelled else { return }
                let player = try self.makeAudioPlayer(data: downloaded.data, audioFormat: downloaded.audioFormat)
                self.beginPlaying(player, key: key, generation: generation)
            } catch {
                guard generation == self.audioPlaybackGeneration, !Task.isCancelled else { return }
                self.loadingAudioKey = nil
                self.showToast("Lecture impossible : \(error.localizedDescription)", isError: true)
            }
        }
    }

    func stopAudioPlayback() {
        audioPlaybackGeneration &+= 1
        audioLoadTask?.cancel()
        audioLoadTask = nil
        audioPlayer?.stop()
        audioPlayer = nil
        audioPlayerDelegate = nil
        playingAudioKey = nil
        loadingAudioKey = nil
    }

    private func startAudioLoad(key: String, operation: @escaping @MainActor (UInt64) async -> Void) {
        stopAudioPlayback()
        let generation = audioPlaybackGeneration
        loadingAudioKey = key
        audioLoadTask = Task { @MainActor in
            await operation(generation)
        }
    }

    private func makeAudioPlayer(data: Data, audioFormat: String) throws -> AVAudioPlayer {
        if let player = try? AVAudioPlayer(data: data) {
            return player
        }
        if let typeHint = UTType(filenameExtension: audioFormat)?.identifier {
            return try AVAudioPlayer(data: data, fileTypeHint: typeHint)
        }
        return try AVAudioPlayer(data: data)
    }

    private func beginPlaying(_ player: AVAudioPlayer, key: String, generation: UInt64) {
        guard generation == audioPlaybackGeneration else { return }
        loadingAudioKey = nil
        let delegateBox = AudioPlayerDelegateBox()
        delegateBox.onFinish = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.audioPlaybackGeneration == generation else { return }
                self.stopAudioPlayback()
            }
        }
        player.delegate = delegateBox
        player.prepareToPlay()
        guard player.play() else {
            showToast("Lecture audio impossible", isError: true)
            return
        }
        audioPlayer = player
        audioPlayerDelegate = delegateBox
        playingAudioKey = key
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

        // Non-blocking: sheet on the Hub window (or a regular async panel), never `runModal()`
        // which would freeze the MainActor and the global hotkeys.
        let handler: @MainActor (NSApplication.ModalResponse) -> Void = { [weak self, weak panel] response in
            guard response == .OK, let url = panel?.url else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await Task.detached(priority: .utility) {
                        try data.write(to: url, options: .atomic)
                    }.value
                    self.showToast("Historique exporté en JSON", isError: false)
                } catch {
                    self.showToast(error.localizedDescription, isError: true)
                }
            }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow, !(window is NSPanel) {
            panel.beginSheetModal(for: window) { response in
                Task { @MainActor in handler(response) }
            }
        } else {
            panel.begin { response in
                Task { @MainActor in handler(response) }
            }
        }
    }

    // MARK: - HUD Helpers

    private func showToast(_ message: String, isError: Bool, action: MacHUDToastAction? = nil) {
        hudToastMessage = message
        hudToastIsError = isError
        // Error toasts are always actionable: default to opening the Hub.
        hudToastAction = action ?? (isError ? .openHub(nil) : nil)
        syncHUDVisibility()

        toastClearTask?.cancel()
        let isActionable = hudToastAction != nil
        let duration: Duration = isError ? (isActionable ? .milliseconds(6500) : .milliseconds(4500)) : .milliseconds(2400)
        toastClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self else { return }
            self.hudToastMessage = nil
            self.hudToastAction = nil
            self.syncHUDVisibility()
        }
    }

    /// Called when the user clicks the floating toast.
    func performToastAction() {
        let action = hudToastAction
        clearToast()
        syncHUDVisibility()
        switch action {
        case .openHub(let tab):
            onOpenHub?(tab)
        case .retryPending(let id):
            if let pending = failedPendingAudios.first(where: { $0.id == id }) {
                Task { await retryPendingAudio(pending) }
            } else {
                onOpenHub?(nil)
            }
        case nil:
            break
        }
    }

    private func clearToast() {
        toastClearTask?.cancel()
        toastClearTask = nil
        hudToastMessage = nil
        hudToastIsError = false
        hudToastAction = nil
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

private enum DictationValidationError: LocalizedError {
    case promptLeakDetected

    var errorDescription: String? {
        "Transcription invalide (audio trop court ou réponse corrompue). L'audio est conservé pour réessayer."
    }
}

private final class AudioPlayerDelegateBox: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
    var onFinish: (@Sendable () -> Void)?

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        onFinish?()
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        onFinish?()
    }
}
