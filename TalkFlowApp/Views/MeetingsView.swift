import SwiftUI
import TalkFlowCore
import UIKit
import UniformTypeIdentifiers

struct MeetingsView: View {
    @Bindable var viewModel: IOSMeetingViewModel
    @Bindable var dictationViewModel: DictationViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var isShowingFileImporter = false
    @State private var pendingDeleteID: UUID?

    var body: some View {
        NavigationStack(path: $viewModel.navigationPath) {
            meetingsListView
                .navigationTitle("Réunions")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Fermer") {
                            dismiss()
                        }
                        .disabled(viewModel.isProcessing || viewModel.isReconciling)
                    }

                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if viewModel.isServerLoggedIn {
                            Button {
                                Task {
                                    await viewModel.syncWithServer()
                                }
                            } label: {
                                if viewModel.isSyncingCloud {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                }
                            }
                            .accessibilityLabel("Synchroniser les réunions")
                            .disabled(viewModel.isSyncingCloud || viewModel.isProcessing || viewModel.isReconciling)
                        }

                        Button {
                            isShowingFileImporter = true
                        } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel("Importer un audio")
                        .disabled(viewModel.isProcessing || viewModel.isReconciling || viewModel.isImportingFile)
                    }
                }
                .navigationDestination(for: IOSMeetingViewModel.Route.self) { route in
                    switch route {
                    case .newMeeting:
                        NewMeetingView(
                            viewModel: viewModel,
                            onPickFile: { isShowingFileImporter = true }
                        )
                    case .detail(let recordID):
                        if let record = viewModel.record(for: recordID) {
                            MeetingDetailView(
                                record: record,
                                viewModel: viewModel,
                                onRequestDelete: { pendingDeleteID = record.id }
                            )
                        } else {
                            ContentUnavailableView(
                                "Réunion introuvable",
                                systemImage: "doc.questionmark",
                                description: Text("Cette réunion a été supprimée.")
                            )
                        }
                    }
                }
        }
        .interactiveDismissDisabled(viewModel.isProcessing || viewModel.isReconciling)
        .fileImporter(
            isPresented: $isShowingFileImporter,
            allowedContentTypes: [.audio, .mpeg4Audio, .mp3, .wav, .movie],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task {
                    await viewModel.importPickedFile(url: url)
                }
            case .failure(let error):
                viewModel.errorMessage = error.localizedDescription
            }
        }
        .confirmationDialog(
            "Supprimer cette réunion ?",
            isPresented: Binding(
                get: { pendingDeleteID != nil },
                set: { if !$0 { pendingDeleteID = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeleteID
        ) { recordID in
            Button("Supprimer", role: .destructive) {
                viewModel.deleteRecord(id: recordID)
                pendingDeleteID = nil
            }
            Button("Annuler", role: .cancel) {
                pendingDeleteID = nil
            }
        } message: { _ in
            Text("La transcription et le récapitulatif enregistrés localement seront supprimés.")
        }
        .task {
            await viewModel.onAppear()
            await viewModel.syncWithServer()
        }
    }

    // MARK: - Root List View

    private var meetingsListView: some View {
        List {
            Section {
                Button {
                    isShowingFileImporter = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "waveform.badge.plus")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Importer un audio")
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text("Audio ou vidéo (.m4a, .mp3, .wav, .mp4…)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if viewModel.isImportingFile {
                            ProgressView()
                        } else {
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .disabled(viewModel.isProcessing || viewModel.isReconciling || viewModel.isImportingFile)

                if let metadata = viewModel.fileMetadata {
                    Button {
                        viewModel.openNewMeetingScreen()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "doc.badge.clock")
                                .foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Import en cours : \(metadata.fileName)")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text("\(MeetingSegment.formatDuration(metadata.durationSeconds)) · Appuyer pour continuer")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            } footer: {
                Label("Astuce : depuis Dictaphone, touchez Partager → TalkFlow", systemImage: "lightbulb")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }

            if !viewModel.isServerLoggedIn {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "person.crop.circle.badge.exclamationmark")
                            .font(.title3)
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Connexion requise")
                                .font(.subheadline.weight(.semibold))
                            Text("Connecte-toi à ton compte TalkFlow dans Réglages pour transcrire une réunion.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Réglages") {
                            viewModel.openSettingsFromMeetings()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 4)
                }
            }

            Section("Réunions enregistrées (\(viewModel.records.count))") {
                if viewModel.records.isEmpty {
                    ContentUnavailableView(
                        "Aucune réunion",
                        systemImage: "person.2.wave.2",
                        description: Text("Importe un audio ou partage un mémo vocal depuis Dictaphone pour obtenir une transcription diarisée et un récapitulatif.")
                    )
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(viewModel.records) { record in
                        NavigationLink(value: IOSMeetingViewModel.Route.detail(record.id)) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(record.exportTitle)
                                    .font(.headline)
                                    .lineLimit(2)

                                HStack(spacing: 6) {
                                    Text(record.createdAt, format: .dateTime.day().month().year().hour().minute())
                                    Text("·")
                                    Text(MeetingSegment.formatDuration(record.durationSeconds))
                                    if !record.uniqueSpeakers.isEmpty {
                                        Text("·")
                                        Text("\(record.uniqueSpeakers.count) interv.")
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            }
                            .padding(.vertical, 3)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                pendingDeleteID = record.id
                            } label: {
                                Label("Supprimer", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .refreshable {
            await viewModel.syncWithServer()
        }
    }
}

// MARK: - New Meeting Setup & Progress

private struct NewMeetingView: View {
    @Bindable var viewModel: IOSMeetingViewModel
    let onPickFile: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let statusMessage = viewModel.statusMessage {
                    Label(statusMessage, systemImage: "checkmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.green)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                if let errorMessage = viewModel.errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                if !viewModel.isServerLoggedIn {
                    loginRequiredBanner
                }

                selectedAudioCard

                if let metadata = viewModel.fileMetadata, let estimate = viewModel.costEstimate {
                    costEstimateCard(metadata: metadata, estimate: estimate)
                }

                participantsCard

                contextCard

                modelCard

                if viewModel.isProcessing {
                    progressCard
                } else {
                    Button {
                        viewModel.startTranscription()
                    } label: {
                        Label("Transcrire et résumer", systemImage: "sparkles")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!viewModel.canStartTranscription)
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Nouvelle réunion")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(viewModel.isProcessing)
    }

    private var loginRequiredBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "person.crop.circle.badge.exclamationmark")
                .font(.title3)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Compte TalkFlow requis")
                    .font(.subheadline.weight(.semibold))
                Text("Connecte-toi dans Réglages avant de lancer la transcription.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Réglages") {
                viewModel.openSettingsFromMeetings()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(14)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var selectedAudioCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if viewModel.isImportingFile {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Analyse du fichier audio…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else if let metadata = viewModel.fileMetadata {
                HStack(spacing: 12) {
                    Image(systemName: "waveform.badge.mic")
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(metadata.fileName)
                            .font(.headline)
                            .lineLimit(2)
                        Text("\(metadata.formatDescription) · \(MeetingSegment.formatDuration(metadata.durationSeconds)) · \(MeetingFormatting.bytes(metadata.fileSizeBytes))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                HStack(spacing: 10) {
                    Button("Changer de fichier") {
                        onPickFile()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(viewModel.isProcessing)

                    Button("Effacer", role: .destructive) {
                        viewModel.clearSelectedFile()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(viewModel.isProcessing)
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "arrow.down.doc")
                        .font(.title)
                        .foregroundStyle(.secondary)
                    Text("Aucun fichier audio sélectionné")
                        .font(.headline)
                    Button("Importer un audio") {
                        onPickFile()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func costEstimateCard(metadata: IOSMeetingAudioMetadata, estimate: MeetingCostEstimate) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Estimation", systemImage: "gauge.with.dots.needle.33percent")
                    .font(.headline)
                Spacer()
                Text("Indicatif")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.15), in: Capsule())
                    .foregroundStyle(.orange)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                estimateMetric(title: "Durée", value: MeetingSegment.formatDuration(metadata.durationSeconds))
                estimateMetric(
                    title: "Taille compressée",
                    value: "\(MeetingFormatting.bytes(estimate.originalFileSizeBytes)) → ~\(MeetingFormatting.bytes(estimate.estimatedCompressedBytes))"
                )
                estimateMetric(
                    title: "Segments",
                    value: "\(estimate.chunkCount) tranche\(estimate.chunkCount > 1 ? "s" : "") (15 min)"
                )
                estimateMetric(
                    title: "Coût estimé",
                    value: String(format: "~$%.4f", estimate.estimatedCostUSD)
                )
            }

            Divider()

            HStack {
                tokenStat(label: "Audio", count: estimate.estimatedAudioInputTokens)
                Spacer()
                tokenStat(label: "Prompt", count: estimate.estimatedPromptInputTokens)
                Spacer()
                tokenStat(label: "Sortie", count: estimate.estimatedOutputTokens)
                Spacer()
                tokenStat(label: "Total", count: estimate.estimatedTotalTokens, emphasized: true)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func estimateMetric(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func tokenStat(label: String, count: Int, emphasized: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text("~\(MeetingFormatting.integer(count))")
                .font(emphasized ? .subheadline.bold() : .caption.weight(.semibold))
                .foregroundStyle(emphasized ? Color.accentColor : .primary)
                .monospacedDigit()
        }
    }

    private var participantsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Participants & indices")
                .font(.headline)

            TextField("Nom (ex. Aymen)", text: $viewModel.newParticipantName)
                .textFieldStyle(.roundedBorder)
                .disabled(viewModel.isProcessing)
                .onSubmit { viewModel.addParticipant() }

            HStack(spacing: 8) {
                TextField("Rôle ou indices (ex. de Kabylie, arrive plus tard…)", text: $viewModel.newParticipantRole)
                    .textFieldStyle(.roundedBorder)
                    .disabled(viewModel.isProcessing)
                    .onSubmit { viewModel.addParticipant() }

                Button("Ajouter") {
                    viewModel.addParticipant()
                }
                .buttonStyle(.bordered)
                .disabled(
                    viewModel.newParticipantName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || viewModel.isProcessing
                )
            }

            if !viewModel.participants.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(viewModel.participants) { participant in
                            HStack(spacing: 6) {
                                Text(MeetingFormatting.participantLabel(participant))
                                    .font(.subheadline)
                                    .lineLimit(1)
                                Button {
                                    viewModel.removeParticipant(id: participant.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .disabled(viewModel.isProcessing)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var contextCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Contexte de la réunion")
                .font(.headline)

            TextField(
                "Sujet, noms de projets, termes techniques…",
                text: $viewModel.meetingContext,
                axis: .vertical
            )
            .textFieldStyle(.roundedBorder)
            .lineLimit(2...5)
            .disabled(viewModel.isProcessing)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var modelCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Modèle")
                    .font(.headline)
                Spacer()
                if viewModel.isLoadingCatalog {
                    ProgressView().controlSize(.small)
                }
            }

            Picker("Modèle", selection: $viewModel.selectedModelID) {
                ForEach(viewModel.modelChoices) { choice in
                    if let detail = choice.detail {
                        Text("\(choice.label) — \(detail)").tag(choice.id)
                    } else {
                        Text(choice.label).tag(choice.id)
                    }
                }
            }
            .pickerStyle(.menu)
            .disabled(viewModel.isProcessing || viewModel.modelChoices.isEmpty)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var progressCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                ProgressView()
                    .controlSize(.small)
                Text(viewModel.progressDescription)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("Annuler", role: .destructive) {
                    viewModel.cancelTranscription()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            ProgressView(value: viewModel.progressValue)
                .progressViewStyle(.linear)
        }
        .padding(14)
        .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// MARK: - Meeting Detail View

private struct MeetingDetailView: View {
    enum ResultSubtab: String, CaseIterable, Identifiable {
        case summary = "Récapitulatif"
        case transcript = "Transcription diarisée"

        var id: String { rawValue }
    }

    let record: MeetingRecord
    @Bindable var viewModel: IOSMeetingViewModel
    let onRequestDelete: () -> Void

    @State private var resultSubtab: ResultSubtab = .summary
    @State private var searchQuery: String = ""
    @State private var speakerBeingRenamed: String?
    @State private var renameDraft: String = ""
    @State private var shareFileItem: ShareableFileItem?
    @State private var isShowingReconcileSheet: Bool = false

    @State private var reconcileDraftParticipants: [MeetingParticipant] = []
    @State private var reconcileDraftContext: String = ""
    @State private var reconcileNewParticipantName: String = ""
    @State private var reconcileNewParticipantRole: String = ""
    @State private var reconcileRegenerateSummary: Bool = true
    @State private var reconcileErrorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            Picker("Vue", selection: $resultSubtab) {
                ForEach(ResultSubtab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    headerCard

                    actionToolbarCard

                    if let statusMessage = viewModel.statusMessage {
                        Label(statusMessage, systemImage: "checkmark.circle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.green)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    if let errorMessage = viewModel.errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    if let notes = record.reconciliationNotes?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !notes.isEmpty {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "person.2.badge.gearshape")
                                .font(.footnote)
                                .foregroundStyle(Color.accentColor)
                                .padding(.top, 2)
                            Text(notes)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    speakerPillsBar

                    switch resultSubtab {
                    case .summary:
                        summaryContent
                    case .transcript:
                        transcriptContent
                    }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
        }
        .navigationTitle(record.exportTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .destructive) {
                    onRequestDelete()
                } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel("Supprimer la réunion")
            }
        }
        .alert(
            "Renommer l'intervenant",
            isPresented: Binding(
                get: { speakerBeingRenamed != nil },
                set: { if !$0 { speakerBeingRenamed = nil } }
            )
        ) {
            TextField("Nouveau nom", text: $renameDraft)
            Button("Annuler", role: .cancel) {
                speakerBeingRenamed = nil
            }
            Button("Renommer") {
                if let oldName = speakerBeingRenamed {
                    viewModel.renameSpeaker(in: record.id, from: oldName, to: renameDraft)
                }
                speakerBeingRenamed = nil
            }
            .disabled(
                renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || renameDraft.trimmingCharacters(in: .whitespacesAndNewlines) == speakerBeingRenamed
            )
        } message: {
            if let oldName = speakerBeingRenamed {
                Text("Remplacer toutes les occurrences de « \(oldName) » dans la transcription et les actions.")
            }
        }
        .sheet(item: $shareFileItem) { item in
            IOSShareSheet(activityItems: [item.url])
        }
        .sheet(isPresented: $isShowingReconcileSheet) {
            reconcileSpeakersSheet
        }
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(record.exportTitle)
                .font(.title3.bold())
                .textSelection(.enabled)

            HStack(spacing: 6) {
                Text(record.createdAt, format: .dateTime.day().month().year().hour().minute())
                Text("·")
                Text(MeetingSegment.formatDuration(record.durationSeconds))
                Text("·")
                Text(record.model)
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if let usage = record.actualUsage, usage.totalTokens > 0 {
                Text("\(MeetingFormatting.integer(usage.totalTokens)) tokens · \(String(format: "$%.4f", usage.estimatedCostUSD))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var actionToolbarCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Sommaire", isOn: $viewModel.includeTableOfContents)
                .font(.subheadline.weight(.medium))

            Divider()

            HStack(spacing: 8) {
                Button {
                    viewModel.copyPlainText(for: record)
                } label: {
                    Label("Copier texte brut", systemImage: "doc.on.doc")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                .buttonStyle(.bordered)

                Menu {
                    ForEach(IOSMeetingExportFormat.allCases) { format in
                        Button(format.displayName) {
                            Task {
                                if let url = await viewModel.exportShareFileURL(for: record, format: format) {
                                    shareFileItem = ShareableFileItem(url: url)
                                }
                            }
                        }
                    }
                    Divider()
                    Button("Copier en Markdown") {
                        viewModel.copyMarkdown(for: record)
                    }
                } label: {
                    Label("Partager", systemImage: "square.and.arrow.up")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                .buttonStyle(.borderedProminent)

                Button {
                    openReconcileSheet()
                } label: {
                    Label(
                        viewModel.isReconciling ? "Recoupement…" : "Recouper",
                        systemImage: "person.2.badge.gearshape"
                    )
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.isProcessing || viewModel.isReconciling || !viewModel.hasValidCredential)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private var speakerPillsBar: some View {
        let speakers = record.uniqueSpeakers
        if !speakers.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Intervenants (toucher pour renommer)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(speakers, id: \.self) { speaker in
                            Button {
                                renameDraft = speaker
                                speakerBeingRenamed = speaker
                            } label: {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(MeetingFormatting.speakerColor(for: speaker))
                                        .frame(width: 7, height: 7)
                                    Text(speaker)
                                        .font(.caption.weight(.semibold))
                                    Image(systemName: "pencil")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    MeetingFormatting.speakerColor(for: speaker).opacity(0.14),
                                    in: Capsule()
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Summary Tab

    private var summaryContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Label("Résumé exécutif", systemImage: "doc.text")
                    .font(.headline)
                Text(record.summary.executiveSummary.isEmpty ? "Aucun résumé généré." : record.summary.executiveSummary)
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            if !record.summary.keyPoints.isEmpty {
                bulletSectionCard(
                    title: "Points clés",
                    systemImage: "list.bullet",
                    items: record.summary.keyPoints
                )
            }

            if !record.summary.decisions.isEmpty {
                bulletSectionCard(
                    title: "Décisions",
                    systemImage: "checkmark.seal",
                    items: record.summary.decisions
                )
            }

            VStack(alignment: .leading, spacing: 10) {
                Label("Actions (\(record.summary.actionItems.count))", systemImage: "checklist")
                    .font(.headline)

                if record.summary.actionItems.isEmpty {
                    Text("Aucune action identifiée.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(record.summary.actionItems) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(item.owner)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(MeetingFormatting.speakerColor(for: item.owner).opacity(0.18), in: Capsule())
                                    .foregroundStyle(MeetingFormatting.speakerColor(for: item.owner))

                                if let due = item.due, !due.isEmpty {
                                    Text(due)
                                        .font(.caption2.weight(.medium))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Color.orange.opacity(0.14), in: Capsule())
                                        .foregroundStyle(.orange)
                                }
                            }

                            Text(item.task)
                                .font(.body)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func bulletSectionCard(title: String, systemImage: String, items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.headline)
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .top, spacing: 8) {
                    Text("•")
                        .foregroundStyle(Color.accentColor)
                    Text(item)
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Transcript Tab

    private var transcriptContent: some View {
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filteredSegments = trimmedQuery.isEmpty
            ? record.segments
            : record.segments.filter {
                $0.text.localizedCaseInsensitiveContains(trimmedQuery)
                    || $0.speaker.localizedCaseInsensitiveContains(trimmedQuery)
            }

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Rechercher dans la transcription ou par intervenant…", text: $searchQuery)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(10)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            if filteredSegments.isEmpty {
                ContentUnavailableView(
                    "Aucun passage trouvé",
                    systemImage: "magnifyingglass",
                    description: Text("Essaie un autre mot-clé ou efface le filtre.")
                )
                .padding(.top, 20)
            } else {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(filteredSegments) { segment in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Text("[\(segment.formattedLongTimestamp)]")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)

                                Button {
                                    renameDraft = segment.speaker
                                    speakerBeingRenamed = segment.speaker
                                } label: {
                                    Text(segment.resolvedSpeakerLabel)
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(
                                            MeetingFormatting.speakerColor(for: segment.resolvedSpeakerLabel).opacity(0.16),
                                            in: Capsule()
                                        )
                                        .foregroundStyle(MeetingFormatting.speakerColor(for: segment.resolvedSpeakerLabel))
                                }
                                .buttonStyle(.plain)

                                Spacer()
                            }

                            Text(segment.text)
                                .font(.body)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(12)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
            }
        }
    }

    // MARK: - Reconcile Sheet

    private var reconcileSpeakersSheet: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Ajuste les participants, leurs indices ou le contexte pour réattribuer les prises de parole sans renvoyer l'audio.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("Ajouter un participant") {
                    TextField("Nom (ex. Aymen)", text: $reconcileNewParticipantName)
                    TextField("Rôle ou indices (ex. de Kabylie, arrive plus tard…)", text: $reconcileNewParticipantRole)
                    Button("Ajouter") {
                        addReconcileDraftParticipant()
                    }
                    .disabled(
                        reconcileNewParticipantName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || viewModel.isReconciling
                    )
                }

                if !reconcileDraftParticipants.isEmpty {
                    Section("Participants") {
                        ForEach($reconcileDraftParticipants) { $participant in
                            VStack(alignment: .leading, spacing: 6) {
                                TextField("Nom", text: $participant.name)
                                    .font(.subheadline.weight(.semibold))
                                TextField(
                                    "Rôle ou indices",
                                    text: Binding(
                                        get: { participant.role ?? "" },
                                        set: { newValue in
                                            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                                            participant.role = trimmed.isEmpty ? nil : newValue
                                        }
                                    )
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    reconcileDraftParticipants.removeAll { $0.id == participant.id }
                                } label: {
                                    Label("Supprimer", systemImage: "trash")
                                }
                            }
                        }
                    }
                }

                Section("Contexte de la réunion") {
                    TextField(
                        "Sujet, noms de projets, termes techniques…",
                        text: $reconcileDraftContext,
                        axis: .vertical
                    )
                    .lineLimit(2...5)
                    .disabled(viewModel.isReconciling)
                }

                Section {
                    Toggle("Mettre à jour le récapitulatif et les actions", isOn: $reconcileRegenerateSummary)
                        .disabled(viewModel.isReconciling)
                }

                if viewModel.isReconciling {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(viewModel.progressDescription)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if let reconcileErrorMessage {
                    Section {
                        Label(reconcileErrorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Recouper les intervenants")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") {
                        isShowingReconcileSheet = false
                    }
                    .disabled(viewModel.isReconciling)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Recouper") {
                        Task {
                            addReconcileDraftParticipant()
                            reconcileErrorMessage = nil
                            let sanitized = reconcileDraftParticipants.compactMap { p -> MeetingParticipant? in
                                let name = p.name.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !name.isEmpty else { return nil }
                                return MeetingParticipant(id: p.id, name: name, role: p.role)
                            }
                            let succeeded = await viewModel.reconcileSpeakers(
                                for: record,
                                participants: sanitized,
                                meetingContext: reconcileDraftContext,
                                regenerateSummary: reconcileRegenerateSummary
                            )
                            if succeeded {
                                isShowingReconcileSheet = false
                            } else {
                                reconcileErrorMessage = viewModel.errorMessage ?? "Impossible de recouper les intervenants."
                            }
                        }
                    }
                    .disabled(viewModel.isReconciling || !viewModel.hasValidCredential)
                }
            }
        }
        .interactiveDismissDisabled(viewModel.isReconciling)
    }

    private func openReconcileSheet() {
        reconcileDraftParticipants = record.participants
        reconcileDraftContext = record.meetingContext
        reconcileNewParticipantName = ""
        reconcileNewParticipantRole = ""
        reconcileRegenerateSummary = true
        reconcileErrorMessage = nil
        isShowingReconcileSheet = true
    }

    private func addReconcileDraftParticipant() {
        let trimmedName = reconcileNewParticipantName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }
        let trimmedRole = reconcileNewParticipantRole.trimmingCharacters(in: .whitespacesAndNewlines)
        if !reconcileDraftParticipants.contains(where: { $0.name.caseInsensitiveCompare(trimmedName) == .orderedSame }) {
            reconcileDraftParticipants.append(
                MeetingParticipant(
                    name: trimmedName,
                    role: trimmedRole.isEmpty ? nil : trimmedRole
                )
            )
        }
        reconcileNewParticipantName = ""
        reconcileNewParticipantRole = ""
    }
}

// MARK: - Helpers & Native Share Sheet

private struct ShareableFileItem: Identifiable {
    let id = UUID()
    let url: URL
}

private struct IOSShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

private enum MeetingFormatting {
    static func participantLabel(_ participant: MeetingParticipant) -> String {
        if let role = participant.role, !role.isEmpty {
            return "\(participant.name) (\(role))"
        }
        return participant.name
    }

    static func speakerColor(for speaker: String) -> Color {
        let palette: [Color] = [.indigo, .teal, .orange, .pink, .blue, .purple, .green]
        let hash = speaker.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return palette[abs(hash) % palette.count]
    }

    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, value), countStyle: .file)
    }

    static func integer(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "fr_FR")
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }
}
