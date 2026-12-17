import AppKit
import SwiftUI
import TalkFlowCore
import UniformTypeIdentifiers

struct MacMeetingsTabView: View {
    enum ResultSubtab: String, CaseIterable, Identifiable {
        case summary = "Récapitulatif"
        case transcript = "Transcription diarisée"

        var id: String { rawValue }
    }

    @Bindable var viewModel: MacMeetingViewModel
    @Bindable var dictationViewModel: MacDictationViewModel

    @State private var showMeetingsSidebar: Bool = true
    @State private var resultSubtab: ResultSubtab = .summary
    @State private var searchQuery: String = ""
    @State private var selectedSpeakerFilter: String?
    @State private var isDropTargeted: Bool = false
    @State private var speakerBeingRenamed: String?
    @State private var renameDraft: String = ""
    @State private var pendingDeleteID: UUID?
    @State private var isShowingReconcileSheet: Bool = false
    @State private var reconcileDraftParticipants: [MeetingParticipant] = []
    @State private var reconcileDraftContext: String = ""
    @State private var reconcileNewParticipantName: String = ""
    @State private var reconcileNewParticipantRole: String = ""
    @State private var reconcileRegenerateSummary: Bool = true
    @State private var reconcileErrorMessage: String?

    var body: some View {
        HStack(spacing: 0) {
            if showMeetingsSidebar {
                meetingsListColumn
                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(width: 0.5)
            }
            detailArea
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle("Réunions")
        .task {
            await viewModel.onAppear()
            await viewModel.syncWithServer()
        }
        .onChange(of: viewModel.selectedRecordID) { _, _ in
            selectedSpeakerFilter = nil
            searchQuery = ""
        }
        .confirmationDialog(
            "Supprimer cette réunion ?",
            isPresented: Binding(
                get: { pendingDeleteID != nil },
                set: { if !$0 { pendingDeleteID = nil } }
            ),
            presenting: pendingDeleteID
        ) { recordID in
            Button("Supprimer", role: .destructive) {
                viewModel.deleteRecord(id: recordID)
            }
            Button("Annuler", role: .cancel) {}
        } message: { _ in
            Text("La transcription et le récapitulatif enregistrés localement seront supprimés.")
        }
    }

    // MARK: - Left Saved Meetings Column

    private var meetingsListColumn: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    viewModel.startNewMeeting()
                } label: {
                    Label("Nouvelle réunion", systemImage: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.indigo)
                        )
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isProcessing || viewModel.isReconciling)
                .opacity((viewModel.isProcessing || viewModel.isReconciling) ? 0.55 : 1)

                if viewModel.isServerLoggedIn {
                    Button {
                        Task {
                            await viewModel.syncWithServer()
                        }
                    } label: {
                        Group {
                            if viewModel.isSyncingCloud {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 32, height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isSyncingCloud || viewModel.isProcessing || viewModel.isReconciling)
                    .help("Synchroniser les réunions avec le cloud")
                }
            }
            .padding(12)

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)

            if viewModel.records.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "person.2.wave.2")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("Aucune réunion")
                        .font(.subheadline.weight(.medium))
                    Text("Importe un audio pour obtenir une transcription diarisée et un récapitulatif.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(18)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(viewModel.records) { record in
                            MeetingSidebarCard(
                                title: recordDisplayTitle(record),
                                date: record.createdAt,
                                durationText: MeetingSegment.formatDuration(record.durationSeconds),
                                participantCount: max(record.participants.count, record.uniqueSpeakers.count),
                                isSelected: viewModel.selectedRecordID == record.id,
                                isDisabled: viewModel.isProcessing || viewModel.isReconciling
                            ) {
                                viewModel.selectedRecordID = record.id
                            }
                            .contextMenu {
                                Button("Supprimer", role: .destructive) {
                                    pendingDeleteID = record.id
                                }
                            }
                        }
                    }
                    .padding(10)
                }
            }
        }
        .frame(width: 250)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.55))
    }

    // MARK: - Detail Area

    @ViewBuilder
    private var detailArea: some View {
        if let record = viewModel.selectedRecord, !viewModel.isProcessing {
            resultView(record)
        } else {
            newMeetingSetupView
        }
    }

    // MARK: - New Meeting Setup & Progress

    private var newMeetingSetupView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 12) {
                    sidebarToggleButton

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Nouvelle réunion")
                            .font(.system(size: 26, weight: .bold))
                        Text("Importe un enregistrement audio ou vidéo pour générer une transcription diarisée et un compte rendu structuré.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                if let statusMessage = viewModel.statusMessage {
                    Label(statusMessage, systemImage: "checkmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.green)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.green.opacity(0.10))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(Color.green.opacity(0.25), lineWidth: 0.5)
                                )
                        )
                }

                if let errorMessage = viewModel.errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.red.opacity(0.10))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(Color.red.opacity(0.25), lineWidth: 0.5)
                                )
                        )
                }

                fileDropCard

                if let metadata = viewModel.fileMetadata, let estimate = viewModel.costEstimate {
                    costEstimateCard(metadata: metadata, estimate: estimate)
                }

                participantsCard

                contextAndModelCard

                if viewModel.isProcessing {
                    progressCard
                } else {
                    Button {
                        viewModel.startTranscription()
                    } label: {
                        Label("Transcrire et résumer", systemImage: "sparkles")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.indigo)
                    .controlSize(.large)
                    .disabled(!viewModel.canStartTranscription)
                }
            }
            .frame(maxWidth: 780, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
    }

    private var fileDropCard: some View {
        VStack(spacing: 12) {
            if let metadata = viewModel.fileMetadata {
                HStack(spacing: 14) {
                    ZStack {
                        Circle()
                            .fill(Color.indigo.opacity(0.14))
                            .frame(width: 46, height: 46)
                        Image(systemName: "waveform")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(.indigo)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(metadata.fileName)
                            .font(.headline)
                            .lineLimit(1)
                        Text("\(metadata.formatDescription) · \(MeetingSegment.formatDuration(metadata.durationSeconds)) · \(formatBytes(metadata.fileSizeBytes))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button("Choisir un autre fichier…") {
                        presentOpenPanel()
                    }
                    .buttonStyle(.bordered)
                    .disabled(viewModel.isProcessing)

                    Button(role: .destructive) {
                        viewModel.clearSelectedFile()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isProcessing)
                    .help("Retirer le fichier")
                }
                .padding(18)
            } else {
                VStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(Color.indigo.opacity(isDropTargeted ? 0.22 : 0.12))
                            .frame(width: 56, height: 56)
                        Image(systemName: "waveform.badge.plus")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(.indigo)
                    }

                    VStack(spacing: 4) {
                        Text("Glisser-déposer un enregistrement ici")
                            .font(.headline)
                        Text("Dictaphone .m4a, .mp3, .wav, .mp4 (.aac, .mov, .caf, .aiff)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Button("Parcourir les fichiers…") {
                        presentOpenPanel()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.indigo)
                    .disabled(viewModel.isProcessing)
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
                .padding(.horizontal, 20)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isDropTargeted ? Color.indigo.opacity(0.08) : Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(
                            isDropTargeted ? Color.indigo : Color.primary.opacity(viewModel.fileMetadata == nil ? 0.18 : 0.08),
                            style: StrokeStyle(lineWidth: viewModel.fileMetadata == nil ? 1.25 : 0.5, dash: viewModel.fileMetadata == nil ? [6, 5] : [])
                        )
                )
        )
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
    }

    private func costEstimateCard(metadata: MeetingAudioMetadata, estimate: MeetingCostEstimate) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("ESTIMATION AVANT LANCEMENT", systemImage: "gauge.with.dots.needle.33percent")
                    .font(.caption.weight(.semibold))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Indicatif")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.orange.opacity(0.14)))
                    .foregroundStyle(.orange)
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 10)], spacing: 10) {
                estimateMetric(
                    title: "Durée",
                    value: MeetingSegment.formatDuration(metadata.durationSeconds)
                )
                estimateMetric(
                    title: "Taille compressée",
                    value: "~\(formatBytes(estimate.estimatedCompressedBytes))"
                )
                estimateMetric(
                    title: "Segments",
                    value: "\(estimate.chunkCount) tranche\(estimate.chunkCount > 1 ? "s" : "")"
                )
                estimateMetric(
                    title: "Tokens estimés",
                    value: "~\(formatInteger(estimate.estimatedTotalTokens))"
                )
                estimateMetric(
                    title: "Coût indicatif",
                    value: String(format: "~$%.4f", estimate.estimatedCostUSD),
                    emphasized: true
                )
            }

            Text("Brut \(formatBytes(estimate.originalFileSizeBytes)) · Audio ~\(formatInteger(estimate.estimatedAudioInputTokens)) · Prompt ~\(formatInteger(estimate.estimatedPromptInputTokens)) · Sortie ~\(formatInteger(estimate.estimatedOutputTokens)) tokens")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .meetingSurfaceCard()
    }

    private func estimateMetric(title: String, value: String, emphasized: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 14, weight: .semibold).monospacedDigit())
                .foregroundStyle(emphasized ? Color.indigo : Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.035))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
                )
        )
    }

    private var participantsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("PARTICIPANTS & INDICES")
                    .font(.caption.weight(.semibold))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
                Spacer()
                if !viewModel.participants.isEmpty {
                    Text("\(viewModel.participants.count) ajouté\(viewModel.participants.count > 1 ? "s" : "")")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                TextField("Prénom", text: $viewModel.newParticipantName)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 180)
                    .onSubmit { viewModel.addParticipant() }

                TextField("Rôle ou indices (ex. de Kabylie, arrive plus tard…)", text: $viewModel.newParticipantRole)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { viewModel.addParticipant() }

                Button {
                    viewModel.addParticipant()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 24, height: 18)
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
                .disabled(viewModel.newParticipantName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.isProcessing)
                .help("Ajouter le participant")
            }

            if !viewModel.participants.isEmpty {
                FlowLayout(spacing: 8) {
                    ForEach(viewModel.participants) { participant in
                        HStack(spacing: 6) {
                            Circle()
                                .fill(speakerColor(for: participant.name))
                                .frame(width: 6, height: 6)
                            Text(participant.name)
                                .font(.caption.weight(.semibold))
                            if let role = participant.role, !role.isEmpty {
                                Text("· \(role)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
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
                        .padding(.vertical, 5)
                        .background(
                            Capsule()
                                .fill(Color.primary.opacity(0.05))
                                .overlay(
                                    Capsule()
                                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                                )
                        )
                    }
                }
            }
        }
        .meetingSurfaceCard()
    }

    private var contextAndModelCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("CONTEXTE & MODÈLE")
                .font(.caption.weight(.semibold))
                .tracking(0.6)
                .foregroundStyle(.secondary)

            TextField(
                "Contexte de la réunion (sujet, noms de projets, termes techniques…)",
                text: $viewModel.meetingContext,
                axis: .vertical
            )
            .textFieldStyle(.roundedBorder)
            .lineLimit(2...4)
            .disabled(viewModel.isProcessing)

            Rectangle()
                .fill(Color.primary.opacity(0.07))
                .frame(height: 0.5)

            Picker("Mode", selection: $viewModel.selectedProvider) {
                ForEach(TranscriptionProvider.allCases) { provider in
                    Text(provider.displayName).tag(provider)
                }
            }
            .pickerStyle(.segmented)
            .disabled(viewModel.isProcessing)

            if viewModel.selectedProvider == .talkflowServer && !viewModel.isServerLoggedIn {
                HStack {
                    Label("Non connecté au serveur TalkFlow.", systemImage: "person.crop.circle.badge.exclamationmark")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Se connecter dans Réglages") {
                        dictationViewModel.requestedTab = .settings
                    }
                    .buttonStyle(.link)
                }
            } else if viewModel.selectedProvider != .talkflowServer {
                SecureField("Clé API \(viewModel.selectedProvider.displayName) (\(viewModel.selectedProvider.apiKeyPlaceholder))", text: $viewModel.directAPIKey)
                    .textFieldStyle(.roundedBorder)
                    .disabled(viewModel.isProcessing)
                    .onSubmit {
                        viewModel.saveDirectAPIKeyIfNeeded()
                    }
            }

            HStack {
                Picker("Modèle", selection: $viewModel.selectedModelID) {
                    ForEach(viewModel.modelChoices) { choice in
                        if let detail = choice.detail {
                            Text("\(choice.label) — \(detail)").tag(choice.id)
                        } else {
                            Text(choice.label).tag(choice.id)
                        }
                    }
                }
                .disabled(viewModel.isProcessing || viewModel.modelChoices.isEmpty)

                if viewModel.isLoadingCatalog {
                    ProgressView().controlSize(.small)
                }
            }
        }
        .meetingSurfaceCard()
    }

    private var progressCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                ProgressView().controlSize(.small)
                Text(progressLabel)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("Annuler", role: .destructive) {
                    viewModel.cancelTranscription()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            ProgressView(value: progressFraction)
                .progressViewStyle(.linear)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.indigo.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.indigo.opacity(0.22), lineWidth: 0.5)
                )
        )
    }

    // MARK: - Result View

    private func resultView(_ record: MeetingRecord) -> some View {
        let maxContentWidth: CGFloat = showMeetingsSidebar ? 960 : 1100

        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                resultEditorialHeader(record)

                if let notes = record.reconciliationNotes?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !notes.isEmpty {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "sparkles")
                            .font(.subheadline)
                            .foregroundStyle(.indigo)
                            .padding(.top, 1)
                        Text(notes)
                            .font(.subheadline)
                            .foregroundStyle(.primary.opacity(0.85))
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(14)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.indigo.opacity(0.07))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.indigo.opacity(0.18), lineWidth: 0.5)
                            )
                    )
                }

                let speakers = record.uniqueSpeakers
                if !speakers.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("INTERVENANTS")
                            .font(.caption2.weight(.semibold))
                            .tracking(0.6)
                            .foregroundStyle(.secondary)

                        FlowLayout(spacing: 8) {
                            ForEach(speakers, id: \.self) { speaker in
                                Button {
                                    renameDraft = speaker
                                    speakerBeingRenamed = speaker
                                } label: {
                                    HStack(spacing: 6) {
                                        Circle()
                                            .fill(speakerColor(for: speaker))
                                            .frame(width: 7, height: 7)
                                        Text(speaker)
                                            .font(.caption.weight(.semibold))
                                        Image(systemName: "pencil")
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(
                                        Capsule()
                                            .fill(speakerColor(for: speaker).opacity(0.12))
                                            .overlay(
                                                Capsule()
                                                    .strokeBorder(speakerColor(for: speaker).opacity(0.25), lineWidth: 0.5)
                                            )
                                    )
                                }
                                .buttonStyle(.plain)
                                .help("Cliquer pour renommer \(speaker) sur toute la réunion")
                            }
                        }
                    }
                }

                Picker("Vue", selection: $resultSubtab) {
                    ForEach(ResultSubtab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)

                switch resultSubtab {
                case .summary:
                    summaryResultView(record)
                case .transcript:
                    transcriptResultView(record)
                }
            }
            .frame(maxWidth: maxContentWidth, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $isShowingReconcileSheet) {
            reconcileSpeakersSheet(for: record)
        }
        .sheet(
            isPresented: Binding(
                get: { speakerBeingRenamed != nil },
                set: { if !$0 { speakerBeingRenamed = nil } }
            )
        ) {
            renameSpeakerSheet(recordID: record.id)
        }
    }

    private func resultEditorialHeader(_ record: MeetingRecord) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            // Barre d'actions bien rangée
            HStack(spacing: 8) {
                sidebarToggleButton

                Button {
                    openReconcileSheet(for: record)
                } label: {
                    Label(
                        viewModel.isReconciling ? "Recoupement…" : "Recouper",
                        systemImage: "person.2.badge.gearshape"
                    )
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.isProcessing || viewModel.isReconciling)
                .help("Recouper les intervenants à partir des indices et du contexte sans renvoyer l'audio")

                Toggle("Sommaire", isOn: $viewModel.includeTableOfContents)
                    .toggleStyle(.checkbox)
                    .help("Inclure un sommaire dans les exports et la copie")
                    .padding(.horizontal, 4)

                Spacer()

                if let errorMessage = viewModel.errorMessage {
                    Text(errorMessage)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.red)
                        .lineLimit(1)
                } else if let statusMessage = viewModel.statusMessage {
                    Text(statusMessage)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                        .lineLimit(1)
                }

                Button {
                    viewModel.copyPlainText(for: record)
                } label: {
                    Label("Copier texte brut", systemImage: "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .help("Copier le compte rendu complet en texte brut sans marqueurs Markdown")

                Menu {
                    Button("Texte brut sans marqueurs") {
                        viewModel.copyPlainText(for: record)
                    }
                    Divider()
                    Button("Récapitulatif") {
                        viewModel.copySummary()
                    }
                    Button("Transcription") {
                        viewModel.copyTranscript()
                    }
                    Button("Markdown") {
                        viewModel.copyMarkdown(for: record)
                    }
                } label: {
                    Label("Copier", systemImage: "doc.on.clipboard")
                }
                .menuStyle(.borderedButton)

                Menu {
                    ForEach(MeetingExportFormat.allCases) { format in
                        Button(format.displayName) {
                            viewModel.export(record: record, format: format)
                        }
                    }
                } label: {
                    Label("Exporter", systemImage: "square.and.arrow.up")
                }
                .menuStyle(.borderedButton)
                .tint(.indigo)

                Button(role: .destructive) {
                    pendingDeleteID = record.id
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .help("Supprimer la réunion")
            }
            .controlSize(.small)

            Text(recordDisplayTitle(record))
                .font(.title.bold())
                .textSelection(.enabled)

            // Métadonnées avec icônes SF Symbols
            FlowLayout(spacing: 16) {
                Label {
                    Text(record.createdAt, format: .dateTime.day().month().year().hour().minute())
                } icon: {
                    Image(systemName: "calendar")
                        .foregroundStyle(.secondary)
                }

                Label {
                    Text(MeetingSegment.formatDuration(record.durationSeconds))
                } icon: {
                    Image(systemName: "clock")
                        .foregroundStyle(.secondary)
                }

                if let usage = record.actualUsage, usage.totalTokens > 0 {
                    Label {
                        Text("\(formatInteger(usage.totalTokens)) tokens")
                    } icon: {
                        Image(systemName: "number")
                            .foregroundStyle(.secondary)
                    }

                    Label {
                        Text(String(format: "$%.4f", usage.estimatedCostUSD))
                    } icon: {
                        Image(systemName: "dollarsign.circle")
                            .foregroundStyle(.secondary)
                    }
                }

                Label {
                    Text(record.model)
                } icon: {
                    Image(systemName: "cpu")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func summaryResultView(_ record: MeetingRecord) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                Text("RÉSUMÉ EXÉCUTIF")
                    .font(.caption.weight(.semibold))
                    .tracking(0.7)
                    .foregroundStyle(.secondary)

                Text(record.summary.executiveSummary.isEmpty ? "Aucun résumé généré." : record.summary.executiveSummary)
                    .font(.body)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .meetingSurfaceCard(padding: 18)

            if !record.summary.keyPoints.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("POINTS CLÉS")
                        .font(.caption.weight(.semibold))
                        .tracking(0.7)
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(record.summary.keyPoints.enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .top, spacing: 10) {
                                Circle()
                                    .fill(Color.indigo)
                                    .frame(width: 6, height: 6)
                                    .padding(.top, 7)
                                Text(item)
                                    .font(.body)
                                    .lineSpacing(4)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
                .meetingSurfaceCard(padding: 18)
            }

            if !record.summary.decisions.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("DÉCISIONS")
                        .font(.caption.weight(.semibold))
                        .tracking(0.7)
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(record.summary.decisions.enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .top, spacing: 10) {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 7, height: 7)
                                    .padding(.top, 6)
                                Text(item)
                                    .font(.body)
                                    .lineSpacing(4)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
                .meetingSurfaceCard(padding: 18)
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("ACTIONS")
                        .font(.caption.weight(.semibold))
                        .tracking(0.7)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(record.summary.actionItems.count)")
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                if record.summary.actionItems.isEmpty {
                    Text("Aucune action identifiée.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(record.summary.actionItems.enumerated()), id: \.element.id) { index, item in
                            HStack(alignment: .top, spacing: 12) {
                                Text(item.owner)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3.5)
                                    .background(Capsule().fill(speakerColor(for: item.owner).opacity(0.16)))
                                    .foregroundStyle(speakerColor(for: item.owner))

                                Text(item.task)
                                    .font(.body)
                                    .lineSpacing(4)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                if let due = item.due, !due.isEmpty {
                                    Text(due)
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3.5)
                                        .background(Capsule().fill(Color.orange.opacity(0.14)))
                                        .foregroundStyle(.orange)
                                }
                            }
                            .padding(.vertical, 8)

                            if index < record.summary.actionItems.count - 1 {
                                Rectangle()
                                    .fill(Color.primary.opacity(0.06))
                                    .frame(height: 0.5)
                            }
                        }
                    }
                }
            }
            .meetingSurfaceCard(padding: 18)
        }
    }

    private func transcriptResultView(_ record: MeetingRecord) -> some View {
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let speakers = record.uniqueSpeakers
        let filteredSegments = record.segments.filter { segment in
            let matchesSpeaker = selectedSpeakerFilter == nil || segment.speaker == selectedSpeakerFilter
            let matchesQuery = trimmedQuery.isEmpty
                || segment.text.localizedCaseInsensitiveContains(trimmedQuery)
                || segment.speaker.localizedCaseInsensitiveContains(trimmedQuery)
            return matchesSpeaker && matchesQuery
        }

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Rechercher dans la transcription ou par intervenant…", text: $searchQuery)
                            .textFieldStyle(.plain)
                        if !searchQuery.isEmpty {
                            Button {
                                searchQuery = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                            )
                    )

                    if !speakers.isEmpty {
                        Menu {
                            ForEach(speakers, id: \.self) { speaker in
                                Button("Renommer « \(speaker) »…") {
                                    renameDraft = speaker
                                    speakerBeingRenamed = speaker
                                }
                            }
                        } label: {
                            Label("Renommer", systemImage: "person.badge.key")
                        }
                        .menuStyle(.borderedButton)
                    }
                }

                if !speakers.isEmpty {
                    FlowLayout(spacing: 6) {
                        speakerFilterButton(title: "Tous", speaker: nil, count: record.segments.count)
                        ForEach(speakers, id: \.self) { speaker in
                            let count = record.segments.filter { $0.speaker == speaker }.count
                            speakerFilterButton(title: speaker, speaker: speaker, count: count)
                        }
                    }
                }
            }

            if filteredSegments.isEmpty {
                ContentUnavailableView(
                    "Aucun passage trouvé",
                    systemImage: "magnifyingglass",
                    description: Text("Essaie un autre mot-clé ou efface le filtre.")
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
                .meetingSurfaceCard(padding: 0)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(filteredSegments.enumerated()), id: \.element.id) { index, segment in
                        HStack(alignment: .top, spacing: 14) {
                            Text(segment.formattedLongTimestamp)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .frame(width: 58, alignment: .leading)
                                .padding(.top, 3)

                            Button {
                                renameDraft = segment.speaker
                                speakerBeingRenamed = segment.speaker
                            } label: {
                                Text(segment.speaker)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(speakerColor(for: segment.speaker).opacity(0.15)))
                                    .foregroundStyle(speakerColor(for: segment.speaker))
                            }
                            .buttonStyle(.plain)
                            .help("Renommer cet intervenant")

                            Text(segment.text)
                                .font(.body)
                                .lineSpacing(4)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)

                        if index < filteredSegments.count - 1 {
                            Rectangle()
                                .fill(Color.primary.opacity(0.06))
                                .frame(height: 0.5)
                                .padding(.leading, 90)
                        }
                    }
                }
                .meetingSurfaceCard(padding: 0)
            }
        }
    }

    private func speakerFilterButton(title: String, speaker: String?, count: Int) -> some View {
        let isSelected = selectedSpeakerFilter == speaker
        let tint: Color = speaker.map { speakerColor(for: $0) } ?? .indigo

        return Button {
            selectedSpeakerFilter = speaker
        } label: {
            HStack(spacing: 5) {
                if let speaker {
                    Circle()
                        .fill(speakerColor(for: speaker))
                        .frame(width: 6, height: 6)
                }
                Text(title)
                    .font(.caption.weight(isSelected ? .semibold : .medium))
                Text("\(count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(isSelected ? tint.opacity(0.85) : .secondary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(isSelected ? tint.opacity(0.16) : Color.primary.opacity(0.05))
                    .overlay(
                        Capsule()
                            .strokeBorder(isSelected ? tint.opacity(0.45) : Color.clear, lineWidth: 0.8)
                    )
            )
            .foregroundStyle(isSelected ? tint : .primary.opacity(0.85))
        }
        .buttonStyle(.plain)
    }

    private var sidebarToggleButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                showMeetingsSidebar.toggle()
            }
        } label: {
            Image(systemName: "sidebar.left")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help(showMeetingsSidebar ? "Masquer la liste des réunions" : "Afficher la liste des réunions")
    }

    // MARK: - Sheets

    private func renameSpeakerSheet(recordID: UUID) -> some View {
        let oldName = speakerBeingRenamed ?? ""
        let trimmedNew = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 14) {
            Text("Renommer l'intervenant")
                .font(.headline)
            Text("Remplacer toutes les occurrences de « \(oldName) » dans la transcription et les actions :")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Nouveau nom", text: $renameDraft)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    guard !trimmedNew.isEmpty else { return }
                    viewModel.renameSpeaker(in: recordID, from: oldName, to: trimmedNew)
                    if selectedSpeakerFilter == oldName {
                        selectedSpeakerFilter = trimmedNew
                    }
                    speakerBeingRenamed = nil
                }
            HStack {
                Spacer()
                Button("Annuler") {
                    speakerBeingRenamed = nil
                }
                .keyboardShortcut(.cancelAction)

                Button("Renommer") {
                    viewModel.renameSpeaker(in: recordID, from: oldName, to: trimmedNew)
                    if selectedSpeakerFilter == oldName {
                        selectedSpeakerFilter = trimmedNew
                    }
                    speakerBeingRenamed = nil
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(trimmedNew.isEmpty || trimmedNew == oldName)
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    private func reconcileSpeakersSheet(for record: MeetingRecord) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Recouper les intervenants")
                    .font(.headline)
                Text("Ajuste les participants, leurs indices ou le contexte pour réattribuer les prises de parole sans renvoyer l'audio.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                TextField("Nom du participant (ex. Aymen)", text: $reconcileNewParticipantName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { addReconcileDraftParticipant() }

                TextField("Rôle ou indices (ex. de Kabylie, arrive plus tard…)", text: $reconcileNewParticipantRole)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 200)
                    .onSubmit { addReconcileDraftParticipant() }

                Button("Ajouter") {
                    addReconcileDraftParticipant()
                }
                .buttonStyle(.bordered)
                .disabled(
                    reconcileNewParticipantName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || viewModel.isReconciling
                )
            }

            if !reconcileDraftParticipants.isEmpty {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach($reconcileDraftParticipants) { $participant in
                            HStack(spacing: 8) {
                                TextField("Nom", text: $participant.name)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(maxWidth: 160)

                                TextField(
                                    "Rôle ou indices (ex. de Kabylie, arrive plus tard…)",
                                    text: Binding(
                                        get: { participant.role ?? "" },
                                        set: { newValue in
                                            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                                            participant.role = trimmed.isEmpty ? nil : newValue
                                        }
                                    )
                                )
                                .textFieldStyle(.roundedBorder)

                                Button(role: .destructive) {
                                    reconcileDraftParticipants.removeAll { $0.id == participant.id }
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .disabled(viewModel.isReconciling)
                            }
                        }
                    }
                }
                .frame(maxHeight: 150)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Contexte de la réunion")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField(
                    "Contexte de la réunion (sujet, noms de projets, termes techniques…)",
                    text: $reconcileDraftContext,
                    axis: .vertical
                )
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...4)
                .disabled(viewModel.isReconciling)
            }

            Toggle("Mettre à jour le récapitulatif et les actions", isOn: $reconcileRegenerateSummary)
                .disabled(viewModel.isReconciling)

            if viewModel.isReconciling {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(viewModel.progressDescription)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            } else if let reconcileErrorMessage {
                Label(reconcileErrorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Annuler") {
                    isShowingReconcileSheet = false
                }
                .keyboardShortcut(.cancelAction)
                .disabled(viewModel.isReconciling)

                Button {
                    Task {
                        addReconcileDraftParticipant()
                        reconcileErrorMessage = nil
                        let sanitizedParticipants = reconcileDraftParticipants.compactMap { p -> MeetingParticipant? in
                            let name = p.name.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !name.isEmpty else { return nil }
                            return MeetingParticipant(id: p.id, name: name, role: p.role)
                        }
                        let succeeded = await viewModel.reconcileSpeakers(
                            for: record,
                            participants: sanitizedParticipants,
                            meetingContext: reconcileDraftContext,
                            regenerateSummary: reconcileRegenerateSummary
                        )
                        if succeeded {
                            isShowingReconcileSheet = false
                        } else {
                            reconcileErrorMessage = viewModel.errorMessage ?? "Impossible de recouper les intervenants."
                        }
                    }
                } label: {
                    Label("Recouper", systemImage: "person.2.badge.gearshape")
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
                .disabled(viewModel.isReconciling || !viewModel.hasValidCredentialForSelectedProvider)
            }
        }
        .padding(20)
        .frame(width: 520)
        .interactiveDismissDisabled(viewModel.isReconciling)
    }

    private func openReconcileSheet(for record: MeetingRecord) {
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

    // MARK: - Helpers

    private var progressLabel: String {
        viewModel.progressDescription
    }

    private var progressFraction: Double {
        viewModel.progressValue
    }

    private func recordDisplayTitle(_ record: MeetingRecord) -> String {
        let title = record.summary.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? record.sourceFileName : title
    }

    private func speakerColor(for speaker: String) -> Color {
        let palette: [Color] = [.indigo, .teal, .orange, .pink, .blue, .purple, .green]
        let hash = speaker.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        let idx = abs(hash) % palette.count
        return palette[idx]
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    private func formatInteger(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "fr_FR")
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    private func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .mpeg4Audio, .mp3, .wav, .movie]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            Task {
                await viewModel.selectFile(url: url)
            }
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !viewModel.isProcessing,
              let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) })
        else { return false }

        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let droppedURL: URL?
            if let data = item as? Data {
                droppedURL = URL(dataRepresentation: data, relativeTo: nil)
            } else if let url = item as? URL {
                droppedURL = url
            } else {
                droppedURL = nil
            }
            guard let droppedURL else { return }
            Task { @MainActor in
                await viewModel.selectFile(url: droppedURL)
            }
        }
        return true
    }
}

// MARK: - Supporting Components

private struct MeetingSidebarCard: View {
    let title: String
    let date: Date
    let durationText: String
    let participantCount: Int
    let isSelected: Bool
    let isDisabled: Bool
    let onSelect: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                HStack(spacing: 5) {
                    Text(date, format: .dateTime.day().month(.abbreviated))
                    Text("·")
                    Text(durationText)
                    if participantCount > 0 {
                        Text("·")
                        HStack(spacing: 2) {
                            Image(systemName: "person.2")
                                .font(.system(size: 9.5))
                            Text("\(participantCount)")
                        }
                    }
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        isSelected
                            ? Color.indigo.opacity(0.11)
                            : (isHovered ? Color.primary.opacity(0.05) : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(
                                isSelected ? Color.indigo.opacity(0.45) : Color.clear,
                                lineWidth: 1
                            )
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

private struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += lineHeight + spacing
                lineHeight = 0
            }
            usedWidth = max(usedWidth, currentX + size.width)
            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }

        return CGSize(width: proposal.width ?? usedWidth, height: currentY + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += lineHeight + spacing
                lineHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                proposal: ProposedViewSize(size)
            )
            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

private extension View {
    func meetingSurfaceCard(padding: CGFloat = 16) -> some View {
        self
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
            )
    }
}
