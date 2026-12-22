import AppKit
import Foundation
import Observation
import os
import Security
import TalkFlowCore

/// In-app updater fed by the rolling GitHub release `latest`.
///
/// Trust model: the archive URL is hard-coded, the manifest only carries version/size/hash, and the unpacked app
/// must satisfy the *running* app's designated requirement (same signing identity) before it replaces anything.
/// There is deliberately no bypass: an ad hoc signed running app simply cannot update itself.
@MainActor
@Observable
final class MacUpdater {
    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(MacUpdateManifest)
        case downloading
        case installing
        case failed(message: String)
    }

    private(set) var state: State = .idle

    /// Wired by the app delegate. Defaults to refusing so a forgotten wiring can never interrupt a dictation.
    @ObservationIgnored var canInstall: @MainActor () -> Bool = { false }

    @ObservationIgnored private var scheduleTask: Task<Void, Never>?
    @ObservationIgnored private let logger = Logger(subsystem: "com.youssef.talkflow.mac", category: "MacUpdater")

    private static let manifestURL = URL(string: "https://github.com/youssef-aitelourf/talkflow/releases/download/latest/mac.json")!
    private static let archiveURL = URL(string: "https://github.com/youssef-aitelourf/talkflow/releases/download/latest/TalkFlow-mac.zip")!
    private static let initialDelay: Duration = .seconds(15)
    private static let checkInterval: Duration = .seconds(6 * 3600)
    private static let maxManifestBytes = 64 * 1024

    static let busyMessage = "Termine la dictée ou la réunion en cours avant de mettre à jour."

    var currentVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0"
    }

    /// `false` when running outside an `.app` bundle (`swift run`): there is nothing to replace.
    var isSupported: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    var isBusy: Bool {
        switch state {
        case .checking, .downloading, .installing: true
        default: false
        }
    }

    var availableManifest: MacUpdateManifest? {
        if case .available(let manifest) = state { return manifest }
        return nil
    }

    /// Short French description of the current state, shared by the menu bar and the settings tab.
    var statusDescription: String {
        switch state {
        case .idle: "Aucune vérification effectuée"
        case .checking: "Recherche en cours…"
        case .upToDate: "TalkFlow est à jour"
        case .available(let manifest): "Version \(manifest.version) disponible"
        case .downloading: "Téléchargement de la mise à jour…"
        case .installing: "Installation de la mise à jour…"
        case .failed(let message): message
        }
    }

    // MARK: - Scheduling

    /// Checks shortly after launch, then every 6 hours. Silent on errors.
    func start() {
        guard isSupported, scheduleTask == nil else { return }
        scheduleTask = Task { [weak self] in
            try? await Task.sleep(for: Self.initialDelay)
            while !Task.isCancelled {
                await self?.check(userInitiated: false)
                try? await Task.sleep(for: Self.checkInterval)
            }
        }
    }

    // MARK: - Check

    func check(userInitiated: Bool) async {
        guard isSupported, !isBusy else { return }
        let previous = state
        state = .checking
        logger.notice("Checking for update (userInitiated: \(userInitiated, privacy: .public))")

        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 20
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        do {
            var request = URLRequest(url: Self.manifestURL)
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            request.timeoutInterval = 20
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw UpdateFailure("Réponse inattendue du serveur de mises à jour.")
            }
            if http.statusCode == 404 {
                logger.notice("No Mac release published yet")
                if userInitiated {
                    state = .failed(message: "Aucune version Mac n'est encore publiée.")
                } else {
                    state = .idle
                }
                return
            }
            guard http.statusCode == 200 else {
                throw UpdateFailure("Le serveur de mises à jour a répondu avec le code \(http.statusCode).")
            }
            guard data.count <= Self.maxManifestBytes,
                  let manifest = try? MacUpdateManifest.decode(from: data) else {
                throw UpdateFailure("Les informations de mise à jour sont invalides.")
            }
            if MacUpdatePolicy.isNewer(manifest.version, than: currentVersion) {
                logger.notice("Update available: \(manifest.version, privacy: .public)")
                state = .available(manifest)
            } else {
                logger.notice("Already up to date")
                state = .upToDate
            }
        } catch {
            logger.notice("Update check failed: \(error.localizedDescription, privacy: .public)")
            if userInitiated {
                state = .failed(message: (error as? UpdateFailure)?.message
                    ?? "Impossible de vérifier les mises à jour. Vérifie ta connexion.")
            } else {
                state = previous
            }
        }
    }

    // MARK: - Install (user click only)

    func installUpdate() async {
        guard case .available(let manifest) = state else { return }
        guard isSupported else { return }
        guard MacUpdatePolicy.isNewer(manifest.version, than: currentVersion) else {
            state = .upToDate
            return
        }
        guard canInstall() else {
            logger.notice("Install refused: app is busy")
            state = .failed(message: Self.busyMessage)
            return
        }

        // Set synchronously so a second click cannot start a parallel install.
        state = .downloading
        logger.notice("Downloading update \(manifest.version, privacy: .public)")

        var workDirectory: URL?
        defer {
            if let workDirectory { try? FileManager.default.removeItem(at: workDirectory) }
        }

        do {
            let downloaded = try await Self.download()
            state = .installing
            logger.notice("Verifying and unpacking update")
            let prepared = try await Task.detached(priority: .userInitiated) {
                try MacUpdateInstaller.prepare(
                    downloadedFile: downloaded,
                    manifest: manifest,
                    expectedBundleID: Bundle.main.bundleIdentifier,
                    currentVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
                    runningBundleURL: Bundle.main.bundleURL
                )
            }.value
            workDirectory = prepared.workDirectory

            guard canInstall() else {
                logger.notice("Install aborted just before replacement: app is busy")
                state = .failed(message: Self.busyMessage)
                return
            }

            let bundleURL = Bundle.main.bundleURL
            logger.notice("Replacing application bundle")
            do {
                _ = try FileManager.default.replaceItemAt(bundleURL, withItemAt: prepared.appURL)
            } catch {
                logger.notice("Replacement failed: \(error.localizedDescription, privacy: .public)")
                state = .failed(message: "Impossible de remplacer TalkFlow. Vérifie que tu as le droit d'écrire dans le dossier de l'app.")
                return
            }

            do {
                try Self.scheduleRelaunch(of: bundleURL)
            } catch {
                logger.notice("Relaunch scheduling failed: \(error.localizedDescription, privacy: .public)")
                state = .failed(message: "Mise à jour installée. Quitte puis relance TalkFlow pour l'utiliser.")
                return
            }
            logger.notice("Update installed, terminating for relaunch")
            NSApp.terminate(nil)
        } catch {
            logger.notice("Update failed: \(error.localizedDescription, privacy: .public)")
            state = .failed(message: (error as? UpdateFailure)?.message
                ?? "La mise à jour a échoué. Réessaie plus tard.")
        }
    }

    // MARK: - Helpers

    private static func download() async throws -> URL {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 15 * 60
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: archiveURL)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let location: URL
        let response: URLResponse
        do {
            (location, response) = try await session.download(for: request)
        } catch {
            throw UpdateFailure("Le téléchargement de la mise à jour a échoué. Vérifie ta connexion.")
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            try? FileManager.default.removeItem(at: location)
            throw UpdateFailure("Le téléchargement de la mise à jour a échoué.")
        }
        return location
    }

    /// Detached `/bin/sh` that waits (bounded) for this process to exit, then reopens the bundle.
    /// PID and path are positional parameters, never interpolated into the script.
    private static func scheduleRelaunch(of bundleURL: URL) throws {
        let script = """
        pid="$1"; app="$2"; i=0
        while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 100 ]; do sleep 0.2; i=$((i+1)); done
        /usr/bin/open "$app"
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "talkflow-relaunch", String(ProcessInfo.processInfo.processIdentifier), bundleURL.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }
}

/// Error carrying a user-facing French message.
private struct UpdateFailure: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// Off-main-actor work: integrity check, unpack, code-signature and metadata verification.
private enum MacUpdateInstaller {
    struct Prepared: Sendable {
        let workDirectory: URL
        let appURL: URL
    }

    static func prepare(
        downloadedFile: URL,
        manifest: MacUpdateManifest,
        expectedBundleID: String?,
        currentVersion: String,
        runningBundleURL: URL
    ) throws -> Prepared {
        let fileManager = FileManager.default
        defer { try? fileManager.removeItem(at: downloadedFile) }

        // Cheap size check before reading the file into memory.
        let attributes = try? fileManager.attributesOfItem(atPath: downloadedFile.path)
        guard (attributes?[.size] as? NSNumber)?.intValue == manifest.size else {
            throw UpdateFailure("La mise à jour téléchargée est corrompue (taille inattendue).")
        }
        let data = try Data(contentsOf: downloadedFile)
        guard MacUpdatePolicy.archiveMatches(data: data, manifest: manifest) else {
            throw UpdateFailure("La mise à jour téléchargée est corrompue (empreinte invalide).")
        }

        let workDirectory: URL
        do {
            workDirectory = try fileManager.url(
                for: .itemReplacementDirectory,
                in: .userDomainMask,
                appropriateFor: runningBundleURL,
                create: true
            )
        } catch {
            throw UpdateFailure("Impossible de préparer l'installation de la mise à jour.")
        }

        do {
            let archiveURL = workDirectory.appendingPathComponent("TalkFlow-mac.zip")
            let unpackedURL = workDirectory.appendingPathComponent("unpacked", isDirectory: true)
            try data.write(to: archiveURL, options: .atomic)
            try fileManager.createDirectory(at: unpackedURL, withIntermediateDirectories: false)
            try unpack(archive: archiveURL, into: unpackedURL)

            let appURL = unpackedURL.appendingPathComponent("TalkFlow.app", isDirectory: true)
            let values = try? appURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isDirectory == true, values?.isSymbolicLink != true else {
                throw UpdateFailure("L'archive de mise à jour ne contient pas TalkFlow.app.")
            }

            try verifySignature(of: appURL)
            try verifyMetadata(of: appURL, manifest: manifest, expectedBundleID: expectedBundleID, currentVersion: currentVersion)
            return Prepared(workDirectory: workDirectory, appURL: appURL)
        } catch {
            try? fileManager.removeItem(at: workDirectory)
            throw error
        }
    }

    private static func unpack(archive: URL, into directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", archive.path, directory.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw UpdateFailure("Impossible de décompresser la mise à jour.")
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateFailure("Impossible de décompresser la mise à jour.")
        }
    }

    /// The new app must satisfy the running app's own designated requirement, with strict, nested, all-arch validation.
    private static func verifySignature(of appURL: URL) throws {
        let failure = UpdateFailure("La signature de la mise à jour est invalide : installation annulée.")

        var selfCode: SecCode?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let selfCode else { throw failure }
        var selfStatic: SecStaticCode?
        guard SecCodeCopyStaticCode(selfCode, [], &selfStatic) == errSecSuccess, let selfStatic else { throw failure }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(selfStatic, [], &requirement) == errSecSuccess,
              let requirement else { throw failure }

        var newCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &newCode) == errSecSuccess, let newCode else { throw failure }

        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(newCode, flags, requirement) == errSecSuccess else { throw failure }
    }

    private static func verifyMetadata(
        of appURL: URL,
        manifest: MacUpdateManifest,
        expectedBundleID: String?,
        currentVersion: String
    ) throws {
        guard let info = Bundle(url: appURL)?.infoDictionary,
              let bundleID = info["CFBundleIdentifier"] as? String,
              let version = info["CFBundleShortVersionString"] as? String,
              let expectedBundleID, bundleID == expectedBundleID else {
            throw UpdateFailure("La mise à jour ne correspond pas à cette app : installation annulée.")
        }
        guard version == manifest.version, MacUpdatePolicy.isNewer(version, than: currentVersion) else {
            throw UpdateFailure("La version de la mise à jour est inattendue : installation annulée.")
        }
    }
}
