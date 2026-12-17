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
}
