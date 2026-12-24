import Foundation
import Testing
@testable import TalkFlowCore

/// Manual, corpus-based autocorrect quality benchmark.
///
/// Not part of the normal test suite. Enable it with either
/// - `TALKFLOW_RUN_BENCHMARKS=1 swift test --package-path Packages/TalkFlowCore --filter AutocorrectBenchmark`, or
/// - an (untracked) marker file `logs/.run-benchmarks` at the repository root.
///
/// The corpus TSV is derived from UD French GSD (CC BY-SA 4.0, see `README.md` in this folder).
/// The harness is test-only and never alters production code.
///
/// Tuning discipline: the report prints per-sentence failure details for `split=dev` only. The `test`
/// split is reported as aggregate metrics, so engine rules are never tuned against test sentences.
@Suite("Autocorrect Quality Benchmarks (manual)")
@MainActor
struct AutocorrectBenchmarkTests {
    // MARK: - Data model

    private struct TargetSpec: Sendable {
        let ordinal: Int
        let category: String
        let typed: String
        let gold: String
    }

    private struct CorpusRow: Sendable {
        let id: String
        let split: String
        let text: String
        let targets: [TargetSpec]
    }

    private struct EdgeRow: Sendable {
        let id: String
        let tag: String
        let typed: String
        let expected: String
    }

    private struct WordOutcome: Sendable {
        let sentenceID: String
        let split: String
        let ordinal: Int
        let typed: String
        var finalWord: String
        let spec: TargetSpec?
        /// Set when the deferred pass (not the immediate one) produced the final form.
        var changedByDeferred = false
        let topSuggestion: String?
        var barContainsGold: Bool
    }

    private struct SimulationResult {
        let finalText: String
        var outcomes: [WordOutcome]
        let deferredCount: Int
        let maxCommitMicroseconds: Double
    }

    private struct CorpusRun {
        let row: CorpusRow
        let simulation: SimulationResult
    }

    private struct CategoryMetrics {
        var total = 0
        var accentedGold = 0
        var plainGold = 0
        var applied = 0
        var appliedCorrect = 0
        var recalled = 0
        var falseCorrections = 0
        var plainFalseCorrections = 0
    }

    private enum Mode: String, CaseIterable {
        case immediateOnly = "immediat seul"
        case withDeferred = "immediat + differe"
    }

    private nonisolated static let benchmarkDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    private nonisolated static var repoRoot: URL {
        var root = benchmarkDir
        for _ in 0..<5 { root.deleteLastPathComponent() }
        return root
    }

    fileprivate nonisolated static var isEnabled: Bool {
        if ProcessInfo.processInfo.environment["TALKFLOW_RUN_BENCHMARKS"] == "1" { return true }
        return FileManager.default.fileExists(atPath: repoRoot.appendingPathComponent("logs/.run-benchmarks").path)
    }

    // MARK: - Entry point

    @Test("Corpus + edge-case autocorrect benchmark report", .enabled(if: AutocorrectBenchmarkTests.isEnabled))
    func runBenchmark() throws {
        let corpusRows = try Self.loadCorpus(from: Self.benchmarkDir.appendingPathComponent("autocorrect-corpus.tsv"))
        let edgeRows = try Self.loadEdges(from: Self.benchmarkDir.appendingPathComponent("autocorrect-edge-cases.tsv"))
        let typoURL = Self.benchmarkDir.appendingPathComponent("autocorrect-typos.tsv")
        let typoRows = FileManager.default.fileExists(atPath: typoURL.path) ? try Self.loadEdges(from: typoURL) : []
        #expect(!corpusRows.isEmpty)
        #expect(!edgeRows.isEmpty)

        let frenchDictionary = CompactFrequencyDictionary.loadBundled(languageCode: "fr")
        let englishDictionary = CompactFrequencyDictionary.loadBundled(languageCode: "en")
        #expect(frenchDictionary != nil)
        #expect(englishDictionary != nil)

        let limit = ProcessInfo.processInfo.environment["TALKFLOW_BENCHMARK_LIMIT"].flatMap(Int.init) ?? corpusRows.count
        let rowsToRun = Array(corpusRows.prefix(max(1, limit)))

        // `logs/.bench-fast` (untracked) skips the immediate-only comparison run while iterating.
        let fastOnly = FileManager.default.fileExists(atPath: Self.repoRoot.appendingPathComponent("logs/.bench-fast").path)
        let modes: [Mode] = fastOnly ? [.withDeferred] : Mode.allCases
        var runsByMode: [Mode: [CorpusRun]] = [:]
        for mode in modes {
            var runs: [CorpusRun] = []
            runs.reserveCapacity(rowsToRun.count)
            for row in rowsToRun {
                let engine = BilingualCorrectionEngine(
                    frenchDictionary: frenchDictionary,
                    englishDictionary: englishDictionary,
                    languageModel: LanguageContextModel()
                )
                var targetByOrdinal: [Int: TargetSpec] = [:]
                for target in row.targets { targetByOrdinal[target.ordinal] = target }
                let sim = Self.simulate(
                    engine: engine,
                    text: row.text,
                    sentenceID: row.id,
                    split: row.split,
                    targetByOrdinal: targetByOrdinal,
                    useDeferred: mode == .withDeferred
                )
                runs.append(CorpusRun(row: row, simulation: sim))
            }
            runsByMode[mode] = runs
        }

        var lines: [String] = []
        lines.append("TalkFlow — Benchmark qualité autocorrection clavier")
        lines.append("Corpus: UD French GSD (CC BY-SA 4.0), \(rowsToRun.count) phrases (dev=\(rowsToRun.filter { $0.split == "dev" }.count), test=\(rowsToRun.filter { $0.split == "test" }.count))")
        lines.append("Edge cases: \(edgeRows.count) phrases franglais, typos: \(typoRows.count) phrases")
        lines.append("Règle de mise au point: détails d'échec imprimés pour split=dev uniquement.")
        lines.append("")

        for mode in modes {
            let runs = runsByMode[mode] ?? []
            for split in ["dev", "test"] {
                lines.append("##### Corpus \(split) — mode: \(mode.rawValue) #####")
                Self.appendCategoryReport(corpusRuns: runs.filter { $0.row.split == split }, lines: &lines)
            }
        }

        var edgeSummaries: [String] = []
        for (title, rows) in [("Edge cases franglais", edgeRows), ("Typos tactiles (nouveau jeu)", typoRows)] where !rows.isEmpty {
            for mode in modes {
                lines.append("##### \(title) — mode: \(mode.rawValue) #####")
                let summary = Self.appendEdgeReport(
                    edgeRows: rows,
                    frenchDictionary: frenchDictionary,
                    englishDictionary: englishDictionary,
                    useDeferred: mode == .withDeferred,
                    lines: &lines
                )
                edgeSummaries.append("\(title) [\(mode.rawValue)]: \(summary.passed)/\(summary.total)")
            }
        }

        if let finalRuns = runsByMode[.withDeferred] {
            Self.appendDevFailures(corpusRuns: finalRuns.filter { $0.row.split == "dev" }, lines: &lines)
            let maxMicros = finalRuns.map(\.simulation.maxCommitMicroseconds).max() ?? 0
            let deferredTotal = finalRuns.reduce(0) { $0 + $1.simulation.deferredCount }
            lines.append("Passes différées appliquées (corpus, dev+test): \(deferredTotal)")
            lines.append("Pire coût d'un commit complet (immédiat+différé), µs: \(Int(maxMicros))")
            lines.append("")
        }
        lines.append("== Résumé ==")
        lines.append(contentsOf: edgeSummaries)

        let report = lines.joined(separator: "\n")
        let reportURL: URL = {
            if let env = ProcessInfo.processInfo.environment["TALKFLOW_BENCHMARK_REPORT"], !env.isEmpty {
                return URL(fileURLWithPath: env)
            }
            return Self.repoRoot.appendingPathComponent("logs/autocorrect-benchmark-report.txt")
        }()
        try FileManager.default.createDirectory(at: reportURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try report.write(to: reportURL, atomically: true, encoding: .utf8)
        print(report)
        print("\nRapport écrit dans \(reportURL.path)")
    }

    // MARK: - Simulation (keyboard word-by-word + space/punctuation)

    private static func isWordChar(_ character: Character) -> Bool {
        character.isLetter || character == "'" || character == "\u{2019}" || character == "-"
    }

    private static func wordRuns(in text: String) -> [String] {
        var runs: [String] = []
        var current = ""
        for ch in text {
            if isWordChar(ch) {
                current.append(ch)
            } else if !current.isEmpty {
                runs.append(current)
                current = ""
            }
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    private static let commitSeparators: Set<Character> = [" ", ".", ",", ";", ":", "!", "?", "\n"]

    /// Types `text` like the keyboard: each word is queried once in full context (no trailing text), the
    /// immediate auto-correction is applied on space/punctuation, the committed context is recorded, and
    /// then (optionally) the deferred pass revisits the previous word with the just-committed word known.
    private static func simulate(
        engine: BilingualCorrectionEngine,
        text: String,
        sentenceID: String,
        split: String,
        targetByOrdinal: [Int: TargetSpec],
        useDeferred: Bool
    ) -> SimulationResult {
        let chars = Array(text)
        var context = ""
        var outcomes: [WordOutcome] = []
        var deferredCount = 0
        var maxMicros = 0.0
        var ordinal = 0
        var index = 0
        while index < chars.count {
            let ch = chars[index]
            guard isWordChar(ch) else {
                context.append(ch)
                index += 1
                continue
            }
            var originalWord = ""
            while index < chars.count, isWordChar(chars[index]) {
                originalWord.append(chars[index])
                index += 1
            }
            let spec = targetByOrdinal[ordinal]
            let typedWord = spec?.typed ?? originalWord
            let fullContext = context + typedWord
            let started = DispatchTime.now().uptimeNanoseconds
            let result = engine.computeSuggestionBar(contextBeforeInput: fullContext, layoutMode: .azerty)
            var finalWord = typedWord
            var appliedAuto: String?
            if let auto = result.autoCorrection, auto != typedWord {
                let replaceCount = result.autoCorrectionReplaceCount ?? typedWord.count
                context = String(fullContext.dropLast(min(fullContext.count, replaceCount))) + auto
                finalWord = auto
                appliedAuto = auto
            } else {
                context = fullContext
            }
            engine.recordCommittedContext(contextBeforeInput: context)

            var changedByDeferred = false
            var deferredFinalWords: [(offset: Int, word: String)] = []
            // The last word of a typed text is committed like the others (the user ends it with a space).
            let separator: Character = index < chars.count ? chars[index] : " "
            if useDeferred, commitSeparators.contains(separator) {
                if let deferred = engine.deferredCorrection(
                    contextBeforeInput: context,
                    committedWord: finalWord,
                    suffix: String(separator)
                ), deferred.replaceCharacterCount > 0, deferred.replaceCharacterCount <= context.count {
                    let replacedSpan = String(context.suffix(deferred.replaceCharacterCount))
                    let oldWords = wordRuns(in: replacedSpan)
                    let newWords = wordRuns(in: deferred.replacement)
                    context = String(context.dropLast(deferred.replaceCharacterCount)) + deferred.replacement
                    deferredCount += 1
                    if oldWords.count == newWords.count {
                        for (offset, pair) in zip(oldWords, newWords).enumerated() where pair.0 != pair.1 {
                            // offset counted from the earliest word of the span
                            deferredFinalWords.append((offset: offset - (oldWords.count - 1), word: pair.1))
                        }
                    } else {
                        // Merged/split words (e.g. "la bas" -> "là-bas"): attribute to the committed word.
                        deferredFinalWords.append((offset: 0, word: newWords.last ?? finalWord))
                    }
                    changedByDeferred = true
                }
            }
            maxMicros = max(maxMicros, Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000.0)

            if changedByDeferred {
                for item in deferredFinalWords {
                    let target = outcomes.count + item.offset
                    if item.offset == 0 {
                        finalWord = item.word
                    } else if target >= 0 && target < outcomes.count {
                        outcomes[target].finalWord = item.word
                        outcomes[target].changedByDeferred = true
                        if let spec = outcomes[target].spec, item.word.lowercased() == spec.gold.lowercased() {
                            outcomes[target].barContainsGold = true
                        }
                    }
                }
            }

            let barContainsGold: Bool = {
                guard let spec else { return false }
                if let auto = appliedAuto, auto.lowercased() == spec.gold.lowercased() { return true }
                return result.bar.contains { suggestionMatchesGold($0.replacementText, gold: spec.gold) }
            }()
            outcomes.append(
                WordOutcome(
                    sentenceID: sentenceID,
                    split: split,
                    ordinal: ordinal,
                    typed: typedWord,
                    finalWord: finalWord,
                    spec: spec,
                    changedByDeferred: changedByDeferred && finalWord != typedWord,
                    topSuggestion: result.bar.first?.replacementText,
                    barContainsGold: barContainsGold
                )
            )
            ordinal += 1
        }
        return SimulationResult(
            finalText: context,
            outcomes: outcomes,
            deferredCount: deferredCount,
            maxCommitMicroseconds: maxMicros
        )
    }

    private static func suggestionMatchesGold(_ suggestion: String, gold: String) -> Bool {
        let candidate = suggestion.lowercased()
        let target = gold.lowercased()
        return candidate == target || candidate.hasPrefix(target + " ")
    }

    // MARK: - Corpus metrics

    private static let categoryOrder = ["a/à", "ou/où", "la/là", "du/dû", "sur/sûr", "ca/ça", "des/dès", "mur/mûr", "jusqu_à", "accent"]

    private static func appendCategoryReport(corpusRuns: [CorpusRun], lines: inout [String]) {
        var byCategory: [String: CategoryMetrics] = [:]
        var falseNonTargets = 0
        var nonTargetWords = 0
        for run in corpusRuns {
            for outcome in run.simulation.outcomes {
                guard let spec = outcome.spec else {
                    nonTargetWords += 1
                    if outcome.finalWord.lowercased() != outcome.typed.lowercased() { falseNonTargets += 1 }
                    continue
                }
                var metrics = byCategory[spec.category] ?? CategoryMetrics()
                metrics.total += 1
                let typedLower = spec.typed.lowercased()
                let goldLower = spec.gold.lowercased()
                let finalLower = outcome.finalWord.lowercased()
                let applied = finalLower != typedLower
                let matches = applied && finalLower == goldLower
                if typedLower != goldLower {
                    metrics.accentedGold += 1
                    if matches { metrics.recalled += 1 }
                } else {
                    metrics.plainGold += 1
                    if applied { metrics.plainFalseCorrections += 1 }
                }
                if applied {
                    metrics.applied += 1
                    if matches { metrics.appliedCorrect += 1 } else { metrics.falseCorrections += 1 }
                }
                byCategory[spec.category] = metrics
            }
        }

        lines.append("rappel = corrigé exactement en forme dorée / cibles dont la forme dorée est accentuée")
        lines.append("précision = corrections correctes / corrections appliquées sur des cibles")
        lines.append(["cas", "N", "gold accentué", "rappel", "précision", "fausses corrections", "dont gold non accentué"].joined(separator: "\t"))
        var totals = CategoryMetrics()
        for key in categoryOrder {
            guard let m = byCategory[key] else { continue }
            totals.total += m.total
            totals.accentedGold += m.accentedGold
            totals.recalled += m.recalled
            totals.applied += m.applied
            totals.appliedCorrect += m.appliedCorrect
            totals.falseCorrections += m.falseCorrections
            totals.plainFalseCorrections += m.plainFalseCorrections
            lines.append([
                key == "jusqu_à" ? "jusqu'à" : key,
                "\(m.total)",
                "\(m.accentedGold)",
                "\(pct(m.recalled, m.accentedGold)) (\(m.recalled)/\(m.accentedGold))",
                "\(pct(m.appliedCorrect, m.applied)) (\(m.appliedCorrect)/\(m.applied))",
                "\(m.falseCorrections)",
                "\(m.plainFalseCorrections)/\(m.plainGold)",
            ].joined(separator: "\t"))
        }
        lines.append("Total cibles: rappel \(pct(totals.recalled, totals.accentedGold)), précision \(pct(totals.appliedCorrect, totals.applied)), fausses corrections sur cibles \(totals.falseCorrections)")
        lines.append("Mots hors cible modifiés à tort: \(falseNonTargets)/\(nonTargetWords)")
        lines.append("")
    }

    // MARK: - Edge cases and typo sets

    private struct EdgeSummary {
        let passed: Int
        let total: Int
    }

    @discardableResult
    private static func appendEdgeReport(
        edgeRows: [EdgeRow],
        frenchDictionary: CompactFrequencyDictionary?,
        englishDictionary: CompactFrequencyDictionary?,
        useDeferred: Bool,
        lines: inout [String]
    ) -> EdgeSummary {
        struct TagStats {
            var total = 0
            var passed = 0
        }
        var byTag: [String: TagStats] = [:]
        var failures: [(row: EdgeRow, actual: String)] = []
        var passedTotal = 0
        for row in edgeRows {
            let engine = BilingualCorrectionEngine(
                frenchDictionary: frenchDictionary,
                englishDictionary: englishDictionary,
                languageModel: LanguageContextModel()
            )
            let sim = simulate(
                engine: engine,
                text: row.typed,
                sentenceID: row.id,
                split: "edge",
                targetByOrdinal: [:],
                useDeferred: useDeferred
            )
            // A sentence ending without punctuation is committed by a trailing space in real typing.
            let ok = sim.finalText == row.expected
            var stats = byTag[row.tag] ?? TagStats()
            stats.total += 1
            if ok { stats.passed += 1; passedTotal += 1 }
            byTag[row.tag] = stats
            if !ok { failures.append((row: row, actual: sim.finalText)) }
        }
        for tag in byTag.keys.sorted() {
            guard let stats = byTag[tag] else { continue }
            lines.append("\(tag)\t\(stats.passed)/\(stats.total)\t\(pct(stats.passed, stats.total))")
        }
        lines.append("Total: \(passedTotal)/\(edgeRows.count)")
        if useDeferred {
            lines.append("-- Échecs (max 60, tri par tag) --")
            let sorted = failures.sorted { ($0.row.tag, $0.row.id) < ($1.row.tag, $1.row.id) }
            for failure in sorted.prefix(60) {
                lines.append("\(failure.row.id) (\(failure.row.tag)): « \(failure.row.typed) » -> « \(failure.actual) » attendu « \(failure.row.expected) »")
            }
        }
        lines.append("")
        return EdgeSummary(passed: passedTotal, total: edgeRows.count)
    }

    // MARK: - Dev-only failure details

    private static func appendDevFailures(corpusRuns: [CorpusRun], lines: inout [String]) {
        var byKind: [String: [String]] = [:]
        for run in corpusRuns {
            let words = run.simulation.outcomes
            for (idx, outcome) in words.enumerated() {
                let prev = idx > 0 ? words[idx - 1].finalWord : "^"
                let next = idx + 1 < words.count ? words[idx + 1].typed : "$"
                if let spec = outcome.spec {
                    let finalLower = outcome.finalWord.lowercased()
                    if finalLower == spec.gold.lowercased() { continue }
                    let wrongApplied = finalLower != spec.typed.lowercased()
                    let falseLabel = outcome.changedByDeferred ? "FAUSSE-differe" : "FAUSSE"
                    let kind = "\(wrongApplied ? falseLabel : "MANQUE") \(spec.category)"
                    byKind[kind, default: []].append("\(prev) [\(spec.typed)->\(outcome.finalWord), attendu \(spec.gold)] \(next)")
                } else if outcome.finalWord.lowercased() != outcome.typed.lowercased() {
                    let kind = outcome.changedByDeferred ? "FAUSSE-differe hors cible" : "FAUSSE hors cible"
                    byKind[kind, default: []].append("\(prev) [\(outcome.typed)->\(outcome.finalWord)] \(next)")
                }
            }
        }
        lines.append("== Échecs dev (mode immédiat + différé), échantillons ==")
        for kind in byKind.keys.sorted() {
            let items = byKind[kind] ?? []
            lines.append("-- \(kind): \(items.count)")
            // Spread the sample over the list instead of printing only the first rows.
            let sampleSize = ProcessInfo.processInfo.environment["TALKFLOW_BENCHMARK_SAMPLES"].flatMap(Int.init) ?? 40
            let step = max(1, items.count / sampleSize)
            for item in stride(from: 0, to: items.count, by: step).prefix(sampleSize).map({ items[$0] }) {
                lines.append("   \(item)")
            }
        }
        lines.append("")
    }

    // MARK: - TSV loading

    private static func loadCorpus(from url: URL) throws -> [CorpusRow] {
        let content = try String(contentsOf: url, encoding: .utf8)
        var rows: [CorpusRow] = []
        for line in content.components(separatedBy: .newlines).filter({ !$0.isEmpty }).dropFirst() {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard cols.count >= 4 else { continue }
            var targets: [TargetSpec] = []
            for item in cols[3].split(separator: "|") {
                let parts = item.split(separator: ":", maxSplits: 3)
                guard parts.count == 4, let ordinal = Int(parts[0]) else { continue }
                targets.append(TargetSpec(ordinal: ordinal, category: String(parts[1]), typed: String(parts[2]), gold: String(parts[3])))
            }
            rows.append(CorpusRow(id: String(cols[0]), split: String(cols[1]), text: String(cols[2]), targets: targets))
        }
        return rows
    }

    private static func loadEdges(from url: URL) throws -> [EdgeRow] {
        let content = try String(contentsOf: url, encoding: .utf8)
        var rows: [EdgeRow] = []
        for line in content.components(separatedBy: .newlines).filter({ !$0.isEmpty }).dropFirst() {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard cols.count >= 4 else { continue }
            rows.append(EdgeRow(id: String(cols[0]), tag: String(cols[1]), typed: String(cols[2]), expected: String(cols[3])))
        }
        return rows
    }

    private static func pct(_ numerator: Int, _ denominator: Int) -> String {
        guard denominator > 0 else { return "n/a" }
        return String(format: "%.1f%%", 100.0 * Double(numerator) / Double(denominator))
    }
}
