import Foundation

/// Read-only, memory-mapped (`mmap`) compact frequency dictionary with precomputed SymSpell delete index.
///
/// Design constraints:
/// - Zero heap dictionaries (`[String: Int]` is never materialized).
/// - Backed by `Data(contentsOf: url, options: .alwaysMapped)` so pages are clean, file-backed memory
///   (~0 bytes of dirty RAM under iOS Keyboard Extension Jetsam limits).
/// - O(log N) exact lookup, folded lookup, prefix completions, and SymSpell candidate generation.
public final class CompactFrequencyDictionary: @unchecked Sendable {
    public struct Entry: Equatable, Sendable {
        public let word: String
        public let zipf: Float
        public let zipfByte: UInt8

        public init(word: String, zipfByte: UInt8) {
            self.word = word
            self.zipfByte = zipfByte
            self.zipf = Float(zipfByte) / 32.0
        }

        /// Natural log probability `ln P(word | lang)` derived from Zipf frequency (`log10(freq_per_billion)`).
        public var logProbability: Double {
            (Double(zipf) - 9.0) * 2.302585092994046
        }
    }

    private let data: Data
    public let wordCount: Int
    private let wordIndexOffset: Int
    private let wordBlobOffset: Int
    private let deleteCount: Int
    private let deleteIndexOffset: Int
    private let postingOffset: Int

    public var mappedByteCount: Int { data.count }

    public init?(url: URL) {
        guard let mapped = try? Data(contentsOf: url, options: [.alwaysMapped]) else {
            return nil
        }
        guard mapped.count >= 40 else { return nil }
        guard mapped[0] == 0x54, mapped[1] == 0x46, mapped[2] == 0x44, mapped[3] == 0x31 else {
            // Magic "TFD1"
            return nil
        }

        let version = Self.readUInt32(in: mapped, at: 4)
        guard version == 1 else { return nil }

        let wCount = Int(Self.readUInt32(in: mapped, at: 8))
        let wIdxOff = Int(Self.readUInt32(in: mapped, at: 12))
        let wBlobOff = Int(Self.readUInt32(in: mapped, at: 16))
        let dCount = Int(Self.readUInt32(in: mapped, at: 20))
        let dIdxOff = Int(Self.readUInt32(in: mapped, at: 24))
        let pOff = Int(Self.readUInt32(in: mapped, at: 28))

        guard wCount > 0,
              wIdxOff >= 40,
              wBlobOff >= wIdxOff + wCount * 4,
              dIdxOff >= wBlobOff,
              pOff >= dIdxOff + dCount * 8,
              pOff <= mapped.count
        else {
            return nil
        }

        self.data = mapped
        self.wordCount = wCount
        self.wordIndexOffset = wIdxOff
        self.wordBlobOffset = wBlobOff
        self.deleteCount = dCount
        self.deleteIndexOffset = dIdxOff
        self.postingOffset = pOff
    }

    /// Loads the bundled FR (`"fr"`) or EN (`"en"`) `.tfd` dictionary via `mmap`.
    public static func loadBundled(languageCode: String) -> CompactFrequencyDictionary? {
        guard let url = bundledDictionaryURL(languageCode: languageCode) else {
            return nil
        }
        return CompactFrequencyDictionary(url: url)
    }

    private static func bundledDictionaryURL(languageCode: String) -> URL? {
        #if SWIFT_PACKAGE
        if let url = Bundle.module.url(
            forResource: languageCode,
            withExtension: "tfd",
            subdirectory: "Dictionaries"
        ) {
            return url
        }
        if let url = Bundle.module.url(forResource: languageCode, withExtension: "tfd") {
            return url
        }
        #endif

        // Fallback search for host app / extension bundles
        let candidateBundles = [Bundle.main] + Bundle.allBundles + Bundle.allFrameworks
        for bundle in candidateBundles {
            if let url = bundle.url(forResource: languageCode, withExtension: "tfd", subdirectory: "Dictionaries") {
                return url
            }
            if let url = bundle.url(forResource: languageCode, withExtension: "tfd") {
                return url
            }
        }
        return nil
    }

    // MARK: - Exact & Folded Lookups

    /// Exact (case-insensitive, accent-sensitive) Zipf lookup. Returns `0` when absent.
    public func zipfFrequency(of word: String) -> Float {
        guard let entry = exactEntry(for: word) else { return 0 }
        return entry.zipf
    }

    /// Returns exact matching entry (lowercased, accent-preserving).
    public func exactEntry(for word: String) -> Entry? {
        let lower = word.lowercased()
        let foldedBytes = Self.foldASCIIBytes(lower)
        guard !foldedBytes.isEmpty else { return nil }
        let targetUTF8 = Array(lower.utf8)

        return data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return nil }
            let startIdx = lowerBoundFolded(foldedBytes, base: base)
            var idx = startIdx
            while idx < wordCount {
                let cmp = compareFolded(at: idx, with: foldedBytes, base: base)
                if cmp != 0 { break }
                if let entry = readEntryIfUTF8Matches(at: idx, targetUTF8: targetUTF8, base: base) {
                    return entry
                }
                idx += 1
            }
            return nil
        }
    }

    /// Returns all dictionary entries sharing the same ASCII-folded form (e.g. `"desole"` -> `["désolé"]`, `"ou"` -> `["ou", "où"]`).
    public func foldedMatches(for word: String) -> [Entry] {
        let foldedBytes = Self.foldASCIIBytes(word)
        guard !foldedBytes.isEmpty else { return [] }

        return data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return [] }
            let startIdx = lowerBoundFolded(foldedBytes, base: base)
            var results: [Entry] = []
            var idx = startIdx
            while idx < wordCount {
                if compareFolded(at: idx, with: foldedBytes, base: base) != 0 { break }
                if let entry = readEntry(at: idx, base: base) {
                    results.append(entry)
                }
                idx += 1
            }
            return results.sorted { $0.zipfByte > $1.zipfByte }
        }
    }

    // MARK: - Frequency-Ranked Prefix Completions

    /// Returns top prefix completions ranked by Zipf frequency descending (not alphabetical!).
    public func completions(forPrefix prefix: String, limit: Int = 6, maxScan: Int = 180) -> [Entry] {
        let foldedPrefix = Self.foldASCIIBytes(prefix)
        guard foldedPrefix.count >= 2, limit > 0 else { return [] }
        let lowerPrefix = prefix.lowercased()

        return data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return [] }
            let startIdx = lowerBoundFolded(foldedPrefix, base: base)
            var top: [Entry] = []
            top.reserveCapacity(limit + 1)

            var idx = startIdx
            var scanned = 0
            while idx < wordCount && scanned < maxScan {
                if !hasFoldedPrefix(at: idx, prefix: foldedPrefix, base: base) {
                    break
                }
                scanned += 1
                let blobOff = entryBlobOffset(at: idx, base: base)
                let fLen = Int(base.load(fromByteOffset: blobOff, as: UInt8.self))
                if fLen > foldedPrefix.count {
                    let zByte = base.load(fromByteOffset: blobOff + 2, as: UInt8.self)
                    // Fast reject if top buffer is already full with higher-frequency entries
                    if top.count < limit || zByte > (top.last?.zipfByte ?? 0) {
                        if let entry = readEntry(at: idx, base: base), entry.word != lowerPrefix {
                            insertTop(&top, entry: entry, limit: limit)
                        }
                    }
                }
                idx += 1
            }
            return top
        }
    }

    // MARK: - SymSpell Candidate Generation (Edit Distance <= 2)

    /// Generates spelling candidates from the precomputed SymSpell delete index (folded exact + delete-1 + delete-2).
    /// Returns unique dictionary entries sorted by Zipf descending.
    public func symSpellCandidates(for word: String, maxDistance: Int = 2, maxCandidates: Int = 24) -> [Entry] {
        let folded = Self.foldASCIIBytes(word)
        guard !folded.isEmpty else { return [] }

        var seenIndices = Set<UInt16>()
        seenIndices.reserveCapacity(32)
        var results: [Entry] = []
        results.reserveCapacity(min(maxCandidates, 32))

        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }

            func collect(wordIdx: UInt16) {
                guard seenIndices.insert(wordIdx).inserted else { return }
                if let entry = readEntry(at: Int(wordIdx), base: base) {
                    results.append(entry)
                }
            }

            func collectDeleteHash(_ bytes: [UInt8]) {
                guard !bytes.isEmpty else { return }
                let h = Self.fnv1a32(bytes)
                lookupDeleteBucket(hash: h, base: base) { wordIdx in
                    collect(wordIdx: wordIdx)
                }
            }

            // 1. Folded exact matches (handles missing accents like "verifie" -> "vérifie", "desole" -> "désolé")
            let exactStart = lowerBoundFolded(folded, base: base)
            var eIdx = exactStart
            while eIdx < wordCount && compareFolded(at: eIdx, with: folded, base: base) == 0 {
                collect(wordIdx: UInt16(eIdx))
                eIdx += 1
            }

            // 2. Direct hash lookup (handles missing apostrophes/hyphens like "cest" -> "c'est", and typed == delete1(dict))
            let prefix1 = folded.count > 10 ? Array(folded.prefix(10)) : folded
            collectDeleteHash(folded)
            if prefix1.count != folded.count {
                collectDeleteHash(prefix1)
            }

            // 3. Delete-1 of typed word (matches dict exact, dict delete-1 -> substitutions & adjacent transpositions)
            if maxDistance >= 1 && prefix1.count >= 2 {
                var d1Buf: [UInt8] = []
                d1Buf.reserveCapacity(prefix1.count - 1)
                for i in 0..<prefix1.count {
                    d1Buf.removeAll(keepingCapacity: true)
                    for k in 0..<prefix1.count where k != i {
                        d1Buf.append(prefix1[k])
                    }
                    // Check if d1 is itself an exact folded dictionary word (1 insertion typo in typed word)
                    let sIdx = lowerBoundFolded(d1Buf, base: base)
                    var cIdx = sIdx
                    while cIdx < wordCount && compareFolded(at: cIdx, with: d1Buf, base: base) == 0 {
                        collect(wordIdx: UInt16(cIdx))
                        cIdx += 1
                    }
                    // Check delete bucket (substitutions & transpositions)
                    collectDeleteHash(d1Buf)
                }
            }

            // 4. Delete-2 of typed word (handles 2-edit typos on common words like "prochiakn" -> "prochain")
            if maxDistance >= 2 && folded.count >= 4 {
                let prefix2 = folded.count > 6 ? Array(folded.prefix(6)) : folded
                var d2Buf: [UInt8] = []
                d2Buf.reserveCapacity(prefix2.count - 2)
                for i in 0..<prefix2.count {
                    for j in (i + 1)..<prefix2.count {
                        d2Buf.removeAll(keepingCapacity: true)
                        for k in 0..<prefix2.count where k != i && k != j {
                            d2Buf.append(prefix2[k])
                        }
                        if d2Buf.count >= 2 {
                            collectDeleteHash(d2Buf)
                        }
                    }
                }
            }
        }

        if results.count > maxCandidates {
            // Closest first, then most frequent: a 1-edit "typed" must not be pushed out by frequent 2-edit words.
            let typed = word.lowercased()
            let edits = Dictionary(results.map { ($0.word, Self.damerauLevenshteinEdits(typed, $0.word)) }, uniquingKeysWith: { a, _ in a })
            results.sort {
                let l = edits[$0.word] ?? Int.max, r = edits[$1.word] ?? Int.max
                return l != r ? l < r : $0.zipfByte > $1.zipfByte
            }
            return Array(results.prefix(maxCandidates))
        }
        return results
    }

    /// Checks whether `word` is within 1 edit of any frequent dictionary word (used by P6 to prevent learning typos).
    public func isNearFrequentWord(_ word: String, minZipf: Float = 4.0) -> Bool {
        let lower = word.lowercased()
        let candidates = symSpellCandidates(for: lower, maxDistance: 1, maxCandidates: 16)
        for candidate in candidates {
            guard candidate.zipf >= minZipf else { continue }
            guard candidate.word != lower else { continue }
            if Self.damerauLevenshteinEdits(lower, candidate.word) <= 1 {
                return true
            }
        }
        return false
    }

    // MARK: - Low-Level Binary Readers (Zero Allocation)

    private func entryBlobOffset(at index: Int, base: UnsafeRawPointer) -> Int {
        let rel = Int(base.loadUnaligned(fromByteOffset: wordIndexOffset + index * 4, as: UInt32.self).littleEndian)
        return wordBlobOffset + rel
    }

    private func compareFolded(at index: Int, with key: [UInt8], base: UnsafeRawPointer) -> Int {
        let off = entryBlobOffset(at: index, base: base)
        let fLen = Int(base.load(fromByteOffset: off, as: UInt8.self))
        let fStart = off + 3
        let minLen = min(fLen, key.count)
        for i in 0..<minLen {
            let a = base.load(fromByteOffset: fStart + i, as: UInt8.self)
            let b = key[i]
            if a != b {
                return a < b ? -1 : 1
            }
        }
        if fLen == key.count { return 0 }
        return fLen < key.count ? -1 : 1
    }

    private func hasFoldedPrefix(at index: Int, prefix: [UInt8], base: UnsafeRawPointer) -> Bool {
        let off = entryBlobOffset(at: index, base: base)
        let fLen = Int(base.load(fromByteOffset: off, as: UInt8.self))
        guard fLen >= prefix.count else { return false }
        let fStart = off + 3
        for i in 0..<prefix.count {
            if base.load(fromByteOffset: fStart + i, as: UInt8.self) != prefix[i] {
                return false
            }
        }
        return true
    }

    private func lowerBoundFolded(_ key: [UInt8], base: UnsafeRawPointer) -> Int {
        var lo = 0
        var hi = wordCount
        while lo < hi {
            let mid = lo + ((hi - lo) >> 1)
            if compareFolded(at: mid, with: key, base: base) < 0 {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo
    }

    private func readEntry(at index: Int, base: UnsafeRawPointer) -> Entry? {
        let off = entryBlobOffset(at: index, base: base)
        let fLen = Int(base.load(fromByteOffset: off, as: UInt8.self))
        let wLen = Int(base.load(fromByteOffset: off + 1, as: UInt8.self))
        let zByte = base.load(fromByteOffset: off + 2, as: UInt8.self)
        let wStart = off + 3 + fLen
        guard wStart + wLen <= data.count else { return nil }
        let ptr = base.advanced(by: wStart).assumingMemoryBound(to: UInt8.self)
        let buf = UnsafeBufferPointer(start: ptr, count: wLen)
        let str = String(decoding: buf, as: UTF8.self)
        return Entry(word: str, zipfByte: zByte)
    }

    private func readEntryIfUTF8Matches(at index: Int, targetUTF8: [UInt8], base: UnsafeRawPointer) -> Entry? {
        let off = entryBlobOffset(at: index, base: base)
        let fLen = Int(base.load(fromByteOffset: off, as: UInt8.self))
        let wLen = Int(base.load(fromByteOffset: off + 1, as: UInt8.self))
        guard wLen == targetUTF8.count else { return nil }
        let wStart = off + 3 + fLen
        guard wStart + wLen <= data.count else { return nil }
        for i in 0..<wLen {
            if base.load(fromByteOffset: wStart + i, as: UInt8.self) != targetUTF8[i] {
                return nil
            }
        }
        let zByte = base.load(fromByteOffset: off + 2, as: UInt8.self)
        let str = String(decoding: targetUTF8, as: UTF8.self)
        return Entry(word: str, zipfByte: zByte)
    }

    private func lookupDeleteBucket(hash: UInt32, base: UnsafeRawPointer, body: (UInt16) -> Void) {
        var lo = 0
        var hi = deleteCount
        while lo < hi {
            let mid = lo + ((hi - lo) >> 1)
            let h = base.loadUnaligned(fromByteOffset: deleteIndexOffset + mid * 8, as: UInt32.self).littleEndian
            if h < hash {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        guard lo < deleteCount else { return }
        let foundHash = base.loadUnaligned(fromByteOffset: deleteIndexOffset + lo * 8, as: UInt32.self).littleEndian
        guard foundHash == hash else { return }

        let meta = base.loadUnaligned(fromByteOffset: deleteIndexOffset + lo * 8 + 4, as: UInt32.self).littleEndian
        let start = Int(meta >> 8)
        let count = Int(meta & 0xFF)
        let byteStart = postingOffset + start * 2
        guard byteStart + count * 2 <= data.count else { return }
        for i in 0..<count {
            let wIdx = base.loadUnaligned(fromByteOffset: byteStart + i * 2, as: UInt16.self).littleEndian
            body(wIdx)
        }
    }

    private func insertTop(_ top: inout [Entry], entry: Entry, limit: Int) {
        var pos = top.count
        while pos > 0 && top[pos - 1].zipfByte < entry.zipfByte {
            pos -= 1
        }
        if pos < limit {
            top.insert(entry, at: pos)
            if top.count > limit {
                top.removeLast()
            }
        }
    }

    // MARK: - Helpers

    private static func readUInt32(in data: Data, at offset: Int) -> UInt32 {
        data.withUnsafeBytes { raw in
            raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian
        }
    }

    public static func foldASCIIBytes(_ word: String) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(word.utf8.count)
        let lowered = word.lowercased()
        for scalar in lowered.unicodeScalars {
            let v = scalar.value
            if v < 128 {
                out.append(UInt8(v))
            } else {
                switch scalar {
                case "à", "á", "â", "ã", "ä", "å": out.append(0x61) // a
                case "ç": out.append(0x63) // c
                case "è", "é", "ê", "ë": out.append(0x65) // e
                case "ì", "í", "î", "ï": out.append(0x69) // i
                case "ñ": out.append(0x6E) // n
                case "ò", "ó", "ô", "õ", "ö": out.append(0x6F) // o
                case "ù", "ú", "û", "ü": out.append(0x75) // u
                case "ý", "ÿ": out.append(0x79) // y
                case "œ":
                    out.append(0x6F)
                    out.append(0x65)
                case "æ":
                    out.append(0x61)
                    out.append(0x65)
                case "\u{2019}", "\u{2018}":
                    out.append(0x27) // '
                default:
                    let folded = String(scalar).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
                    for b in folded.utf8 where b < 128 {
                        out.append(b)
                    }
                }
            }
        }
        return out
    }

    public static func fnv1a32(_ bytes: [UInt8]) -> UInt32 {
        var h: UInt32 = 0x811C_9DC5
        for b in bytes {
            h ^= UInt32(b)
            h = h &* 0x0100_0193
        }
        return h
    }

    /// Standard unweighted Damerau-Levenshtein edit count (diacritic-folded).
    public static func damerauLevenshteinEdits(_ lhs: String, _ rhs: String) -> Int {
        let a = foldASCIIBytes(lhs)
        let b = foldASCIIBytes(rhs)
        let m = a.count
        let n = b.count
        if m == 0 { return n }
        if n == 0 { return m }
        if abs(m - n) > 3 { return abs(m - n) }

        let stride = n + 1
        var dp = [Int](repeating: 0, count: (m + 1) * stride)
        for i in 1...m { dp[i * stride] = i }
        for j in 1...n { dp[j] = j }

        for i in 1...m {
            for j in 1...n {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                var best = min(
                    dp[(i - 1) * stride + j] + 1,
                    dp[i * stride + (j - 1)] + 1,
                    dp[(i - 1) * stride + (j - 1)] + cost
                )
                if i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1] {
                    best = min(best, dp[(i - 2) * stride + (j - 2)] + 1)
                }
                dp[i * stride + j] = best
            }
        }
        return dp[m * stride + n]
    }
}
