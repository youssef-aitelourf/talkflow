import Foundation

/// Reads macOS's user spelling dictionary (`~/Library/Spelling/LocalDictionary`) on demand for 1-click import.
enum MacLocalBootstrap {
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
}
