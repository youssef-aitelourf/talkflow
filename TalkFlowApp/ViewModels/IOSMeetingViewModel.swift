import Foundation
import Observation
import os
import TalkFlowCore
import UIKit

@MainActor
@Observable
final class IOSMeetingViewModel {
    enum Route: Hashable {
        case newMeeting
        case detail(UUID)
    }

    struct ModelChoice: Identifiable, Hashable {
        let id: String
        let label: String
        let detail: String?
        let costPerMinCents: Double?
    }

    private let dictationViewModel: DictationViewModel
    private let recordStore: MeetingRecordStore
    private let audioPreparer: IOSMeetingAudioPreparer
    private let meetingService: MeetingTranscriptionService
    private let serverClient: TalkFlowServerClient

    var navigationPath: [Route] = []

    var selectedFileURL: URL?
    private var managedTempFileURL: URL?
    private(set) var fileMetadata: IOSMeetingAudioMetadata?
    private(set) var costEstimate: MeetingCostEstimate?

    var participants: [MeetingParticipant] = []
    var newParticipantName: String = ""
    var newParticipantRole: String = ""
    var meetingContext: String = ""

    var selectedModelID: String {
        didSet {
            updateCostEstimate()
        }
    }

    private(set) var availableServerModels: [ServerModel] = []
    private(set) var isLoadingCatalog: Bool = false
    private(set) var isSyncingCloud: Bool = false
    private(set) var isImportingFile: Bool = false
    private(set) var isExporting: Bool = false
    private(set) var isProcessing: Bool = false
    private(set) var isReconciling: Bool = false
    private(set) var progress: MeetingTranscriptionProgress?
    private(set) var preparationProgress: Double = 0
    var errorMessage: String?
    var statusMessage: String?

    private(set) var records: [MeetingRecord]
    var includeTableOfContents: Bool = true

    private static let syncTTL: TimeInterval = 45
    private var lastSuccessfulSyncAt: Date?
    private var activeTask: Task<Void, Never>?
    private var statusClearTask: Task<Void, Never>?

    init(
        dictationViewModel: DictationViewModel,
        recordStore: MeetingRecordStore = MeetingRecordStore(),
        audioPreparer: IOSMeetingAudioPreparer = IOSMeetingAudioPreparer(),
        meetingService: MeetingTranscriptionService = MeetingTranscriptionService(),
        serverClient: TalkFlowServerClient = TalkFlowServerClient()
    ) {
        self.dictationViewModel = dictationViewModel
        self.recordStore = recordStore
        self.audioPreparer = audioPreparer
        self.meetingService = meetingService
        self.serverClient = serverClient

        self.records = recordStore.load()
        self.availableServerModels = dictationViewModel.availableServerModels

        if !TranscriptionProvider.allowSecondaryModels {
            self.selectedModelID = dictationViewModel.availableServerModels.first?.id
                ?? dictationViewModel.settings.provider.defaultModel
        } else {
            let active = dictationViewModel.settings.activeModel.trimmingCharacters(in: .whitespacesAndNewlines)
            self.selectedModelID = active.isEmpty ? dictationViewModel.settings.provider.defaultModel : active
        }
        dictationViewModel.onClearServerSession = { [weak self] in
            self?.clearForLogout()
        }
    }

    func clearForLogout() {
        activeTask?.cancel()
        activeTask = nil
        statusClearTask?.cancel()
        statusClearTask = nil
        isProcessing = false
        isReconciling = false
        isSyncingCloud = false
        isImportingFile = false
        isExporting = false
        progress = nil
        preparationProgress = 0
        records = []
        recordStore.clearAll()
        navigationPath = []
        clearManagedTempFile()
        selectedFileURL = nil
        fileMetadata = nil
        costEstimate = nil
        participants = []
        newParticipantName = ""
        newParticipantRole = ""
        meetingContext = ""
        availableServerModels = []
        lastSuccessfulSyncAt = nil
        errorMessage = nil
        statusMessage = nil
    }

    var activeProvider: TranscriptionProvider {
        dictationViewModel.settings.provider
    }

    var isServerLoggedIn: Bool {
        dictationViewModel.isServerLoggedIn
    }

    var hasValidCredential: Bool {
        !dictationViewModel.credential(for: activeProvider)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }

    var canStartTranscription: Bool {
        fileMetadata != nil && !isImportingFile && !isProcessing && !isReconciling && hasValidCredential
    }

    var modelChoices: [ModelChoice] {
        if activeProvider == .talkflowServer && !availableServerModels.isEmpty {
            var choices = availableServerModels.map { model in
                ModelChoice(
                    id: model.id,
                    label: model.label,
                    detail: model.costPerMinCents > 0 ? model.pickerDetailLine : nil,
                    costPerMinCents: model.costPerMinCents > 0 ? model.costPerMinCents : nil
                )
            }
            if TranscriptionProvider.allowSecondaryModels {
                let trimmedSelected = selectedModelID.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedSelected.isEmpty && !choices.contains(where: { $0.id == trimmedSelected }) {
                    choices.insert(ModelChoice(id: trimmedSelected, label: trimmedSelected, detail: nil, costPerMinCents: nil), at: 0)
                }
            }
            return choices
        }
        return activeProvider.modelPickerChoices(savedModel: selectedModelID).map { id in
            ModelChoice(id: id, label: id, detail: nil, costPerMinCents: nil)
        }
    }

    var progressDescription: String {
        switch progress {
        case .preparingAudio:
            let pct = Int(round(preparationProgress * 100))
            return "Préparation et découpage audio… (\(pct)%)"
        case .transcribingChunk(let current, let total):
            return "Transcription du segment \(current) sur \(total)…"
        case .reconcilingSpeakers:
            return "Recoupement des intervenants…"
        case .summarizing:
            return "Génération du récapitulatif structuré…"
        case .completed:
            return "Terminé"
        case nil:
            return "Traitement en cours…"
        }
    }

    var progressValue: Double {
        switch progress {
        case .preparingAudio:
            return max(0.02, preparationProgress * 0.25)
        case .transcribingChunk(let current, let total):
            let ratio = Double(max(0, current - 1)) / Double(max(1, total))
            return 0.25 + ratio * 0.55
        case .reconcilingSpeakers:
            return 0.84
        case .summarizing:
            return 0.92
        case .completed:
            return 1.0
        case nil:
            return 0.05
        }
    }

    func record(for id: UUID) -> MeetingRecord? {
        records.first(where: { $0.id == id })
    }

    func onAppear() async {
        records = recordStore.load()
        if activeProvider == .talkflowServer {
            let active = dictationViewModel.settings.activeModel.trimmingCharacters(in: .whitespacesAndNewlines)
            if selectedModelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !active.isEmpty {
                selectedModelID = active
            }
        }
        normalizeSelectedModelIfNeeded()
        await loadServerCatalogIfNeeded()
    }

    /// Synchronises meetings with the account. Skipped while a sync is in flight or when the last one
    /// succeeded less than 45 s ago, unless `force` (manual sync / pull-to-refresh).
    func syncWithServer(force: Bool = false) async {
        if !force, let last = lastSuccessfulSyncAt, Date().timeIntervalSince(last) < Self.syncTTL {
            return
        }
        await syncWithServer(allowConflictRefresh: true)
    }

    private func syncWithServer(allowConflictRefresh: Bool) async {
        guard !isSyncingCloud, let credentials = resolvedServerCredentials() else { return }

        isSyncingCloud = true
        defer { isSyncingCloud = false }

        do {
            let pageSize = 50
            var offset = 0
            var remoteRecords: [MeetingRecord] = []
            var remoteDeletedIDs: Set<UUID> = []
            for _ in 0..<20 {
                let page = try await serverClient.listMeetings(
                    baseURL: credentials.baseURL,
                    token: credentials.token,
                    limit: pageSize,
                    offset: offset
                )
                remoteRecords.append(contentsOf: page.items)
                remoteDeletedIDs.formUnion(page.deletedIDs)
                if page.items.count < pageSize {
                    break
                }
                offset += page.items.count
            }

            let pendingDeleted = recordStore.loadPendingDeletedIDs()
            for id in pendingDeleted where remoteDeletedIDs.contains(id) {
                recordStore.clearPendingDeleted(id: id)
            }
            let remainingPendingDeleted = recordStore.loadPendingDeletedIDs()

            let (merged, toUpload) = MeetingRecordStore.merge(
                local: records,
                remote: remoteRecords,
                remoteDeletedIDs: remoteDeletedIDs,
                pendingDeletedIDs: remainingPendingDeleted
            )
            records = merged
            recordStore.save(merged)
            navigationPath.removeAll { route in
                if case .detail(let routeID) = route {
                    return !merged.contains(where: { $0.id == routeID })
                }
                return false
            }

            let remoteIDs = Set(remoteRecords.map(\.id))
            for pendingID in remainingPendingDeleted where remoteIDs.contains(pendingID) {
                deleteMeetingInBackground(id: pendingID)
            }

            if !toUpload.isEmpty {
                uploadMeetingsInBackground(
                    toUpload,
                    baseURL: credentials.baseURL,
                    token: credentials.token,
                    allowConflictRefresh: allowConflictRefresh
                )
            }
            lastSuccessfulSyncAt = Date()
        } catch {
            dictationViewModel.handleAuxiliaryServerError(error)
        }
    }

    func loadServerCatalogIfNeeded() async {
        guard dictationViewModel.isServerLoggedIn, !isLoadingCatalog else { return }
        if !dictationViewModel.availableServerModels.isEmpty {
            availableServerModels = dictationViewModel.availableServerModels
            normalizeSelectedModelIfNeeded()
            updateCostEstimate()
            return
        }
        isLoadingCatalog = true
        defer { isLoadingCatalog = false }
        do {
            let response = try await dictationViewModel.fetchServerModelCatalog()
            availableServerModels = response.models
            if selectedModelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let active = dictationViewModel.settings.activeModel.trimmingCharacters(in: .whitespacesAndNewlines)
                selectedModelID = active.isEmpty ? response.defaultModelID : active
            }
            normalizeSelectedModelIfNeeded()
            updateCostEstimate()
        } catch {
            // Keep graceful fallback to activeModel if offline.
            normalizeSelectedModelIfNeeded()
        }
    }

    private func normalizeSelectedModelIfNeeded() {
        guard !TranscriptionProvider.allowSecondaryModels else { return }
        if activeProvider == .talkflowServer, !availableServerModels.isEmpty {
            if !availableServerModels.contains(where: { $0.id == selectedModelID }) {
                selectedModelID = availableServerModels.first?.id ?? TranscriptionProvider.talkflowServer.defaultModel
            }
        } else if selectedModelID != activeProvider.defaultModel {
            selectedModelID = activeProvider.defaultModel
        }
    }

    func importIncomingFile(url: URL) async {
        await loadImportedAudio(from: url, navigateToNewMeeting: true)
    }

    func importPickedFile(url: URL) async {
        await loadImportedAudio(from: url, navigateToNewMeeting: true)
    }

    private func loadImportedAudio(from url: URL, navigateToNewMeeting: Bool) async {
        guard !isProcessing && !isReconciling else {
            errorMessage = "Une transcription de réunion est déjà en cours."
            return
        }

        errorMessage = nil
        statusMessage = nil
        isImportingFile = true
        defer { isImportingFile = false }

        do {
            let localCopyURL = try await Task.detached(priority: .userInitiated) {
                try IOSMeetingAudioPreparer.copyToManagedTempFile(from: url)
            }.value
            if let previous = managedTempFileURL, previous != localCopyURL {
                IOSMeetingAudioPreparer.removeManagedTempFile(at: previous)
            }
            managedTempFileURL = localCopyURL
            selectedFileURL = localCopyURL

            let metadata = try await audioPreparer.inspect(url: localCopyURL)
            fileMetadata = metadata
            updateCostEstimate()

            if navigateToNewMeeting {
                navigationPath = [.newMeeting]
            }

            if availableServerModels.isEmpty && isServerLoggedIn {
                Task { await loadServerCatalogIfNeeded() }
            }
        } catch {
            clearManagedTempFile()
            selectedFileURL = nil
            fileMetadata = nil
            costEstimate = nil
            errorMessage = error.localizedDescription
            if navigateToNewMeeting {
                navigationPath = [.newMeeting]
            }
        }
    }

    func openNewMeetingScreen() {
        guard !isProcessing && !isReconciling else { return }
        errorMessage = nil
        navigationPath = [.newMeeting]
    }

    func openDetail(for id: UUID) {
        navigationPath = [.detail(id)]
    }

    func clearSelectedFile() {
        guard !isProcessing && !isReconciling else { return }
        clearManagedTempFile()
        selectedFileURL = nil
        fileMetadata = nil
        costEstimate = nil
        errorMessage = nil
    }

    func addParticipant() {
        let trimmedName = newParticipantName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }
        let trimmedRole = newParticipantRole.trimmingCharacters(in: .whitespacesAndNewlines)
        if !participants.contains(where: { $0.name.caseInsensitiveCompare(trimmedName) == .orderedSame }) {
            participants.append(
                MeetingParticipant(
                    name: trimmedName,
                    role: trimmedRole.isEmpty ? nil : trimmedRole
                )
            )
        }
        newParticipantName = ""
        newParticipantRole = ""
    }

    func removeParticipant(id: UUID) {
        participants.removeAll { $0.id == id }
    }

    func updateCostEstimate() {
        guard let metadata = fileMetadata else {
            costEstimate = nil
            return
        }
        let costPerMinCents: Double?
        if activeProvider == .talkflowServer {
            costPerMinCents = availableServerModels.first(where: { $0.id == selectedModelID })?.costPerMinCents
        } else {
            costPerMinCents = nil
        }

        costEstimate = MeetingCostEstimate.estimate(
            durationSeconds: metadata.durationSeconds,
            originalFileSizeBytes: metadata.fileSizeBytes,
            modelID: selectedModelID,
            costPerMinCents: costPerMinCents
        )
    }

    func startTranscription() {
        guard !isProcessing,
              !isReconciling,
              let fileURL = selectedFileURL,
              let metadata = fileMetadata
        else { return }

        errorMessage = nil
        statusMessage = nil

        guard let config = resolveExecutionConfiguration() else { return }

        addParticipant()
        let capturedParticipants = participants
        let capturedContext = meetingContext

        isProcessing = true
        preparationProgress = 0
        progress = .preparingAudio

        activeTask?.cancel()
        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            UIApplication.shared.isIdleTimerDisabled = true
            let bgTaskLock = OSAllocatedUnfairLock(initialState: UIBackgroundTaskIdentifier.invalid)
            let endBackgroundTaskIfNeeded: @Sendable () -> Void = {
                let taskID = bgTaskLock.withLock { id -> UIBackgroundTaskIdentifier in
                    let current = id
                    id = .invalid
                    return current
                }
                if taskID != .invalid {
                    Task { @MainActor in
                        UIApplication.shared.endBackgroundTask(taskID)
                    }
                }
            }
            let startedTaskID = UIApplication.shared.beginBackgroundTask(withName: "TalkFlowMeetingTranscription") {
                endBackgroundTaskIfNeeded()
            }
            bgTaskLock.withLock { $0 = startedTaskID }
            defer {
                UIApplication.shared.isIdleTimerDisabled = false
                let taskID = bgTaskLock.withLock { id -> UIBackgroundTaskIdentifier in
                    let current = id
                    id = .invalid
                    return current
                }
                if taskID != .invalid {
                    UIApplication.shared.endBackgroundTask(taskID)
                }
            }

            // Transcoded chunks live on disk; they are mapped only when the upload starts and removed afterwards.
            var preparedAudio: PreparedMeetingAudio?
            defer { preparedAudio?.cleanup() }

            do {
                let prepared = try await self.audioPreparer.prepareChunks(
                    from: fileURL,
                    chunkDurationSeconds: MeetingCostEstimate.defaultChunkDurationSeconds
                ) { [weak self] fraction in
                    Task { @MainActor [weak self] in
                        self?.preparationProgress = fraction
                    }
                }
                preparedAudio = prepared

                try Task.checkCancellation()
                let chunks = try prepared.makeAudioChunks()

                let request = MeetingTranscriptionRequest(
                    sourceFileName: metadata.fileName,
                    totalDurationSeconds: metadata.durationSeconds,
                    chunks: chunks,
                    participants: capturedParticipants,
                    meetingContext: capturedContext,
                    provider: config.provider,
                    model: config.model,
                    apiKeyOrToken: config.credential,
                    serverBaseURL: config.baseURL
                )

                let record = try await self.meetingService.transcribeAndSummarize(request) { [weak self] step in
                    Task { @MainActor [weak self] in
                        self?.progress = step
                    }
                }

                try Task.checkCancellation()
                self.records = self.recordStore.upsert(record)
                self.clearManagedTempFile()
                self.selectedFileURL = nil
                self.fileMetadata = nil
                self.costEstimate = nil
                self.participants = []
                self.meetingContext = ""
                self.isProcessing = false
                self.progress = .completed
                self.activeTask = nil
                self.navigationPath = [.detail(record.id)]
                self.showStatus("Réunion transcrite et enregistrée")
                self.pushMeetingInBackground(record)
            } catch where Self.isCancellation(error) {
                self.isProcessing = false
                self.progress = nil
                self.preparationProgress = 0
                self.activeTask = nil
                self.showStatus("Transcription annulée")
            } catch {
                self.dictationViewModel.handleAuxiliaryServerError(error)
                self.isProcessing = false
                self.progress = nil
                self.activeTask = nil
                self.errorMessage = error.localizedDescription
            }
        }
    }

    @discardableResult
    func reconcileSpeakers(
        for record: MeetingRecord,
        participants: [MeetingParticipant],
        meetingContext: String,
        regenerateSummary: Bool
    ) async -> Bool {
        guard !isProcessing && !isReconciling else { return false }

        errorMessage = nil
        statusMessage = nil

        guard let config = resolveExecutionConfiguration() else { return false }

        isReconciling = true
        progress = .reconcilingSpeakers

        do {
            let updated = try await meetingService.reconcileAndResummarize(
                record: record,
                participants: participants,
                meetingContext: meetingContext,
                provider: config.provider,
                model: config.model,
                apiKeyOrToken: config.credential,
                serverBaseURL: config.baseURL,
                regenerateSummary: regenerateSummary
            ) { [weak self] step in
                Task { @MainActor [weak self] in
                    self?.progress = step
                }
            }

            try Task.checkCancellation()
            records = recordStore.upsert(updated)
            isReconciling = false
            progress = .completed
            showStatus(
                regenerateSummary
                    ? "Intervenants recoupés et résumé mis à jour"
                    : "Intervenants recoupés"
            )
            pushMeetingInBackground(updated)
            return true
        } catch where Self.isCancellation(error) {
            isReconciling = false
            progress = nil
            return false
        } catch {
            dictationViewModel.handleAuxiliaryServerError(error)
            isReconciling = false
            progress = nil
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// Cancelling an upload in flight surfaces as `URLError.cancelled` or a mapped network error, not `CancellationError`.
    nonisolated private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled
    }

    func cancelTranscription() {
        guard isProcessing else { return }
        activeTask?.cancel()
        activeTask = nil
        isProcessing = false
        progress = nil
        preparationProgress = 0
        showStatus("Transcription annulée")
    }

    func renameSpeaker(in recordID: UUID, from oldName: String, to newName: String) {
        guard let existing = records.first(where: { $0.id == recordID }) else { return }
        let updated = existing.renamingSpeaker(from: oldName, to: newName)
        guard updated != existing else { return }
        records = recordStore.upsert(updated)
        showStatus("Intervenant renommé : \(newName.trimmingCharacters(in: .whitespacesAndNewlines))")
        pushMeetingInBackground(updated)
    }

    func deleteRecord(id: UUID) {
        records = recordStore.delete(id: id)
        navigationPath.removeAll { route in
            if case .detail(let routeID) = route {
                return routeID == id
            }
            return false
        }
        deleteMeetingInBackground(id: id)
    }

    // MARK: - Copy & Export

    func copyPlainText(for record: MeetingRecord) {
        let text = record.formattedPlainText(includeTableOfContents: includeTableOfContents)
        UIPasteboard.general.string = text
        triggerSuccessHaptic()
        showStatus("Texte brut copié")
    }

    func copyMarkdown(for record: MeetingRecord) {
        let text = record.formattedMarkdown(includeTableOfContents: includeTableOfContents)
        UIPasteboard.general.string = text
        triggerSuccessHaptic()
        showStatus("Markdown copié")
    }

    func copySummary(for record: MeetingRecord) {
        var lines: [String] = []
        lines.append(record.summary.title)
        lines.append("")
        lines.append("Résumé :")
        lines.append(record.summary.executiveSummary)
        if !record.summary.keyPoints.isEmpty {
            lines.append("")
            lines.append("Points clés :")
            for point in record.summary.keyPoints {
                lines.append("- \(point)")
            }
        }
        if !record.summary.decisions.isEmpty {
            lines.append("")
            lines.append("Décisions :")
            for decision in record.summary.decisions {
                lines.append("- \(decision)")
            }
        }
        if !record.summary.actionItems.isEmpty {
            lines.append("")
            lines.append("Actions :")
            for item in record.summary.actionItems {
                if let due = item.due, !due.isEmpty {
                    lines.append("- \(item.owner) : \(item.task) (\(due))")
                } else {
                    lines.append("- \(item.owner) : \(item.task)")
                }
            }
        }
        UIPasteboard.general.string = lines.joined(separator: "\n")
        triggerSuccessHaptic()
        showStatus("Récapitulatif copié")
    }

    func copyTranscript(for record: MeetingRecord) {
        UIPasteboard.general.string = record.formattedTranscript()
        triggerSuccessHaptic()
        showStatus("Transcription copiée")
    }

    func exportShareFileURL(for record: MeetingRecord, format: IOSMeetingExportFormat) async -> URL? {
        guard !isExporting else { return nil }
        errorMessage = nil
        isExporting = true
        defer { isExporting = false }
        let includeTOC = includeTableOfContents
        do {
            return try await Task.detached(priority: .userInitiated) {
                try IOSMeetingExporter.writeTemporaryExportFile(
                    record: record,
                    format: format,
                    includeTableOfContents: includeTOC
                )
            }.value
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func openSettingsFromMeetings() {
        dictationViewModel.selectedTab = .settings
    }

    // MARK: - Private Helpers

    private func clearManagedTempFile() {
        IOSMeetingAudioPreparer.removeManagedTempFile(at: managedTempFileURL)
        managedTempFileURL = nil
    }

    private func resolveExecutionConfiguration() -> (
        provider: TranscriptionProvider,
        model: String,
        credential: String,
        baseURL: String
    )? {
        let provider = activeProvider
        let model = selectedModelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? provider.defaultModel
            : selectedModelID.trimmingCharacters(in: .whitespacesAndNewlines)

        let credential = dictationViewModel.credential(for: provider)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !credential.isEmpty else {
            errorMessage = TranscriptionError.missingAPIKey(provider).localizedDescription
            return nil
        }

        let baseURL = dictationViewModel.settings.resolvedTalkflowServerBaseURL
        return (provider, model, credential, baseURL)
    }

    private func resolvedServerCredentials() -> (baseURL: String, token: String)? {
        guard dictationViewModel.isServerLoggedIn else { return nil }
        let token = dictationViewModel.credential(for: .talkflowServer)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return nil }
        return (dictationViewModel.settings.resolvedTalkflowServerBaseURL, token)
    }

    private func pushMeetingInBackground(_ record: MeetingRecord) {
        guard let credentials = resolvedServerCredentials() else { return }
        uploadMeetingsInBackground([record], baseURL: credentials.baseURL, token: credentials.token)
    }

    private func uploadMeetingsInBackground(
        _ items: [MeetingRecord],
        baseURL: String,
        token: String,
        allowConflictRefresh: Bool = true
    ) {
        guard !items.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            var didHandleConflict = false
            for item in items {
                do {
                    let synced = try await self.serverClient.upsertMeeting(
                        baseURL: baseURL,
                        token: token,
                        record: item
                    )
                    self.applyServerSyncedMetadataIfCurrent(synced, uploadedRecord: item)
                } catch TranscriptionError.serverError(statusCode: 410, _) {
                    self.records = self.recordStore.delete(id: item.id, recordTombstone: false)
                    self.recordStore.clearPendingDeleted(id: item.id)
                    self.navigationPath.removeAll { route in
                        if case .detail(let routeID) = route {
                            return routeID == item.id
                        }
                        return false
                    }
                } catch TranscriptionError.serverError(statusCode: 409, _) {
                    if allowConflictRefresh && !didHandleConflict {
                        didHandleConflict = true
                        await self.syncWithServer(allowConflictRefresh: false)
                    }
                } catch {
                    self.dictationViewModel.handleAuxiliaryServerError(error)
                }
            }
        }
    }

    private func applyServerSyncedMetadataIfCurrent(_ synced: MeetingRecord, uploadedRecord: MeetingRecord) {
        guard let index = records.firstIndex(where: { $0.id == synced.id }) else { return }
        let current = records[index]
        let currentTimestamp = current.updatedAt ?? current.createdAt
        let uploadedTimestamp = uploadedRecord.updatedAt ?? uploadedRecord.createdAt
        guard currentTimestamp <= uploadedTimestamp else { return }

        var updated = current
        if let syncedUpdatedAt = synced.updatedAt {
            updated.updatedAt = syncedUpdatedAt
        }
        updated.revision = synced.revision
        if updated != current {
            records = recordStore.upsert(updated)
        }
    }

    private func deleteMeetingInBackground(id: UUID) {
        guard let credentials = resolvedServerCredentials() else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.serverClient.deleteMeeting(
                    baseURL: credentials.baseURL,
                    token: credentials.token,
                    id: id
                )
                self.recordStore.clearPendingDeleted(id: id)
            } catch {
                self.dictationViewModel.handleAuxiliaryServerError(error)
            }
        }
    }

    private func showStatus(_ message: String) {
        statusMessage = message
        statusClearTask?.cancel()
        statusClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            self.statusMessage = nil
        }
    }

    private func triggerSuccessHaptic() {
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)
    }
}
