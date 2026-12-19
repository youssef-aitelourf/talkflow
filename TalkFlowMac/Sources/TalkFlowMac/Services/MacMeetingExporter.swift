import AppKit
import CoreText
import Foundation
import TalkFlowCore
import UniformTypeIdentifiers

enum MeetingExportFormat: String, CaseIterable, Identifiable {
    case docx
    case pdf
    case markdown
    case plainText

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .docx:
            return "Word (.docx)"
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
        case .docx:
            return "docx"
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
        case .docx:
            return UTType(filenameExtension: "docx") ?? .data
        case .pdf:
            return .pdf
        case .markdown:
            return UTType(filenameExtension: "md") ?? .plainText
        case .plainText:
            return .plainText
        }
    }
}

enum MacMeetingExporterError: Error, LocalizedError {
    case docxEncodingFailed
    case pdfGenerationFailed

    var errorDescription: String? {
        switch self {
        case .docxEncodingFailed:
            return "Impossible de générer le document Word (.docx)."
        case .pdfGenerationFailed:
            return "Impossible de générer le document PDF (.pdf)."
        }
    }
}

enum MacMeetingExporter {
    private enum Palette {
        static var primaryText: NSColor { NSColor(srgbRed: 0.11, green: 0.12, blue: 0.15, alpha: 1.0) }
        static var secondaryText: NSColor { NSColor(srgbRed: 0.42, green: 0.45, blue: 0.50, alpha: 1.0) }
        static var accent: NSColor { NSColor(srgbRed: 0.28, green: 0.30, blue: 0.72, alpha: 1.0) }
    }

    private enum Fonts {
        static var title: NSFont { NSFont.systemFont(ofSize: 20, weight: .bold) }
        static var section: NSFont { NSFont.systemFont(ofSize: 14, weight: .bold) }
        static var body: NSFont { NSFont.systemFont(ofSize: 11, weight: .regular) }
        static var bodyBold: NSFont { NSFont.systemFont(ofSize: 11, weight: .semibold) }
        static var metadata: NSFont { NSFont.systemFont(ofSize: 10.5, weight: .regular) }
        static var metadataBold: NSFont { NSFont.systemFont(ofSize: 10.5, weight: .semibold) }
        static var timestamp: NSFont { NSFont.systemFont(ofSize: 10.5, weight: .regular) }
    }

    private static let a4PageSize = CGSize(width: 595, height: 842)
    private static let pdfMargin: CGFloat = 48

    static func export(
        record: MeetingRecord,
        format: MeetingExportFormat,
        includeTableOfContents: Bool
    ) throws -> Data {
        switch format {
        case .docx:
            let attributed = attributedString(
                for: record,
                includeTableOfContents: includeTableOfContents
            )
            return try renderDOCX(from: attributed)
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

    // MARK: - Renderers

    private static func renderDOCX(from attributedString: NSAttributedString) throws -> Data {
        let range = NSRange(location: 0, length: attributedString.length)
        do {
            return try attributedString.data(
                from: range,
                documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]
            )
        } catch {
            throw MacMeetingExporterError.docxEncodingFailed
        }
    }

    private static func renderPDF(from attributedString: NSAttributedString) throws -> Data {
        let pdfData = NSMutableData()
        var mediaBox = CGRect(origin: .zero, size: a4PageSize)
        let textRect = mediaBox.insetBy(dx: pdfMargin, dy: pdfMargin)

        guard let consumer = CGDataConsumer(data: pdfData as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil)
        else {
            throw MacMeetingExporterError.pdfGenerationFailed
        }

        let framesetter = CTFramesetterCreateWithAttributedString(attributedString as CFAttributedString)
        let totalLength = attributedString.length
        var currentRange = CFRange(location: 0, length: 0)

        if totalLength == 0 {
            context.beginPDFPage(nil)
            context.endPDFPage()
        } else {
            while currentRange.location < totalLength {
                context.beginPDFPage(nil)
                context.saveGState()
                context.textMatrix = .identity

                let path = CGMutablePath()
                path.addRect(textRect)

                let frame = CTFramesetterCreateFrame(framesetter, currentRange, path, nil)
                CTFrameDraw(frame, context)

                let visibleRange = CTFrameGetVisibleStringRange(frame)
                context.restoreGState()
                context.endPDFPage()

                if visibleRange.length <= 0 {
                    break
                }
                currentRange.location += visibleRange.length
                currentRange.length = 0
            }
        }

        context.closePDF()
        guard pdfData.length > 0 else {
            throw MacMeetingExporterError.pdfGenerationFailed
        }
        return pdfData as Data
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
        font: NSFont,
        color: NSColor,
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
        bulletColor: NSColor,
        textColor: NSColor,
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
