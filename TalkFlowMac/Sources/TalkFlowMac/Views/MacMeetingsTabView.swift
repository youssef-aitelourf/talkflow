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

    @State private var resultSubtab: ResultSubtab = .summary
    @State private var searchQuery: String = ""
    @State private var isDropTargeted: Bool = false
    @State private var speakerBeingRenamed: String?
    @State private var renameDraft: String = ""
    @State private var pendingDeleteID: UUID?

    var body: some View {
        HStack(spacing: 0) {
            meetingsListColumn
            Divider()
            detailArea
        }
        .navigationTitle("Réunions")
        .task {
            await viewModel.onAppear()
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
            HStack {
                Text("Enregistrées")
                    .font(.headline)
                Spacer()
                Button {
                    viewModel.startNewMeeting()
                } label: {
                    Label("Nouvelle réunion", systemImage: "plus")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
                .controlSize(.small)
                .disabled(viewModel.isProcessing)
                .help("Nouvelle réunion")
            }
            .padding(12)

            Button {
                viewModel.startNewMeeting()
            } label: {
                Label("Nouvelle réunion", systemImage: "plus.circle.fill")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
            .disabled(viewModel.isProcessing)
            .padding(.horizontal, 12)
            .padding(.bottom, 10)

            Divider()

            if viewModel.records.isEmpty {
                VStack(spacing: 8) {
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
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $viewModel.selectedRecordID) {
                    ForEach(viewModel.records) { record in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(recordDisplayTitle(record))
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            HStack(spacing: 4) {
                                Text(record.createdAt, style: .date)
                                Text("·")
                                Text(MeetingSegment.formatDuration(record.durationSeconds))
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        }
                        .padding(.vertical, 3)
                        .tag(record.id)
                        .contextMenu {
                            Button("Supprimer", role: .destructive) {
                                pendingDeleteID = record.id
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .disabled(viewModel.isProcessing)
            }
        }
        .frame(width: 215)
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
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Transcrire une réunion")
                            .font(.title2.bold())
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
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.green.opacity(0.10)))
                }

                if let errorMessage = viewModel.errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.red.opacity(0.10)))
                }

                fileDropCard

                if let metadata = viewModel.fileMetadata, let estimate = viewModel.costEstimate {
                    costEstimateCard(metadata: metadata, estimate: estimate)
                }

                participantsAndContextCard

                providerAndModelCard

                if viewModel.isProcessing {
                    progressCard
                } else {
                    HStack {
                        Spacer()
                        Button {
                            viewModel.startTranscription()
                        } label: {
                            Label("Transcrire et résumer", systemImage: "sparkles")
                                .font(.headline)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.indigo)
                        .disabled(!viewModel.canStartTranscription)
                    }
                }
            }
            .padding(24)
        }
    }

    private var fileDropCard: some View {
        VStack(spacing: 12) {
            if let metadata = viewModel.fileMetadata {
                HStack(spacing: 14) {
                    Image(systemName: "waveform.badge.mic")
                        .font(.system(size: 28))
                        .foregroundStyle(.indigo)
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
                    }
                    .buttonStyle(.borderless)
                    .disabled(viewModel.isProcessing)
                }
                .padding(16)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "arrow.down.doc")
                        .font(.system(size: 30))
                        .foregroundStyle(isDropTargeted ? .indigo : .secondary)
                    Text("Glisse un fichier audio ici")
                        .font(.headline)
                    Text("Formats supportés : .m4a, .mp3, .wav, .aac, .mp4, .mov, .caf, .aiff")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Choisir un fichier audio…") {
                        presentOpenPanel()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.indigo)
                    .disabled(viewModel.isProcessing)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 26)
                .padding(.horizontal, 16)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isDropTargeted ? Color.indigo.opacity(0.10) : Color.secondary.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(
                            isDropTargeted ? Color.indigo : Color.secondary.opacity(0.25),
                            style: StrokeStyle(lineWidth: 1.5, dash: viewModel.fileMetadata == nil ? [6] : [])
                        )
                )
        )
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
    }

    private func costEstimateCard(metadata: MeetingAudioMetadata, estimate: MeetingCostEstimate) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Estimation avant lancement", systemImage: "gauge.with.dots.needle.33percent")
                    .font(.headline)
                Spacer()
                Text("Estimation indicative")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.orange.opacity(0.15)))
                    .foregroundStyle(.orange)
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 10)], spacing: 10) {
                estimateMetric(
                    title: "Durée",
                    value: MeetingSegment.formatDuration(metadata.durationSeconds)
                )
                estimateMetric(
                    title: "Taille brute → compressée",
                    value: "\(formatBytes(estimate.originalFileSizeBytes)) → ~\(formatBytes(estimate.estimatedCompressedBytes))"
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

            HStack(spacing: 16) {
                tokenStat(label: "Audio", count: estimate.estimatedAudioInputTokens)
                tokenStat(label: "Prompt", count: estimate.estimatedPromptInputTokens)
                tokenStat(label: "Sortie", count: estimate.estimatedOutputTokens)
                Spacer()
                tokenStat(label: "Total estimé", count: estimate.estimatedTotalTokens, emphasized: true)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.quaternary.opacity(0.35)))
    }

    private func estimateMetric(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.background))
    }

    private func tokenStat(label: String, count: Int, emphasized: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text("~\(formatInteger(count)) tok")
                .font(emphasized ? .subheadline.bold() : .caption.weight(.semibold))
                .foregroundStyle(emphasized ? .indigo : .primary)
        }
    }

    private var participantsAndContextCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Participants & Contexte")
                .font(.headline)

            HStack(spacing: 8) {
                TextField("Nom du participant (ex. Aymen)", text: $viewModel.newParticipantName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { viewModel.addParticipant() }

                TextField("Rôle optionnel (ex. Tech Lead)", text: $viewModel.newParticipantRole)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 200)
                    .onSubmit { viewModel.addParticipant() }

                Button("Ajouter") {
                    viewModel.addParticipant()
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.newParticipantName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.isProcessing)
            }

            if !viewModel.participants.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], alignment: .leading, spacing: 8) {
                    ForEach(viewModel.participants) { participant in
                        HStack(spacing: 6) {
                            Text(participantChipLabel(participant))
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
                        .padding(.vertical, 5)
                        .background(Capsule().fill(.quaternary))
                    }
                }
            }

            TextField(
                "Contexte de la réunion (sujet, noms de projets, termes techniques…)",
                text: $viewModel.meetingContext,
                axis: .vertical
            )
            .textFieldStyle(.roundedBorder)
            .lineLimit(2...4)
            .disabled(viewModel.isProcessing)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.quaternary.opacity(0.35)))
    }

    private var providerAndModelCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Fournisseur & Modèle")
                .font(.headline)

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
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.quaternary.opacity(0.35)))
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
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.indigo.opacity(0.08)))
    }

    // MARK: - Result View

    private func resultView(_ record: MeetingRecord) -> some View {
        VStack(spacing: 0) {
            resultHeader(record)
            Divider()

            Picker("Vue", selection: $resultSubtab) {
                ForEach(ResultSubtab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)

            Divider()

            switch resultSubtab {
            case .summary:
                summaryResultView(record)
            case .transcript:
                transcriptResultView(record)
            }
        }
    }

    private func resultHeader(_ record: MeetingRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(recordDisplayTitle(record))
                        .font(.title3.bold())
                        .textSelection(.enabled)

                    HStack(spacing: 8) {
                        Text(record.createdAt, format: .dateTime.day().month().year().hour().minute())
                        Text("·")
                        Text(MeetingSegment.formatDuration(record.durationSeconds))
                        Text("·")
                        Text(record.model)
                        if let usage = record.actualUsage, usage.totalTokens > 0 {
                            Text("·")
                            Text("\(formatInteger(usage.totalTokens)) tokens (\(String(format: "$%.4f", usage.estimatedCostUSD)))")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                Button(role: .destructive) {
                    pendingDeleteID = record.id
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .help("Supprimer la réunion")
            }

            HStack(spacing: 8) {
                Toggle("Sommaire", isOn: $viewModel.includeTableOfContents)
                    .toggleStyle(.checkbox)
                    .help("Inclure un sommaire dans les exports et la copie")

                Divider()
                    .frame(height: 16)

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
                }
            }
            .controlSize(.small)
        }
        .padding(20)
    }

    private func summaryResultView(_ record: MeetingRecord) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Résumé exécutif", systemImage: "doc.text")
                        .font(.headline)
                    Text(record.summary.executiveSummary.isEmpty ? "Aucun résumé généré." : record.summary.executiveSummary)
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(16)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.quaternary.opacity(0.35)))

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
                            HStack(alignment: .top, spacing: 10) {
                                Text(item.owner)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(speakerColor(for: item.owner).opacity(0.18)))
                                    .foregroundStyle(speakerColor(for: item.owner))

                                Text(item.task)
                                    .font(.body)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                if let due = item.due, !due.isEmpty {
                                    Text(due)
                                        .font(.caption2.weight(.medium))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Capsule().fill(Color.orange.opacity(0.14)))
                                        .foregroundStyle(.orange)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
                .padding(16)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.quaternary.opacity(0.35)))
            }
            .padding(20)
        }
    }

    private func bulletSectionCard(title: String, systemImage: String, items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.headline)
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .top, spacing: 8) {
                    Text("•")
                        .foregroundStyle(.indigo)
                    Text(item)
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.quaternary.opacity(0.35)))
    }

    private func transcriptResultView(_ record: MeetingRecord) -> some View {
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filteredSegments = trimmedQuery.isEmpty
            ? record.segments
            : record.segments.filter {
                $0.text.localizedCaseInsensitiveContains(trimmedQuery)
                    || $0.speaker.localizedCaseInsensitiveContains(trimmedQuery)
            }
        let speakers = record.uniqueSpeakers

        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    TextField("Rechercher dans la transcription ou par intervenant…", text: $searchQuery)
                        .textFieldStyle(.roundedBorder)

                    if !speakers.isEmpty {
                        Menu {
                            ForEach(speakers, id: \.self) { speaker in
                                Button("Renommer « \(speaker) »…") {
                                    renameDraft = speaker
                                    speakerBeingRenamed = speaker
                                }
                            }
                        } label: {
                            Label("Renommer un intervenant", systemImage: "person.badge.key")
                        }
                        .menuStyle(.borderedButton)
                    }
                }

                if !speakers.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(speakers, id: \.self) { speaker in
                                Button {
                                    renameDraft = speaker
                                    speakerBeingRenamed = speaker
                                } label: {
                                    HStack(spacing: 5) {
                                        Circle()
                                            .fill(speakerColor(for: speaker))
                                            .frame(width: 7, height: 7)
                                        Text(speaker)
                                            .font(.caption.weight(.semibold))
                                        Image(systemName: "pencil")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(Capsule().fill(speakerColor(for: speaker).opacity(0.12)))
                                }
                                .buttonStyle(.plain)
                                .help("Cliquer pour renommer \(speaker)")
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)

            Divider()

            if filteredSegments.isEmpty {
                ContentUnavailableView(
                    "Aucun passage trouvé",
                    systemImage: "magnifyingglass",
                    description: Text("Essaie un autre mot-clé ou efface le filtre.")
                )
            } else {
                List(filteredSegments) { segment in
                    HStack(alignment: .top, spacing: 12) {
                        Text("[\(segment.formattedLongTimestamp)]")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)

                        Button {
                            renameDraft = segment.speaker
                            speakerBeingRenamed = segment.speaker
                        } label: {
                            Text(segment.speaker)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(speakerColor(for: segment.speaker).opacity(0.16)))
                                .foregroundStyle(speakerColor(for: segment.speaker))
                        }
                        .buttonStyle(.plain)
                        .help("Renommer cet intervenant")

                        Text(segment.text)
                            .font(.body)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.inset)
            }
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

    // MARK: - Helpers

    private var progressLabel: String {
        switch viewModel.progress {
        case .preparingAudio:
            let pct = Int(round(viewModel.preparationProgress * 100))
            return "Préparation et découpage audio… (\(pct)%)"
        case .transcribingChunk(let current, let total):
            return "Transcription du segment \(current) sur \(total)…"
        case .summarizing:
            return "Génération du récapitulatif structuré…"
        case .completed:
            return "Terminé"
        case nil:
            return "Traitement en cours…"
        }
    }

    private var progressFraction: Double {
        switch viewModel.progress {
        case .preparingAudio:
            return max(0.02, viewModel.preparationProgress * 0.25)
        case .transcribingChunk(let current, let total):
            let ratio = Double(max(0, current - 1)) / Double(max(1, total))
            return 0.25 + ratio * 0.60
        case .summarizing:
            return 0.90
        case .completed:
            return 1.0
        case nil:
            return 0.05
        }
    }

    private func recordDisplayTitle(_ record: MeetingRecord) -> String {
        let title = record.summary.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? record.sourceFileName : title
    }

    private func participantChipLabel(_ participant: MeetingParticipant) -> String {
        if let role = participant.role, !role.isEmpty {
            return "\(participant.name) (\(role))"
        }
        return participant.name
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
