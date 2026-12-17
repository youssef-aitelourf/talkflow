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
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let safeChunkDuration = max(60, chunkDurationSeconds)

        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                let didAccess = url.startAccessingSecurityScopedResource()
                defer {
                    if didAccess {
                        url.stopAccessingSecurityScopedResource()
                    }
                }

                if cancelled.withLock({ $0 }) || Task.isCancelled {
                    throw CancellationError()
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

                if cancelled.withLock({ $0 }) || Task.isCancelled {
                    throw CancellationError()
                }
                onProgress(0)

                return try Self.encodeChunksSync(
                    url: url,
                    asset: asset,
                    audioTracks: audioTracks,
                    totalDuration: totalDuration,
                    chunkDurationSeconds: safeChunkDuration,
                    isCancelled: { cancelled.withLock { $0 } || Task.isCancelled },
                    onProgress: onProgress
                )
            }.value
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    // MARK: - Synchronous AVFoundation Transcoding Worker

    private struct RawEncodedChunk {
        let data: Data
        let offsetSeconds: Double
        let durationSeconds: Double
    }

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
    ) throws -> [MeetingAudioChunk] {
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
            throw MacMeetingAudioPreparerError.fileNotFound
        }

        var tempURLs: [URL] = []
        defer {
            for tempURL in tempURLs {
                try? FileManager.default.removeItem(at: tempURL)
            }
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
        let readerOutput = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: pcmOutputSettings)
        readerOutput.alwaysCopiesSampleData = false

        guard reader.canAdd(readerOutput) else {
            throw MacMeetingAudioPreparerError.readerFailed("Impossible d'ajouter la sortie audio PCM.")
        }
        reader.add(readerOutput)

        guard reader.startReading() else {
            let reason = reader.error?.localizedDescription ?? "démarrage impossible"
            throw MacMeetingAudioPreparerError.readerFailed(reason)
        }

        var activeWriter: ActiveWriter?
        var rawChunks: [RawEncodedChunk] = []
        var lastReportedProgress = 0.0

        func openWriter(originPTS: CMTime, startSeconds: Double) throws -> ActiveWriter {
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

            return ActiveWriter(
                writer: writer,
                input: input,
                fileURL: tempURL,
                originPTS: originPTS,
                startSeconds: startSeconds,
                endSeconds: startSeconds
            )
        }

        func finalize(_ active: ActiveWriter) throws -> RawEncodedChunk {
            if isCancelled() {
                active.writer.cancelWriting()
                throw CancellationError()
            }
            active.input.markAsFinished()
            let semaphore = DispatchSemaphore(value: 0)
            active.writer.finishWriting {
                semaphore.signal()
            }
            semaphore.wait()

            if isCancelled() {
                try? FileManager.default.removeItem(at: active.fileURL)
                throw CancellationError()
            }

            guard active.writer.status == .completed else {
                let reason = active.writer.error?.localizedDescription ?? "finalisation échouée"
                throw MacMeetingAudioPreparerError.writerFailed(reason)
            }

            let data = try Data(contentsOf: active.fileURL)
            try? FileManager.default.removeItem(at: active.fileURL)
            let chunkDuration = max(0.1, active.endSeconds - active.startSeconds)
            return RawEncodedChunk(
                data: data,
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
                let closed = try finalize(current)
                rawChunks.append(closed)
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
                throw MacMeetingAudioPreparerError.writerFailed(reason)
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
            throw MacMeetingAudioPreparerError.readerFailed(reason)
        }

        if let remaining = activeWriter {
            let closed = try finalize(remaining)
            rawChunks.append(closed)
            activeWriter = nil
        }

        guard !rawChunks.isEmpty else {
            throw MacMeetingAudioPreparerError.noAudioTrack
        }

        onProgress(1.0)

        let totalChunks = rawChunks.count
        return rawChunks.enumerated().map { index, raw in
            MeetingAudioChunk(
                data: raw.data,
                audioFormat: "m4a",
                offsetSeconds: raw.offsetSeconds,
                durationSeconds: raw.durationSeconds,
                chunkIndex: index,
                totalChunks: totalChunks
            )
        }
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
