import AppKit
import Foundation
import Observation
import TalkFlowCore
import UniformTypeIdentifiers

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
    private(set) var isProcessing: Bool = false
    private(set) var progress: MeetingTranscriptionProgress?
    private(set) var preparationProgress: Double = 0
    var errorMessage: String?
    var statusMessage: String?

    private(set) var records: [MeetingRecord]
    var selectedRecordID: UUID?
    var includeTableOfContents: Bool = true

    private var activeTask: Task<Void, Never>?
    private var statusClearTask: Task<Void, Never>?

    init(
        dictationViewModel: MacDictationViewModel,
        recordStore: MeetingRecordStore = MeetingRecordStore(),
        audioPreparer: MacMeetingAudioPreparer = MacMeetingAudioPreparer(),
        meetingService: MeetingTranscriptionService = MeetingTranscriptionService()
    ) {
        self.dictationViewModel = dictationViewModel
        self.recordStore = recordStore
        self.audioPreparer = audioPreparer
        self.meetingService = meetingService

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
                let trimmedSelected = selectedModelID.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedSelected.isEmpty && !choices.contains(where: { $0.id == trimmedSelected }) {
                    choices.insert(ModelChoice(id: trimmedSelected, label: trimmedSelected, detail: nil, costPerMinCents: nil), at: 0)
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
        fileMetadata != nil && !isProcessing && hasValidCredentialForSelectedProvider
    }

    func onAppear() async {
        await loadServerCatalogIfNeeded()
    }

    func loadServerCatalogIfNeeded() async {
        guard dictationViewModel.isServerLoggedIn, !isLoadingCatalog else { return }
        if !dictationViewModel.availableServerModels.isEmpty {
            availableServerModels = dictationViewModel.availableServerModels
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
            updateCostEstimate()
        } catch {
            // Keep graceful fallback to activeModel if offline
        }
    }

    func selectFile(url: URL) async {
        guard !isProcessing else { return }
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
        guard !isProcessing else { return }
        selectedRecordID = nil
        errorMessage = nil
    }

    func clearSelectedFile() {
        guard !isProcessing else { return }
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
              let fileURL = selectedFileURL,
              let metadata = fileMetadata
        else { return }

        errorMessage = nil
        statusMessage = nil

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
            return
        }

        let capturedParticipants = participants
        let capturedContext = meetingContext
        let baseURL = dictationViewModel.settings.resolvedTalkflowServerBaseURL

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
                    provider: provider,
                    model: model,
                    apiKeyOrToken: credential,
                    serverBaseURL: baseURL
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
            } catch is CancellationError {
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
    }

    func deleteRecord(id: UUID) {
        records = recordStore.delete(id: id)
        if selectedRecordID == id {
            selectedRecordID = nil
        }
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

        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let data = try MacMeetingExporter.export(
                record: record,
                format: format,
                includeTableOfContents: includeTableOfContents
            )
            try data.write(to: url, options: .atomic)
            showStatus("Export \(format.displayName) enregistré")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Private Helpers

    private func syncDefaultsForProviderChange() {
        if selectedProvider == .talkflowServer {
            let active = dictationViewModel.settings.activeModel.trimmingCharacters(in: .whitespacesAndNewlines)
            selectedModelID = active.isEmpty ? TranscriptionProvider.talkflowServer.defaultModel : active
            directAPIKey = ""
        } else {
            selectedModelID = dictationViewModel.settings.model(for: selectedProvider)
            directAPIKey = dictationViewModel.credential(for: selectedProvider)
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
