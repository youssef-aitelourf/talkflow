import Foundation

public struct MeetingParticipant: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var role: String?

    public init(id: UUID = UUID(), name: String, role: String? = nil) {
        self.id = id
        self.name = name
        let trimmedRole = role?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.role = (trimmedRole?.isEmpty == false) ? trimmedRole : nil
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case role
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try container.decode(String.self, forKey: .name)
        let rawRole = try container.decodeIfPresent(String.self, forKey: .role)
        let trimmedRole = rawRole?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.role = (trimmedRole?.isEmpty == false) ? trimmedRole : nil
    }
}

public struct MeetingSegment: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var startSeconds: Double
    public var endSeconds: Double
    public var speaker: String
    public var text: String

    public init(
        id: UUID = UUID(),
        startSeconds: Double,
        endSeconds: Double,
        speaker: String,
        text: String
    ) {
        self.id = id
        self.startSeconds = max(0, startSeconds)
        self.endSeconds = max(self.startSeconds, endSeconds)
        self.speaker = speaker
        self.text = text
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case startSeconds
        case endSeconds
        case speaker
        case text
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        let start = try container.decode(Double.self, forKey: .startSeconds)
        let end = try container.decode(Double.self, forKey: .endSeconds)
        self.startSeconds = max(0, start)
        self.endSeconds = max(self.startSeconds, end)
        self.speaker = try container.decode(String.self, forKey: .speaker)
        self.text = try container.decode(String.self, forKey: .text)
    }

    /// Formats `startSeconds` as `HH:MM:SS` when >= 1 hour, or `MM:SS` otherwise.
    public var formattedTimestamp: String {
        Self.formatTimestamp(startSeconds)
    }

    /// Formats `startSeconds` as `HH:MM:SS`.
    public var formattedLongTimestamp: String {
        Self.formatLongTimestamp(startSeconds)
    }

    /// Trimmed speaker name with fallback to `"Intervenant"`.
    public var resolvedSpeakerLabel: String {
        let trimmed = speaker.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Intervenant" : trimmed
    }

    public static func formatTimestamp(_ seconds: Double) -> String {
        let totalSeconds = max(0, Int(floor(seconds)))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let secs = totalSeconds % 60
        if hours > 0 {
            return String(format: "%02d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    public static func formatLongTimestamp(_ seconds: Double) -> String {
        let totalSeconds = max(0, Int(floor(seconds)))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let secs = totalSeconds % 60
        return String(format: "%02d:%02d:%02d", hours, minutes, secs)
    }

    public static func formatDuration(_ seconds: Double) -> String {
        let totalSeconds = max(0, Int(round(seconds)))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let secs = totalSeconds % 60
        if hours > 0 {
            return "\(hours)h \(String(format: "%02d", minutes))min"
        }
        if minutes > 0 {
            return "\(minutes) min \(String(format: "%02d", secs)) s"
        }
        return "\(secs) s"
    }
}

public struct MeetingActionItem: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var owner: String
    public var task: String
    public var due: String?

    public init(
        id: UUID = UUID(),
        owner: String,
        task: String,
        due: String? = nil
    ) {
        self.id = id
        self.owner = owner
        self.task = task
        let trimmedDue = due?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.due = (trimmedDue?.isEmpty == false) ? trimmedDue : nil
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case owner
        case task
        case due
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.owner = try container.decode(String.self, forKey: .owner)
        self.task = try container.decode(String.self, forKey: .task)
        let rawDue = try container.decodeIfPresent(String.self, forKey: .due)
        let trimmedDue = rawDue?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.due = (trimmedDue?.isEmpty == false) ? trimmedDue : nil
    }
}

public struct MeetingSummary: Codable, Hashable, Sendable {
    public var title: String
    public var executiveSummary: String
    public var keyPoints: [String]
    public var decisions: [String]
    public var actionItems: [MeetingActionItem]

    public init(
        title: String,
        executiveSummary: String,
        keyPoints: [String] = [],
        decisions: [String] = [],
        actionItems: [MeetingActionItem] = []
    ) {
        self.title = title
        self.executiveSummary = executiveSummary
        self.keyPoints = keyPoints
        self.decisions = decisions
        self.actionItems = actionItems
    }
}

public struct MeetingSpeakerMapping: Codable, Hashable, Sendable {
    public var fromLabel: String
    public var toSpeaker: String

    public init(fromLabel: String, toSpeaker: String) {
        self.fromLabel = fromLabel
        self.toSpeaker = toSpeaker
    }
}

public struct MeetingSpeakerOverride: Codable, Hashable, Sendable {
    public var index: Int
    public var speaker: String

    public init(index: Int, speaker: String) {
        self.index = index
        self.speaker = speaker
    }
}

public struct MeetingSpeakerReconciliation: Codable, Hashable, Sendable {
    public var speakerMap: [MeetingSpeakerMapping]
    public var segmentOverrides: [MeetingSpeakerOverride]
    public var notes: String

    public init(
        speakerMap: [MeetingSpeakerMapping] = [],
        segmentOverrides: [MeetingSpeakerOverride] = [],
        notes: String = ""
    ) {
        self.speakerMap = speakerMap
        self.segmentOverrides = segmentOverrides
        self.notes = notes
    }

    /// Applies global label mappings first, then targeted segment index overrides,
    /// without ever modifying segment text or timestamps.
    public func applying(to segments: [MeetingSegment]) -> [MeetingSegment] {
        guard !segments.isEmpty else { return [] }
        let lookup = buildSpeakerLookup()

        var result = segments.map { segment -> MeetingSegment in
            guard let mapped = mappedSpeaker(for: segment.speaker, using: lookup) else {
                return segment
            }
            var copy = segment
            copy.speaker = mapped
            return copy
        }

        for item in segmentOverrides {
            guard item.index >= 0, item.index < result.count else { continue }
            let trimmedSpeaker = item.speaker.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedSpeaker.isEmpty else { continue }
            result[item.index].speaker = trimmedSpeaker
        }

        return result
    }

    /// Applies `speakerMap` to a single label (e.g. an action item owner) when not regenerating the summary.
    func applyingSpeakerMap(to label: String) -> String {
        mappedSpeaker(for: label, using: buildSpeakerLookup()) ?? label
    }

    private func buildSpeakerLookup() -> (exact: [String: String], folded: [String: String]) {
        var exact: [String: String] = [:]
        var folded: [String: String] = [:]
        for mapping in speakerMap {
            let from = mapping.fromLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            let to = mapping.toSpeaker.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !from.isEmpty, !to.isEmpty else { continue }
            exact[from] = to
            folded[from.lowercased()] = to
        }
        return (exact, folded)
    }

    private func mappedSpeaker(
        for label: String,
        using lookup: (exact: [String: String], folded: [String: String])
    ) -> String? {
        let current = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !current.isEmpty else { return nil }
        return lookup.exact[current] ?? lookup.folded[current.lowercased()]
    }
}

public struct MeetingTokenUsage: Codable, Hashable, Sendable {
    public var inputTokens: Int
    public var outputTokens: Int
    public var totalTokens: Int
    public var estimatedCostUSD: Double

    public static let zero = MeetingTokenUsage(
        inputTokens: 0,
        outputTokens: 0,
        totalTokens: 0,
        estimatedCostUSD: 0
    )

    public init(
        inputTokens: Int,
        outputTokens: Int,
        totalTokens: Int,
        estimatedCostUSD: Double
    ) {
        self.inputTokens = max(0, inputTokens)
        self.outputTokens = max(0, outputTokens)
        self.totalTokens = max(0, totalTokens)
        self.estimatedCostUSD = max(0, estimatedCostUSD)
    }

    public static func + (lhs: MeetingTokenUsage, rhs: MeetingTokenUsage) -> MeetingTokenUsage {
        MeetingTokenUsage(
            inputTokens: lhs.inputTokens + rhs.inputTokens,
            outputTokens: lhs.outputTokens + rhs.outputTokens,
            totalTokens: lhs.totalTokens + rhs.totalTokens,
            estimatedCostUSD: lhs.estimatedCostUSD + rhs.estimatedCostUSD
        )
    }
}

public struct MeetingAudioChunk: Equatable, Sendable {
    public let data: Data
    public let audioFormat: String
    public let offsetSeconds: Double
    public let durationSeconds: Double
    public let chunkIndex: Int
    public let totalChunks: Int

    public init(
        data: Data,
        audioFormat: String,
        offsetSeconds: Double,
        durationSeconds: Double,
        chunkIndex: Int,
        totalChunks: Int
    ) {
        self.data = data
        self.audioFormat = audioFormat
        self.offsetSeconds = offsetSeconds
        self.durationSeconds = durationSeconds
        self.chunkIndex = chunkIndex
        self.totalChunks = totalChunks
    }
}

public struct MeetingCostEstimate: Equatable, Sendable {
    public static let defaultChunkDurationSeconds: Double = 900
    public static let defaultCostPerMinCents: Double = 0.26

    public let durationSeconds: Double
    public let originalFileSizeBytes: Int64
    public let estimatedCompressedBytes: Int64
    public let chunkDurationSeconds: Double
    public let chunkCount: Int
    public let estimatedAudioInputTokens: Int
    public let estimatedPromptInputTokens: Int
    public let estimatedSummaryInputTokens: Int
    public let estimatedOutputTokens: Int
    public let estimatedTotalTokens: Int
    public let estimatedCostUSD: Double

    public static func estimate(
        durationSeconds: Double,
        originalFileSizeBytes: Int64,
        modelID: String,
        costPerMinCents: Double?,
        chunkDurationSeconds: Double = defaultChunkDurationSeconds
    ) -> MeetingCostEstimate {
        _ = modelID
        let safeDuration = max(0, durationSeconds)
        let safeOriginalBytes = max(0, originalFileSizeBytes)
        let safeChunkDuration = max(60, chunkDurationSeconds)

        let chunkCount = max(1, Int(ceil(safeDuration / safeChunkDuration)))

        // AAC mono 16 kHz @ 32 kbps ≈ 4,000 bytes/s + ~3% container overhead
        let estimatedCompressedBytes: Int64
        if safeDuration == 0 {
            estimatedCompressedBytes = 0
        } else {
            estimatedCompressedBytes = Int64(ceil(safeDuration * 4_000.0 * 1.03)) + Int64(chunkCount * 2_048)
        }

        // Gemini official audio rate: 32 tokens/second
        let estimatedAudioInputTokens = Int(ceil(safeDuration * 32.0))

        // Output estimate: ~150 words/min * 1.35 tok/word for transcript + ~1,200 tokens for summary
        let estimatedTranscriptTokens = Int(ceil((safeDuration / 60.0) * 150.0 * 1.35))
        let estimatedSummaryOutputTokens = safeDuration > 0 ? 1_200 : 0
        let estimatedOutputTokens = estimatedTranscriptTokens + estimatedSummaryOutputTokens

        // Summary input receives the full transcript + summary prompt (~600 tokens)
        let estimatedSummaryInputTokens = safeDuration > 0 ? (estimatedTranscriptTokens + 600) : 0
        let estimatedPromptInputTokens = (safeDuration > 0 ? chunkCount * 650 : 0) + estimatedSummaryInputTokens

        let estimatedTotalTokens = estimatedAudioInputTokens + estimatedPromptInputTokens + estimatedOutputTokens

        let effectiveCostPerMinCents: Double
        if let costPerMinCents, costPerMinCents > 0 {
            effectiveCostPerMinCents = costPerMinCents
        } else {
            effectiveCostPerMinCents = defaultCostPerMinCents
        }
        // Include 15% margin for the summarization pass
        let estimatedCostUSD = (safeDuration / 60.0) * (effectiveCostPerMinCents / 100.0) * 1.15

        return MeetingCostEstimate(
            durationSeconds: safeDuration,
            originalFileSizeBytes: safeOriginalBytes,
            estimatedCompressedBytes: estimatedCompressedBytes,
            chunkDurationSeconds: safeChunkDuration,
            chunkCount: chunkCount,
            estimatedAudioInputTokens: estimatedAudioInputTokens,
            estimatedPromptInputTokens: estimatedPromptInputTokens,
            estimatedSummaryInputTokens: estimatedSummaryInputTokens,
            estimatedOutputTokens: estimatedOutputTokens,
            estimatedTotalTokens: estimatedTotalTokens,
            estimatedCostUSD: estimatedCostUSD
        )
    }
}

public enum MeetingExportSection: String, CaseIterable, Hashable, Sendable {
    case summary
    case keyPoints
    case decisions
    case actionItems
    case transcript

    public var title: String {
        switch self {
        case .summary:
            return "Résumé"
        case .keyPoints:
            return "Points clés"
        case .decisions:
            return "Décisions"
        case .actionItems:
            return "Actions"
        case .transcript:
            return "Transcription diarisée"
        }
    }

    public var markdownAnchor: String {
        title
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
    }
}

public struct MeetingExportMetadataItem: Hashable, Sendable {
    public let label: String
    public let value: String

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

public struct MeetingRecord: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public var updatedAt: Date?
    public var sourceFileName: String
    public var durationSeconds: Double
    public var participants: [MeetingParticipant]
    public var meetingContext: String
    public var model: String
    public var segments: [MeetingSegment]
    public var summary: MeetingSummary
    public var actualUsage: MeetingTokenUsage?
    public var reconciliationNotes: String?
    public var revision: Int

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        updatedAt: Date? = nil,
        sourceFileName: String,
        durationSeconds: Double,
        participants: [MeetingParticipant] = [],
        meetingContext: String = "",
        model: String,
        segments: [MeetingSegment],
        summary: MeetingSummary,
        actualUsage: MeetingTokenUsage? = nil,
        reconciliationNotes: String? = nil,
        revision: Int = 1
    ) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.sourceFileName = sourceFileName
        self.durationSeconds = durationSeconds
        self.participants = participants
        self.meetingContext = meetingContext
        self.model = model
        self.segments = segments
        self.summary = summary
        self.actualUsage = actualUsage
        let trimmedNotes = reconciliationNotes?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.reconciliationNotes = (trimmedNotes?.isEmpty == false) ? trimmedNotes : nil
        self.revision = max(1, revision)
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case createdAt
        case updatedAt
        case sourceFileName
        case durationSeconds
        case participants
        case meetingContext
        case model
        case segments
        case summary
        case actualUsage
        case reconciliationNotes
        case revision
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt)
        self.sourceFileName = try container.decode(String.self, forKey: .sourceFileName)
        self.durationSeconds = try container.decode(Double.self, forKey: .durationSeconds)
        self.participants = try container.decodeIfPresent([MeetingParticipant].self, forKey: .participants) ?? []
        self.meetingContext = try container.decodeIfPresent(String.self, forKey: .meetingContext) ?? ""
        self.model = try container.decode(String.self, forKey: .model)
        self.segments = try container.decode([MeetingSegment].self, forKey: .segments)
        self.summary = try container.decode(MeetingSummary.self, forKey: .summary)
        self.actualUsage = try container.decodeIfPresent(MeetingTokenUsage.self, forKey: .actualUsage)
        let rawNotes = try container.decodeIfPresent(String.self, forKey: .reconciliationNotes)
        let trimmedNotes = rawNotes?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.reconciliationNotes = (trimmedNotes?.isEmpty == false) ? trimmedNotes : nil
        self.revision = max(1, try container.decodeIfPresent(Int.self, forKey: .revision) ?? 1)
    }

    /// Unique speaker labels in order of first appearance across `segments`.
    public var uniqueSpeakers: [String] {
        var seen: Set<String> = []
        var ordered: [String] = []
        for segment in segments {
            let trimmed = segment.speaker.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            ordered.append(trimmed)
        }
        return ordered
    }

    /// Returns a copy with all occurrences of `oldName` renamed to `newName` in `segments` and `summary.actionItems`.
    public func renamingSpeaker(from oldName: String, to newName: String) -> MeetingRecord {
        let trimmedOld = oldName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNew = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedOld.isEmpty, !trimmedNew.isEmpty, trimmedOld != trimmedNew else {
            return self
        }

        var updated = self
        updated.segments = segments.map { segment in
            let current = segment.speaker.trimmingCharacters(in: .whitespacesAndNewlines)
            guard current == trimmedOld || segment.speaker == oldName else { return segment }
            var copy = segment
            copy.speaker = trimmedNew
            return copy
        }
        updated.summary.actionItems = summary.actionItems.map { item in
            let current = item.owner.trimmingCharacters(in: .whitespacesAndNewlines)
            guard current == trimmedOld || item.owner == oldName else { return item }
            var copy = item
            copy.owner = trimmedNew
            return copy
        }
        if updated != self {
            updated.updatedAt = Date()
        }
        return updated
    }

    /// Formats the diarized transcript with `[HH:MM:SS] Speaker: text` lines.
    public func formattedTranscript() -> String {
        segments
            .map { segment in
                let ts = segment.formattedLongTimestamp
                return "[\(ts)] \(segment.resolvedSpeakerLabel): \(segment.text)"
            }
            .joined(separator: "\n")
    }

    /// Display title used at the top of meeting exports.
    public var exportTitle: String {
        let titleText = summary.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return titleText.isEmpty ? sourceFileName : titleText
    }

    /// Ordered metadata pairs shared across Markdown, plain text, Word, and PDF exports.
    private static let exportDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    public var exportMetadataItems: [MeetingExportMetadataItem] {
        var items: [MeetingExportMetadataItem] = [
            MeetingExportMetadataItem(label: "Date", value: Self.exportDateFormatter.string(from: createdAt)),
            MeetingExportMetadataItem(label: "Fichier", value: sourceFileName),
            MeetingExportMetadataItem(label: "Durée", value: MeetingSegment.formatDuration(durationSeconds)),
            MeetingExportMetadataItem(label: "Modèle", value: model),
        ]

        if !participants.isEmpty {
            let participantList = participants.map { participant in
                if let role = participant.role, !role.isEmpty {
                    return "\(participant.name) (\(role))"
                }
                return participant.name
            }.joined(separator: ", ")
            items.append(MeetingExportMetadataItem(label: "Participants", value: participantList))
        }

        let trimmedContext = meetingContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedContext.isEmpty {
            items.append(MeetingExportMetadataItem(label: "Contexte", value: trimmedContext))
        }

        if let actualUsage {
            let costText = String(format: "$%.4f", actualUsage.estimatedCostUSD)
            items.append(
                MeetingExportMetadataItem(
                    label: "Consommation",
                    value: "\(actualUsage.totalTokens) tokens (\(costText))"
                )
            )
        }

        return items
    }

    /// Non-empty sections present in this record, in export display order.
    public var exportSections: [MeetingExportSection] {
        var sections: [MeetingExportSection] = []
        if !cleanedExecutiveSummary.isEmpty {
            sections.append(.summary)
        }
        if !cleanedKeyPoints.isEmpty {
            sections.append(.keyPoints)
        }
        if !cleanedDecisions.isEmpty {
            sections.append(.decisions)
        }
        if !cleanedActionItems.isEmpty {
            sections.append(.actionItems)
        }
        if !cleanedSegments.isEmpty {
            sections.append(.transcript)
        }
        return sections
    }

    public var cleanedExecutiveSummary: String {
        summary.executiveSummary.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var cleanedKeyPoints: [String] {
        summary.keyPoints
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public var cleanedDecisions: [String] {
        summary.decisions
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public var cleanedActionItems: [MeetingActionItem] {
        summary.actionItems.filter {
            !$0.task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !$0.owner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    public var cleanedSegments: [MeetingSegment] {
        segments.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// Formats the full meeting summary and diarized transcript as clean Markdown.
    public func formattedMarkdown(includeTableOfContents: Bool = true) -> String {
        let sections = exportSections
        var lines: [String] = []
        lines.append("# \(exportTitle)")
        lines.append("")

        for item in exportMetadataItems {
            lines.append("- **\(item.label)** : \(item.value)")
        }

        if includeTableOfContents, !sections.isEmpty {
            lines.append("")
            lines.append("## Sommaire")
            lines.append("")
            for section in sections {
                lines.append("- [\(section.title)](#\(section.markdownAnchor))")
            }
        }

        for section in sections {
            lines.append("")
            lines.append("## \(section.title)")
            lines.append("")
            switch section {
            case .summary:
                lines.append(cleanedExecutiveSummary)
            case .keyPoints:
                for point in cleanedKeyPoints {
                    lines.append("- \(point)")
                }
            case .decisions:
                for decision in cleanedDecisions {
                    lines.append("- \(decision)")
                }
            case .actionItems:
                for item in cleanedActionItems {
                    if let due = item.due, !due.isEmpty {
                        lines.append("- **\(item.owner)** : \(item.task) _(échéance : \(due))_")
                    } else {
                        lines.append("- **\(item.owner)** : \(item.task)")
                    }
                }
            case .transcript:
                for segment in cleanedSegments {
                    let ts = segment.formattedLongTimestamp
                    lines.append("- **[\(ts)] \(segment.resolvedSpeakerLabel)** : \(segment.text)")
                }
            }
        }

        return lines.joined(separator: "\n")
    }

    /// Formats the full meeting summary and diarized transcript as unstructured plain text
    /// without Markdown markers or brackets, ready to paste into email, Teams, or Word.
    public func formattedPlainText(includeTableOfContents: Bool = false) -> String {
        let sections = exportSections
        var blocks: [String] = []

        blocks.append(exportTitle)

        let metadataLines = exportMetadataItems.map { "\($0.label) : \($0.value)" }
        if !metadataLines.isEmpty {
            blocks.append(metadataLines.joined(separator: "\n"))
        }

        if includeTableOfContents, !sections.isEmpty {
            let tocLines = ["Sommaire", ""] + sections.map(\.title)
            blocks.append(tocLines.joined(separator: "\n"))
        }

        for section in sections {
            var sectionLines: [String] = [section.title, ""]
            switch section {
            case .summary:
                sectionLines.append(cleanedExecutiveSummary)
            case .keyPoints:
                sectionLines.append(contentsOf: cleanedKeyPoints)
            case .decisions:
                sectionLines.append(contentsOf: cleanedDecisions)
            case .actionItems:
                for item in cleanedActionItems {
                    if let due = item.due, !due.isEmpty {
                        sectionLines.append("\(item.owner) : \(item.task) (échéance : \(due))")
                    } else {
                        sectionLines.append("\(item.owner) : \(item.task)")
                    }
                }
            case .transcript:
                for segment in cleanedSegments {
                    let ts = segment.formattedLongTimestamp
                    sectionLines.append("\(segment.resolvedSpeakerLabel) (\(ts)) : \(segment.text)")
                }
            }
            blocks.append(sectionLines.joined(separator: "\n"))
        }

        return blocks.joined(separator: "\n\n")
    }
}
