import Foundation
import Testing
@testable import TalkFlowCore

/// Manual, corpus-based autocorrect quality benchmark.
///
/// Not part of the normal test suite: run with
/// `TALKFLOW_RUN_BENCHMARKS=1 swift test --package-path Packages/TalkFlowCore --filter AutocorrectBenchmark`.
///
/// The corpus TSV is derived from UD French GSD (CC BY-SA 4.0, see `README.md` in this folder).
/// The harness is test-only and never alters production code.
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
        let ordinal: Int
        let typed: String
        let finalWord: String
        let autoCorrection: String?
        let previousWord: String?
        let nextWord: String?
        let frenchProbability: Double
        let spec: TargetSpec?
        let topSuggestion: String?
        let barContainsGold: Bool
    }

    private struct CorrectionEvent: Sendable {
        let sentenceID: String
        let ordinal: Int
        let typed: String
        let corrected: String
        let spec: TargetSpec?
    }

    private struct SimulationResult {
        let finalText: String
        let outcomes: [WordOutcome]
        let corrections: [CorrectionEvent]
    }

    private struct CorpusRun {
        let row: CorpusRow
        let simulation: SimulationResult
        let failCount: Int
        let failureDetails: [String]
    }

    private struct CategoryMetrics {
        var total = 0
        var accentedGold = 0
        var plainGold = 0
        var autoApplied = 0
        var autoCorrect = 0
        var autoCorrectOnAccented = 0
        var falseCorrections = 0
        var plainFalseCorrections = 0
        var suggestionCorrectOnAccented = 0
    }

    private struct RuleStats {
        let name: String
        let triggerDescription: String
        let triggered: Int
        let fixed: Int
        let broken: Int
        let falseOnPlainA: Int
        let triggeredAccentedGold: Int
        let triggeredPlainGold: Int
        let baselineAccentedCorrect: Int
        let ruleAccentedCorrect: Int
        let totalAccentedGold: Int
        let totalPlainGold: Int
    }

    // MARK: - Entry point

    @Test(
        "Corpus + edge-case autocorrect benchmark report",
        .enabled(if: ProcessInfo.processInfo.environment["TALKFLOW_RUN_BENCHMARKS"] == "1")
    )
    func runBenchmark() throws {
        let benchmarkDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        var repoRoot = benchmarkDir
        for _ in 0..<5 { repoRoot.deleteLastPathComponent() }
        let corpusURL = benchmarkDir.appendingPathComponent("autocorrect-corpus.tsv")
        let edgeURL = benchmarkDir.appendingPathComponent("autocorrect-edge-cases.tsv")

        let corpusRows = try Self.loadCorpus(from: corpusURL)
        let edgeRows = try Self.loadEdges(from: edgeURL)
        #expect(!corpusRows.isEmpty)
        #expect(!edgeRows.isEmpty)

        let frenchDictionary = CompactFrequencyDictionary.loadBundled(languageCode: "fr")
        let englishDictionary = CompactFrequencyDictionary.loadBundled(languageCode: "en")
        #expect(frenchDictionary != nil)
        #expect(englishDictionary != nil)

        let limit = ProcessInfo.processInfo.environment["TALKFLOW_BENCHMARK_LIMIT"].flatMap(Int.init) ?? corpusRows.count
        let rowsToRun = Array(corpusRows.prefix(max(1, limit)))

        var corpusRuns: [CorpusRun] = []
        corpusRuns.reserveCapacity(rowsToRun.count)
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
                targetByOrdinal: targetByOrdinal
            )
            var failCount = 0
            var details: [String] = []
            for outcome in sim.outcomes {
                if let spec = outcome.spec {
                    if outcome.finalWord.lowercased() != spec.gold.lowercased() {
                        failCount += 1
                        let top = outcome.topSuggestion.map { "[bar: \($0)]" } ?? "[bar: vide]"
                        details.append("\(spec.typed)->\(outcome.finalWord) (attendu \(spec.gold)) \(top)")
                    }
                } else if let auto = outcome.autoCorrection,
                          auto.lowercased() != outcome.typed.lowercased() {
                    failCount += 1
                    details.append("[hors cible] \(outcome.typed)->\(auto)")
                }
            }
            if sim.finalText != row.text && failCount == 0 {
                failCount = 1
                details.append("[texte final] \(sim.finalText) != \(row.text)")
            }
            corpusRuns.append(CorpusRun(row: row, simulation: sim, failCount: failCount, failureDetails: details))
        }

        var lines: [String] = []
        lines.append("TalkFlow — Benchmark qualité autocorrection clavier")
        lines.append("Corpus: UD French GSD dev+test subset (CC BY-SA 4.0), \(rowsToRun.count) phrases, \(rowsToRun.reduce(0) { $0 + $1.targets.count }) cibles")
        lines.append("Edge cases: \(edgeRows.count) phrases franglais manuscrites")
        lines.append("")

        Self.appendCategoryReport(corpusRuns: corpusRuns, lines: &lines)
        Self.appendRuleReport(corpusRuns: corpusRuns, lines: &lines)
        let edgeSummary = Self.appendEdgeReport(
            edgeRows: edgeRows,
            frenchDictionary: frenchDictionary,
            englishDictionary: englishDictionary,
            lines: &lines
        )
        Self.appendTopFailures(corpusRuns: corpusRuns, lines: &lines)
        Self.appendFalseCorrections(corpusRuns: corpusRuns, lines: &lines)
        lines.append("")
        lines.append("Résumé edge cases: \(edgeSummary.passed)/\(edgeSummary.total) phrases exactement conformes (\(Self.pct(edgeSummary.passed, edgeSummary.total)))")

        let report = lines.joined(separator: "\n")
        let reportURL: URL = {
            if let env = ProcessInfo.processInfo.environment["TALKFLOW_BENCHMARK_REPORT"], !env.isEmpty {
                return URL(fileURLWithPath: env)
            }
            return repoRoot.appendingPathComponent("logs/autocorrect-benchmark-report.txt")
        }()
        try FileManager.default.createDirectory(at: reportURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try report.write(to: reportURL, atomically: true, encoding: .utf8)
        print(report)
        print("\nRapport écrit dans \(reportURL.path)")
    }

    // MARK: - Simulation (keyboard word-by-word + space/punctuation)

    private static func isWordChar(_ character: Character) -> Bool {
        character.isLetter || character == "'" || character == "’" || character == "-"
    }

    private static func wordRuns(in text: String) -> [String] {
        let chars = Array(text)
        var runs: [String] = []
        var index = 0
        while index < chars.count {
            if isWordChar(chars[index]) {
                var word = ""
                while index < chars.count, isWordChar(chars[index]) {
                    word.append(chars[index])
                    index += 1
                }
                runs.append(word)
            } else {
                index += 1
            }
        }
        return runs
    }

    /// Types `text` exactly like the keyboard: each word is queried once in full context, then
    /// auto-correction is applied on space/punctuation, and the committed context is recorded.
    private static func simulate(
        engine: BilingualCorrectionEngine,
        text: String,
        sentenceID: String,
        targetByOrdinal: [Int: TargetSpec]
    ) -> SimulationResult {
        let chars = Array(text)
        let originalRuns = wordRuns(in: text)
        var context = ""
        var outcomes: [WordOutcome] = []
        var corrections: [CorrectionEvent] = []
        var ordinal = 0
        var index = 0
        while index < chars.count {
            let ch = chars[index]
            if isWordChar(ch) {
                var originalWord = ""
                while index < chars.count, isWordChar(chars[index]) {
                    originalWord.append(chars[index])
                    index += 1
                }
                let spec = targetByOrdinal[ordinal]
                let typedWord = spec?.typed ?? originalWord
                let fullContext = context + typedWord
                let previousWord = LanguageContextModel.previousWord(from: fullContext, currentWord: typedWord)
                let nextWord = ordinal + 1 < originalRuns.count ? originalRuns[ordinal + 1] : nil
                let result = engine.computeSuggestionBar(
                    contextBeforeInput: fullContext,
                    layoutMode: .azerty
                )
                var finalWord = typedWord
                var appliedAuto: String? = nil
                if let auto = result.autoCorrection, auto != typedWord {
                    let replaceCount = result.autoCorrectionReplaceCount ?? typedWord.count
                    let base = String(fullContext.dropLast(min(fullContext.count, replaceCount)))
                    context = base + auto
                    finalWord = auto
                    appliedAuto = auto
                    corrections.append(
                        CorrectionEvent(
                            sentenceID: sentenceID,
                            ordinal: ordinal,
                            typed: typedWord,
                            corrected: auto,
                            spec: spec
                        )
                    )
                } else {
                    context = fullContext
                }
                engine.recordCommittedContext(contextBeforeInput: context)

                let barContainsGold: Bool = {
                    guard let spec else { return false }
                    if let auto = appliedAuto, auto.lowercased() == spec.gold.lowercased() { return true }
                    return result.bar.contains { suggestionMatchesGold($0.replacementText, gold: spec.gold) }
                }()
                outcomes.append(
                    WordOutcome(
                        sentenceID: sentenceID,
                        ordinal: ordinal,
                        typed: typedWord,
                        finalWord: finalWord,
                        autoCorrection: appliedAuto,
                        previousWord: previousWord,
                        nextWord: nextWord,
                        frenchProbability: result.languageProbabilities.french,
                        spec: spec,
                        topSuggestion: result.bar.first?.replacementText,
                        barContainsGold: barContainsGold
                    )
                )
                ordinal += 1
            } else {
                context.append(ch)
                index += 1
            }
        }
        return SimulationResult(finalText: context, outcomes: outcomes, corrections: corrections)
    }

    private static func suggestionMatchesGold(_ suggestion: String, gold: String) -> Bool {
        let candidate = suggestion.lowercased()
        let target = gold.lowercased()
        if candidate == target { return true }
        if candidate.hasPrefix(target + " ") { return true }
        return false
    }

    // MARK: - Corpus metrics

    private static func categoryOrder() -> [String] {
        ["a/à", "ou/où", "la/là", "du/dû", "sur/sûr", "ca/ça", "des/dès", "mur/mûr", "jusqu_à", "accent"]
    }

    private static func categoryDisplayName(_ key: String) -> String {
        key == "jusqu_à" ? "jusqu'à" : key
    }

    private static func appendCategoryReport(corpusRuns: [CorpusRun], lines: inout [String]) {
        var byCategory: [String: CategoryMetrics] = [:]
        for run in corpusRuns {
            for outcome in run.simulation.outcomes {
                guard let spec = outcome.spec else { continue }
                var metrics = byCategory[spec.category] ?? CategoryMetrics()
                metrics.total += 1
                let typedLower = spec.typed.lowercased()
                let goldLower = spec.gold.lowercased()
                let requiresAccent = typedLower != goldLower
                let auto = outcome.autoCorrection
                let autoApplied = auto != nil && auto!.lowercased() != typedLower
                let autoMatches = autoApplied && auto!.lowercased() == goldLower
                if requiresAccent {
                    metrics.accentedGold += 1
                    if autoMatches { metrics.autoCorrectOnAccented += 1 }
                    if outcome.barContainsGold || autoMatches { metrics.suggestionCorrectOnAccented += 1 }
                } else {
                    metrics.plainGold += 1
                    if autoApplied && !autoMatches {
                        metrics.plainFalseCorrections += 1
                    }
                }
                if autoApplied {
                    metrics.autoApplied += 1
                    if autoMatches {
                        metrics.autoCorrect += 1
                    } else {
                        metrics.falseCorrections += 1
                    }
                }
                byCategory[spec.category] = metrics
            }
        }

        lines.append("== Métriques par homographe / catégorie ==")
        lines.append("rappel auto = auto-correction correcte / occurrences dont la forme dorée est accentuée")
        lines.append("précision auto = auto-corrections correctes / toutes les auto-corrections appliquées")
        lines.append("suggestion = forme dorée présente dans la barre (ou auto-correction correcte) / occurrences accentuées")
        lines.append("")
        let header = [
            "cas", "N", "gold accentué", "rappel auto", "précision auto",
            "suggestion correcte", "fausses corrections", "dont gold non accentué",
        ].joined(separator: "\t")
        lines.append(header)
        for key in categoryOrder() {
            guard let m = byCategory[key] else { continue }
            let recall = m.accentedGold > 0 ? pct(m.autoCorrectOnAccented, m.accentedGold) : "n/a"
            let precision = m.autoApplied > 0 ? pct(m.autoCorrect, m.autoApplied) : "n/a"
            let suggestion = m.accentedGold > 0 ? pct(m.suggestionCorrectOnAccented, m.accentedGold) : "n/a"
            lines.append([
                categoryDisplayName(key),
                "\(m.total)",
                "\(m.accentedGold)",
                "\(recall) (\(m.autoCorrectOnAccented)/\(m.accentedGold))",
                "\(precision) (\(m.autoCorrect)/\(m.autoApplied))",
                "\(suggestion) (\(m.suggestionCorrectOnAccented)/\(m.accentedGold))",
                "\(m.falseCorrections)",
                "\(m.plainFalseCorrections)/\(m.plainGold)",
            ].joined(separator: "\t"))
        }
        lines.append("")
    }

    // MARK: - Rule proposals simulation

    private static let verbBeforeA: Set<String> = [
        "vais", "va", "vas", "allons", "allez", "vont",
        "pense", "penses", "pensez", "pensent",
        "arrive", "arrives", "arrivez", "arrivent",
        "commence", "commences", "commencez", "commencent",
        "reste", "restes", "restent",
        "habite", "habites", "habitent",
        "travaille", "travailles", "travaillent",
        "etudie", "etudies", "etudient",
        "suis", "es", "est", "sommes", "êtes", "etes", "sont",
        "viens", "vient", "venons", "venez", "viennent",
        "retourne", "retournes", "retournent",
        "parle", "parles", "parlent",
        "compte", "comptes", "comptent",
        "joue", "joues", "jouent",
        "mange", "manges", "mangent",
        "bois", "boit", "boivent",
        "cours", "court", "courent",
        "marche", "marches", "marchent",
        "monte", "montes", "montent",
        "descend", "descends", "descendent",
        "commande", "commandes", "commandent",
        "demande", "demandes", "demandent",
        "cherche", "cherches", "cherchent",
        "trouve", "trouves", "trouvent",
        "appelle", "appelles", "appellent",
        "achete", "achetes", "achetent",
        "prends", "prend", "prennent",
        "mets", "met", "mettent",
        "fais", "fait", "font",
        "dis", "dit", "disent",
        "c'est", "c’est",
    ]

    private static func appendRuleReport(corpusRuns: [CorpusRun], lines: inout [String]) {
        let allOutcomes = corpusRuns.flatMap { $0.simulation.outcomes }
        let aOutcomes = allOutcomes.filter {
            $0.spec?.category == "a/à" && $0.spec?.typed.lowercased() == "a"
        }
        let jusquOutcomes = allOutcomes.filter { $0.spec?.category == "jusqu_à" }

        func proposedAccent(_ outcome: WordOutcome) -> String {
            (outcome.typed.first?.isUppercase == true) ? "À" : "à"
        }

        func evaluate(
            name: String,
            description: String,
            outcomes: [WordOutcome],
            replacement: @escaping (WordOutcome) -> String,
            trigger: (WordOutcome) -> Bool
        ) -> RuleStats {
            var triggered = 0
            var fixed = 0
            var broken = 0
            var falseOnPlainA = 0
            var triggeredAccented = 0
            var triggeredPlain = 0
            var baselineAccentedCorrect = 0
            var ruleAccentedCorrect = 0
            let totalAccented = outcomes.filter { $0.spec!.typed.lowercased() != $0.spec!.gold.lowercased() }.count
            let totalPlain = outcomes.count - totalAccented
            for outcome in outcomes {
                guard let spec = outcome.spec else { continue }
                let typedLower = spec.typed.lowercased()
                let goldLower = spec.gold.lowercased()
                let requiresAccent = typedLower != goldLower
                let baselineWord = outcome.finalWord.lowercased()
                let isBaselineCorrect = baselineWord == goldLower
                let fires = trigger(outcome)
                if fires { triggered += 1 }
                let proposed = fires ? replacement(outcome) : baselineWord
                let isRuleCorrect = proposed.lowercased() == goldLower
                if requiresAccent {
                    if isBaselineCorrect { baselineAccentedCorrect += 1 }
                    if isRuleCorrect { ruleAccentedCorrect += 1 }
                    if fires {
                        triggeredAccented += 1
                        if !isBaselineCorrect && isRuleCorrect {
                            fixed += 1
                        } else if isBaselineCorrect && !isRuleCorrect {
                            broken += 1
                        }
                    }
                } else {
                    if fires {
                        triggeredPlain += 1
                        if !isRuleCorrect { falseOnPlainA += 1 }
                    }
                }
            }
            return RuleStats(
                name: name,
                triggerDescription: description,
                triggered: triggered,
                fixed: fixed,
                broken: broken,
                falseOnPlainA: falseOnPlainA,
                triggeredAccentedGold: triggeredAccented,
                triggeredPlainGold: triggeredPlain,
                baselineAccentedCorrect: baselineAccentedCorrect,
                ruleAccentedCorrect: ruleAccentedCorrect,
                totalAccentedGold: totalAccented,
                totalPlainGold: totalPlain
            )
        }

        let rules: [RuleStats] = [
            evaluate(
                name: "R1 — a→à après verbe conjugué non-sujet",
                description: "prev ∈ verbes conjugués (vais, va, vas, allons, pense, arrive, commence, suis/es/est/sont, c'est…)",
                outcomes: aOutcomes,
                replacement: { proposedAccent($0) },
                trigger: { outcome in
                    guard let prev = outcome.previousWord?.lowercased() else { return false }
                    return verbBeforeA.contains(prev)
                }
            ),
            evaluate(
                name: "R1b — sous-cas « a la » après verbe",
                description: "R1 et le mot suivant est « la » (bigramme a la → à la)",
                outcomes: aOutcomes,
                replacement: { proposedAccent($0) },
                trigger: { outcome in
                    guard let prev = outcome.previousWord?.lowercased(),
                          let next = outcome.nextWord?.lowercased()
                    else { return false }
                    return verbBeforeA.contains(prev) && next == "la"
                }
            ),
            evaluate(
                name: "R2 — jusqu'a → jusqu'à",
                description: "auto-corriger le suffixe a→à des mots collés jusqu'a / jusqu'a",
                outcomes: jusquOutcomes,
                replacement: { outcome in
                    let typed = outcome.typed
                    if typed.hasSuffix("a") { return String(typed.dropLast()) + "à" }
                    if typed.hasSuffix("A") { return String(typed.dropLast()) + "À" }
                    return typed
                },
                trigger: { _ in true }
            ),
        ]

        lines.append("== Simulation de règles proposées (corpus, sans modifier le moteur) ==")
        for rule in rules {
            let totalOutcomes = rule.totalAccentedGold + rule.totalPlainGold
            lines.append("\(rule.name)")
            lines.append("  déclencheur: \(rule.triggerDescription)")
            lines.append("  déclenchements: \(rule.triggered) (gold accentué: \(rule.triggeredAccentedGold), gold non accentué: \(rule.triggeredPlainGold))")
            lines.append("  gain: +\(rule.fixed) cas correctement auto-corrigés")
            lines.append("  risque: \(rule.falseOnPlainA) faux positifs sur gold non accentué, \(rule.broken) régressions")
            lines.append("  rappel auto-correction: avant \(pct(rule.baselineAccentedCorrect, rule.totalAccentedGold)) → après \(pct(rule.ruleAccentedCorrect, rule.totalAccentedGold))")
            lines.append("  cibles dans le périmètre: \(totalOutcomes)")
        }
        lines.append("")
    }

    // MARK: - Edge cases

    private struct EdgeSummary {
        let passed: Int
        let total: Int
    }

    @discardableResult
    private static func appendEdgeReport(
        edgeRows: [EdgeRow],
        frenchDictionary: CompactFrequencyDictionary?,
        englishDictionary: CompactFrequencyDictionary?,
        lines: inout [String]
    ) -> EdgeSummary {
        struct TagStats {
            var total = 0
            var passed = 0
            var falseCorrections = 0
        }
        var byTag: [String: TagStats] = [:]
        var failures: [(row: EdgeRow, actual: String, corrections: [String])] = []
        var passedTotal = 0
        for row in edgeRows {
            let engine = BilingualCorrectionEngine(
                frenchDictionary: frenchDictionary,
                englishDictionary: englishDictionary,
                languageModel: LanguageContextModel()
            )
            let sim = simulate(engine: engine, text: row.typed, sentenceID: row.id, targetByOrdinal: [:])
            let ok = sim.finalText == row.expected
            var stats = byTag[row.tag] ?? TagStats()
            stats.total += 1
            if ok { stats.passed += 1; passedTotal += 1 }
            // Any auto-correction on English-only rows is a false correction by construction.
            if row.tag == "english" {
                stats.falseCorrections += sim.corrections.count
            }
            byTag[row.tag] = stats
            if !ok {
                let correctionDescriptions = sim.corrections.map { "\($0.typed)->\($0.corrected)" }
                failures.append((row: row, actual: sim.finalText, corrections: correctionDescriptions))
            }
        }
        lines.append("== Edge cases franglais manuscrits ==")
        for tag in byTag.keys.sorted() {
            guard let stats = byTag[tag] else { continue }
            var suffix = ""
            if tag == "english" {
                suffix = ", fausses corrections=\(stats.falseCorrections)"
            }
            lines.append("\(tag)\t\(stats.passed)/\(stats.total)\t\(pct(stats.passed, stats.total))\(suffix)")
        }
        lines.append("")
        lines.append("-- Échecs edge cases (max 25, tri par tag) --")
        let sortedFailures = failures.sorted { lhs, rhs in
            if lhs.row.tag != rhs.row.tag { return lhs.row.tag < rhs.row.tag }
            return lhs.row.id < rhs.row.id
        }
        for failure in sortedFailures.prefix(25) {
            let corrections = failure.corrections.isEmpty ? "" : " [auto: \(failure.corrections.joined(separator: ", "))]"
            lines.append("\(failure.row.id) (\(failure.row.tag)): « \(failure.row.typed) » -> « \(failure.actual) » attendu « \(failure.row.expected) »\(corrections)")
        }
        lines.append("")
        return EdgeSummary(passed: passedTotal, total: edgeRows.count)
    }

    // MARK: - Failure reports

    private static func appendTopFailures(corpusRuns: [CorpusRun], lines: inout [String]) {
        lines.append("== Top 15 phrases en échec (corpus) ==")
        let sorted = corpusRuns.sorted { lhs, rhs in
            if lhs.failCount != rhs.failCount { return lhs.failCount > rhs.failCount }
            return lhs.row.id < rhs.row.id
        }
        for run in sorted.prefix(15) where run.failCount > 0 {
            let preview = run.row.text.count > 160 ? String(run.row.text.prefix(160)) + "…" : run.row.text
            let details = run.failureDetails.prefix(4).joined(separator: "; ")
            let extra = run.failureDetails.count > 4 ? " (+\(run.failureDetails.count - 4))" : ""
            lines.append("\(run.row.id) [\(run.row.split)] échecs=\(run.failCount): \(preview)")
            lines.append("  détails: \(details)\(extra)")
        }
        lines.append("")
    }

    private static func appendFalseCorrections(corpusRuns: [CorpusRun], lines: inout [String]) {
        var falseTargets: [(String, String, String, String, String)] = []
        var falseNonTargets: [(String, String, String)] = []
        for run in corpusRuns {
            for outcome in run.simulation.outcomes {
                if let spec = outcome.spec {
                    if let auto = outcome.autoCorrection,
                       auto.lowercased() != spec.gold.lowercased() {
                        falseTargets.append((run.row.id, spec.category, spec.typed, auto, spec.gold))
                    }
                } else if let auto = outcome.autoCorrection,
                          auto.lowercased() != outcome.typed.lowercased() {
                    falseNonTargets.append((run.row.id, outcome.typed, auto))
                }
            }
        }
        lines.append("== Fausses auto-corrections (corpus) ==")
        lines.append("cibles: \(falseTargets.count), hors cibles: \(falseNonTargets.count)")
        for item in falseTargets.prefix(25) {
            lines.append("  \(item.0) [\(item.1)] \(item.2)->\(item.3) (attendu \(item.4))")
        }
        for item in falseNonTargets.prefix(25) {
            lines.append("  \(item.0) [hors cible] \(item.1)->\(item.2)")
        }
        lines.append("")
    }

    // MARK: - TSV loading

    private static func loadCorpus(from url: URL) throws -> [CorpusRow] {
        let content = try String(contentsOf: url, encoding: .utf8)
        var rows: [CorpusRow] = []
        let lines = content.components(separatedBy: .newlines).filter { !$0.isEmpty }
        for line in lines.dropFirst() {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard cols.count >= 4 else { continue }
            let id = String(cols[0])
            let split = String(cols[1])
            let text = String(cols[2])
            var targets: [TargetSpec] = []
            for item in cols[3].split(separator: "|") {
                let parts = item.split(separator: ":", maxSplits: 3)
                guard parts.count == 4, let ordinal = Int(parts[0]) else { continue }
                targets.append(
                    TargetSpec(
                        ordinal: ordinal,
                        category: String(parts[1]),
                        typed: String(parts[2]),
                        gold: String(parts[3])
                    )
                )
            }
            rows.append(CorpusRow(id: id, split: split, text: text, targets: targets))
        }
        return rows
    }

    private static func loadEdges(from url: URL) throws -> [EdgeRow] {
        let content = try String(contentsOf: url, encoding: .utf8)
        var rows: [EdgeRow] = []
        let lines = content.components(separatedBy: .newlines).filter { !$0.isEmpty }
        for line in lines.dropFirst() {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard cols.count >= 4 else { continue }
            rows.append(
                EdgeRow(
                    id: String(cols[0]),
                    tag: String(cols[1]),
                    typed: String(cols[2]),
                    expected: String(cols[3])
                )
            )
        }
        return rows
    }

    private static func pct(_ numerator: Int, _ denominator: Int) -> String {
        guard denominator > 0 else { return "n/a" }
        return String(format: "%.1f%%", 100.0 * Double(numerator) / Double(denominator))
    }
}
