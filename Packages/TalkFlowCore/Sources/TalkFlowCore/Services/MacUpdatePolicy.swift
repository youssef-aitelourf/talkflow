import CryptoKit
import Foundation

/// Manifest published next to the Mac archive (`mac.json` on the rolling `latest` release).
/// The archive URL is intentionally absent: the app hard-codes it and never trusts the manifest for it.
public struct MacUpdateManifest: Codable, Equatable, Sendable {
    public static let maxArchiveSize = 200 * 1024 * 1024

    public let version: String
    public let build: String
    public let sha256: String
    public let size: Int

    public init(version: String, build: String, sha256: String, size: Int) {
        self.version = version
        self.build = build
        self.sha256 = sha256
        self.size = size
    }

    public enum ValidationError: Error, Equatable, Sendable {
        case malformedJSON
        case invalidVersion
        case invalidSHA256
        case invalidSize
    }

    /// Decodes and validates a manifest. The returned `sha256` is lowercase.
    public static func decode(from data: Data) throws -> MacUpdateManifest {
        let raw: MacUpdateManifest
        do {
            raw = try JSONDecoder().decode(MacUpdateManifest.self, from: data)
        } catch {
            throw ValidationError.malformedJSON
        }
        guard MacUpdatePolicy.parseVersion(raw.version) != nil else {
            throw ValidationError.invalidVersion
        }
        let hash = raw.sha256.lowercased()
        guard hash.utf8.count == 64, hash.utf8.allSatisfy(MacUpdatePolicy.isLowerHexDigit) else {
            throw ValidationError.invalidSHA256
        }
        guard raw.size > 0, raw.size <= maxArchiveSize else {
            throw ValidationError.invalidSize
        }
        return MacUpdateManifest(version: raw.version, build: raw.build, sha256: hash, size: raw.size)
    }
}

public enum MacUpdatePolicy {
    /// Parses 1 to 4 dot-separated non-negative integers (ASCII digits only). Returns `nil` when malformed.
    static func parseVersion(_ string: String) -> [Int]? {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
                  let number = Int(part) else { return nil }
            numbers.append(number)
        }
        return numbers
    }

    static func isLowerHexDigit(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x61 && byte <= 0x66)
    }

    /// `true` when `candidate` is strictly newer than `current`. Missing components count as 0; malformed input yields `false`.
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard var lhs = parseVersion(candidate), var rhs = parseVersion(current) else { return false }
        let count = max(lhs.count, rhs.count)
        lhs += Array(repeating: 0, count: count - lhs.count)
        rhs += Array(repeating: 0, count: count - rhs.count)
        for (a, b) in zip(lhs, rhs) where a != b {
            return a > b
        }
        return false
    }

    public static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Checks the downloaded archive against the manifest (size first, then hash).
    public static func archiveMatches(data: Data, manifest: MacUpdateManifest) -> Bool {
        guard data.count == manifest.size else { return false }
        return sha256Hex(of: data) == manifest.sha256.lowercased()
    }
}
