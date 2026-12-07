import Foundation
import TalkFlowCore

/// First-launch local helper:
/// 1. Imports API keys from a local developer `.env` file into macOS Keychain ONCE if Keychain is empty
///    (never logs or embeds secrets in the compiled app).
/// 2. Reads macOS's user spelling dictionary (`~/Library/Spelling/LocalDictionary`) on demand for 1-click import.
enum MacLocalBootstrap {
    static func bootstrapHostedAPIFromLocalEnvIfNeeded(
        secretStore: any SecretStoring,
        settings: inout TranscriptionSettings
    ) {
        let envPaths = candidateEnvPaths()
        for path in envPaths {
            guard let contents = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            let values = parseDotEnv(contents)

            if let apiToken = values["TALKFLOW_API_TOKEN"],
               !apiToken.isEmpty,
               ((try? secretStore.readSecret(for: TranscriptionProvider.hostedAPI.keychainAccount)) ?? "").isEmpty {
                try? secretStore.saveSecret(apiToken, for: TranscriptionProvider.hostedAPI.keychainAccount)
            }

            if let apiURL = values["TALKFLOW_API_URL"],
               !apiURL.isEmpty,
               settings.hostedAPIBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                   || settings.hostedAPIBaseURL == TranscriptionSettings.defaultHostedAPIBaseURL
                   || settings.hostedAPIBaseURL.contains(".sslip.io") {
                settings.hostedAPIBaseURL = apiURL
            }
            return
        }
    }

    /// Reads custom words learned on this Mac (`~/Library/Spelling/LocalDictionary`).
    static func readMacOSLocalDictionaryWords() -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let paths = [
            home.appendingPathComponent("Library/Spelling/LocalDictionary"),
            home.appendingPathComponent("Library/Spelling/fr"),
            home.appendingPathComponent("Library/Spelling/en"),
        ]
        var seen = Set<String>()
        var result: [String] = []
        for url in paths {
            guard let raw = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for line in raw.components(separatedBy: .newlines) {
                let word = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard word.count >= 2, !word.contains(" ") else { continue }
                let lower = word.lowercased()
                if seen.insert(lower).inserted {
                    result.append(word)
                }
            }
        }
        return result
    }

    private static func candidateEnvPaths() -> [String] {
        var paths: [String] = []
        if let custom = ProcessInfo.processInfo.environment["TALKFLOW_ENV_PATH"], !custom.isEmpty {
            paths.append(custom)
        }
        let cwd = FileManager.default.currentDirectoryPath
        paths.append("\(cwd)/.env")
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        paths.append("\(home)/documents/projets/whispr-flow/.env")
        paths.append("\(home)/Documents/Projets/whispr-flow/.env")
        paths.append("\(home)/.config/talkflow/.env")
        return paths
    }

    private static func parseDotEnv(_ content: String) -> [String: String] {
        var dict: [String: String] = [:]
        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"), let eq = line.firstIndex(of: "=") else {
                continue
            }
            let key = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
            var val = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if (val.hasPrefix("\"") && val.hasSuffix("\"")) || (val.hasPrefix("'") && val.hasSuffix("'")) {
                val = String(val.dropFirst().dropLast())
            }
            if !key.isEmpty && !val.isEmpty {
                dict[key] = val
            }
        }
        return dict
    }
}
