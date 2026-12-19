import CoreText
import Foundation
import TalkFlowCore
import UIKit
import UniformTypeIdentifiers

enum IOSMeetingExportFormat: String, CaseIterable, Identifiable {
    case pdf
    case markdown
    case plainText

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .pdf:
            return "PDF (.pdf)"
        case .markdown:
            return "Markdown (.md)"
        case .plainText:
            return "Texte brut (.txt)"
        }
    }

    var fileExtension: String {
        switch self {
        case .pdf:
            return "pdf"
        case .markdown:
            return "md"
        case .plainText:
            return "txt"
        }
    }

    var contentType: UTType {
        switch self {
        case .pdf:
            return .pdf
        case .markdown:
            return UTType(filenameExtension: "md") ?? .plainText
        case .plainText:
            return .plainText
        }
    }
}

enum IOSMeetingExporterError: Error, LocalizedError {
    case pdfGenerationFailed

    var errorDescription: String? {
        switch self {
        case .pdfGenerationFailed:
            return "Impossible de générer le document PDF (.pdf)."
        }
    }
}

enum IOSMeetingExporter: Sendable {
    private enum Palette {
        static let primaryText = UIColor(red: 0.11, green: 0.12, blue: 0.15, alpha: 1.0)
        static let secondaryText = UIColor(red: 0.42, green: 0.45, blue: 0.50, alpha: 1.0)
        static let accent = UIColor(red: 0.28, green: 0.30, blue: 0.72, alpha: 1.0)
    }

    private enum Fonts {
        static let title = UIFont.systemFont(ofSize: 20, weight: .bold)
        static let section = UIFont.systemFont(ofSize: 14, weight: .bold)
        static let body = UIFont.systemFont(ofSize: 11, weight: .regular)
        static let bodyBold = UIFont.systemFont(ofSize: 11, weight: .semibold)
        static let metadata = UIFont.systemFont(ofSize: 10.5, weight: .regular)
        static let metadataBold = UIFont.systemFont(ofSize: 10.5, weight: .semibold)
        static let timestamp = UIFont.systemFont(ofSize: 10.5, weight: .regular)
    }

    private static let a4PageRect = CGRect(x: 0, y: 0, width: 595, height: 842)
    private static let pdfMargin: CGFloat = 48
    private static let exportDirectoryName = "TalkFlowMeetingExports"

    static func export(
        record: MeetingRecord,
        format: IOSMeetingExportFormat,
        includeTableOfContents: Bool
    ) throws -> Data {
        switch format {
        case .pdf:
            let attributed = attributedString(
                for: record,
                includeTableOfContents: includeTableOfContents
            )
            return try renderPDF(from: attributed)
        case .markdown:
            return Data(record.formattedMarkdown(includeTableOfContents: includeTableOfContents).utf8)
        case .plainText:
            return Data(record.formattedPlainText(includeTableOfContents: includeTableOfContents).utf8)
        }
    }

    /// Deletes export files (PDF / Markdown / text) older than `maxAge` from the temporary export folder.
    static func purgeStaleExports(maxAge: TimeInterval = 24 * 3_600) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(exportDirectoryName, isDirectory: true)
        IOSMeetingAudioPreparer.purgeEntries(in: dir, olderThan: maxAge)
    }

    static func writeTemporaryExportFile(
        record: MeetingRecord,
        format: IOSMeetingExportFormat,
        includeTableOfContents: Bool
    ) throws -> URL {
        let data = try export(
            record: record,
            format: format,
            includeTableOfContents: includeTableOfContents
        )

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(exportDirectoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let rawTitle = record.exportTitle
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let baseName = rawTitle.isEmpty ? "reunion" : rawTitle
        let url = dir.appendingPathComponent("\(baseName).\(format.fileExtension)")
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return url
    }

    // MARK: - Attributed Document

    static func attributedString(
        for record: MeetingRecord,
        includeTableOfContents: Bool
    ) -> NSAttributedString {
        let document = NSMutableAttributedString()
        let sections = record.exportSections

        appendParagraph(
            record.exportTitle,
            font: Fonts.title,
            color: Palette.primaryText,
            style: makeParagraphStyle(spacingAfter: 8),
            to: document
        )

        let metadataItems = record.exportMetadataItems
        for (index, item) in metadataItems.enumerated() {
            let isLast = index == metadataItems.count - 1
            let line = NSMutableAttributedString(
                string: "\(item.label) : ",
                attributes: [
                    .font: Fonts.metadataBold,
                    .foregroundColor: Palette.secondaryText,
                ]
            )
            line.append(
                NSAttributedString(
                    string: "\(item.value)\n",
                    attributes: [
                        .font: Fonts.metadata,
                        .foregroundColor: Palette.secondaryText,
                    ]
                )
            )
            let style = makeParagraphStyle(spacingAfter: isLast ? 14 : 3, lineSpacing: 1.5)
            line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
            document.append(line)
        }

        if includeTableOfContents, !sections.isEmpty {
            appendParagraph(
                "Sommaire",
                font: Fonts.section,
                color: Palette.primaryText,
                style: makeParagraphStyle(spacingBefore: 4, spacingAfter: 6),
                to: document
            )
            for (index, section) in sections.enumerated() {
                let isLast = index == sections.count - 1
                appendBulletLine(
                    section.title,
                    bulletColor: Palette.accent,
                    textColor: Palette.primaryText,
                    spacingAfter: isLast ? 14 : 3,
                    to: document
                )
            }
        }

        for section in sections {
            appendParagraph(
                section.title,
                font: Fonts.section,
                color: Palette.primaryText,
                style: makeParagraphStyle(spacingBefore: 12, spacingAfter: 6),
                to: document
            )

            switch section {
            case .summary:
                appendParagraph(
                    record.cleanedExecutiveSummary,
                    font: Fonts.body,
                    color: Palette.primaryText,
                    style: makeParagraphStyle(spacingAfter: 8, lineSpacing: 3),
                    to: document
                )

            case .keyPoints:
                for point in record.cleanedKeyPoints {
                    appendBulletLine(
                        point,
                        bulletColor: Palette.accent,
                        textColor: Palette.primaryText,
                        spacingAfter: 4,
                        to: document
                    )
                }

            case .decisions:
                for decision in record.cleanedDecisions {
                    appendBulletLine(
                        decision,
                        bulletColor: Palette.accent,
                        textColor: Palette.primaryText,
                        spacingAfter: 4,
                        to: document
                    )
                }

            case .actionItems:
                for item in record.cleanedActionItems {
                    appendActionItem(item, to: document)
                }

            case .transcript:
                for segment in record.cleanedSegments {
                    appendTranscriptSegment(segment, to: document)
                }
            }
        }

        return document
    }

    // MARK: - PDF Renderer

    private static func renderPDF(from attributedString: NSAttributedString) throws -> Data {
        let renderer = UIGraphicsPDFRenderer(bounds: a4PageRect)
        let textRect = a4PageRect.insetBy(dx: pdfMargin, dy: pdfMargin)
        let framesetter = CTFramesetterCreateWithAttributedString(attributedString as CFAttributedString)
        let totalLength = attributedString.length

        let data = renderer.pdfData { pdfContext in
            if totalLength == 0 {
                pdfContext.beginPage()
                return
            }

            var currentRange = CFRange(location: 0, length: 0)
            while currentRange.location < totalLength {
                pdfContext.beginPage()
                let cgContext = pdfContext.cgContext
                cgContext.saveGState()
                // CoreText draws from bottom-left origin while UIGraphicsPDFRenderer uses top-left.
                cgContext.translateBy(x: 0, y: a4PageRect.height)
                cgContext.scaleBy(x: 1, y: -1)
                cgContext.textMatrix = .identity

                let path = CGMutablePath()
                path.addRect(textRect)

                let frame = CTFramesetterCreateFrame(framesetter, currentRange, path, nil)
                CTFrameDraw(frame, cgContext)

                let visibleRange = CTFrameGetVisibleStringRange(frame)
                cgContext.restoreGState()

                if visibleRange.length <= 0 {
                    break
                }
                currentRange.location += visibleRange.length
                currentRange.length = 0
            }
        }

        guard !data.isEmpty else {
            throw IOSMeetingExporterError.pdfGenerationFailed
        }
        return data
    }

    // MARK: - Attributed String Helpers

    private static func makeParagraphStyle(
        spacingBefore: CGFloat = 0,
        spacingAfter: CGFloat = 4,
        lineSpacing: CGFloat = 2.5,
        firstLineIndent: CGFloat = 0,
        headIndent: CGFloat = 0
    ) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = spacingBefore
        style.paragraphSpacing = spacingAfter
        style.lineSpacing = lineSpacing
        style.firstLineHeadIndent = firstLineIndent
        style.headIndent = headIndent
        return style
    }

    private static func appendParagraph(
        _ text: String,
        font: UIFont,
        color: UIColor,
        style: NSParagraphStyle,
        to target: NSMutableAttributedString
    ) {
        let attr = NSAttributedString(
            string: "\(text)\n",
            attributes: [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: style,
            ]
        )
        target.append(attr)
    }

    private static func appendBulletLine(
        _ text: String,
        bulletColor: UIColor,
        textColor: UIColor,
        spacingAfter: CGFloat,
        to target: NSMutableAttributedString
    ) {
        let line = NSMutableAttributedString(
            string: "•  ",
            attributes: [
                .font: Fonts.bodyBold,
                .foregroundColor: bulletColor,
            ]
        )
        line.append(
            NSAttributedString(
                string: "\(text)\n",
                attributes: [
                    .font: Fonts.body,
                    .foregroundColor: textColor,
                ]
            )
        )
        let style = makeParagraphStyle(
            spacingAfter: spacingAfter,
            lineSpacing: 2.5,
            firstLineIndent: 8,
            headIndent: 20
        )
        line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
        target.append(line)
    }

    private static func appendActionItem(
        _ item: MeetingActionItem,
        to target: NSMutableAttributedString
    ) {
        let line = NSMutableAttributedString(
            string: "•  ",
            attributes: [
                .font: Fonts.bodyBold,
                .foregroundColor: Palette.accent,
            ]
        )
        line.append(
            NSAttributedString(
                string: item.owner,
                attributes: [
                    .font: Fonts.bodyBold,
                    .foregroundColor: Palette.primaryText,
                ]
            )
        )
        line.append(
            NSAttributedString(
                string: " : \(item.task)",
                attributes: [
                    .font: Fonts.body,
                    .foregroundColor: Palette.primaryText,
                ]
            )
        )
        if let due = item.due, !due.isEmpty {
            line.append(
                NSAttributedString(
                    string: " (échéance : \(due))",
                    attributes: [
                        .font: Fonts.metadata,
                        .foregroundColor: Palette.secondaryText,
                    ]
                )
            )
        }
        line.append(NSAttributedString(string: "\n"))

        let style = makeParagraphStyle(
            spacingAfter: 5,
            lineSpacing: 2.5,
            firstLineIndent: 8,
            headIndent: 20
        )
        line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
        target.append(line)
    }

    private static func appendTranscriptSegment(
        _ segment: MeetingSegment,
        to target: NSMutableAttributedString
    ) {
        let line = NSMutableAttributedString(
            string: segment.resolvedSpeakerLabel,
            attributes: [
                .font: Fonts.bodyBold,
                .foregroundColor: Palette.primaryText,
            ]
        )
        line.append(
            NSAttributedString(
                string: " (\(segment.formattedLongTimestamp))",
                attributes: [
                    .font: Fonts.timestamp,
                    .foregroundColor: Palette.secondaryText,
                ]
            )
        )
        line.append(
            NSAttributedString(
                string: " : \(segment.text)\n",
                attributes: [
                    .font: Fonts.body,
                    .foregroundColor: Palette.primaryText,
                ]
            )
        )
        let style = makeParagraphStyle(spacingAfter: 6, lineSpacing: 2.5)
        line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
        target.append(line)
    }
}
