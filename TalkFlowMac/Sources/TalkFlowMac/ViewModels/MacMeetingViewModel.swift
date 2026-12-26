import AppKit
import Foundation
import Observation
import TalkFlowCore
import UniformTypeIdentifiers

/// Values derived from a record's segments, cached so list rows / transcript renders don't re-scan segments.
struct MeetingDerivedStats: Sendable {
    let speakers: [String]
    let segmentCountBySpeaker: [String: Int]
    let totalWordCount: Int
}

@MainActor
@Observable
final class MacMeetingViewModel {
    struct ModelChoice: Identifiable, Hashable {
        let id: String
        let label: String
        let detail: String?
        let costPerMinCents: Double?
    }

    private let dictationViewModel: MacDictationViewModel
    private let recordStore: MeetingRecordStore
    private let audioPreparer: MacMeetingAudioPreparer
    private let meetingService: MeetingTranscriptionService
    private let serverClient: TalkFlowServerClient

    var selectedFileURL: URL?
    private(set) var fileMetadata: MeetingAudioMetadata?
    private(set) var costEstimate: MeetingCostEstimate?

    var participants: [MeetingParticipant] = []
    var newParticipantName: String = ""
    var newParticipantRole: String = ""
    var meetingContext: String = ""

    var selectedProvider: TranscriptionProvider {
        didSet {
            guard selectedProvider != oldValue else { return }
            syncDefaultsForProviderChange()
            updateCostEstimate()
        }
    }

    var selectedModelID: String {
        didSet {
            updateCostEstimate()
        }
    }

    var directAPIKey: String = ""

    private(set) var availableServerModels: [ServerModel] = []
    private(set) var isLoadingCatalog: Bool = false
    private(set) var isSyncingCloud: Bool = false
    private(set) var isProcessing: Bool = false
    private(set) var isReconciling: Bool = false
    private(set) var progress: MeetingTranscriptionProgress?
    private(set) var preparationProgress: Double = 0
    var errorMessage: String?
    var statusMessage: String?

    private(set) var records: [MeetingRecord] {
        didSet {
            derivedStatsCache.removeAll(keepingCapacity: true)
        }
    }
    var selectedRecordID: UUID?
    var includeTableOfContents: Bool = true

    private(set) var isExporting: Bool = false

    private var activeTask: Task<Void, Never>?
    private var reconcileTask: Task<Void, Never>?
    private var statusClearTask: Task<Void, Never>?
    private var lastCloudSync: Date?
    private static let syncTTL: TimeInterval = 45
    @ObservationIgnored private var derivedStatsCache: [UUID: MeetingDerivedStats] = [:]

    init(
        dictationViewModel: MacDictationViewModel,
        recordStore: MeetingRecordStore = MeetingRecordStore(),
        audioPreparer: MacMeetingAudioPreparer = MacMeetingAudioPreparer(),
        meetingService: MeetingTranscriptionService = MeetingTranscriptionService(),
        serverClient: TalkFlowServerClient = TalkFlowServerClient()
    ) {
        self.dictationViewModel = dictationViewModel
        self.recordStore = recordStore
        self.audioPreparer = audioPreparer
        self.meetingService = meetingService
        self.serverClient = serverClient

        let loadedRecords = recordStore.load()
        self.records = loadedRecords
        self.selectedRecordID = nil

        self.availableServerModels = dictationViewModel.availableServerModels
        if dictationViewModel.isServerLoggedIn {
            self.selectedProvider = .talkflowServer
            let active = dictationViewModel.settings.activeModel.trimmingCharacters(in: .whitespacesAndNewlines)
            self.selectedModelID = active.isEmpty ? TranscriptionProvider.talkflowServer.defaultModel : active
        } else if !dictationViewModel.credential(for: .googleAIStudio).isEmpty {
            self.selectedProvider = .googleAIStudio
            self.selectedModelID = dictationViewModel.settings.model(for: .googleAIStudio)
            self.directAPIKey = dictationViewModel.credential(for: .googleAIStudio)
        } else if !dictationViewModel.credential(for: .openRouter).isEmpty {
            self.selectedProvider = .openRouter
            self.selectedModelID = dictationViewModel.settings.model(for: .openRouter)
            self.directAPIKey = dictationViewModel.credential(for: .openRouter)
        } else {
            self.selectedProvider = .talkflowServer
            let active = dictationViewModel.settings.activeModel.trimmingCharacters(in: .whitespacesAndNewlines)
            self.selectedModelID = active.isEmpty ? TranscriptionProvider.talkflowServer.defaultModel : active
        }

        dictationViewModel.onClearServerSession = { [weak self] in
            self?.clearForLogout()
        }
        normalizeSelectedModelIfNeeded()
    }

    func clearForLogout() {
        activeTask?.cancel()
        activeTask = nil
        reconcileTask?.cancel()
        reconcileTask = nil
        lastCloudSync = nil
        isExporting = false
        statusClearTask?.cancel()
        statusClearTask = nil
        isProcessing = false
        isReconciling = false
        isSyncingCloud = false
        progress = nil
        preparationProgress = 0
        records = []
        recordStore.clearAll()
        selectedRecordID = nil
        selectedFileURL = nil
        fileMetadata = nil
        costEstimate = nil
        participants = []
        newParticipantName = ""
        newParticipantRole = ""
        meetingContext = ""
        directAPIKey = ""
        availableServerModels = []
        errorMessage = nil
        statusMessage = nil
    }

    var isServerLoggedIn: Bool {
        dictationViewModel.isServerLoggedIn
    }

    var selectedRecord: MeetingRecord? {
        guard let selectedRecordID else { return nil }
        return records.first(where: { $0.id == selectedRecordID })
    }

    var modelChoices: [ModelChoice] {
        switch selectedProvider {
        case .talkflowServer:
            if !availableServerModels.isEmpty {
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
            return dictationViewModel.settings.provider == .talkflowServer
                ? TranscriptionProvider.talkflowServer.modelPickerChoices(savedModel: selectedModelID).map {
                    ModelChoice(id: $0, label: $0, detail: nil, costPerMinCents: nil)
                }
                : [ModelChoice(id: TranscriptionProvider.talkflowServer.defaultModel, label: TranscriptionProvider.talkflowServer.defaultModel, detail: nil, costPerMinCents: nil)]

        case .googleAIStudio, .openRouter:
            return selectedProvider.modelPickerChoices(savedModel: selectedModelID).map { id in
                ModelChoice(id: id, label: id, detail: nil, costPerMinCents: nil)
            }
        }
    }

    var hasValidCredentialForSelectedProvider: Bool {
        if selectedProvider == .talkflowServer {
            return !dictationViewModel.credential(for: .talkflowServer)
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let direct = directAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !direct.isEmpty { return true }
        return !dictationViewModel.credential(for: selectedProvider)
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var canStartTranscription: Bool {
        fileMetadata != nil && !isProcessing && !isReconciling && hasValidCredentialForSelectedProvider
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

    func onAppear() async {
        await loadServerCatalogIfNeeded()
    }

    /// Syncs with the cloud. Tab changes are throttled by a 45 s TTL; pass `force` for explicit refreshes.
    func syncWithServer(force: Bool = false) async {
        await syncWithServer(allowConflictRefresh: true, force: force)
    }

    private func syncWithServer(allowConflictRefresh: Bool, force: Bool = true) async {
        guard dictationViewModel.isServerLoggedIn, !isSyncingCloud else { return }
        if !force, let lastCloudSync, Date().timeIntervalSince(lastCloudSync) < Self.syncTTL {
            return
        }
        let token = dictationViewModel.credential(for: .talkflowServer)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }

        let baseURL = dictationViewModel.settings.resolvedTalkflowServerBaseURL
        isSyncingCloud = true
        defer { isSyncingCloud = false }

        do {
            let pageSize = 50
            var offset = 0
            var remoteRecords: [MeetingRecord] = []
            var remoteDeletedIDs: Set<UUID> = []
            for _ in 0..<20 {
                let page = try await serverClient.listMeetings(
                    baseURL: baseURL,
                    token: token,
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
            lastCloudSync = Date()
            if let selectedRecordID, !merged.contains(where: { $0.id == selectedRecordID }) {
                self.selectedRecordID = nil
            }

            let remoteIDs = Set(remoteRecords.map(\.id))
            for pendingID in remainingPendingDeleted where remoteIDs.contains(pendingID) {
                deleteMeetingInBackground(id: pendingID)
            }

            if !toUpload.isEmpty {
                uploadMeetingsInBackground(
                    toUpload,
                    baseURL: baseURL,
                    token: token,
                    allowConflictRefresh: allowConflictRefresh
                )
            }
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
            if selectedProvider == .talkflowServer,
               selectedModelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let active = dictationViewModel.settings.activeModel.trimmingCharacters(in: .whitespacesAndNewlines)
                selectedModelID = active.isEmpty ? response.defaultModelID : active
            }
            normalizeSelectedModelIfNeeded()
            updateCostEstimate()
        } catch {
            // Keep graceful fallback to activeModel if offline
            normalizeSelectedModelIfNeeded()
        }
    }

    private func normalizeSelectedModelIfNeeded() {
        guard !TranscriptionProvider.allowSecondaryModels else { return }
        if selectedProvider == .talkflowServer, !availableServerModels.isEmpty {
            if !availableServerModels.contains(where: { $0.id == selectedModelID }) {
                selectedModelID = availableServerModels.first?.id ?? TranscriptionProvider.talkflowServer.defaultModel
            }
        } else if selectedModelID != selectedProvider.defaultModel {
            selectedModelID = selectedProvider.defaultModel
        }
    }

    func selectFile(url: URL) async {
        guard !isProcessing && !isReconciling else { return }
        errorMessage = nil
        selectedFileURL = url
        selectedRecordID = nil

        do {
            let metadata = try await audioPreparer.inspect(url: url)
            fileMetadata = metadata
            updateCostEstimate()
        } catch {
            fileMetadata = nil
            costEstimate = nil
            errorMessage = error.localizedDescription
        }
    }

    func startNewMeeting() {
        guard !isProcessing && !isReconciling else { return }
        selectedRecordID = nil
        errorMessage = nil
    }

    func clearSelectedFile() {
        guard !isProcessing && !isReconciling else { return }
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

    func saveDirectAPIKeyIfNeeded() {
        guard !selectedProvider.usesSessionToken else { return }
        let trimmed = directAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        try? dictationViewModel.saveDirectAPIKey(trimmed, for: selectedProvider)
    }

    func updateCostEstimate() {
        guard let metadata = fileMetadata else {
            costEstimate = nil
            return
        }
        let costPerMinCents: Double?
        if selectedProvider == .talkflowServer {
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

        let capturedParticipants = participants
        let capturedContext = meetingContext

        isProcessing = true
        preparationProgress = 0
        progress = .preparingAudio

        activeTask?.cancel()
        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let chunks = try await self.audioPreparer.prepareChunks(
                    from: fileURL,
                    chunkDurationSeconds: MeetingCostEstimate.defaultChunkDurationSeconds
                ) { [weak self] fraction in
                    Task { @MainActor [weak self] in
                        self?.preparationProgress = fraction
                    }
                }

                try Task.checkCancellation()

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
                self.selectedRecordID = record.id
                self.isProcessing = false
                self.progress = .completed
                self.activeTask = nil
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

    /// Starts the speaker reconciliation in a stored, cancellable task and returns immediately
    /// (the UI stays usable; progress is shown in the non-blocking banner).
    func startReconcileSpeakers(
        for record: MeetingRecord,
        participants: [MeetingParticipant],
        meetingContext: String,
        regenerateSummary: Bool
    ) {
        guard !isProcessing && !isReconciling else { return }

        errorMessage = nil
        statusMessage = nil

        guard let config = resolveExecutionConfiguration() else { return }

        isReconciling = true
        progress = .reconcilingSpeakers

        reconcileTask?.cancel()
        reconcileTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let updated = try await self.meetingService.reconcileAndResummarize(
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
                        guard self?.isReconciling == true else { return }
                        self?.progress = step
                    }
                }

                try Task.checkCancellation()
                self.records = self.recordStore.upsert(updated)
                self.selectedRecordID = updated.id
                self.isReconciling = false
                self.progress = .completed
                self.reconcileTask = nil
                self.showStatus(
                    regenerateSummary
                        ? "Intervenants recoupés et résumé mis à jour"
                        : "Intervenants recoupés"
                )
                self.pushMeetingInBackground(updated)
            } catch where Self.isCancellation(error) {
                self.isReconciling = false
                self.progress = nil
                self.reconcileTask = nil
                self.showStatus("Recoupement annulé")
            } catch {
                self.dictationViewModel.handleAuxiliaryServerError(error)
                self.isReconciling = false
                self.progress = nil
                self.reconcileTask = nil
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func cancelReconciliation() {
        guard isReconciling else { return }
        reconcileTask?.cancel()
        reconcileTask = nil
        isReconciling = false
        progress = nil
        showStatus("Recoupement annulé")
    }

    nonisolated private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled
    }

    // MARK: - Cached derived values

    func derivedStats(for record: MeetingRecord) -> MeetingDerivedStats {
        if let cached = derivedStatsCache[record.id] {
            return cached
        }
        var seen: Set<String> = []
        var speakers: [String] = []
        var counts: [String: Int] = [:]
        var words = 0
        for segment in record.segments {
            if seen.insert(segment.speaker).inserted {
                speakers.append(segment.speaker)
            }
            counts[segment.speaker, default: 0] += 1
            words += segment.text.split(whereSeparator: \.isWhitespace).count
        }
        let stats = MeetingDerivedStats(speakers: speakers, segmentCountBySpeaker: counts, totalWordCount: words)
        derivedStatsCache[record.id] = stats
        return stats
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
        if selectedRecordID == id {
            selectedRecordID = nil
        }
        deleteMeetingInBackground(id: id)
    }

    func copySummary() {
        guard let record = selectedRecord else { return }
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
        dictationViewModel.copyToClipboard(lines.joined(separator: "\n"))
        showStatus("Récapitulatif copié")
    }

    func copyTranscript() {
        guard let record = selectedRecord else { return }
        dictationViewModel.copyToClipboard(record.formattedTranscript())
        showStatus("Transcription copiée")
    }

    func copyPlainText(for record: MeetingRecord) {
        dictationViewModel.copyToClipboard(
            record.formattedPlainText(includeTableOfContents: includeTableOfContents)
        )
        showStatus("Texte brut copié")
    }

    func copyMarkdown() {
        guard let record = selectedRecord else { return }
        copyMarkdown(for: record)
    }

    func copyMarkdown(for record: MeetingRecord) {
        dictationViewModel.copyToClipboard(
            record.formattedMarkdown(includeTableOfContents: includeTableOfContents)
        )
        showStatus("Markdown copié")
    }

    func export(record: MeetingRecord, format: MeetingExportFormat) {
        errorMessage = nil
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true

        let sanitizedFileName = record.exportTitle
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        panel.nameFieldStringValue = "\(sanitizedFileName).\(format.fileExtension)"

        let includeTOC = includeTableOfContents
        // Non-blocking: sheet on the Hub window, then DOCX/PDF generation off the MainActor.
        let handler: @MainActor (NSApplication.ModalResponse) -> Void = { [weak self, weak panel] response in
            guard response == .OK, let url = panel?.url, let self else { return }
            self.isExporting = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await Task.detached(priority: .userInitiated) {
                        let data = try MacMeetingExporter.export(
                            record: record,
                            format: format,
                            includeTableOfContents: includeTOC
                        )
                        try data.write(to: url, options: .atomic)
                    }.value
                    self.showStatus("Export \(format.displayName) enregistré")
                } catch {
                    self.errorMessage = error.localizedDescription
                }
                self.isExporting = false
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

    // MARK: - Private Helpers

    private func resolveExecutionConfiguration() -> (
        provider: TranscriptionProvider,
        model: String,
        credential: String,
        baseURL: String
    )? {
        let provider = selectedProvider
        let model = selectedModelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? provider.defaultModel
            : selectedModelID.trimmingCharacters(in: .whitespacesAndNewlines)

        let credential: String
        if provider == .talkflowServer {
            credential = dictationViewModel.credential(for: .talkflowServer)
        } else {
            let typed = directAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !typed.isEmpty {
                try? dictationViewModel.saveDirectAPIKey(typed, for: provider)
                credential = typed
            } else {
                credential = dictationViewModel.credential(for: provider)
            }
        }

        guard !credential.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = TranscriptionError.missingAPIKey(provider).localizedDescription
            return nil
        }

        let baseURL = dictationViewModel.settings.resolvedTalkflowServerBaseURL
        return (provider, model, credential, baseURL)
    }

    private func syncDefaultsForProviderChange() {
        if selectedProvider == .talkflowServer {
            let active = dictationViewModel.settings.activeModel.trimmingCharacters(in: .whitespacesAndNewlines)
            selectedModelID = active.isEmpty ? TranscriptionProvider.talkflowServer.defaultModel : active
            directAPIKey = ""
        } else {
            selectedModelID = dictationViewModel.settings.model(for: selectedProvider)
            directAPIKey = dictationViewModel.credential(for: selectedProvider)
        }
        normalizeSelectedModelIfNeeded()
    }

    private func pushMeetingInBackground(_ record: MeetingRecord) {
        guard dictationViewModel.isServerLoggedIn else { return }
        let token = dictationViewModel.credential(for: .talkflowServer)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        let baseURL = dictationViewModel.settings.resolvedTalkflowServerBaseURL
        uploadMeetingsInBackground([record], baseURL: baseURL, token: token)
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
                    if self.selectedRecordID == item.id {
                        self.selectedRecordID = nil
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
        guard dictationViewModel.isServerLoggedIn else { return }
        let token = dictationViewModel.credential(for: .talkflowServer)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        let baseURL = dictationViewModel.settings.resolvedTalkflowServerBaseURL
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.serverClient.deleteMeeting(
                    baseURL: baseURL,
                    token: token,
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
}
