import Foundation
import Testing
@testable import TalkFlowCore

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }
}

private final class MeetingMockURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    static func setHandler(_ newHandler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) {
        lock.lock()
        defer { lock.unlock() }
        handler = newHandler
    }

    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        handler = nil
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let currentHandler = Self.handler
        Self.lock.unlock()
        guard let currentHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try currentHandler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite(.serialized)
struct MeetingTranscriptionTests {
    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MeetingMockURLProtocol.self]
        return URLSession(configuration: config)
    }

    private func requestBodyData(from request: URLRequest) -> Data? {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: bufferSize)
            if read > 0 {
                data.append(buffer, count: read)
            } else {
                break
            }
        }
        return data
    }

    @Test("MeetingCostEstimate handles 1h42 (6143s / 98 MB) meeting consistently")
    func costEstimateLongMeeting() {
        let originalBytes: Int64 = 98 * 1024 * 1024
        let estimateDefault = MeetingCostEstimate.estimate(
            durationSeconds: 6143,
            originalFileSizeBytes: originalBytes,
            modelID: "gemini-3.8-flash",
            costPerMinCents: nil
        )

        #expect(estimateDefault.chunkCount == 7)
        #expect(estimateDefault.estimatedAudioInputTokens == 196_576)
        #expect(estimateDefault.estimatedCompressedBytes < originalBytes)
        #expect(estimateDefault.estimatedCompressedBytes > 24_000_000)
        #expect(estimateDefault.estimatedPromptInputTokens > 7 * 650)
        #expect(estimateDefault.estimatedOutputTokens > 1_200)
        #expect(
            estimateDefault.estimatedTotalTokens ==
                estimateDefault.estimatedAudioInputTokens +
                estimateDefault.estimatedPromptInputTokens +
                estimateDefault.estimatedOutputTokens
        )
        let expectedDefaultCost = (6143.0 / 60.0) * (0.26 / 100.0) * 1.15
        #expect(abs(estimateDefault.estimatedCostUSD - expectedDefaultCost) < 0.0001)

        let estimateCatalog = MeetingCostEstimate.estimate(
            durationSeconds: 6143,
            originalFileSizeBytes: originalBytes,
            modelID: "custom-model",
            costPerMinCents: 0.50
        )
        let expectedCatalogCost = (6143.0 / 60.0) * (0.50 / 100.0) * 1.15
        #expect(abs(estimateCatalog.estimatedCostUSD - expectedCatalogCost) < 0.0001)
    }

    @Test("MeetingRecord speaker ordering, renaming, transcript and markdown formatting")
    func recordFormattingAndRenaming() {
        let segments = [
            MeetingSegment(startSeconds: 5, endSeconds: 18, speaker: "Intervenant 1", text: "Bonjour à tous."),
            MeetingSegment(startSeconds: 75, endSeconds: 92, speaker: "Sarah", text: "On valide le sprint."),
            MeetingSegment(startSeconds: 3661, endSeconds: 3670, speaker: "Intervenant 1", text: "Parfait, je m'en occupe."),
        ]
        let summary = MeetingSummary(
            title: "Point Produit Hebdo",
            executiveSummary: "Alignement sur la roadmap Q4.",
            keyPoints: ["Livraison iOS validée"],
            decisions: ["Lancement prévu mardi"],
            actionItems: [
                MeetingActionItem(owner: "Intervenant 1", task: "Publier la build", due: "Vendredi"),
                MeetingActionItem(owner: "Sarah", task: "Préparer les notes", due: nil),
            ]
        )
        let record = MeetingRecord(
            createdAt: Date(timeIntervalSince1970: 1_765_000_000),
            sourceFileName: "hebdo.m4a",
            durationSeconds: 3700,
            participants: [
                MeetingParticipant(name: "Aymen", role: "Tech Lead"),
                MeetingParticipant(name: "Sarah", role: "PM"),
            ],
            meetingContext: "Revue de sprint",
            model: "gemini-3.8-flash",
            segments: segments,
            summary: summary,
            actualUsage: MeetingTokenUsage(inputTokens: 1200, outputTokens: 300, totalTokens: 1500, estimatedCostUSD: 0.0123)
        )

        #expect(record.uniqueSpeakers == ["Intervenant 1", "Sarah"])
        #expect(segments[0].formattedTimestamp == "00:05")
        #expect(segments[2].formattedTimestamp == "01:01:01")

        let renamed = record.renamingSpeaker(from: "Intervenant 1", to: "Aymen")
        #expect(renamed.uniqueSpeakers == ["Aymen", "Sarah"])
        #expect(renamed.segments[0].speaker == "Aymen")
        #expect(renamed.segments[2].speaker == "Aymen")
        #expect(renamed.summary.actionItems[0].owner == "Aymen")
        #expect(renamed.summary.actionItems[1].owner == "Sarah")

        let transcript = renamed.formattedTranscript()
        #expect(transcript.contains("[00:00:05] Aymen: Bonjour à tous."))
        #expect(transcript.contains("[00:01:15] Sarah: On valide le sprint."))
        #expect(transcript.contains("[01:01:01] Aymen: Parfait, je m'en occupe."))

        let markdown = renamed.formattedMarkdown()
        #expect(markdown.contains("# Point Produit Hebdo"))
        #expect(markdown.contains("## Sommaire"))
        #expect(markdown.contains("- [Résumé](#résumé)"))
        #expect(markdown.contains("- [Points clés](#points-clés)"))
        #expect(markdown.contains("- [Décisions](#décisions)"))
        #expect(markdown.contains("- [Actions](#actions)"))
        #expect(markdown.contains("- [Transcription diarisée](#transcription-diarisée)"))
        #expect(markdown.contains("## Résumé"))
        #expect(markdown.contains("## Points clés"))
        #expect(markdown.contains("## Décisions"))
        #expect(markdown.contains("## Actions"))
        #expect(markdown.contains("**Aymen** : Publier la build _(échéance : Vendredi)_"))
        #expect(markdown.contains("## Transcription diarisée"))
        #expect(markdown.contains("**[00:00:05] Aymen** : Bonjour à tous."))
    }

    @Test("MeetingRecord table of contents and plain text export formatting")
    func recordTableOfContentsAndPlainTextExport() {
        let partialRecord = MeetingRecord(
            createdAt: Date(timeIntervalSince1970: 1_765_000_000),
            sourceFileName: "point-tech.m4a",
            durationSeconds: 754,
            participants: [MeetingParticipant(name: "Youssef", role: "Lead")],
            meetingContext: "Architecture export",
            model: "gemini-3.8-flash",
            segments: [
                MeetingSegment(startSeconds: 754, endSeconds: 765, speaker: "Youssef", text: "On valide l'export natif.")
            ],
            summary: MeetingSummary(
                title: "Sync Export",
                executiveSummary: "Validation de l'export Word et PDF.",
                keyPoints: ["Support DOCX natif"],
                decisions: [],
                actionItems: []
            )
        )

        #expect(partialRecord.exportSections == [.summary, .keyPoints, .transcript])

        let markdownWithTOC = partialRecord.formattedMarkdown(includeTableOfContents: true)
        #expect(markdownWithTOC.contains("## Sommaire"))
        #expect(markdownWithTOC.contains("- [Résumé](#résumé)"))
        #expect(markdownWithTOC.contains("- [Points clés](#points-clés)"))
        #expect(markdownWithTOC.contains("- [Transcription diarisée](#transcription-diarisée)"))
        #expect(!markdownWithTOC.contains("Décisions"))
        #expect(!markdownWithTOC.contains("#décisions"))
        #expect(!markdownWithTOC.contains("Actions"))
        #expect(!markdownWithTOC.contains("#actions"))

        let markdownWithoutTOC = partialRecord.formattedMarkdown(includeTableOfContents: false)
        #expect(!markdownWithoutTOC.contains("## Sommaire"))
        #expect(!markdownWithoutTOC.contains("#résumé"))
        #expect(markdownWithoutTOC.contains("## Résumé"))

        let plainDefault = partialRecord.formattedPlainText()
        #expect(!plainDefault.contains("Sommaire"))
        #expect(plainDefault.contains("Sync Export"))
        #expect(plainDefault.contains("Youssef (00:12:34) : On valide l'export natif."))
        #expect(!plainDefault.contains("[00:12:34]"))

        let plainWithTOC = partialRecord.formattedPlainText(includeTableOfContents: true)
        #expect(plainWithTOC.contains("Sommaire"))
        #expect(plainWithTOC.contains("Résumé\nPoints clés\nTranscription diarisée"))

        for plainText in [plainDefault, plainWithTOC] {
            #expect(!plainText.contains("#"))
            #expect(!plainText.contains("**"))
            #expect(!plainText.contains("- "))
            #expect(!plainText.contains("* "))
            #expect(!plainText.contains("|"))
            #expect(!plainText.contains("`"))
        }
    }

    @Test("MeetingRecordStore persists, upserts and deletes records on disk")
    func recordStorePersistence() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetingRecordStoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storeURL = tempDir.appendingPathComponent("meetings.json")
        let store = MeetingRecordStore(fileURL: storeURL)
        #expect(store.load().isEmpty)

        let first = MeetingRecord(
            createdAt: Date(timeIntervalSince1970: 1_000),
            sourceFileName: "m1.m4a",
            durationSeconds: 120,
            model: "gemini-3.8-flash",
            segments: [MeetingSegment(startSeconds: 0, endSeconds: 5, speaker: "Alice", text: "Salut")],
            summary: MeetingSummary(title: "Réunion 1", executiveSummary: "Résumé 1")
        )
        let second = MeetingRecord(
            createdAt: Date(timeIntervalSince1970: 2_000),
            sourceFileName: "m2.m4a",
            durationSeconds: 240,
            model: "gemini-3.8-flash",
            segments: [MeetingSegment(startSeconds: 0, endSeconds: 5, speaker: "Bob", text: "Hello")],
            summary: MeetingSummary(title: "Réunion 2", executiveSummary: "Résumé 2")
        )

        store.upsert(first)
        let afterSecond = store.upsert(second)
        #expect(afterSecond.count == 2)
        #expect(afterSecond[0].id == second.id)
        #expect(afterSecond[1].id == first.id)

        let renamedFirst = first.renamingSpeaker(from: "Alice", to: "Alicia")
        let afterRename = store.upsert(renamedFirst)
        #expect(afterRename.first(where: { $0.id == first.id })?.segments[0].speaker == "Alicia")

        let reloaded = MeetingRecordStore(fileURL: storeURL).load()
        #expect(reloaded.count == 2)
        #expect(reloaded.first(where: { $0.id == first.id })?.segments[0].speaker == "Alicia")

        let afterDelete = store.delete(id: second.id)
        #expect(afterDelete.count == 1)
        #expect(afterDelete[0].id == first.id)
    }

    @Test("MeetingTranscriptionService orchestrates multi-chunk server flow, previous_context and token aggregation")
    func multiChunkServerOrchestration() async throws {
        defer { MeetingMockURLProtocol.reset() }

        let chunkBodies = LockedBox<[String]>([])
        let summarizeBody = LockedBox<[String: Any]?>(nil)

        MeetingMockURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok_meeting")

            if path == "/v1/meetings/transcribe-chunk" {
                let body = try #require(requestBodyData(from: request))
                let text = String(decoding: body, as: UTF8.self)
                let callIndex = chunkBodies.withLock { bodies -> Int in
                    bodies.append(text)
                    return bodies.count
                }
                #expect(text.contains("name=\"participants\""))
                #expect(text.contains("Aymen"))
                #expect(text.contains("name=\"meeting_context\""))
                #expect(text.contains("Architecture VPS"))

                let responseJSON: String
                if callIndex == 1 {
                    #expect(text.contains("name=\"chunk_index\"\r\n\r\n0\r\n"))
                    #expect(text.contains("name=\"offset_seconds\"\r\n\r\n0.00\r\n"))
                    responseJSON = """
                    {
                      "segments": [
                        {"start_seconds": 1.0, "end_seconds": 8.0, "speaker": "Aymen", "text": "On démarre — sans souci."}
                      ],
                      "provider": "gemini",
                      "model": "gemini-3.8-flash",
                      "usage": {"input_tokens": 1000, "output_tokens": 200, "total_tokens": 1200, "estimated_cost_usd": 0.002}
                    }
                    """
                } else {
                    #expect(text.contains("name=\"chunk_index\"\r\n\r\n1\r\n"))
                    #expect(text.contains("name=\"offset_seconds\"\r\n\r\n900.00\r\n"))
                    #expect(text.contains("name=\"previous_context\""))
                    #expect(text.contains("Aymen"))
                    #expect(text.contains("On démarre, sans souci."))
                    responseJSON = """
                    {
                      "segments": [
                        {"start_seconds": 902.0, "end_seconds": 910.0, "speaker": "Yanis", "text": "C'est déployé."}
                      ],
                      "provider": "gemini",
                      "model": "gemini-3.8-flash",
                      "usage": {"input_tokens": 1100, "output_tokens": 250, "total_tokens": 1350, "estimated_cost_usd": 0.003}
                    }
                    """
                }
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data(responseJSON.utf8))
            }

            if path == "/v1/meetings/reconcile-speakers" {
                let responseJSON = """
                {
                  "speaker_map": [],
                  "segment_overrides": [],
                  "notes": "",
                  "provider": "gemini",
                  "model": "gemini-3.8-flash",
                  "usage": {"input_tokens": 0, "output_tokens": 0, "total_tokens": 0, "estimated_cost_usd": 0}
                }
                """
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data(responseJSON.utf8))
            }

            if path == "/v1/meetings/summarize" {
                let body = try #require(requestBodyData(from: request))
                let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                summarizeBody.withLock { $0 = json }
                let responseJSON = """
                {
                  "title": "Sync Architecture",
                  "executive_summary": "Déploiement validé — tout est en ligne.",
                  "key_points": ["Backend prêt"],
                  "decisions": ["Mise en prod immédiate"],
                  "action_items": [{"owner": "Yanis", "task": "Vérifier les logs", "due": "Demain"}],
                  "provider": "gemini",
                  "model": "gemini-3.8-flash",
                  "usage": {"input_tokens": 500, "output_tokens": 150, "total_tokens": 650, "estimated_cost_usd": 0.001}
                }
                """
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data(responseJSON.utf8))
            }

            throw URLError(.badURL)
        }

        let service = MeetingTranscriptionService(session: makeSession())
        let chunks = [
            MeetingAudioChunk(data: Data([0x01, 0x02]), audioFormat: "m4a", offsetSeconds: 0, durationSeconds: 900, chunkIndex: 0, totalChunks: 2),
            MeetingAudioChunk(data: Data([0x03, 0x04]), audioFormat: "m4a", offsetSeconds: 900, durationSeconds: 300, chunkIndex: 1, totalChunks: 2),
        ]
        let req = MeetingTranscriptionRequest(
            sourceFileName: "sync.m4a",
            totalDurationSeconds: 1200,
            chunks: chunks,
            participants: [MeetingParticipant(name: "Aymen", role: "Lead"), MeetingParticipant(name: "Yanis")],
            meetingContext: "Architecture VPS",
            provider: .talkflowServer,
            model: "gemini-3.8-flash",
            apiKeyOrToken: "tok_meeting",
            serverBaseURL: "https://talk.test.example.com"
        )

        let progressEvents = LockedBox<[MeetingTranscriptionProgress]>([])
        let record = try await service.transcribeAndSummarize(req) { event in
            progressEvents.withLock { $0.append(event) }
        }

        #expect(progressEvents.withLock { $0 } == [
            .transcribingChunk(current: 1, total: 2),
            .transcribingChunk(current: 2, total: 2),
            .reconcilingSpeakers,
            .summarizing,
            .completed,
        ])
        #expect(record.segments.count == 2)
        #expect(record.segments[0].text == "On démarre, sans souci.")
        #expect(record.segments[1].startSeconds == 902.0)
        #expect(record.summary.title == "Sync Architecture")
        #expect(!record.summary.executiveSummary.contains("—"))
        #expect(record.summary.actionItems.count == 1)
        #expect(record.actualUsage?.inputTokens == 2600)
        #expect(record.actualUsage?.outputTokens == 600)
        #expect(record.actualUsage?.totalTokens == 3200)
        #expect(abs((record.actualUsage?.estimatedCostUSD ?? 0) - 0.006) < 0.0001)

        let capturedSummarize = summarizeBody.withLock { $0 }
        let transcriptSent = capturedSummarize?["transcript"] as? String ?? ""
        #expect(transcriptSent.contains("[00:00:01] Aymen: On démarre, sans souci."))
        #expect(transcriptSent.contains("[00:15:02] Yanis: C'est déployé."))
    }

    @Test("MeetingTranscriptionService direct Google AI Studio mode adds chunk offsetSeconds to timestamps")
    func directGoogleAIStudioOffsets() async throws {
        defer { MeetingMockURLProtocol.reset() }

        let callCount = LockedBox<Int>(0)

        MeetingMockURLProtocol.setHandler { request in
            let current = callCount.withLock { count -> Int in
                count += 1
                return count
            }
            let json: String
            switch current {
            case 1:
                json = """
                {
                  "candidates": [{"content": {"parts": [{"text": "{\\"segments\\":[{\\"start_seconds\\":2.5,\\"end_seconds\\":9.0,\\"speaker\\":\\"Intervenant 1\\",\\"text\\":\\"Premier point.\\"}]}"}]}}],
                  "usageMetadata": {"promptTokenCount": 400, "candidatesTokenCount": 50, "totalTokenCount": 450}
                }
                """
            case 2:
                json = """
                {
                  "candidates": [{"content": {"parts": [{"text": "{\\"segments\\":[{\\"start_seconds\\":5.0,\\"end_seconds\\":12.0,\\"speaker\\":\\"Intervenant 1\\",\\"text\\":\\"Deuxième point.\\"}]}"}]}}],
                  "usageMetadata": {"promptTokenCount": 450, "candidatesTokenCount": 60, "totalTokenCount": 510}
                }
                """
            case 3:
                json = """
                {
                  "candidates": [{"content": {"parts": [{"text": "{\\"speaker_map\\":[],\\"segment_overrides\\":[],\\"notes\\":\\"\\"}"}]}}],
                  "usageMetadata": {"promptTokenCount": 0, "candidatesTokenCount": 0, "totalTokenCount": 0}
                }
                """
            default:
                json = """
                {
                  "candidates": [{"content": {"parts": [{"text": "{\\"title\\":\\"Réunion Directe\\",\\"executive_summary\\":\\"Tout est clair.\\",\\"key_points\\":[\\"Point 1\\"],\\"decisions\\":[],\\"action_items\\":[]}"}]}}],
                  "usageMetadata": {"promptTokenCount": 200, "candidatesTokenCount": 80, "totalTokenCount": 280}
                }
                """
            }
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(json.utf8))
        }

        let service = MeetingTranscriptionService(session: makeSession())
        let chunks = [
            MeetingAudioChunk(data: Data([0x01]), audioFormat: "m4a", offsetSeconds: 0, durationSeconds: 900, chunkIndex: 0, totalChunks: 2),
            MeetingAudioChunk(data: Data([0x02]), audioFormat: "m4a", offsetSeconds: 900, durationSeconds: 120, chunkIndex: 1, totalChunks: 2),
        ]
        let req = MeetingTranscriptionRequest(
            sourceFileName: "direct.m4a",
            totalDurationSeconds: 1020,
            chunks: chunks,
            provider: .googleAIStudio,
            model: "gemini-3.8-flash",
            apiKeyOrToken: "AIza-test"
        )

        let record = try await service.transcribeAndSummarize(req)
        #expect(record.segments.count == 2)
        #expect(record.segments[0].startSeconds == 2.5)
        #expect(record.segments[1].startSeconds == 905.0)
        #expect(record.segments[1].endSeconds == 912.0)
        #expect(record.summary.title == "Réunion Directe")
        #expect(record.actualUsage?.totalTokens == 1240)
    }

    @Test("MeetingSpeakerReconciliation.applying applies speakerMap then segmentOverrides while preserving text and timestamps")
    func reconciliationApplyingToSegments() {
        let original = [
            MeetingSegment(startSeconds: 1.5, endSeconds: 6.0, speaker: " Intervenant 1 ", text: "Bonjour tout le monde."),
            MeetingSegment(startSeconds: 7.0, endSeconds: 12.5, speaker: "intervenant 2", text: "Salut, je viens de Kabylie."),
            MeetingSegment(startSeconds: 13.0, endSeconds: 20.0, speaker: "intervenant 1", text: "C'est noté pour le sprint."),
        ]

        let reconciliation = MeetingSpeakerReconciliation(
            speakerMap: [
                MeetingSpeakerMapping(fromLabel: "Intervenant 1", toSpeaker: "Aymen"),
                MeetingSpeakerMapping(fromLabel: "Intervenant 2", toSpeaker: "Yanis"),
                MeetingSpeakerMapping(fromLabel: "Intervenant 3", toSpeaker: "   "),
            ],
            segmentOverrides: [
                MeetingSpeakerOverride(index: 2, speaker: "Sarah"),
                MeetingSpeakerOverride(index: -1, speaker: "Fantôme"),
                MeetingSpeakerOverride(index: 99, speaker: "Hors bornes"),
                MeetingSpeakerOverride(index: 0, speaker: "   "),
            ],
            notes: "Intervenant 1 associé à Aymen ; segment 2 réattribué à Sarah."
        )

        let updated = reconciliation.applying(to: original)
        #expect(updated.count == 3)
        #expect(updated[0].speaker == "Aymen")
        #expect(updated[1].speaker == "Yanis")
        #expect(updated[2].speaker == "Sarah")

        for idx in 0..<original.count {
            #expect(updated[idx].id == original[idx].id)
            #expect(updated[idx].startSeconds == original[idx].startSeconds)
            #expect(updated[idx].endSeconds == original[idx].endSeconds)
            #expect(updated[idx].text == original[idx].text)
        }
    }

    @Test("MeetingRecord decoding remains backward-compatible without reconciliationNotes")
    func meetingRecordBackwardCompatibleDecoding() throws {
        let legacyRecord = MeetingRecord(
            createdAt: Date(timeIntervalSince1970: 1_765_000_000),
            sourceFileName: "legacy.m4a",
            durationSeconds: 60,
            model: "gemini-3.8-flash",
            segments: [MeetingSegment(startSeconds: 0, endSeconds: 5, speaker: "Alice", text: "Test")],
            summary: MeetingSummary(title: "Legacy", executiveSummary: "OK")
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(legacyRecord)

        var dict = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        dict.removeValue(forKey: "reconciliationNotes")
        let legacyData = try JSONSerialization.data(withJSONObject: dict)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(MeetingRecord.self, from: legacyData)
        #expect(decoded.reconciliationNotes == nil)
        #expect(decoded.updatedAt == nil)
        #expect(decoded.revision == 1)
        #expect(decoded.summary.title == "Legacy")

        let renamed = decoded.renamingSpeaker(from: "Alice", to: "Alicia")
        #expect(renamed.updatedAt != nil)
    }

    @Test("MeetingTranscriptionService orchestrates transcribe-chunk -> reconcile-speakers -> summarize and aggregates usage")
    func fullServerReconcileFlowAndUsageAggregation() async throws {
        defer { MeetingMockURLProtocol.reset() }

        let reconcileBody = LockedBox<[String: Any]?>(nil)
        let summarizeBody = LockedBox<[String: Any]?>(nil)

        MeetingMockURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""

            if path == "/v1/meetings/transcribe-chunk" {
                let responseJSON = """
                {
                  "segments": [
                    {"start_seconds": 1.0, "end_seconds": 8.0, "speaker": "Intervenant 1", "text": "Bonjour Yanis."},
                    {"start_seconds": 9.0, "end_seconds": 15.0, "speaker": "Intervenant 2", "text": "Salut, je suis en route."}
                  ],
                  "provider": "gemini",
                  "model": "gemini-3.8-flash",
                  "usage": {"input_tokens": 1000, "output_tokens": 200, "total_tokens": 1200, "estimated_cost_usd": 0.002}
                }
                """
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data(responseJSON.utf8))
            }

            if path == "/v1/meetings/reconcile-speakers" {
                let body = try #require(requestBodyData(from: request))
                let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                reconcileBody.withLock { $0 = json }

                let responseJSON = """
                {
                  "speaker_map": [{"from_label": "Intervenant 1", "to_speaker": "Aymen"}],
                  "segment_overrides": [{"index": 1, "speaker": "Yanis"}],
                  "notes": "Intervenant 1 identifié comme Aymen — segment 2 attribué à Yanis.",
                  "provider": "gemini",
                  "model": "gemini-3.8-flash",
                  "usage": {"input_tokens": 300, "output_tokens": 50, "total_tokens": 350, "estimated_cost_usd": 0.0005}
                }
                """
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data(responseJSON.utf8))
            }

            if path == "/v1/meetings/summarize" {
                let body = try #require(requestBodyData(from: request))
                let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                summarizeBody.withLock { $0 = json }

                let responseJSON = """
                {
                  "title": "Point Équipe",
                  "executive_summary": "Aymen et Yanis ont démarré le point.",
                  "key_points": ["Alignement initial"],
                  "decisions": [],
                  "action_items": [{"owner": "Yanis", "task": "Envoyer le compte rendu", "due": null}],
                  "provider": "gemini",
                  "model": "gemini-3.8-flash",
                  "usage": {"input_tokens": 500, "output_tokens": 150, "total_tokens": 650, "estimated_cost_usd": 0.001}
                }
                """
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data(responseJSON.utf8))
            }

            throw URLError(.badURL)
        }

        let service = MeetingTranscriptionService(session: makeSession())
        let req = MeetingTranscriptionRequest(
            sourceFileName: "team.m4a",
            totalDurationSeconds: 300,
            chunks: [MeetingAudioChunk(data: Data([0x01, 0x02]), audioFormat: "m4a", offsetSeconds: 0, durationSeconds: 300, chunkIndex: 0, totalChunks: 1)],
            participants: [
                MeetingParticipant(name: "Aymen", role: "Lead"),
                MeetingParticipant(name: "Yanis", role: "arrive plus tard"),
            ],
            meetingContext: "Sync hebdo",
            provider: .talkflowServer,
            model: "gemini-3.8-flash",
            apiKeyOrToken: "tok_reconcile",
            serverBaseURL: "https://talk.test.example.com"
        )

        let progressEvents = LockedBox<[MeetingTranscriptionProgress]>([])
        let record = try await service.transcribeAndSummarize(req) { event in
            progressEvents.withLock { $0.append(event) }
        }

        #expect(progressEvents.withLock { $0 } == [
            .transcribingChunk(current: 1, total: 1),
            .reconcilingSpeakers,
            .summarizing,
            .completed,
        ])

        #expect(record.segments.map(\.speaker) == ["Aymen", "Yanis"])
        #expect(record.segments[0].text == "Bonjour Yanis.")
        #expect(record.segments[1].text == "Salut, je suis en route.")
        #expect(record.reconciliationNotes == "Intervenant 1 identifié comme Aymen, segment 2 attribué à Yanis.")
        #expect(record.actualUsage?.inputTokens == 1800)
        #expect(record.actualUsage?.outputTokens == 400)
        #expect(record.actualUsage?.totalTokens == 2200)
        #expect(abs((record.actualUsage?.estimatedCostUSD ?? 0) - 0.0035) < 0.0001)

        let capturedReconcile = reconcileBody.withLock { $0 }
        let sentSegments = capturedReconcile?["segments"] as? [[String: Any]]
        #expect(sentSegments?.count == 2)
        #expect(sentSegments?[0]["index"] as? Int == 0)
        #expect(sentSegments?[1]["index"] as? Int == 1)
        #expect(capturedReconcile?["meeting_context"] as? String == "Sync hebdo")

        let capturedSummarize = summarizeBody.withLock { $0 }
        let transcriptSent = capturedSummarize?["transcript"] as? String ?? ""
        #expect(transcriptSent.contains("[00:00:01] Aymen: Bonjour Yanis."))
        #expect(transcriptSent.contains("[00:00:09] Yanis: Salut, je suis en route."))
        #expect(!transcriptSent.contains("Intervenant 1"))
        #expect(!transcriptSent.contains("Intervenant 2"))
    }

    @Test("MeetingTranscriptionService degrades gracefully when reconcile-speakers returns 404 or 500")
    func reconcileGracefulDegradationOnServerError() async throws {
        for statusCode in [404, 500] {
            defer { MeetingMockURLProtocol.reset() }

            MeetingMockURLProtocol.setHandler { request in
                let path = request.url?.path ?? ""

                if path == "/v1/meetings/transcribe-chunk" {
                    let responseJSON = """
                    {
                      "segments": [
                        {"start_seconds": 2.0, "end_seconds": 6.0, "speaker": "Intervenant 1", "text": "On continue malgré tout."}
                      ],
                      "usage": {"input_tokens": 500, "output_tokens": 100, "total_tokens": 600, "estimated_cost_usd": 0.001}
                    }
                    """
                    let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    return (resp, Data(responseJSON.utf8))
                }

                if path == "/v1/meetings/reconcile-speakers" {
                    let resp = HTTPURLResponse(url: request.url!, statusCode: statusCode, httpVersion: nil, headerFields: nil)!
                    return (resp, Data(#"{"detail":"Error"}"#.utf8))
                }

                if path == "/v1/meetings/summarize" {
                    let responseJSON = """
                    {
                      "title": "Réunion Résiliente",
                      "executive_summary": "La transcription a abouti.",
                      "key_points": [],
                      "decisions": [],
                      "action_items": [],
                      "usage": {"input_tokens": 200, "output_tokens": 80, "total_tokens": 280, "estimated_cost_usd": 0.0004}
                    }
                    """
                    let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    return (resp, Data(responseJSON.utf8))
                }

                throw URLError(.badURL)
            }

            let service = MeetingTranscriptionService(session: makeSession())
            let req = MeetingTranscriptionRequest(
                sourceFileName: "resilient.m4a",
                totalDurationSeconds: 60,
                chunks: [MeetingAudioChunk(data: Data([0x01]), audioFormat: "m4a", offsetSeconds: 0, durationSeconds: 60, chunkIndex: 0, totalChunks: 1)],
                provider: .talkflowServer,
                model: "gemini-3.8-flash",
                apiKeyOrToken: "tok_resilient",
                serverBaseURL: "https://talk.test.example.com"
            )

            let progressEvents = LockedBox<[MeetingTranscriptionProgress]>([])
            let record = try await service.transcribeAndSummarize(req) { event in
                progressEvents.withLock { $0.append(event) }
            }

            #expect(progressEvents.withLock { $0 } == [
                .transcribingChunk(current: 1, total: 1),
                .reconcilingSpeakers,
                .summarizing,
                .completed,
            ])
            #expect(record.segments.count == 1)
            #expect(record.segments[0].speaker == "Intervenant 1")
            #expect(record.reconciliationNotes == nil)
            #expect(record.summary.title == "Réunion Résiliente")
            #expect(record.actualUsage?.totalTokens == 880)
        }
    }

    @Test("MeetingTranscriptionService.reconcileAndResummarize updates existing record without re-sending audio")
    func reconcileAndResummarizeExistingRecord() async throws {
        defer { MeetingMockURLProtocol.reset() }

        let calledPaths = LockedBox<[String]>([])

        MeetingMockURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            calledPaths.withLock { $0.append(path) }

            if path == "/v1/meetings/reconcile-speakers" {
                let responseJSON = """
                {
                  "speaker_map": [{"from_label": "Intervenant 1", "to_speaker": "Karim"}],
                  "segment_overrides": [{"index": 1, "speaker": "Nadia"}],
                  "notes": "Karim et Nadia identifiés grâce aux indices.",
                  "usage": {"input_tokens": 150, "output_tokens": 40, "total_tokens": 190, "estimated_cost_usd": 0.0003}
                }
                """
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data(responseJSON.utf8))
            }

            if path == "/v1/meetings/summarize" {
                let responseJSON = """
                {
                  "title": "Point Mis à Jour",
                  "executive_summary": "Karim et Nadia valident le planning.",
                  "key_points": ["Planning validé"],
                  "decisions": [],
                  "action_items": [{"owner": "Karim", "task": "Partager la feuille de route", "due": "Lundi"}],
                  "usage": {"input_tokens": 250, "output_tokens": 90, "total_tokens": 340, "estimated_cost_usd": 0.0005}
                }
                """
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data(responseJSON.utf8))
            }

            throw URLError(.badURL)
        }

        let existing = MeetingRecord(
            sourceFileName: "existing.m4a",
            durationSeconds: 180,
            participants: [MeetingParticipant(name: "Karim")],
            meetingContext: "Ancien contexte",
            model: "gemini-3.8-flash",
            segments: [
                MeetingSegment(startSeconds: 0, endSeconds: 5, speaker: "Intervenant 1", text: "Je viens de Kabylie."),
                MeetingSegment(startSeconds: 6, endSeconds: 10, speaker: "Intervenant 2", text: "Moi c'est Nadia."),
            ],
            summary: MeetingSummary(
                title: "Ancien Titre",
                executiveSummary: "Ancien résumé.",
                actionItems: [MeetingActionItem(owner: "Intervenant 1", task: "Partager la feuille de route")]
            ),
            actualUsage: MeetingTokenUsage(inputTokens: 1000, outputTokens: 200, totalTokens: 1200, estimatedCostUSD: 0.002)
        )

        let service = MeetingTranscriptionService(session: makeSession())
        let updatedParticipants = [
            MeetingParticipant(name: "Karim", role: "de Kabylie"),
            MeetingParticipant(name: "Nadia", role: "arrive à 00:06"),
        ]

        // 1. With regenerateSummary = false: only reconcile-speakers is called, action items mapped via speakerMap
        let reconcileOnly = try await service.reconcileAndResummarize(
            record: existing,
            participants: updatedParticipants,
            meetingContext: "Nouveau contexte",
            provider: .talkflowServer,
            model: "gemini-3.8-flash",
            apiKeyOrToken: "tok_existing",
            serverBaseURL: "https://talk.test.example.com",
            regenerateSummary: false
        )
        #expect(calledPaths.withLock { $0 } == ["/v1/meetings/reconcile-speakers"])
        #expect(reconcileOnly.segments.map(\.speaker) == ["Karim", "Nadia"])
        #expect(reconcileOnly.summary.title == "Ancien Titre")
        #expect(reconcileOnly.summary.actionItems[0].owner == "Karim")
        #expect(reconcileOnly.reconciliationNotes == "Karim et Nadia identifiés grâce aux indices.")
        #expect(reconcileOnly.actualUsage?.totalTokens == 1390)

        calledPaths.withLock { $0.removeAll() }

        // 2. With regenerateSummary = true: reconcile-speakers + summarize are called, no chunk transcription
        let fullRefresh = try await service.reconcileAndResummarize(
            record: existing,
            participants: updatedParticipants,
            meetingContext: "Nouveau contexte",
            provider: .talkflowServer,
            model: "gemini-3.8-flash",
            apiKeyOrToken: "tok_existing",
            serverBaseURL: "https://talk.test.example.com",
            regenerateSummary: true
        )
        #expect(calledPaths.withLock { $0 } == ["/v1/meetings/reconcile-speakers", "/v1/meetings/summarize"])
        #expect(fullRefresh.segments.map(\.speaker) == ["Karim", "Nadia"])
        #expect(fullRefresh.summary.title == "Point Mis à Jour")
        #expect(fullRefresh.participants == updatedParticipants)
        #expect(fullRefresh.meetingContext == "Nouveau contexte")
        #expect(fullRefresh.actualUsage?.totalTokens == 1730)
    }

    @Test("MeetingRecordStore.merge merges local and remote records by updatedAt ?? createdAt")
    func recordStoreMergeLogic() {
        let localOnlyID = UUID()
        let remoteOnlyID = UUID()
        let localNewerID = UUID()
        let remoteNewerID = UUID()
        let equalTimestampID = UUID()

        let localOnly = MeetingRecord(
            id: localOnlyID,
            createdAt: Date(timeIntervalSince1970: 1_000),
            sourceFileName: "Campus Cyber.m4a",
            durationSeconds: 300,
            model: "gemini-3.8-flash",
            segments: [MeetingSegment(startSeconds: 0, endSeconds: 5, speaker: "Youssef", text: "Local only")],
            summary: MeetingSummary(title: "Campus Cyber", executiveSummary: "Local")
        )

        let remoteOnly = MeetingRecord(
            id: remoteOnlyID,
            createdAt: Date(timeIntervalSince1970: 4_000),
            updatedAt: Date(timeIntervalSince1970: 4_100),
            sourceFileName: "iphone-sync.m4a",
            durationSeconds: 180,
            model: "gemini-3.8-flash",
            segments: [MeetingSegment(startSeconds: 0, endSeconds: 4, speaker: "Sarah", text: "From iPhone")],
            summary: MeetingSummary(title: "Sync iPhone", executiveSummary: "Remote")
        )

        let localNewer = MeetingRecord(
            id: localNewerID,
            createdAt: Date(timeIntervalSince1970: 2_000),
            updatedAt: Date(timeIntervalSince1970: 2_500),
            sourceFileName: "renamed-local.m4a",
            durationSeconds: 240,
            model: "gemini-3.8-flash",
            segments: [MeetingSegment(startSeconds: 0, endSeconds: 4, speaker: "Aymen", text: "Local edited")],
            summary: MeetingSummary(title: "Local Newer", executiveSummary: "Edited locally")
        )
        let remoteOlder = MeetingRecord(
            id: remoteNewerID == localNewerID ? UUID() : localNewerID,
            createdAt: Date(timeIntervalSince1970: 2_000),
            updatedAt: Date(timeIntervalSince1970: 2_100),
            sourceFileName: "renamed-local.m4a",
            durationSeconds: 240,
            model: "gemini-3.8-flash",
            segments: [MeetingSegment(startSeconds: 0, endSeconds: 4, speaker: "Intervenant 1", text: "Old")],
            summary: MeetingSummary(title: "Remote Older", executiveSummary: "Stale")
        )

        let localOlder = MeetingRecord(
            id: remoteNewerID,
            createdAt: Date(timeIntervalSince1970: 3_000),
            updatedAt: nil,
            sourceFileName: "shared.m4a",
            durationSeconds: 120,
            model: "gemini-3.8-flash",
            segments: [MeetingSegment(startSeconds: 0, endSeconds: 4, speaker: "Intervenant 1", text: "Old local")],
            summary: MeetingSummary(title: "Local Older", executiveSummary: "Stale")
        )
        let remoteNewer = MeetingRecord(
            id: remoteNewerID,
            createdAt: Date(timeIntervalSince1970: 3_000),
            updatedAt: Date(timeIntervalSince1970: 3_200),
            sourceFileName: "shared.m4a",
            durationSeconds: 120,
            model: "gemini-3.8-flash",
            segments: [MeetingSegment(startSeconds: 0, endSeconds: 4, speaker: "Yanis", text: "Reconciled remotely")],
            summary: MeetingSummary(title: "Remote Newer", executiveSummary: "Fresh")
        )

        let equalLocal = MeetingRecord(
            id: equalTimestampID,
            createdAt: Date(timeIntervalSince1970: 1_500),
            sourceFileName: "equal.m4a",
            durationSeconds: 60,
            model: "gemini-3.8-flash",
            segments: [],
            summary: MeetingSummary(title: "Equal Local", executiveSummary: "Same")
        )
        let equalRemote = MeetingRecord(
            id: equalTimestampID,
            createdAt: Date(timeIntervalSince1970: 1_500),
            sourceFileName: "equal.m4a",
            durationSeconds: 60,
            model: "gemini-3.8-flash",
            segments: [],
            summary: MeetingSummary(title: "Equal Remote", executiveSummary: "Same")
        )

        let result = MeetingRecordStore.merge(
            local: [localOnly, localNewer, localOlder, equalLocal],
            remote: [remoteOnly, remoteOlder, remoteNewer, equalRemote]
        )

        #expect(result.merged.map(\.id) == [
            remoteOnlyID,
            remoteNewerID,
            localNewerID,
            equalTimestampID,
            localOnlyID,
        ])
        #expect(result.merged.first(where: { $0.id == localNewerID })?.summary.title == "Local Newer")
        #expect(result.merged.first(where: { $0.id == remoteNewerID })?.summary.title == "Remote Newer")
        #expect(result.merged.first(where: { $0.id == equalTimestampID })?.summary.title == "Equal Remote")
        #expect(result.toUpload.map(\.id) == [localNewerID, localOnlyID])
    }

    @Test("TalkFlowServerClient lists, upserts, and deletes meetings")
    func serverClientMeetingsCRUD() async throws {
        defer { MeetingMockURLProtocol.reset() }

        let meetingID = UUID(uuidString: "11111111-2222-4333-8444-555555556666")!
        let missingID = UUID(uuidString: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee")!
        let putBodyBox = LockedBox<[String: Any]?>(nil)
        let deleteStatusCodes = LockedBox<[Int]>([204, 404])

        MeetingMockURLProtocol.setHandler { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok_cloud")
            let path = request.url?.path ?? ""

            if request.httpMethod == "GET" && path == "/v1/meetings" {
                let query = request.url?.query ?? ""
                #expect(query.contains("limit=25"))
                #expect(query.contains("offset=5"))
                let json = """
                {
                  "items": [
                    {
                      "id": "\(meetingID.uuidString.lowercased())",
                      "created_at": "2026-12-16T10:00:00.000000Z",
                      "updated_at": "2026-12-16T10:30:00.500000Z",
                      "source_file_name": "Campus Cyber.m4a",
                      "duration_seconds": 612.5,
                      "participants": [{"name": "Youssef", "role": "Lead"}],
                      "meeting_context": "Sécurité",
                      "model": "gemini-3.8-flash",
                      "segments": [{"start_seconds": 1.5, "end_seconds": 9.0, "speaker": "Youssef", "text": "Bonjour."}],
                      "summary": {
                        "title": "Point Cyber",
                        "executive_summary": "Revue architecture.",
                        "key_points": ["Audit ok"],
                        "decisions": ["Valider le plan"],
                        "action_items": [{"owner": "Youssef", "task": "Déployer", "due": "Demain"}]
                      },
                      "actual_usage": {"input_tokens": 500, "output_tokens": 120, "total_tokens": 620, "estimated_cost_usd": 0.0012},
                      "reconciliation_notes": "Intervenant 1 associé à Youssef."
                    }
                  ],
                  "total": 1
                }
                """
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data(json.utf8))
            }

            if request.httpMethod == "PUT" && path == "/v1/meetings/\(meetingID.uuidString.lowercased())" {
                let body = try #require(requestBodyData(from: request))
                let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                putBodyBox.withLock { $0 = json }

                let responseJSON = """
                {
                  "id": "\(meetingID.uuidString.lowercased())",
                  "created_at": "2026-12-16T10:00:00Z",
                  "updated_at": "2026-12-16T11:00:00Z",
                  "source_file_name": "Campus Cyber.m4a",
                  "duration_seconds": 612.5,
                  "participants": [{"name": "Youssef", "role": "Lead"}],
                  "meeting_context": "Sécurité",
                  "model": "gemini-3.8-flash",
                  "segments": [{"start_seconds": 1.5, "end_seconds": 9.0, "speaker": "Youssef", "text": "Bonjour."}],
                  "summary": {
                    "title": "Point Cyber",
                    "executive_summary": "Revue architecture.",
                    "key_points": ["Audit ok"],
                    "decisions": ["Valider le plan"],
                    "action_items": [{"owner": "Youssef", "task": "Déployer", "due": "Demain"}]
                  },
                  "actual_usage": {"input_tokens": 500, "output_tokens": 120, "total_tokens": 620, "estimated_cost_usd": 0.0012},
                  "reconciliation_notes": "Intervenant 1 associé à Youssef."
                }
                """
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data(responseJSON.utf8))
            }

            if request.httpMethod == "DELETE" && path.hasPrefix("/v1/meetings/") {
                let code = deleteStatusCodes.withLock { codes in
                    codes.isEmpty ? 500 : codes.removeFirst()
                }
                let resp = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!
                return (resp, Data())
            }

            throw URLError(.badURL)
        }

        let client = TalkFlowServerClient(session: makeSession())
        let baseURL = "https://talk.test.example.com"

        let deletedID = UUID(uuidString: "22222222-3333-4444-8555-666666667777")!
        let listedPage = try await client.listMeetings(baseURL: baseURL, token: "tok_cloud", limit: 25, offset: 5)
        let listed = listedPage.items
        #expect(listed.count == 1)
        #expect(listed[0].id == meetingID)
        #expect(listed[0].revision == 1)
        #expect(listed[0].updatedAt != nil)
        #expect(listed[0].sourceFileName == "Campus Cyber.m4a")
        #expect(listed[0].participants.first?.name == "Youssef")
        #expect(listed[0].participants.first?.role == "Lead")
        #expect(listed[0].segments.first?.speaker == "Youssef")
        #expect(listed[0].summary.actionItems.first?.due == "Demain")
        #expect(listed[0].actualUsage?.totalTokens == 620)
        #expect(listed[0].reconciliationNotes == "Intervenant 1 associé à Youssef.")
        #expect(listedPage.deletedIDs.isEmpty)
        _ = deletedID

        let recordToPut = listed[0]
        let upserted = try await client.upsertMeeting(baseURL: baseURL, token: "tok_cloud", record: recordToPut)
        #expect(upserted.id == meetingID)
        #expect(upserted.updatedAt == ServerHistoryMapper.parseCreatedAt("2026-12-16T11:00:00Z"))

        let sentBody = try #require(putBodyBox.withLock { $0 })
        #expect((sentBody["created_at"] as? String)?.isEmpty == false)
        #expect(sentBody["source_file_name"] as? String == "Campus Cyber.m4a")
        #expect(sentBody["duration_seconds"] as? Double == 612.5)
        #expect(sentBody["meeting_context"] as? String == "Sécurité")
        #expect(sentBody["model"] as? String == "gemini-3.8-flash")
        #expect(sentBody["reconciliation_notes"] as? String == "Intervenant 1 associé à Youssef.")
        #expect(sentBody["expected_revision"] as? Int == 1)
        let sentSummary = try #require(sentBody["summary"] as? [String: Any])
        #expect(sentSummary["title"] as? String == "Point Cyber")
        #expect(sentSummary["executive_summary"] as? String == "Revue architecture.")
        let sentUsage = try #require(sentBody["actual_usage"] as? [String: Any])
        #expect(sentUsage["total_tokens"] as? Int == 620)

        // 204 succeeds
        try await client.deleteMeeting(baseURL: baseURL, token: "tok_cloud", id: meetingID)
        // 404 is tolerated
        try await client.deleteMeeting(baseURL: baseURL, token: "tok_cloud", id: missingID)
        // 500 throws
        await #expect(throws: TranscriptionError.self) {
            try await client.deleteMeeting(baseURL: baseURL, token: "tok_cloud", id: missingID)
        }
    }

    @Test("MeetingRecordStore.merge respects remoteDeletedIDs and pendingDeletedIDs tombstones")
    func recordStoreMergeTombstonesAndPersistence() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetingTombstoneTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = MeetingRecordStore(fileURL: tempDir.appendingPathComponent("meetings.json"))

        let remotelyDeletedID = UUID()
        let locallyDeletedID = UUID()
        let survivingID = UUID()

        let remotelyDeleted = MeetingRecord(
            id: remotelyDeletedID,
            createdAt: Date(timeIntervalSince1970: 1_000),
            updatedAt: Date(timeIntervalSince1970: 5_000),
            sourceFileName: "del-remote.m4a",
            durationSeconds: 60,
            model: "gemini-3.8-flash",
            segments: [],
            summary: MeetingSummary(title: "Deleted Remotely", executiveSummary: "Should vanish")
        )
        let locallyDeleted = MeetingRecord(
            id: locallyDeletedID,
            createdAt: Date(timeIntervalSince1970: 2_000),
            sourceFileName: "del-local.m4a",
            durationSeconds: 60,
            model: "gemini-3.8-flash",
            segments: [],
            summary: MeetingSummary(title: "Deleted Locally", executiveSummary: "Should stay deleted")
        )
        let surviving = MeetingRecord(
            id: survivingID,
            createdAt: Date(timeIntervalSince1970: 3_000),
            sourceFileName: "keep.m4a",
            durationSeconds: 60,
            model: "gemini-3.8-flash",
            segments: [],
            summary: MeetingSummary(title: "Keep", executiveSummary: "OK")
        )

        store.upsert(remotelyDeleted)
        store.upsert(locallyDeleted)
        store.upsert(surviving)

        // Delete locally -> creates tombstone in meetings_deleted.json
        store.delete(id: locallyDeletedID)
        #expect(store.loadPendingDeletedIDs() == [locallyDeletedID])

        let mergeResult = MeetingRecordStore.merge(
            local: store.load(),
            remote: [locallyDeleted, surviving],
            remoteDeletedIDs: [remotelyDeletedID],
            pendingDeletedIDs: store.loadPendingDeletedIDs()
        )
        #expect(mergeResult.merged.map(\.id) == [survivingID])
        #expect(mergeResult.toUpload.isEmpty)

        store.clearAll()
        #expect(store.load().isEmpty)
        #expect(store.loadPendingDeletedIDs().isEmpty)
    }

    @Test("TalkFlowServerClient decodes deleted_ids, revision and maps 409/410 errors")
    func serverClientDeletedIDsRevisionAndConflictErrors() async throws {
        defer { MeetingMockURLProtocol.reset() }

        let deletedID = UUID(uuidString: "33333333-4444-4555-8666-777777778888")!
        let conflictID = UUID(uuidString: "44444444-5555-4666-8777-888888889999")!
        let goneID = UUID(uuidString: "55555555-6666-4777-8888-999999990000")!

        MeetingMockURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "GET" && path == "/v1/meetings" {
                let json = """
                {
                  "items": [
                    {
                      "id": "\(conflictID.uuidString.lowercased())",
                      "created_at": "2026-12-16T10:00:00Z",
                      "source_file_name": "rev.m4a",
                      "duration_seconds": 60,
                      "model": "gemini-3.8-flash",
                      "segments": [],
                      "summary": {"title": "Rev", "executive_summary": "OK"},
                      "revision": 4
                    }
                  ],
                  "total": 1,
                  "deleted_ids": ["\(deletedID.uuidString.lowercased())"]
                }
                """
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data(json.utf8))
            }
            if request.httpMethod == "PUT" && path.contains(conflictID.uuidString.lowercased()) {
                let resp = HTTPURLResponse(url: request.url!, statusCode: 409, httpVersion: nil, headerFields: nil)!
                return (resp, Data(#"{"detail":"Revision mismatch"}"#.utf8))
            }
            if request.httpMethod == "PUT" && path.contains(goneID.uuidString.lowercased()) {
                let resp = HTTPURLResponse(url: request.url!, statusCode: 410, httpVersion: nil, headerFields: nil)!
                return (resp, Data())
            }
            throw URLError(.badURL)
        }

        let client = TalkFlowServerClient(session: makeSession())
        let baseURL = "https://talk.test.example.com"

        let page = try await client.listMeetings(baseURL: baseURL, token: "tok")
        #expect(page.deletedIDs == [deletedID])
        #expect(page.items.first?.revision == 4)

        let conflictRecord = page.items[0]
        await #expect(throws: TranscriptionError.serverError(statusCode: 409, message: "Revision mismatch")) {
            _ = try await client.upsertMeeting(baseURL: baseURL, token: "tok", record: conflictRecord)
        }

        let goneRecord = MeetingRecord(
            id: goneID,
            sourceFileName: "gone.m4a",
            durationSeconds: 30,
            model: "gemini-3.8-flash",
            segments: [],
            summary: MeetingSummary(title: "Gone", executiveSummary: "")
        )
        do {
            _ = try await client.upsertMeeting(baseURL: baseURL, token: "tok", record: goneRecord)
            Issue.record("Expected 410 error")
        } catch TranscriptionError.serverError(statusCode: 410, message: let msg) {
            #expect(!msg.isEmpty)
        }
    }

    @Test("MeetingTranscriptionService truncates previousContext <= 3800 keeping latest turns and meetingContext <= 2000")
    func contextTruncationBounds() {
        let longText = String(repeating: "Mot ", count: 1_500) // 6,000 chars
        let segments = [
            MeetingSegment(startSeconds: 0, endSeconds: 10, speaker: "Alice", text: "ANCIEN_DEBUT " + longText),
            MeetingSegment(startSeconds: 10, endSeconds: 20, speaker: "Bob", text: longText + " DERNIERE_REPLIQUE"),
        ]
        let prev = MeetingTranscriptionService.buildPreviousContext(from: segments)
        #expect(prev.count <= 3_800)
        #expect(prev.contains("DERNIERE_REPLIQUE"))

        let longMeetingContext = String(repeating: "Contexte ", count: 500) // 4,500 chars
        let truncatedCtx = MeetingTranscriptionService.truncatedMeetingContext(longMeetingContext)
        #expect(truncatedCtx.count == 2_000)
    }

    @Test("MeetingTranscriptionService retries transient 503 errors and resumes from segment checkpoint")
    func retry503AndCheckpointResume() async throws {
        defer { MeetingMockURLProtocol.reset() }

        let tempCheckpointDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetingCheckpointTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempCheckpointDir) }

        let chunkCalls = LockedBox<[Int]>([])
        let shouldFailChunk1 = LockedBox<Bool>(true)
        let chunk0AttemptsBefore200 = LockedBox<Int>(0)

        MeetingMockURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            if path == "/v1/meetings/transcribe-chunk" {
                let body = try #require(requestBodyData(from: request))
                let text = String(decoding: body, as: UTF8.self)
                let isChunk0 = text.contains("name=\"chunk_index\"\r\n\r\n0\r\n")
                let chunkIndex = isChunk0 ? 0 : 1
                chunkCalls.withLock { $0.append(chunkIndex) }

                if isChunk0 {
                    // Fail twice with 503, then succeed on 3rd attempt
                    let attempt = chunk0AttemptsBefore200.withLock { val -> Int in
                        val += 1
                        return val
                    }
                    if attempt <= 2 {
                        let resp = HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
                        return (resp, Data(#"{"detail":"Service unavailable"}"#.utf8))
                    }
                    let json = """
                    {
                      "segments": [{"start_seconds": 0.0, "end_seconds": 5.0, "speaker": "Alice", "text": "Segment zéro"}],
                      "usage": {"input_tokens": 100, "output_tokens": 20, "total_tokens": 120, "estimated_cost_usd": 0.001}
                    }
                    """
                    let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    return (resp, Data(json.utf8))
                } else {
                    if shouldFailChunk1.withLock({ $0 }) {
                        // Return non-retryable 400 to halt run 1 after chunk 0 checkpoint was written
                        let resp = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
                        return (resp, Data(#"{"detail":"Simulated failure"}"#.utf8))
                    }
                    let json = """
                    {
                      "segments": [{"start_seconds": 60.0, "end_seconds": 65.0, "speaker": "Bob", "text": "Segment un"}],
                      "usage": {"input_tokens": 150, "output_tokens": 30, "total_tokens": 180, "estimated_cost_usd": 0.002}
                    }
                    """
                    let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    return (resp, Data(json.utf8))
                }
            }
            if path == "/v1/meetings/reconcile-speakers" {
                let json = #"{"speaker_map":[],"segment_overrides":[],"notes":"","usage":{"input_tokens":0,"output_tokens":0,"total_tokens":0,"estimated_cost_usd":0}}"#
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data(json.utf8))
            }
            if path == "/v1/meetings/summarize" {
                let json = #"{"title":"Resumed","executive_summary":"OK","key_points":[],"decisions":[],"action_items":[],"usage":{"input_tokens":50,"output_tokens":10,"total_tokens":60,"estimated_cost_usd":0.0005}}"#
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data(json.utf8))
            }
            throw URLError(.badURL)
        }

        let service = MeetingTranscriptionService(
            session: makeSession(),
            retryDelays: [0.01, 0.02, 0.04],
            checkpointDirectoryURL: tempCheckpointDir
        )
        let chunks = [
            MeetingAudioChunk(data: Data([0x01]), audioFormat: "m4a", offsetSeconds: 0, durationSeconds: 60, chunkIndex: 0, totalChunks: 2),
            MeetingAudioChunk(data: Data([0x02]), audioFormat: "m4a", offsetSeconds: 60, durationSeconds: 60, chunkIndex: 1, totalChunks: 2),
        ]
        let req = MeetingTranscriptionRequest(
            sourceFileName: "resume.m4a",
            totalDurationSeconds: 120,
            chunks: chunks,
            provider: .talkflowServer,
            model: "gemini-3.8-flash",
            apiKeyOrToken: "tok_retry",
            serverBaseURL: "https://talk.test.example.com"
        )

        // Run 1: Chunk 0 retries 503 twice then succeeds and checkpoints; Chunk 1 fails with 400
        await #expect(throws: TranscriptionError.self) {
            _ = try await service.transcribeAndSummarize(req)
        }
        #expect(chunkCalls.withLock { $0 } == [0, 0, 0, 1])

        let checkpointFiles = try FileManager.default.contentsOfDirectory(at: tempCheckpointDir, includingPropertiesForKeys: nil)
        #expect(checkpointFiles.count == 1)

        // Run 2: Resume same meeting -> Chunk 0 must NOT be called again!
        shouldFailChunk1.withLock { $0 = false }
        chunkCalls.withLock { $0.removeAll() }

        let record = try await service.transcribeAndSummarize(req)
        #expect(chunkCalls.withLock { $0 } == [1])
        #expect(record.segments.map(\.text) == ["Segment zéro", "Segment un"])
        #expect(record.actualUsage?.totalTokens == 360)

        // Checkpoint must be cleaned up after completion
        let remainingFiles = try FileManager.default.contentsOfDirectory(at: tempCheckpointDir, includingPropertiesForKeys: nil)
        #expect(remainingFiles.isEmpty)
    }

    @Test("parseSegmentsJSON tolerates numeric string timestamps and missing/null speaker")
    func parseSegmentsToleratesStringTimestampsAndNullSpeaker() throws {
        let raw = """
        {
          "segments": [
            {"start_seconds": "1.5", "end_seconds": "4.25", "speaker": null, "text": "Bonjour à tous."},
            {"start_seconds": " 5,5 ", "end_seconds": 8.0, "text": "Deuxième réplique."}
          ]
        }
        """
        let segments = try MeetingTranscriptionService.parseSegmentsJSON(raw, offsetSeconds: 10.0)
        #expect(segments.count == 2)
        #expect(segments[0].startSeconds == 11.5)
        #expect(segments[0].endSeconds == 14.25)
        #expect(segments[0].speaker == "Intervenant")
        #expect(segments[0].text == "Bonjour à tous.")
        #expect(segments[1].startSeconds == 15.5)
        #expect(segments[1].endSeconds == 18.0)
        #expect(segments[1].speaker == "Intervenant")

        #expect(throws: TranscriptionError.invalidResponse) {
            _ = try MeetingTranscriptionService.parseSegmentsJSON(
                #"{"segments":[{"start_seconds":"NaN","end_seconds":5,"speaker":"A","text":"X"}]}"#,
                offsetSeconds: 0
            )
        }
        #expect(throws: TranscriptionError.invalidResponse) {
            _ = try MeetingTranscriptionService.parseSegmentsJSON(
                #"{"segments":[{"start_seconds":"abc","end_seconds":5,"speaker":"A","text":"X"}]}"#,
                offsetSeconds: 0
            )
        }
    }

    @Test("MeetingTranscriptionService retries transient invalidResponse malformed JSON from provider")
    func retriesTransientInvalidResponse() async throws {
        defer { MeetingMockURLProtocol.reset() }

        #expect(MeetingTranscriptionService.isRetryableError(TranscriptionError.invalidResponse))

        let tempCheckpointDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetingRetryInvalidJSON-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempCheckpointDir) }

        let attempts = LockedBox<Int>(0)
        MeetingMockURLProtocol.setHandler { request in
            let attempt = attempts.withLock { count -> Int in
                count += 1
                return count
            }
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if attempt == 1 {
                // Truncated/malformed segments JSON triggers TranscriptionError.invalidResponse
                let malformed = #"{"candidates":[{"content":{"parts":[{"text":"{\"segments\":[{\"start_seconds\":0.0"}]}}]}"#
                return (resp, Data(malformed.utf8))
            }
            if attempt == 2 {
                let validChunk = #"{"candidates":[{"content":{"parts":[{"text":"{\"segments\":[{\"start_seconds\":\"1.0\",\"end_seconds\":\"4.5\",\"speaker\":null,\"text\":\"Récupéré après retry.\"}]}"}]}}]}"#
                return (resp, Data(validChunk.utf8))
            }
            if attempt == 3 {
                let reconcile = #"{"candidates":[{"content":{"parts":[{"text":"{\"speaker_map\":[],\"segment_overrides\":[],\"notes\":\"\"}"}]}}]}"#
                return (resp, Data(reconcile.utf8))
            }
            let summary = #"{"candidates":[{"content":{"parts":[{"text":"{\"title\":\"OK\",\"executive_summary\":\"Résumé\",\"key_points\":[],\"decisions\":[],\"action_items\":[]}"}]}}]}"#
            return (resp, Data(summary.utf8))
        }

        let service = MeetingTranscriptionService(
            session: makeSession(),
            retryDelays: [0.01],
            checkpointDirectoryURL: tempCheckpointDir
        )
        let req = MeetingTranscriptionRequest(
            sourceFileName: "transient-invalid.m4a",
            totalDurationSeconds: 10,
            chunks: [MeetingAudioChunk(data: Data([0x01]), audioFormat: "m4a", offsetSeconds: 0, durationSeconds: 10, chunkIndex: 0, totalChunks: 1)],
            provider: .googleAIStudio,
            model: "gemini-3.8-flash",
            apiKeyOrToken: "AIza-test"
        )

        let record = try await service.transcribeAndSummarize(req)
        #expect(attempts.withLock { $0 } == 4)
        #expect(record.segments.count == 1)
        #expect(record.segments[0].speaker == "Intervenant")
        #expect(record.segments[0].text == "Récupéré après retry.")
    }
}
