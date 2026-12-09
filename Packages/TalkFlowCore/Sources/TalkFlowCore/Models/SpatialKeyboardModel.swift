import Foundation

/// Normalized keyboard touch coordinate in key-unit space (row 0 = y: 0, col 0 = x: 0).
public struct KeyboardTouchPoint: Equatable, Sendable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Geometry-aware spatial cost model for AZERTY and QWERTY keyboards (P3).
///
/// Adjacent keys cost far less to substitute than distant keys (e.g., `a`/`z` or `u`/`i` in AZERTY),
/// and optional actual touch coordinates from `NativeKeyboardGridView` refine substitution cost
/// with a Gaussian distance around each candidate key's center.
public enum SpatialKeyboardModel {
    private static let azertyCenters: [UInt8: KeyboardTouchPoint] = buildKeyCenters(for: .azerty)
    private static let qwertyCenters: [UInt8: KeyboardTouchPoint] = buildKeyCenters(for: .qwerty)

    private static func buildKeyCenters(for layout: KeyboardLayoutMode) -> [UInt8: KeyboardTouchPoint] {
        let rows = KeyboardLayoutEngine.rows(for: .letters, layout: layout)
        var centers: [UInt8: KeyboardTouchPoint] = [:]

        // Match NativeKeyboardGridView geometry in normalized key units (width = 1.0, row spacing = 1.0)
        for (rowIdx, row) in rows.enumerated() {
            let xOffset: Double
            switch (layout, rowIdx) {
            case (.azerty, 0): xOffset = 0.0
            case (.azerty, 1): xOffset = 0.0
            case (.azerty, 2): xOffset = 2.0 // centered between Shift and Backspace (6 keys)
            case (.qwerty, 0): xOffset = 0.0
            case (.qwerty, 1): xOffset = 0.5 // 9 keys centered
            case (.qwerty, 2): xOffset = 1.5 // 7 keys centered
            default: xOffset = 0.0
            }
            for (colIdx, key) in row.enumerated() {
                if let ascii = key.lowercased().utf8.first {
                    centers[ascii] = KeyboardTouchPoint(x: xOffset + Double(colIdx), y: Double(rowIdx))
                }
            }
        }
        return centers
    }

    public static func keyCenter(for asciiLetter: UInt8, layout: KeyboardLayoutMode) -> KeyboardTouchPoint? {
        switch layout {
        case .azerty: return azertyCenters[asciiLetter]
        case .qwerty: return qwertyCenters[asciiLetter]
        }
    }

    /// Euclidean distance in key units between two base ASCII letters on the active layout.
    public static func keyDistance(_ a: UInt8, _ b: UInt8, layout: KeyboardLayoutMode) -> Double {
        if a == b { return 0.0 }
        guard let pa = keyCenter(for: a, layout: layout),
              let pb = keyCenter(for: b, layout: layout) else {
            return 3.0
        }
        return hypot(pa.x - pb.x, pa.y - pb.y)
    }

    /// Spatial substitution cost between typed character and candidate character.
    public static func substitutionCost(
        typedChar: Character,
        typedBase: UInt8,
        candidateChar: Character,
        candidateBase: UInt8,
        layout: KeyboardLayoutMode,
        touchPoint: KeyboardTouchPoint?
    ) -> Double {
        if typedChar == candidateChar {
            return 0.0
        }
        // Accent-only difference (`e` vs `é`, `c` vs `ç`, `a` vs `à`)
        if typedBase == candidateBase {
            return 0.22
        }

        // If we have the real touch point for this typed key, compute Gaussian cost to candidate key center
        if let touch = touchPoint, let candCenter = keyCenter(for: candidateBase, layout: layout) {
            let d = hypot(touch.x - candCenter.x, touch.y - candCenter.y)
            if d <= 0.75 {
                return 0.45
            } else if d <= 1.25 {
                return 0.65 + (d - 0.75) * 0.60
            } else if d <= 2.1 {
                return 0.95 + (d - 1.25) * 0.95
            } else {
                return 2.15
            }
        }

        let dist = keyDistance(typedBase, candidateBase, layout: layout)
        if dist <= 1.05 {
            // Direct orthogonal neighbor (e.g. a/z, u/i, e/r, m/l)
            return 0.75
        } else if dist <= 1.55 {
            // Diagonal neighbor (e.g. e/d, i/k, o/l)
            return 1.05
        } else if dist <= 2.30 {
            return 1.55
        } else {
            return 2.15
        }
    }

    public struct DistanceMetrics: Equatable, Sendable {
        public let spatialCost: Double
        public let rawEdits: Int
        public let isAccentOrApostropheOnly: Bool

        public init(spatialCost: Double, rawEdits: Int, isAccentOrApostropheOnly: Bool) {
            self.spatialCost = spatialCost
            self.rawEdits = rawEdits
            self.isAccentOrApostropheOnly = isAccentOrApostropheOnly
        }
    }

    /// Computes both layout-aware spatial Damerau-Levenshtein cost and unweighted folded edit count.
    public static func distance(
        typed: String,
        candidate: String,
        layout: KeyboardLayoutMode,
        touchPoints: [KeyboardTouchPoint?]? = nil
    ) -> DistanceMetrics {
        let a = Array(typed.lowercased())
        let b = Array(candidate.lowercased())
        let m = a.count
        let n = b.count
        if m == 0 {
            return DistanceMetrics(spatialCost: Double(n) * 1.35, rawEdits: n, isAccentOrApostropheOnly: false)
        }
        if n == 0 {
            return DistanceMetrics(spatialCost: Double(m) * 1.35, rawEdits: m, isAccentOrApostropheOnly: false)
        }

        let aBase = a.map(baseASCII)
        let bBase = b.map(baseASCII)
        let points: [KeyboardTouchPoint?]? = (touchPoints?.count == m) ? touchPoints : nil

        let stride = n + 1
        var dp = [Double](repeating: 0, count: (m + 1) * stride)
        var rawDP = [Int](repeating: 0, count: (m + 1) * stride)

        for i in 1...m {
            dp[i * stride] = Double(i) * 1.35
            rawDP[i * stride] = i
        }
        for j in 1...n {
            let isPunct = (b[j - 1] == "'" || b[j - 1] == "\u{2019}" || b[j - 1] == "-")
            dp[j] = dp[j - 1] + (isPunct ? 0.35 : 1.35)
            rawDP[j] = rawDP[j - 1] + (isPunct ? 0 : 1)
        }

        for i in 1...m {
            let touch = points?[i - 1]
            for j in 1...n {
                let sub = substitutionCost(
                    typedChar: a[i - 1],
                    typedBase: aBase[i - 1],
                    candidateChar: b[j - 1],
                    candidateBase: bBase[j - 1],
                    layout: layout,
                    touchPoint: touch
                )
                let rawSub = (aBase[i - 1] == bBase[j - 1]) ? 0 : 1

                // Duplicate-letter deletion in typed word (e.g. "bonjjour" -> "bonjour") is cheaper
                let isDupDel = (i > 1 && aBase[i - 1] == aBase[i - 2])
                let delCost = isDupDel ? 0.90 : 1.35

                // Punctuation or missing double-letter insertion (e.g. "tomorow" -> "tomorrow") is cheaper
                let isPunctIns = (b[j - 1] == "'" || b[j - 1] == "\u{2019}" || b[j - 1] == "-")
                let isDupIns = (j > 1 && bBase[j - 1] == bBase[j - 2])
                let insCost: Double = isPunctIns ? 0.35 : (isDupIns ? 0.90 : 1.35)
                let rawIns = isPunctIns ? 0 : 1

                var best = dp[(i - 1) * stride + j] + delCost
                var bestRaw = rawDP[(i - 1) * stride + j] + 1

                let insVal = dp[i * stride + (j - 1)] + insCost
                if insVal < best {
                    best = insVal
                    bestRaw = rawDP[i * stride + (j - 1)] + rawIns
                }

                let subVal = dp[(i - 1) * stride + (j - 1)] + sub
                if subVal < best {
                    best = subVal
                    bestRaw = rawDP[(i - 1) * stride + (j - 1)] + rawSub
                }

                // Adjacent transposition (e.g. "demian" -> "demain", "chekc" -> "check", "bonjoru" -> "bonjour")
                if i > 1 && j > 1 && aBase[i - 1] == bBase[j - 2] && aBase[i - 2] == bBase[j - 1] && aBase[i - 1] != aBase[i - 2] {
                    let accentExtra = (a[i - 1] == b[j - 2] ? 0.0 : 0.15) + (a[i - 2] == b[j - 1] ? 0.0 : 0.15)
                    let transVal = dp[(i - 2) * stride + (j - 2)] + 0.95 + accentExtra
                    if transVal < best {
                        best = transVal
                        bestRaw = rawDP[(i - 2) * stride + (j - 2)] + 1
                    }
                }

                dp[i * stride + j] = best
                rawDP[i * stride + j] = bestRaw
            }
        }

        let finalSpatial = dp[m * stride + n]
        let finalRaw = rawDP[m * stride + n]
        return DistanceMetrics(
            spatialCost: finalSpatial,
            rawEdits: finalRaw,
            isAccentOrApostropheOnly: finalRaw == 0 && finalSpatial > 0
        )
    }

    private static func baseASCII(_ ch: Character) -> UInt8 {
        if let b = CompactFrequencyDictionary.foldASCIIBytes(String(ch)).first {
            return b
        }
        return 0
    }
}
