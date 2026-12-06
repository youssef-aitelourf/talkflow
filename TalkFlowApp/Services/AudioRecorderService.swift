import AVFoundation
import Foundation
import Observation

struct RecordedAudio: Sendable {
    let data: Data
    let durationSeconds: TimeInterval
}

enum AudioRecorderError: Error, LocalizedError {
    case microphonePermissionDenied
    case failedToStartRecording(String)
    case noActiveRecording
    case failedToReadRecording

    var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied:
            return "Accès au microphone refusé. Active-le dans Réglages > TalkFlow > Micro."
        case .failedToStartRecording(let details):
            return "Impossible de démarrer l'enregistrement audio (\(details))."
        case .noActiveRecording:
            return "Aucun enregistrement en cours."
        case .failedToReadRecording:
            return "Impossible de lire le fichier audio enregistré."
        }
    }
}

@MainActor
@Observable
final class AudioRecorderService: NSObject {
    private(set) var isRecording = false
    private(set) var elapsedSeconds: TimeInterval = 0
    private(set) var normalizedPower: Float = 0

    private var recorder: AVAudioRecorder?
    private var currentFileURL: URL?
    private var meteringTask: Task<Void, Never>?
    private var startDate: Date?

    func requestPermission() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return true
        case .denied:
            return false
        case .undetermined:
            return await AVAudioApplication.requestRecordPermission()
        @unknown default:
            return false
        }
    }

    func startRecording(
        maxDurationSeconds: Int,
        onAutoStop: @escaping @MainActor () -> Void
    ) throws {
        cancelRecording()

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playAndRecord,
                mode: .spokenAudio,
                options: [.defaultToSpeaker, .allowBluetooth]
            )
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            throw AudioRecorderError.failedToStartRecording(error.localizedDescription)
        }

        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("talkflow-\(UUID().uuidString)")
            .appendingPathExtension("wav")

        // 16 kHz mono 16-bit Linear PCM WAV: ~32 KB/s, universally supported by OpenRouter & Google AI Studio
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsFloatKey: false,
        ]

        do {
            let newRecorder = try AVAudioRecorder(url: fileURL, settings: settings)
            newRecorder.isMeteringEnabled = true
            guard newRecorder.prepareToRecord(), newRecorder.record() else {
                throw AudioRecorderError.failedToStartRecording("AVAudioRecorder n'a pas démarré.")
            }

            recorder = newRecorder
            currentFileURL = fileURL
            startDate = Date()
            elapsedSeconds = 0
            normalizedPower = 0
            isRecording = true

            startMeteringLoop(maxDurationSeconds: maxDurationSeconds, onAutoStop: onAutoStop)
        } catch let error as AudioRecorderError {
            cleanupSessionAndFile(fileURL)
            throw error
        } catch {
            cleanupSessionAndFile(fileURL)
            throw AudioRecorderError.failedToStartRecording(error.localizedDescription)
        }
    }

    func stopRecording(deactivateAudioSession: Bool = true) throws -> RecordedAudio {
        guard let recorder, let fileURL = currentFileURL else {
            throw AudioRecorderError.noActiveRecording
        }

        let duration = max(elapsedSeconds, Date().timeIntervalSince(startDate ?? Date()))

        meteringTask?.cancel()
        meteringTask = nil
        recorder.stop()

        self.recorder = nil
        self.currentFileURL = nil
        self.startDate = nil
        self.isRecording = false
        self.normalizedPower = 0

        defer {
            cleanupSessionAndFile(fileURL, deactivateSession: deactivateAudioSession)
        }

        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else {
            throw AudioRecorderError.failedToReadRecording
        }

        return RecordedAudio(data: data, durationSeconds: duration)
    }

    func cancelRecording(deactivateAudioSession: Bool = true) {
        meteringTask?.cancel()
        meteringTask = nil
        recorder?.stop()
        recorder = nil

        if let fileURL = currentFileURL {
            cleanupSessionAndFile(fileURL, deactivateSession: deactivateAudioSession)
        }

        currentFileURL = nil
        startDate = nil
        isRecording = false
        elapsedSeconds = 0
        normalizedPower = 0
    }

    private func startMeteringLoop(
        maxDurationSeconds: Int,
        onAutoStop: @escaping @MainActor () -> Void
    ) {
        let limit = TimeInterval(max(10, maxDurationSeconds))
        meteringTask?.cancel()
        meteringTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(80))
                guard let self, let recorder = self.recorder, self.isRecording else {
                    break
                }

                recorder.updateMeters()
                let power = recorder.averagePower(forChannel: 0)
                self.normalizedPower = Self.normalize(decibels: power)

                if let startDate = self.startDate {
                    self.elapsedSeconds = Date().timeIntervalSince(startDate)
                    if self.elapsedSeconds >= limit {
                        onAutoStop()
                        break
                    }
                }
            }
        }
    }

    private func cleanupSessionAndFile(_ fileURL: URL, deactivateSession: Bool = true) {
        try? FileManager.default.removeItem(at: fileURL)
        if deactivateSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private static func normalize(decibels: Float) -> Float {
        let minDb: Float = -55
        if decibels <= minDb || !decibels.isFinite {
            return 0
        }
        if decibels >= 0 {
            return 1
        }
        return (decibels - minDb) / abs(minDb)
    }
}
