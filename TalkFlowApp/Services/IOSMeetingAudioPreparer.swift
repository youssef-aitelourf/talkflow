@preconcurrency import AVFoundation
import CoreMedia
import Foundation
import os
import TalkFlowCore

struct IOSMeetingAudioMetadata: Equatable, Sendable {
    let fileName: String
    let fileSizeBytes: Int64
    let durationSeconds: Double
    let formatDescription: String
}

enum IOSMeetingAudioPreparerError: Error, LocalizedError, Equatable {
    case fileNotFound
    case noAudioTrack
    case invalidDuration
    case readerFailed(String)
    case writerFailed(String)
    case copyFailed(String)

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
        case .copyFailed(let detail):
            return "Impossible d'importer ce fichier audio : \(detail)"
        }
    }
}

/// One transcoded M4A chunk kept on disk.
struct PreparedMeetingChunk: Sendable, Equatable {
    let fileURL: URL
    let offsetSeconds: Double
    let durationSeconds: Double
}

/// Transcoded meeting audio kept as `.m4a` files on disk. Nothing is held in memory until
/// `makeAudioChunks()` is called right before the upload; `cleanup()` deletes the files afterwards.
struct PreparedMeetingAudio: Sendable {
    let directoryURL: URL
    let chunks: [PreparedMeetingChunk]

    /// Builds the chunks expected by `MeetingTranscriptionRequest`. The payload is memory-mapped
    /// (`.alwaysMapped`): pages are faulted in from disk only while a chunk is actually being uploaded,
    /// instead of keeping every chunk resident in RAM.
    func makeAudioChunks() throws -> [MeetingAudioChunk] {
        try chunks.enumerated().map { index, chunk in
            let data: Data
            do {
                data = try Data(contentsOf: chunk.fileURL, options: .alwaysMapped)
            } catch {
                throw IOSMeetingAudioPreparerError.readerFailed(error.localizedDescription)
            }
            return MeetingAudioChunk(
                data: data,
                audioFormat: "m4a",
                offsetSeconds: chunk.offsetSeconds,
                durationSeconds: chunk.durationSeconds,
                chunkIndex: index,
                totalChunks: chunks.count
            )
        }
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: directoryURL)
    }
}

struct IOSMeetingAudioPreparer: Sendable {
    private static let managedInboxDirectoryName = "TalkFlowMeetingsInbox"
    private static let chunkDirectoryName = "TalkFlowMeetingChunks"

    static func copyToManagedTempFile(from sourceURL: URL) throws -> URL {
        let didAccess = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let inboxRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent(managedInboxDirectoryName, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)

        try FileManager.default.createDirectory(at: inboxRoot, withIntermediateDirectories: true)

        let rawName = sourceURL.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeFileName = rawName.isEmpty ? "reunion.m4a" : rawName
        let destinationURL = inboxRoot.appendingPathComponent(safeFileName)

        var coordinatorError: NSError?
        var copyError: Error?

        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: sourceURL, options: .withoutChanges, error: &coordinatorError) { coordinatedURL in
            do {
                if FileManager.default.fileExists(atPath: destinationURL.path) {
                    try FileManager.default.removeItem(at: destinationURL)
                }
                try FileManager.default.copyItem(at: coordinatedURL, to: destinationURL)
            } catch {
                copyError = error
            }
        }

        if let copyError {
            try? FileManager.default.removeItem(at: inboxRoot)
            throw IOSMeetingAudioPreparerError.copyFailed(copyError.localizedDescription)
        }
        if let coordinatorError {
            try? FileManager.default.removeItem(at: inboxRoot)
            throw IOSMeetingAudioPreparerError.copyFailed(coordinatorError.localizedDescription)
        }

        return destinationURL
    }

    static func removeManagedTempFile(at url: URL?) {
        guard let url else { return }
        let parent = url.deletingLastPathComponent()
        if parent.deletingLastPathComponent().lastPathComponent == managedInboxDirectoryName {
            try? FileManager.default.removeItem(at: parent)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func inspect(url: URL) async throws -> IOSMeetingAudioMetadata {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        guard FileManager.default.fileExists(atPath: url.path) else {
            throw IOSMeetingAudioPreparerError.fileNotFound
        }

        let resourceValues = try? url.resourceValues(forKeys: [.fileSizeKey])
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let fileSizeBytes = Int64(resourceValues?.fileSize ?? (attrs?[.size] as? NSNumber)?.intValue ?? 0)

        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let durationSeconds = CMTimeGetSeconds(duration)
        guard durationSeconds.isFinite && durationSeconds > 0 else {
            throw IOSMeetingAudioPreparerError.invalidDuration
        }

        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let firstTrack = tracks.first else {
            throw IOSMeetingAudioPreparerError.noAudioTrack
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

        return IOSMeetingAudioMetadata(
            fileName: url.lastPathComponent,
            fileSizeBytes: fileSizeBytes,
            durationSeconds: durationSeconds,
            formatDescription: detailParts.isEmpty ? "Audio" : detailParts.joined(separator: " · ")
        )
    }

    /// Transcodes the audio into 15-minute M4A (AAC mono 16 kHz / 32 kbps) chunks **on disk**.
    ///
    /// The AVAssetReader/Writer pipeline runs on a dedicated serial `DispatchQueue` (it blocks while the writer
    /// finalises), never on the Swift concurrency pool. Chunks are not loaded in memory: the caller reads them
    /// with `PreparedMeetingAudio.makeAudioChunks()` right before sending and calls `cleanup()` afterwards.
    func prepareChunks(
        from url: URL,
        chunkDurationSeconds: Double = MeetingCostEstimate.defaultChunkDurationSeconds,
        onProgress: @Sendable @escaping (Double) -> Void
    ) async throws -> PreparedMeetingAudio {
        try Task.checkCancellation()
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let safeChunkDuration = max(60, chunkDurationSeconds)

        return try await withTaskCancellationHandler {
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
                throw IOSMeetingAudioPreparerError.invalidDuration
            }
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            guard !audioTracks.isEmpty else {
                throw IOSMeetingAudioPreparerError.noAudioTrack
            }
            try Task.checkCancellation()
            onProgress(0)

            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<PreparedMeetingAudio, Error>) in
                Self.transcodeQueue.async {
                    do {
                        let prepared = try Self.encodeChunksSync(
                            url: url,
                            asset: asset,
                            audioTracks: audioTracks,
                            totalDuration: totalDuration,
                            chunkDurationSeconds: safeChunkDuration,
                            isCancelled: { cancelled.withLock { $0 } },
                            onProgress: onProgress
                        )
                        continuation.resume(returning: prepared)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    // MARK: - Temp file hygiene

    /// Removes stale transcoding leftovers (inbox copies, orphaned chunk folders) older than `maxAge`.
    /// Intended to run once at launch on a low-priority task.
    static func purgeStaleTempFiles(maxAge: TimeInterval = 24 * 3_600) {
        let root = FileManager.default.temporaryDirectory
        for name in [managedInboxDirectoryName, chunkDirectoryName] {
            purgeEntries(in: root.appendingPathComponent(name, isDirectory: true), olderThan: maxAge)
        }
    }

    static func purgeEntries(in directory: URL, olderThan maxAge: TimeInterval) {
        let fileManager = FileManager.default
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let threshold = Date().addingTimeInterval(-maxAge)
        for entry in entries {
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            if modified < threshold {
                try? fileManager.removeItem(at: entry)
            }
        }
    }

    // MARK: - Synchronous AVFoundation Transcoding Worker

    private static let transcodeQueue = DispatchQueue(
        label: "com.talkflow.meeting-transcode",
        qos: .userInitiated
    )

    private struct ActiveWriter {
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        let fileURL: URL
        let originPTS: CMTime
        let startSeconds: Double
        var endSeconds: Double
    }

    private static func encodeChunksSync(
        url: URL,
        asset: AVURLAsset,
        audioTracks: [AVAssetTrack],
        totalDuration: Double,
        chunkDurationSeconds: Double,
        isCancelled: @Sendable () -> Bool,
        onProgress: @Sendable (Double) -> Void
    ) throws -> PreparedMeetingAudio {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        if isCancelled() {
            throw CancellationError()
        }

        guard FileManager.default.fileExists(atPath: url.path) else {
            throw IOSMeetingAudioPreparerError.fileNotFound
        }

        let chunksDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(chunkDirectoryName, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: chunksDirectory, withIntermediateDirectories: true)
        } catch {
            throw IOSMeetingAudioPreparerError.writerFailed(error.localizedDescription)
        }

        var succeeded = false
        defer {
            if !succeeded {
                try? FileManager.default.removeItem(at: chunksDirectory)
            }
        }

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw IOSMeetingAudioPreparerError.readerFailed(error.localizedDescription)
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
        let readerOutput = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: pcmOutputSettings)
        readerOutput.alwaysCopiesSampleData = false

        guard reader.canAdd(readerOutput) else {
            throw IOSMeetingAudioPreparerError.readerFailed("Impossible d'ajouter la sortie audio PCM.")
        }
        reader.add(readerOutput)

        guard reader.startReading() else {
            let reason = reader.error?.localizedDescription ?? "démarrage impossible"
            throw IOSMeetingAudioPreparerError.readerFailed(reason)
        }

        var activeWriter: ActiveWriter?
        var closedChunks: [PreparedMeetingChunk] = []
        var lastReportedProgress = 0.0

        func openWriter(originPTS: CMTime, startSeconds: Double) throws -> ActiveWriter {
            let chunkURL = chunksDirectory.appendingPathComponent("chunk-\(closedChunks.count).m4a")

            let writer: AVAssetWriter
            do {
                writer = try AVAssetWriter(outputURL: chunkURL, fileType: .m4a)
            } catch {
                throw IOSMeetingAudioPreparerError.writerFailed(error.localizedDescription)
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
                throw IOSMeetingAudioPreparerError.writerFailed("Configuration AAC non supportée.")
            }
            writer.add(input)

            guard writer.startWriting() else {
                let reason = writer.error?.localizedDescription ?? "écriture impossible"
                throw IOSMeetingAudioPreparerError.writerFailed(reason)
            }
            writer.startSession(atSourceTime: .zero)

            return ActiveWriter(
                writer: writer,
                input: input,
                fileURL: chunkURL,
                originPTS: originPTS,
                startSeconds: startSeconds,
                endSeconds: startSeconds
            )
        }

        func finalize(_ active: ActiveWriter) throws -> PreparedMeetingChunk {
            if isCancelled() {
                active.writer.cancelWriting()
                throw CancellationError()
            }
            active.input.markAsFinished()
            // Blocks only the dedicated transcode queue, never a Swift concurrency thread.
            let finished = DispatchSemaphore(value: 0)
            active.writer.finishWriting {
                finished.signal()
            }
            finished.wait()

            if isCancelled() {
                throw CancellationError()
            }

            guard active.writer.status == .completed else {
                let reason = active.writer.error?.localizedDescription ?? "finalisation échouée"
                throw IOSMeetingAudioPreparerError.writerFailed(reason)
            }

            let chunkDuration = max(0.1, active.endSeconds - active.startSeconds)
            return PreparedMeetingChunk(
                fileURL: active.fileURL,
                offsetSeconds: active.startSeconds,
                durationSeconds: chunkDuration
            )
        }

        while let sampleBuffer = readerOutput.copyNextSampleBuffer() {
            if isCancelled() {
                reader.cancelReading()
                activeWriter?.writer.cancelWriting()
                throw CancellationError()
            }

            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            let ptsSeconds = pts.isValid && pts.isNumeric ? max(0, CMTimeGetSeconds(pts)) : 0
            let sampleDuration = CMSampleBufferGetDuration(sampleBuffer)
            let sampleDurationSeconds = (sampleDuration.isValid && sampleDuration.isNumeric)
                ? max(0, CMTimeGetSeconds(sampleDuration))
                : 0

            if activeWriter == nil {
                activeWriter = try openWriter(originPTS: pts, startSeconds: ptsSeconds)
            } else if let current = activeWriter,
                      (ptsSeconds - current.startSeconds) >= chunkDurationSeconds {
                closedChunks.append(try finalize(current))
                activeWriter = try openWriter(originPTS: pts, startSeconds: ptsSeconds)
            }

            guard var current = activeWriter else { continue }

            while !current.input.isReadyForMoreMediaData {
                if isCancelled() {
                    reader.cancelReading()
                    current.writer.cancelWriting()
                    throw CancellationError()
                }
                Thread.sleep(forTimeInterval: 0.005)
            }

            let bufferToAppend = rebasingSampleBuffer(sampleBuffer, subtracting: current.originPTS) ?? sampleBuffer
            if !current.input.append(bufferToAppend) {
                let reason = current.writer.error?.localizedDescription ?? "échec append audio"
                reader.cancelReading()
                current.writer.cancelWriting()
                throw IOSMeetingAudioPreparerError.writerFailed(reason)
            }

            current.endSeconds = max(current.endSeconds, ptsSeconds + sampleDurationSeconds)
            activeWriter = current

            let fraction = min(0.99, max(0, ptsSeconds / totalDuration))
            if fraction - lastReportedProgress >= 0.02 {
                lastReportedProgress = fraction
                onProgress(fraction)
            }
        }

        if isCancelled() {
            reader.cancelReading()
            activeWriter?.writer.cancelWriting()
            throw CancellationError()
        }

        if reader.status == .failed {
            let reason = reader.error?.localizedDescription ?? "lecture interrompue"
            activeWriter?.writer.cancelWriting()
            throw IOSMeetingAudioPreparerError.readerFailed(reason)
        }

        if let remaining = activeWriter {
            closedChunks.append(try finalize(remaining))
            activeWriter = nil
        }

        guard !closedChunks.isEmpty else {
            throw IOSMeetingAudioPreparerError.noAudioTrack
        }

        onProgress(1.0)
        succeeded = true
        return PreparedMeetingAudio(directoryURL: chunksDirectory, chunks: closedChunks)
    }

    private static func rebasingSampleBuffer(_ sampleBuffer: CMSampleBuffer, subtracting origin: CMTime) -> CMSampleBuffer? {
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
