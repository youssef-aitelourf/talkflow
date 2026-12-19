@preconcurrency import AVFoundation
import CoreMedia
import Foundation
import os
import TalkFlowCore

struct MeetingAudioMetadata: Equatable, Sendable {
    let fileName: String
    let fileSizeBytes: Int64
    let durationSeconds: Double
    let formatDescription: String
}

enum MacMeetingAudioPreparerError: Error, LocalizedError, Equatable {
    case fileNotFound
    case noAudioTrack
    case invalidDuration
    case readerFailed(String)
    case writerFailed(String)

    var errorDescription: String? {
        switch self {
        case .fileNotFound:
            return "Le fichier audio sélectionné est introuvable."
        case .noAudioTrack:
            return "Aucune piste audio exploitable trouvée dans ce fichier."
        case .invalidDuration:
            return "Impossible de déterminer la durée de ce fichier audio."
        case .readerFailed(let detail):
            return "Erreur de lecture audio : \(detail)"
        case .writerFailed(let detail):
            return "Erreur d'encodage audio : \(detail)"
        }
    }
}

struct MacMeetingAudioPreparer: Sendable {
    private static let transcodingQueue = DispatchQueue(
        label: "com.youssef.talkflow.mac.meeting-transcode",
        qos: .userInitiated
    )

    func inspect(url: URL) async throws -> MeetingAudioMetadata {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MacMeetingAudioPreparerError.fileNotFound
        }

        let resourceValues = try? url.resourceValues(forKeys: [.fileSizeKey])
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let fileSizeBytes = Int64(resourceValues?.fileSize ?? (attrs?[.size] as? NSNumber)?.intValue ?? 0)

        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let durationSeconds = CMTimeGetSeconds(duration)
        guard durationSeconds.isFinite && durationSeconds > 0 else {
            throw MacMeetingAudioPreparerError.invalidDuration
        }

        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let firstTrack = tracks.first else {
            throw MacMeetingAudioPreparerError.noAudioTrack
        }

        let ext = url.pathExtension.uppercased()
        var detailParts: [String] = []
        if !ext.isEmpty {
            detailParts.append(ext)
        }
        if let descriptions = try? await firstTrack.load(.formatDescriptions),
           let firstDesc = descriptions.first,
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(firstDesc)?.pointee {
            if asbd.mSampleRate > 0 {
                let khz = asbd.mSampleRate / 1_000.0
                if khz == khz.rounded() {
                    detailParts.append(String(format: "%.0f kHz", khz))
                } else {
                    detailParts.append(String(format: "%.1f kHz", khz))
                }
            }
            if asbd.mChannelsPerFrame > 0 {
                detailParts.append(asbd.mChannelsPerFrame == 1 ? "Mono" : "\(asbd.mChannelsPerFrame) canaux")
            }
        }

        return MeetingAudioMetadata(
            fileName: url.lastPathComponent,
            fileSizeBytes: fileSizeBytes,
            durationSeconds: durationSeconds,
            formatDescription: detailParts.isEmpty ? "Audio" : detailParts.joined(separator: " · ")
        )
    }

    func prepareChunks(
        from url: URL,
        chunkDurationSeconds: Double = MeetingCostEstimate.defaultChunkDurationSeconds,
        onProgress: @Sendable @escaping (Double) -> Void
    ) async throws -> [MeetingAudioChunk] {
        try Task.checkCancellation()
        let safeChunkDuration = max(60, chunkDurationSeconds)

        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let totalDuration = CMTimeGetSeconds(duration)
        guard totalDuration.isFinite && totalDuration > 0 else {
            throw MacMeetingAudioPreparerError.invalidDuration
        }
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard !audioTracks.isEmpty else {
            throw MacMeetingAudioPreparerError.noAudioTrack
        }

        try Task.checkCancellation()
        onProgress(0)

        let transcoder = MeetingChunkTranscoder(
            queue: Self.transcodingQueue,
            asset: asset,
            audioTracks: audioTracks,
            url: url,
            totalDuration: totalDuration,
            chunkDurationSeconds: safeChunkDuration,
            onProgress: onProgress
        )

        // AVAssetReader/Writer run callback-driven on the dedicated serial queue:
        // no blocked thread (no semaphore / sleep) while waiting for the encoder.
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                transcoder.start { result in
                    continuation.resume(with: result)
                }
            }
        } onCancel: {
            transcoder.cancel()
        }
    }

    // MARK: - Sample buffer helpers

    fileprivate static func rebasingSampleBuffer(_ sampleBuffer: CMSampleBuffer, subtracting origin: CMTime) -> CMSampleBuffer? {
        var timingCount: CMItemCount = 0
        let countStatus = CMSampleBufferGetSampleTimingInfoArray(
            sampleBuffer,
            entryCount: 0,
            arrayToFill: nil,
            entriesNeededOut: &timingCount
        )
        guard countStatus == noErr, timingCount > 0 else {
            return nil
        }

        var timings = Array(repeating: CMSampleTimingInfo(), count: timingCount)
        let fetchStatus = CMSampleBufferGetSampleTimingInfoArray(
            sampleBuffer,
            entryCount: timingCount,
            arrayToFill: &timings,
            entriesNeededOut: &timingCount
        )
        guard fetchStatus == noErr else {
            return nil
        }

        for index in 0..<timings.count {
            let originalPTS = timings[index].presentationTimeStamp
            if originalPTS.isValid && originalPTS.isNumeric {
                let shifted = CMTimeSubtract(originalPTS, origin)
                timings[index].presentationTimeStamp = shifted < .zero ? .zero : shifted
            }
            timings[index].decodeTimeStamp = .invalid
        }

        var rebasedBuffer: CMSampleBuffer?
        let copyStatus = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: timings.count,
            sampleTimingArray: &timings,
            sampleBufferOut: &rebasedBuffer
        )
        guard copyStatus == noErr else {
            return nil
        }
        return rebasedBuffer
    }
}

// MARK: - Callback-driven AAC chunk transcoder

/// Reads the source audio as 16 kHz mono PCM and re-encodes it into AAC `.m4a` chunks (32 kbps).
/// All state is confined to the dedicated serial `queue`; the writers pull data through
/// `requestMediaDataWhenReady(on:)` so no thread is ever parked waiting for the encoder.
private final class MeetingChunkTranscoder: @unchecked Sendable {
    private struct ActiveWriter: @unchecked Sendable {
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        let fileURL: URL
        let originPTS: CMTime
        let startSeconds: Double
        var endSeconds: Double
    }

    private struct RawEncodedChunk {
        let data: Data
        let offsetSeconds: Double
        let durationSeconds: Double
    }

    private let queue: DispatchQueue
    private let asset: AVURLAsset
    private let audioTracks: [AVAssetTrack]
    private let url: URL
    private let totalDuration: Double
    private let chunkDurationSeconds: Double
    private let onProgress: @Sendable (Double) -> Void

    private var completion: (@Sendable (Result<[MeetingAudioChunk], Error>) -> Void)?
    private var reader: AVAssetReader?
    private var readerOutput: AVAssetReaderAudioMixOutput?
    private var activeWriter: ActiveWriter?
    private var pendingSample: CMSampleBuffer?
    private var rawChunks: [RawEncodedChunk] = []
    private var tempURLs: [URL] = []
    private var lastReportedProgress = 0.0
    private var isFinished = false
    private var isCancelRequested = false

    init(
        queue: DispatchQueue,
        asset: AVURLAsset,
        audioTracks: [AVAssetTrack],
        url: URL,
        totalDuration: Double,
        chunkDurationSeconds: Double,
        onProgress: @escaping @Sendable (Double) -> Void
    ) {
        self.queue = queue
        self.asset = asset
        self.audioTracks = audioTracks
        self.url = url
        self.totalDuration = totalDuration
        self.chunkDurationSeconds = chunkDurationSeconds
        self.onProgress = onProgress
    }

    func start(completion: @escaping @Sendable (Result<[MeetingAudioChunk], Error>) -> Void) {
        queue.async {
            self.completion = completion
            if self.isCancelRequested {
                self.fail(CancellationError())
                return
            }
            do {
                try self.setUp()
            } catch {
                self.fail(error)
            }
        }
    }

    func cancel() {
        queue.async {
            self.isCancelRequested = true
            self.fail(CancellationError())
        }
    }

    // MARK: Setup

    private func setUp() throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MacMeetingAudioPreparerError.fileNotFound
        }

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw MacMeetingAudioPreparerError.readerFailed(error.localizedDescription)
        }

        let pcmOutputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: pcmOutputSettings)
        output.alwaysCopiesSampleData = false

        guard reader.canAdd(output) else {
            throw MacMeetingAudioPreparerError.readerFailed("Impossible d'ajouter la sortie audio PCM.")
        }
        reader.add(output)

        guard reader.startReading() else {
            let reason = reader.error?.localizedDescription ?? "démarrage impossible"
            throw MacMeetingAudioPreparerError.readerFailed(reason)
        }
        self.reader = reader
        self.readerOutput = output

        guard let first = output.copyNextSampleBuffer() else {
            if reader.status == .failed {
                throw MacMeetingAudioPreparerError.readerFailed(reader.error?.localizedDescription ?? "lecture interrompue")
            }
            throw MacMeetingAudioPreparerError.noAudioTrack
        }
        pendingSample = first
        let pts = CMSampleBufferGetPresentationTimeStamp(first)
        try openWriter(originPTS: pts, startSeconds: Self.seconds(of: pts))
        onProgress(0)
    }

    private func openWriter(originPTS: CMTime, startSeconds: Double) throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("talkflow-meeting-\(UUID().uuidString).m4a")
        tempURLs.append(tempURL)

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: tempURL, fileType: .m4a)
        } catch {
            throw MacMeetingAudioPreparerError.writerFailed(error.localizedDescription)
        }

        let aacSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000,
        ]
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: aacSettings)
        input.expectsMediaDataInRealTime = false

        guard writer.canAdd(input) else {
            throw MacMeetingAudioPreparerError.writerFailed("Configuration AAC non supportée.")
        }
        writer.add(input)

        guard writer.startWriting() else {
            let reason = writer.error?.localizedDescription ?? "écriture impossible"
            throw MacMeetingAudioPreparerError.writerFailed(reason)
        }
        writer.startSession(atSourceTime: .zero)

        activeWriter = ActiveWriter(
            writer: writer,
            input: input,
            fileURL: tempURL,
            originPTS: originPTS,
            startSeconds: startSeconds,
            endSeconds: startSeconds
        )
        input.requestMediaDataWhenReady(on: queue) { [weak self] in
            self?.drain()
        }
    }

    // MARK: Pump

    private func drain() {
        guard !isFinished, let output = readerOutput, let reader else { return }
        guard var current = activeWriter else { return }

        while current.input.isReadyForMoreMediaData {
            let sample: CMSampleBuffer
            if let pending = pendingSample {
                sample = pending
                pendingSample = nil
            } else if let next = output.copyNextSampleBuffer() {
                sample = next
            } else {
                if reader.status == .failed {
                    let reason = reader.error?.localizedDescription ?? "lecture interrompue"
                    fail(MacMeetingAudioPreparerError.readerFailed(reason))
                    return
                }
                activeWriter = current
                finalizeActiveWriter(openNext: false)
                return
            }

            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            let ptsSeconds = Self.seconds(of: pts)
            let sampleDuration = CMSampleBufferGetDuration(sample)
            let sampleDurationSeconds = (sampleDuration.isValid && sampleDuration.isNumeric)
                ? max(0, CMTimeGetSeconds(sampleDuration))
                : 0

            if (ptsSeconds - current.startSeconds) >= chunkDurationSeconds {
                pendingSample = sample
                activeWriter = current
                finalizeActiveWriter(openNext: true)
                return
            }

            let bufferToAppend = MacMeetingAudioPreparer.rebasingSampleBuffer(sample, subtracting: current.originPTS) ?? sample
            if !current.input.append(bufferToAppend) {
                let reason = current.writer.error?.localizedDescription ?? "échec append audio"
                fail(MacMeetingAudioPreparerError.writerFailed(reason))
                return
            }

            current.endSeconds = max(current.endSeconds, ptsSeconds + sampleDurationSeconds)
            activeWriter = current

            let fraction = min(0.99, max(0, ptsSeconds / totalDuration))
            if fraction - lastReportedProgress >= 0.02 {
                lastReportedProgress = fraction
                onProgress(fraction)
            }
        }
    }

    private func finalizeActiveWriter(openNext: Bool) {
        guard let active = activeWriter else { return }
        activeWriter = nil
        active.input.markAsFinished()
        active.writer.finishWriting { [self] in
            queue.async {
                self.writerDidFinish(active, openNext: openNext)
            }
        }
    }

    private func writerDidFinish(_ active: ActiveWriter, openNext: Bool) {
        guard !isFinished else {
            try? FileManager.default.removeItem(at: active.fileURL)
            return
        }
        guard active.writer.status == .completed else {
            let reason = active.writer.error?.localizedDescription ?? "finalisation échouée"
            fail(MacMeetingAudioPreparerError.writerFailed(reason))
            return
        }

        do {
            let data = try Data(contentsOf: active.fileURL)
            try? FileManager.default.removeItem(at: active.fileURL)
            rawChunks.append(
                RawEncodedChunk(
                    data: data,
                    offsetSeconds: active.startSeconds,
                    durationSeconds: max(0.1, active.endSeconds - active.startSeconds)
                )
            )

            if openNext, let sample = pendingSample {
                let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                try openWriter(originPTS: pts, startSeconds: Self.seconds(of: pts))
            } else {
                complete()
            }
        } catch {
            fail(error)
        }
    }

    // MARK: Completion

    private func complete() {
        guard !isFinished else { return }
        guard !rawChunks.isEmpty else {
            fail(MacMeetingAudioPreparerError.noAudioTrack)
            return
        }
        isFinished = true
        onProgress(1.0)

        let totalChunks = rawChunks.count
        let chunks = rawChunks.enumerated().map { index, raw in
            MeetingAudioChunk(
                data: raw.data,
                audioFormat: "m4a",
                offsetSeconds: raw.offsetSeconds,
                durationSeconds: raw.durationSeconds,
                chunkIndex: index,
                totalChunks: totalChunks
            )
        }
        let handler = completion
        completion = nil
        reader = nil
        readerOutput = nil
        handler?(.success(chunks))
    }

    private func fail(_ error: Error) {
        guard !isFinished else { return }
        isFinished = true
        reader?.cancelReading()
        activeWriter?.writer.cancelWriting()
        activeWriter = nil
        pendingSample = nil
        reader = nil
        readerOutput = nil
        for tempURL in tempURLs {
            try? FileManager.default.removeItem(at: tempURL)
        }
        let handler = completion
        completion = nil
        handler?(.failure(error))
    }

    private static func seconds(of time: CMTime) -> Double {
        time.isValid && time.isNumeric ? max(0, CMTimeGetSeconds(time)) : 0
    }
}
