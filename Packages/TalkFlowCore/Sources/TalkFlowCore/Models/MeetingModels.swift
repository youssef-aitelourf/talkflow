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

public struct MeetingRecord: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public var sourceFileName: String
    public var durationSeconds: Double
    public var participants: [MeetingParticipant]
    public var meetingContext: String
    public var model: String
    public var segments: [MeetingSegment]
    public var summary: MeetingSummary
    public var actualUsage: MeetingTokenUsage?

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        sourceFileName: String,
        durationSeconds: Double,
        participants: [MeetingParticipant] = [],
        meetingContext: String = "",
        model: String,
        segments: [MeetingSegment],
        summary: MeetingSummary,
        actualUsage: MeetingTokenUsage? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.sourceFileName = sourceFileName
        self.durationSeconds = durationSeconds
        self.participants = participants
        self.meetingContext = meetingContext
        self.model = model
        self.segments = segments
        self.summary = summary
        self.actualUsage = actualUsage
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
        return updated
    }

    /// Formats the diarized transcript with `[HH:MM:SS] Speaker: text` lines.
    public func formattedTranscript() -> String {
        segments
            .map { segment in
                let ts = MeetingSegment.formatLongTimestamp(segment.startSeconds)
                let speaker = segment.speaker.trimmingCharacters(in: .whitespacesAndNewlines)
                let label = speaker.isEmpty ? "Intervenant" : speaker
                return "[\(ts)] \(label): \(segment.text)"
            }
            .joined(separator: "\n")
    }

    /// Formats the full meeting summary and diarized transcript as clean Markdown.
    public func formattedMarkdown() -> String {
        let titleText = summary.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let heading = titleText.isEmpty ? sourceFileName : titleText

        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "fr_FR")
        dateFormatter.dateStyle = .medium
        dateFormatter.timeStyle = .short

        var lines: [String] = []
        lines.append("# \(heading)")
        lines.append("")
        lines.append("- **Date** : \(dateFormatter.string(from: createdAt))")
        lines.append("- **Fichier** : \(sourceFileName)")
        lines.append("- **Durée** : \(MeetingSegment.formatDuration(durationSeconds))")
        lines.append("- **Modèle** : \(model)")

        if !participants.isEmpty {
            let participantList = participants.map { participant in
                if let role = participant.role, !role.isEmpty {
                    return "\(participant.name) (\(role))"
                }
                return participant.name
            }.joined(separator: ", ")
            lines.append("- **Participants** : \(participantList)")
        }

        let trimmedContext = meetingContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedContext.isEmpty {
            lines.append("- **Contexte** : \(trimmedContext)")
        }

        if let actualUsage {
            let costText = String(format: "$%.4f", actualUsage.estimatedCostUSD)
            lines.append("- **Consommation** : \(actualUsage.totalTokens) tokens (\(costText))")
        }

        lines.append("")
        lines.append("## Résumé")
        lines.append("")
        let execSummary = summary.executiveSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        lines.append(execSummary.isEmpty ? "_Aucun résumé._" : execSummary)

        lines.append("")
        lines.append("## Points clés")
        lines.append("")
        if summary.keyPoints.isEmpty {
            lines.append("- _Aucun point clé._")
        } else {
            for point in summary.keyPoints {
                lines.append("- \(point)")
            }
        }

        lines.append("")
        lines.append("## Décisions")
        lines.append("")
        if summary.decisions.isEmpty {
            lines.append("- _Aucune décision._")
        } else {
            for decision in summary.decisions {
                lines.append("- \(decision)")
            }
        }

        lines.append("")
        lines.append("## Actions")
        lines.append("")
        if summary.actionItems.isEmpty {
            lines.append("- _Aucune action._")
        } else {
            for item in summary.actionItems {
                if let due = item.due, !due.isEmpty {
                    lines.append("- **\(item.owner)** : \(item.task) _(échéance : \(due))_")
                } else {
                    lines.append("- **\(item.owner)** : \(item.task)")
                }
            }
        }

        lines.append("")
        lines.append("## Transcription diarisée")
        lines.append("")
        if segments.isEmpty {
            lines.append("_Aucun segment transcrit._")
        } else {
            for segment in segments {
                let ts = MeetingSegment.formatLongTimestamp(segment.startSeconds)
                let speaker = segment.speaker.trimmingCharacters(in: .whitespacesAndNewlines)
                let label = speaker.isEmpty ? "Intervenant" : speaker
                lines.append("- **[\(ts)] \(label)** : \(segment.text)")
            }
        }

        return lines.joined(separator: "\n")
    }
}
