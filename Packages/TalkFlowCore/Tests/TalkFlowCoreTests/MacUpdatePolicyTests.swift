import Foundation
import Testing
@testable import TalkFlowCore

@Suite("MacUpdatePolicy")
struct MacUpdatePolicyTests {
    private let goodHash = String(repeating: "ab", count: 32)

    private func manifestJSON(
        version: String = "0.3.120",
        build: String = "120",
        sha256: String? = nil,
        size: Int = 1234
    ) -> Data {
        let hash = sha256 ?? goodHash
        return Data(#"{"version":"\#(version)","build":"\#(build)","sha256":"\#(hash)","size":\#(size)}"#.utf8)
    }

    // MARK: Version comparison

    @Test func numericComparisonNotLexicographic() {
        #expect(MacUpdatePolicy.isNewer("0.3.10", than: "0.3.9"))
        #expect(!MacUpdatePolicy.isNewer("0.3.9", than: "0.3.10"))
    }

    @Test func equalIsNotNewer() {
        #expect(!MacUpdatePolicy.isNewer("0.3.120", than: "0.3.120"))
    }

    @Test func olderIsNotNewer() {
        #expect(!MacUpdatePolicy.isNewer("0.2.999", than: "0.3.0"))
    }

    @Test func missingComponentsAreZero() {
        #expect(!MacUpdatePolicy.isNewer("1.0", than: "1.0.0"))
        #expect(!MacUpdatePolicy.isNewer("1.0.0", than: "1"))
        #expect(MacUpdatePolicy.isNewer("1.0.1", than: "1"))
        #expect(MacUpdatePolicy.isNewer("2", than: "1.9.9.9"))
    }

    @Test(arguments: ["", "abc", "1..2", "1.2.3.4.5", "-1.0", "1.0-beta", " 1.0", "1.٣"])
    func malformedVersionIsNeverNewer(_ bad: String) {
        #expect(!MacUpdatePolicy.isNewer(bad, than: "0.0.1"))
        #expect(!MacUpdatePolicy.isNewer("9.9.9", than: bad))
    }

    // MARK: Manifest

    @Test func decodesValidManifestAndNormalizesHash() throws {
        let upper = goodHash.uppercased()
        let manifest = try MacUpdateManifest.decode(from: manifestJSON(sha256: upper))
        #expect(manifest.version == "0.3.120")
        #expect(manifest.build == "120")
        #expect(manifest.sha256 == goodHash)
        #expect(manifest.size == 1234)
    }

    @Test func rejectsBadVersion() {
        for version in ["", "x", "1.2.3.4.5", "1..2", "-1.0"] {
            #expect(throws: MacUpdateManifest.ValidationError.invalidVersion) {
                try MacUpdateManifest.decode(from: manifestJSON(version: version))
            }
        }
    }

    @Test func rejectsBadHash() {
        let bad = [
            String(repeating: "a", count: 63),
            String(repeating: "a", count: 65),
            String(repeating: "g", count: 64),
            "",
        ]
        for hash in bad {
            #expect(throws: MacUpdateManifest.ValidationError.invalidSHA256) {
                try MacUpdateManifest.decode(from: manifestJSON(sha256: hash))
            }
        }
    }

    @Test func rejectsBadSize() {
        for size in [0, -5, MacUpdateManifest.maxArchiveSize + 1] {
            #expect(throws: MacUpdateManifest.ValidationError.invalidSize) {
                try MacUpdateManifest.decode(from: manifestJSON(size: size))
            }
        }
        #expect(throws: Never.self) {
            try MacUpdateManifest.decode(from: manifestJSON(size: MacUpdateManifest.maxArchiveSize))
        }
    }

    @Test func rejectsMalformedJSON() {
        #expect(throws: MacUpdateManifest.ValidationError.malformedJSON) {
            try MacUpdateManifest.decode(from: Data("not json".utf8))
        }
        #expect(throws: MacUpdateManifest.ValidationError.malformedJSON) {
            try MacUpdateManifest.decode(from: Data(#"{"version":"1.0"}"#.utf8))
        }
    }

    // MARK: Archive verification

    @Test func sha256OfKnownInput() {
        #expect(MacUpdatePolicy.sha256Hex(of: Data("abc".utf8))
            == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test func archiveMatchesWhenSizeAndHashAgree() {
        let data = Data("archive".utf8)
        let manifest = MacUpdateManifest(
            version: "1.0.0", build: "1",
            sha256: MacUpdatePolicy.sha256Hex(of: data), size: data.count
        )
        #expect(MacUpdatePolicy.archiveMatches(data: data, manifest: manifest))
    }

    @Test func archiveRejectsHashMismatch() {
        let data = Data("archive".utf8)
        let manifest = MacUpdateManifest(version: "1.0.0", build: "1", sha256: goodHash, size: data.count)
        #expect(!MacUpdatePolicy.archiveMatches(data: data, manifest: manifest))
    }

    @Test func archiveRejectsSizeMismatch() {
        let data = Data("archive".utf8)
        let manifest = MacUpdateManifest(
            version: "1.0.0", build: "1",
            sha256: MacUpdatePolicy.sha256Hex(of: data), size: data.count + 1
        )
        #expect(!MacUpdatePolicy.archiveMatches(data: data, manifest: manifest))
    }
}
