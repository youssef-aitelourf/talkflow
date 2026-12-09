import Foundation

/// Filters candidate words before they can be learned into `KeyboardVocabularyStore`, user bigrams,
/// or `UITextChecker.learnWord`.
///
/// Mirrors Apple's modern keyboard philosophy while protecting privacy:
/// - Everyday conversational swear words (FR/EN) are NOT blocked if the user genuinely uses them.
/// - Explicit adult/NSFW terms & domains (matched via precomputed 64-bit FNV-1a hashes so no raw
///   explicit strings live in UI or source) are NEVER learned or suggested.
/// - "Weird" non-words (URLs, handles, digits, symbols, chaotic alternating case, 3+ repeated
///   identical letters like "aaaaah", or unpronounceable long consonant clusters) are rejected.
public enum VocabularyLearningFilter {
    /// Returns `true` when `word` is safe and structurally sound enough to be learned.
    /// - Parameters:
    ///   - word: Raw candidate token.
    ///   - explicit: `true` when explicitly confirmed by user (`"word"` tap or Backspace undo),
    ///     `false` for passive typing. Explicit adult/NSFW terms and structural junk (URLs, digits,
    ///     symbols) remain blocked even when `explicit == true`.
    public static func isEligibleForLearning(_ word: String, explicit: Bool = false) -> Bool {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        let maxLen = explicit ? 28 : 24
        guard trimmed.count >= 2, trimmed.count <= maxLen else { return false }

        // Never learn tokens containing digits or non-word symbols (URLs, domains, handles, hashes)
        var letterCount = 0
        var hasLeadingOrTrailingSeparator = false
        for (idx, ch) in trimmed.enumerated() {
            if ch.isLetter {
                letterCount += 1
            } else if ch == "'" || ch == "\u{2019}" || ch == "-" {
                if idx == 0 || idx == trimmed.count - 1 {
                    hasLeadingOrTrailingSeparator = true
                }
            } else {
                return false
            }
        }
        guard letterCount >= 2, !hasLeadingOrTrailingSeparator else { return false }

        // Block sensitive/explicit terms unconditionally (both passive & explicit)
        if isBlockedSensitiveTerm(trimmed) {
            return false
        }

        // Reject excessive identical consecutive letters (e.g., "aaaaah", "mdrrrr", "noooo")
        if hasExcessiveRepetition(trimmed) {
            return false
        }

        // Reject chaotic alternating case (e.g. "aBcDeF" / "hElLo" -> > 2 case transitions)
        if hasChaoticCasing(trimmed) {
            return false
        }

        // Reject long unpronounceable consonant-only gibberish (e.g. "sdfghjk", "xqzwtr")
        if !explicit && isUnpronounceableGibberish(trimmed) {
            return false
        }

        return true
    }

    /// Returns `true` if `word` (or a simple singular/inflected base of it) matches the hashed
    /// explicit/adult blocklist. Never returns `true` for everyday conversational swear words.
    public static func isBlockedSensitiveTerm(_ word: String) -> Bool {
        let folded = foldASCII(word)
        guard folded.count >= 3 else { return false }

        if blockedHashes.contains(fnv1a64(folded)) {
            return true
        }

        // Strip simple trailing 's' / 'e' / 'es' / 'ed' / 'ing' to catch plurals & inflections
        let suffixes = ["ing", "es", "ed", "s"]
        for suffix in suffixes where folded.count > suffix.count + 2 && folded.hasSuffix(suffix) {
            let stem = String(folded.dropLast(suffix.count))
            if blockedHashes.contains(fnv1a64(stem)) {
                return true
            }
        }

        // Check hyphenated/apostrophe sub-parts (e.g. "l'..." or "xxx-...")
        let parts = folded.split { $0 == "-" || $0 == "'" }
        if parts.count > 1 {
            for part in parts where part.count >= 3 {
                if blockedHashes.contains(fnv1a64(String(part))) {
                    return true
                }
            }
        }

        return false
    }

    private static func hasExcessiveRepetition(_ word: String) -> Bool {
        var prev: Character?
        var run = 0
        for ch in word.lowercased() {
            if ch == prev {
                run += 1
                if run >= 3 { return true }
            } else {
                prev = ch
                run = 1
            }
        }
        return false
    }

    private static func hasChaoticCasing(_ word: String) -> Bool {
        let letters = word.filter(\.isLetter)
        guard letters.count >= 4 else { return false }
        var transitions = 0
        var lastUpper: Bool?
        for ch in letters {
            let isUpper = ch.isUppercase
            if let prev = lastUpper, prev != isUpper {
                transitions += 1
            }
            lastUpper = isUpper
        }
        // Standard forms: "hello" (0), "Hello" (1), "HELLO" (0), "iPhone" (2), "OpenRouter" (3 -> cap at 3 for explicit-like camelCase)
        return transitions > 3
    }

    private static func isUnpronounceableGibberish(_ word: String) -> Bool {
        let folded = foldASCII(word).filter(\.isLetter)
        guard folded.count >= 5 else { return false }
        let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y"]
        var hasVowel = false
        var consonantRun = 0
        for ch in folded {
            if vowels.contains(ch) {
                hasVowel = true
                consonantRun = 0
            } else {
                consonantRun += 1
                if consonantRun >= 6 {
                    return true
                }
            }
        }
        return !hasVowel
    }

    private static func foldASCII(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func fnv1a64(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return hash
    }

    // Precomputed FNV-1a 64-bit hashes of explicit adult/NSFW terms & domains (FR/EN).
    private static let blockedHashes: Set<UInt64> = [
        0x00521e6927abbdc0, 0x00ef32288a1656c5, 0x00f1f261beed9d93, 0x00f2741d0bcdb615,
        0x0896f29c2d48189a, 0x0919d9b27455e24e, 0x0aa71d54deb86a20, 0x0bb8f591194ef325,
        0x0ca7bf78616c32cf, 0x11d33c4d354e3f7b, 0x12fd3c16192c8bfd, 0x1563d3f202b3e075,
        0x1aebe9b8b10efc87, 0x1e359bef2e850857, 0x1f5bfdab5ea911a9, 0x205e3eae084b3a8f,
        0x20dc3ebadd01b484, 0x24747ca7e95814aa, 0x24d895bd55a548f1, 0x24f7de51f42cb891,
        0x26677c6bb6d9f420, 0x26a61fe3c6296878, 0x275d0b75bd956312, 0x27db0c822ec8b44e,
        0x2885490179cf250f, 0x2a60b28be8f32b9f, 0x2d92efa821c2a4a5, 0x2ebf0b315b61983b,
        0x3059a47b3d25a29b, 0x341605b02928e574, 0x34be948e5844ec1c, 0x3ac042cdb7ef77b2,
        0x3c97b1692c6335d3, 0x42e67a6e55332d70, 0x42fcb5821a01e14a, 0x432b1a3b1589e601,
        0x432b1e3b1589eccd, 0x458468193a7824c6, 0x46f9272971b6f2f1, 0x480052bb0ba30639,
        0x481a74cf3f94d01e, 0x486dff460162043d, 0x48a48eef89ed4c9c, 0x48adfbae3a29c0e9,
        0x49847dba480aed35, 0x4bd7529e0326fb83, 0x4c6d7290acc036bf, 0x5088445ccbd1b6e0,
        0x5203ae13152fe919, 0x52de1dbb573cb772, 0x53a14ede33931098, 0x548f94dddc3013e5,
        0x56b6422354ca9211, 0x57544099439df70b, 0x582afab29d0a0d80, 0x58ace46ae47e6724,
        0x5b1b9854c60a18b5, 0x5c61a44c47e93a33, 0x5c6874a91ee0d808, 0x5cae1dc75e509447,
        0x6295c283dec09d6b, 0x65a266416597fdc3, 0x69b277420c5164df, 0x6acf1218f748a0db,
        0x6c401040334690f5, 0x6c75060e27584331, 0x6d5e262781b042f6, 0x6d97c944092ff7c8,
        0x6defb4d471c55bac, 0x6f59918485a380d8, 0x6fec279a586dba5c, 0x70c3e0520997aabb,
        0x749765628178dd5c, 0x74dca885f83e6b65, 0x751c24ef5fd23b69, 0x75f45f9b951ac3a8,
        0x76034551f705dc81, 0x7d735e9b9905a7b7, 0x7f742190086e20d0, 0x873d68215e811fc9,
        0x886dfdba46fad149, 0x8960bcd0c2915098, 0x8ad00316a0530f30, 0x8afa2cb2bde1c3f1,
        0x8be8fcba55197eec, 0x8c2cf10da8936508, 0x8e72898dc27f9379, 0x918750ea74f92d52,
        0x9256d4df95551806, 0x93cbdebdaed73208, 0x963f8b588dd6075c, 0x96b9a783b558336b,
        0x9888daf8b29c6288, 0x9bb1065459609243, 0x9c3116efef694f06, 0x9d0af7720ebd9868,
        0x9eb293ece3652749, 0x9fad3a90563e0eb2, 0xa33b8bfd0330cd2d, 0xa396d87cac604dbf,
        0xa75cf7d32f20670a, 0xa92c2e56f9930cb6, 0xa9f02cda78ee7682, 0xace725b12f0531bc,
        0xad615bab371474a4, 0xaf02b677c97d9dd5, 0xaffd789348e62053, 0xb0e384ee97c263f3,
        0xb1eed7f7d3425817, 0xb20c47ef826bf0d9, 0xb3b268b741344f35, 0xb5047cfc5b926002,
        0xb53778fc5bbdb2cf, 0xb5e10f9978f625e5, 0xb616198faa12bc36, 0xb664ae174d2a46f9,
        0xb7ff8c018f8a70dd, 0xbb60db445fbf5155, 0xbcdc5e7ab13b0979, 0xbd0899cbfa58117f,
        0xbfdc150cec0b359f, 0xbff7b2198029378f, 0xc1d4e13b1408ea6c, 0xc3ad7e8bfec7f799,
        0xc3c3013572754e05, 0xc8751e5c7ddf25b5, 0xc9d6ad0f337627c1, 0xca0cf512f8c008d4,
        0xca19a5247ce9e9a4, 0xce523be716469cbc, 0xcf25a0cc075b70ef, 0xd1c0c512e5a5edeb,
        0xd56c95695e363268, 0xd63bd81a0d96b155, 0xda5524a2a79516c1, 0xda9bb594658a59c6,
        0xdcb98618fee01108, 0xdd68eec1f0ef1e89, 0xddf9096410410b5a, 0xde87d179d2620cc4,
        0xded7399bd0c75baf, 0xe05848cd73deb7a4, 0xe0ec36c7fd2599ad, 0xe0f0c58862cd1066,
        0xe0f1a55293425d40, 0xe4081b8430d528f1, 0xe4f34a1173bdfed8, 0xe5355c60c6a2fbe1,
        0xe6d1b6410fb35c52, 0xe76777ca63d9ff93, 0xe7dad7add329ad79, 0xe9613c4216932141,
        0xeb4e65040cd1305b, 0xeb883304bbf94937, 0xec1b88387d659588, 0xec5eaad3bc294d53,
        0xeca3e7ff6b404539, 0xeef0690ed2d46215, 0xf0fc351225e0bcf0, 0xf23bf2094a8425af,
        0xf3f2e2031b953b38, 0xf3f5d5031b975af8, 0xf7431e81efc05ad3, 0xfc1f7f6fd519187c,
        0xfd77cdc492ff31fb,
    ]
}
