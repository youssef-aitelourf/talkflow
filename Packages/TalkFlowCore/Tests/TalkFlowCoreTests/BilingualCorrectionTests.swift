import Darwin
import Foundation
import Testing
@testable import TalkFlowCore

@Suite("Bilingual FR/EN Correction Engine (P1–P7)")
@MainActor
struct BilingualCorrectionTests {
    private func makeEngine() -> BilingualCorrectionEngine {
        BilingualCorrectionEngine()
    }

    // MARK: - Core Regression Matrix (Brief Table)

    @Test("All 12 minimum regression cases from the bilingual specification pass")
    func coreRegressionMatrix() {
        let engine = makeEngine()

        // 1. [I think we should meet] tomorow -> tomorrow (even on AZERTY!)
        let r1 = engine.computeSuggestionBar(
            contextBeforeInput: "I think we should meet tomorow",
            layoutMode: .azerty
        )
        #expect(r1.autoCorrection == "tomorrow")
        #expect(r1.languageProbabilities.english > 0.80)

        // 2. [this is my] quest -> quest (unchanged)
        let r2 = engine.computeSuggestionBar(
            contextBeforeInput: "this is my quest",
            layoutMode: .azerty
        )
        #expect(r2.autoCorrection == nil)

        // 3. [the bird left the] nest -> nest (unchanged)
        let r3 = engine.computeSuggestionBar(
            contextBeforeInput: "the bird left the nest",
            layoutMode: .azerty
        )
        #expect(r3.autoCorrection == nil)

        // 4. [je pense que] cest -> c'est
        let r4 = engine.computeSuggestionBar(
            contextBeforeInput: "je pense que cest",
            layoutMode: .azerty
        )
        #expect(r4.autoCorrection == "c'est")

        // 5. [je pense que ce] nest -> n'est
        let r5 = engine.computeSuggestionBar(
            contextBeforeInput: "je pense que ce nest",
            layoutMode: .azerty
        )
        #expect(r5.autoCorrection == "n'est")

        // 6. [on se voit] demian -> demain
        let r6 = engine.computeSuggestionBar(
            contextBeforeInput: "on se voit demian",
            layoutMode: .azerty
        )
        #expect(r6.autoCorrection == "demain")

        // 7. [je déploie] Ministral -> Ministral (unchanged)
        let r7 = engine.computeSuggestionBar(
            contextBeforeInput: "je déploie Ministral",
            layoutMode: .azerty
        )
        #expect(r7.autoCorrection == nil)

        // 8. [ou] + [est] -> suggestion "où est"
        let r8 = engine.computeSuggestionBar(
            contextBeforeInput: "ou est",
            layoutMode: .azerty
        )
        #expect(r8.autoCorrection == nil)
        let hasOuEst = r8.bar.contains { $0.replacementText == "où est" && $0.replaceCharacterCount == 6 }
        #expect(hasOuEst)

        // 9. [I] dont -> don't
        let r9 = engine.computeSuggestionBar(
            contextBeforeInput: "I dont",
            layoutMode: .azerty
        )
        #expect(r9.autoCorrection == "don't")

        // 10. [il] a -> a (unchanged)
        let r10 = engine.computeSuggestionBar(
            contextBeforeInput: "il a",
            layoutMode: .azerty
        )
        #expect(r10.autoCorrection == nil)

        // 11. [we need to] chekc -> check
        let r11 = engine.computeSuggestionBar(
            contextBeforeInput: "we need to chekc",
            layoutMode: .azerty
        )
        #expect(r11.autoCorrection == "check")

        // 12. [faut que je] verifie -> vérifie
        let r12 = engine.computeSuggestionBar(
            contextBeforeInput: "faut que je verifie",
            layoutMode: .azerty
        )
        #expect(r12.autoCorrection == "vérifie")
    }

    // MARK: - P1: Language Context & Merged Completions

    @Test("P1: English completions for 'mee' rank 'meeting' ahead of 'même' on AZERTY (even with alphabetical UITextChecker)")
    func englishCompletionsBeatFrenchInEnglishContext() {
        final class AlphabeticalMockBacking: SpellCheckerBacking {
            private let enValid: Set<String> = ["i", "think", "we", "should", "meek", "meet", "meeting", "tomorrow"]
            private let frValid: Set<String> = ["bonjour", "même", "mère", "métro"]
            func isValidWord(_ word: String, language: BilingualLanguage) -> Bool {
                let l = word.lowercased()
                return language == .english ? enValid.contains(l) : frValid.contains(l)
            }
            func guesses(for word: String, language: BilingualLanguage) -> [String] {
                if word.lowercased() == "bonjoru" && language == .french { return ["bonjour"] }
                return []
            }
            func completions(for prefix: String, language: BilingualLanguage) -> [String] {
                if prefix.lowercased() == "mee" {
                    // Simulate iOS UITextChecker's notorious alphabetical ordering & fuzzy FR match
                    return language == .english ? ["meek", "meet", "meeting"] : ["même", "mère", "métro"]
                }
                return []
            }
            func hasLearnedWord(_ word: String) -> Bool { false }
        }

        let engine = makeEngine()
        let backing = AlphabeticalMockBacking()
        let result = engine.computeSuggestionBar(
            contextBeforeInput: "I think we should mee",
            layoutMode: .azerty,
            backing: backing
        )
        let titles = result.bar.map { $0.replacementText.lowercased() }
        #expect(!titles.isEmpty)
        let meetingIndex = titles.firstIndex(of: "meeting")
        let memeIndex = titles.firstIndex(of: "même")
        #expect(meetingIndex != nil, "Expected 'meeting' in completions, got \(titles)")
        if let mIdx = meetingIndex, let fIdx = memeIndex {
            #expect(mIdx < fIdx)
        }
        // Frequency re-ranking must also put 'meeting' / 'meet' ahead of alphabetical 'meek'
        if let mIdx = meetingIndex, let meekIdx = titles.firstIndex(of: "meek") {
            #expect(mIdx < meekIdx)
        }

        // Verify TalkFlowUITests start-of-sentence typo ("Bonjoru" -> "Bonjour") still auto-corrects
        let uiTestCase = engine.computeSuggestionBar(
            contextBeforeInput: "Bonjoru",
            layoutMode: .azerty,
            backing: backing
        )
        #expect(uiTestCase.autoCorrection == "Bonjour")
    }

    @Test("P1: Sentence boundary resets language window while keeping smoothed session prior")
    func sentenceBoundaryResetsWindow() {
        let engine = makeEngine()
        engine.recordCommittedContext(contextBeforeInput: "Bonjour je pense que tout fonctionne bien.")
        #expect(engine.languageModel.sessionPriorFrench > 0.50)

        // New English sentence immediately switches dominant language to EN despite French session prior
        let enResult = engine.computeSuggestionBar(
            contextBeforeInput: "Bonjour je pense que tout fonctionne bien. I think we should meet tomorow",
            layoutMode: .azerty
        )
        #expect(enResult.languageProbabilities.english > 0.75)
        #expect(enResult.autoCorrection == "tomorrow")
    }

    // MARK: - P2: Fast Corrections Gated by P(lang), Not Layout

    @Test("P2: Safe French fast corrections work in both AZERTY and QWERTY, and 'dont' is protected in French")
    func fastCorrectionsLayoutIndependentAndCollisionSafe() {
        let engine = makeEngine()

        // "jai" -> "j'ai" in BOTH AZERTY and QWERTY!
        let azerty = engine.computeSuggestionBar(contextBeforeInput: "jai", layoutMode: .azerty)
        let qwerty = engine.computeSuggestionBar(contextBeforeInput: "jai", layoutMode: .qwerty)
        #expect(azerty.autoCorrection == "j'ai")
        #expect(qwerty.autoCorrection == "j'ai")

        // French "dont" must NEVER become "don't"
        let frDont = engine.computeSuggestionBar(
            contextBeforeInput: "le livre dont",
            layoutMode: .qwerty
        )
        #expect(frDont.autoCorrection == nil)

        // English contractions work on AZERTY too
        let imResult = engine.computeSuggestionBar(contextBeforeInput: "hey im", layoutMode: .azerty)
        #expect(imResult.autoCorrection == "I'm")

        // High-confidence EN bigram "I wont" -> "won't", while "we were" stays untouched
        let wontResult = engine.computeSuggestionBar(contextBeforeInput: "I wont", layoutMode: .azerty)
        #expect(wontResult.autoCorrection == "won't")

        let wereResult = engine.computeSuggestionBar(contextBeforeInput: "we were", layoutMode: .azerty)
        #expect(wereResult.autoCorrection == nil)
    }

    // MARK: - P3: Spatial Model, Neighbor-Key Benchmark (>= 90% Top-1) & Touch Coordinates

    @Test("P3: Neighbor-key & transposition typo benchmark achieves >= 90% top-1 accuracy")
    func neighborKeyBenchmarkAtLeast90Percent() {
        let engine = makeEngine()

        // 30 realistic FR & EN mobile typos (adjacent AZERTY/QWERTY keys, transpositions, missing double letters, accents)
        let cases: [(context: String, layout: KeyboardLayoutMode, expected: String)] = [
            // French on AZERTY
            ("je dis bonjoir", .azerty, "bonjour"),
            ("on se voit demian", .azerty, "demain"),
            ("mon clvaier", .azerty, "clavier"),
            ("un petit mesage", .azerty, "message"),
            ("je travial", .azerty, "travail"),
            ("c'est un projrt", .azerty, "projet"),
            ("merci beaucop", .azerty, "beaucoup"),
            ("le temps est superbr", .azerty, "superbe"),
            ("j'aime cette ideé", .azerty, "idée"),
            ("faut que je verifie", .azerty, "vérifie"),
            ("il fait froud", .azerty, "froid"),
            ("j'arrive bientot", .azerty, "bientôt"),
            ("c'est un gros probleme", .azerty, "problème"),
            ("le telephonr", .azerty, "téléphone"),
            ("c'est vraimrnt", .azerty, "vraiment"),
            // English on AZERTY & QWERTY
            ("I think we should meet tomorow", .azerty, "tomorrow"),
            ("we need to chekc", .azerty, "check"),
            ("let us schedule a meetong", .azerty, "meeting"),
            ("I really thimk", .azerty, "think"),
            ("you shoyld", .azerty, "should"),
            ("please send the mesage", .qwerty, "message"),
            ("this is an importamt", .qwerty, "important"),
            ("we will build a projrct", .qwerty, "project"),
            ("thanks for your helo", .qwerty, "help"),
            ("see you tomorow", .qwerty, "tomorrow"),
            ("that sounds greay", .qwerty, "great"),
            ("please recieve", .qwerty, "receive"),
            ("can you updatr", .qwerty, "update"),
            ("working on the keybpard", .qwerty, "keyboard"),
            ("the system works perfecly", .qwerty, "perfectly"),
        ]

        var hits = 0
        var misses: [String] = []
        for testCase in cases {
            let res = engine.computeSuggestionBar(
                contextBeforeInput: testCase.context,
                layoutMode: testCase.layout
            )
            let topCandidate = res.autoCorrection ?? res.bar.first(where: { !$0.isKeepOriginal })?.replacementText
            if topCandidate?.caseInsensitiveCompare(testCase.expected) == .orderedSame {
                hits += 1
            } else {
                misses.append("\(testCase.context) -> got \(topCandidate ?? "nil"), expected \(testCase.expected)")
            }
        }

        let accuracy = Double(hits) / Double(cases.count)
        #expect(
            accuracy >= 0.90,
            "Expected >= 90% top-1 accuracy, got \(Int(accuracy * 100))% (\(hits)/\(cases.count)). Misses: \(misses.joined(separator: "; "))"
        )
    }

    @Test("P3: Real touch point coordinates lower substitution cost toward the key the finger landed closest to")
    func touchPointGaussianDisambiguation() {
        // On AZERTY row 0: a(0,0), z(1,0), e(2,0), r(3,0), t(4,0), y(5,0), u(6,0), i(7,0), o(8,0), p(9,0)
        let nearU = KeyboardTouchPoint(x: 6.45, y: 0.0) // landed on edge between 'u' and 'i'
        let costToU = SpatialKeyboardModel.substitutionCost(
            typedChar: "i",
            typedBase: UInt8(ascii: "i"),
            candidateChar: "u",
            candidateBase: UInt8(ascii: "u"),
            layout: .azerty,
            touchPoint: nearU
        )
        let costToO = SpatialKeyboardModel.substitutionCost(
            typedChar: "i",
            typedBase: UInt8(ascii: "i"),
            candidateChar: "o",
            candidateBase: UInt8(ascii: "o"),
            layout: .azerty,
            touchPoint: nearU
        )
        #expect(costToU < costToO)
    }

    // MARK: - P4: Confidence Thresholds & Exclusions

    @Test("P4: Never auto-corrects internal uppercase, acronyms, URLs, emails, mentions, tags, or proper nouns")
    func p4Exclusions() {
        let engine = makeEngine()
        let protectedInputs = [
            "je déploie Ministral",
            "je déploie Ministral sur vLLM",
            "sur mon iPhone",
            "avec OpenRouter",
            "mon mail youssef@example.com",
            "voir https://github.com/youssef",
            "ping @youssef",
            "tag #talkflow",
            "version v2",
            "utilise API",
            "domaine google.com",
        ]
        for input in protectedInputs {
            let res = engine.computeSuggestionBar(contextBeforeInput: input, layoutMode: .azerty)
            #expect(res.autoCorrection == nil, "Expected no auto-correction for '\(input)', got '\(res.autoCorrection ?? "")'")
        }

        // Meanwhile clear single neighbor typo IS corrected
        let typoRes = engine.computeSuggestionBar(contextBeforeInput: "je dis bonjoir", layoutMode: .azerty)
        #expect(typoRes.autoCorrection == "bonjour")
    }

    // MARK: - P5: Accented Homographs & Single-Letter Words

    @Test("P5: Contextual French homographs and single-letter a/i handling")
    func p5HomographsAndSingleLetters() {
        let engine = makeEngine()

        // "bien sur" -> "sûr"
        let bienSur = engine.computeSuggestionBar(contextBeforeInput: "oui bien sur", layoutMode: .azerty)
        #expect(bienSur.autoCorrection == "sûr")

        // "la bas" -> "là-bas" (replaces 6 chars)
        let laBas = engine.computeSuggestionBar(contextBeforeInput: "je vais la bas", layoutMode: .azerty)
        #expect(laBas.autoCorrection == "là-bas")
        #expect(laBas.autoCorrectionReplaceCount == 6)

        // "par ou" -> "où"
        let parOu = engine.computeSuggestionBar(contextBeforeInput: "tu passes par ou", layoutMode: .azerty)
        #expect(parOu.autoCorrection == "où")

        // "a la" -> neutral suggestion "à la", NEVER auto-corrected
        let aLa = engine.computeSuggestionBar(contextBeforeInput: "il a la", layoutMode: .azerty)
        #expect(aLa.autoCorrection == nil)
        let hasALaSuggestion = aLa.bar.contains { $0.replacementText == "à la" && !$0.isAutoCorrection }
        #expect(hasALaSuggestion)

        // Standalone lowercase "i" in English -> "I"
        let enI = engine.computeSuggestionBar(contextBeforeInput: "when i", layoutMode: .azerty)
        #expect(enI.autoCorrection == "I")
    }

    // MARK: - P6: Safe Learning Integration

    @Test("P6: Engine detects typos close to frequent dictionary words so passive typing won't learn them")
    func p6NearFrequentWordDetection() {
        let engine = makeEngine()
        #expect(engine.isNearFrequentWord("bonjoir") == true)
        #expect(engine.isNearFrequentWord("tomorow") == true)
        #expect(engine.isNearFrequentWord("Ministral") == false)
        #expect(engine.isNearFrequentWord("SideStore") == false)
    }

    // MARK: - P7: Cache Invalidation, Next-Word Predictions, Elisions & Field Traits

    @Test("P7: Next-word predictions after space, elision guards, cache language bucket, and field traits")
    func p7SecondaryFeatures() {
        let engine = makeEngine()

        // 1. Next-word prediction after space (no longer empty!)
        let frNext = engine.computeSuggestionBar(contextBeforeInput: "je ", layoutMode: .azerty)
        #expect(!frNext.bar.isEmpty)
        let frAllNeutral = frNext.bar.allSatisfy { $0.replaceCharacterCount == 0 && !$0.isAutoCorrection }
        #expect(frAllNeutral)

        let enNext = engine.computeSuggestionBar(contextBeforeInput: "I think we ", layoutMode: .azerty)
        #expect(!enNext.bar.isEmpty)
        let enNextWords = Set(enNext.bar.map(\.replacementText))
        let hasExpectedEnNext = !enNextWords.isDisjoint(with: ["need", "can", "should"])
        #expect(hasExpectedEnNext)

        // 2. English contractions are never split as French elisions
        #expect(KeyboardLayoutEngine.splitFrenchElision("don't") == nil)
        #expect(KeyboardLayoutEngine.splitFrenchElision("I'm") == nil)
        #expect(KeyboardLayoutEngine.splitFrenchElision("can't") == nil)
        #expect(KeyboardLayoutEngine.splitFrenchElision("c'mon") == nil)
        #expect(KeyboardLayoutEngine.splitFrenchElision("j'ecris")?.stem == "ecris")

        // 3. Cache does not serve stale results when context language flips
        let enQuest = engine.computeSuggestionBar(contextBeforeInput: "this is my quest", layoutMode: .azerty)
        #expect(enQuest.autoCorrection == nil)
        let frQuest = engine.computeSuggestionBar(contextBeforeInput: "je sais ce quest", layoutMode: .azerty)
        #expect(frQuest.autoCorrection == "qu'est")

        // 4. Field traits suppress auto-correction (and suggestions on secure fields)
        let noAuto = engine.computeSuggestionBar(
            contextBeforeInput: "je dis bonjoir",
            layoutMode: .azerty,
            fieldTraits: KeyboardFieldTraits(autocorrectionDisabled: true)
        )
        #expect(noAuto.autoCorrection == nil)

        let urlField = engine.computeSuggestionBar(
            contextBeforeInput: "je dis bonjoir",
            layoutMode: .azerty,
            fieldTraits: KeyboardFieldTraits(isNonProseKeyboardType: true)
        )
        #expect(urlField.autoCorrection == nil)

        let secureField = engine.computeSuggestionBar(
            contextBeforeInput: "je dis bonjoir",
            layoutMode: .azerty,
            fieldTraits: KeyboardFieldTraits(isSecureTextEntry: true)
        )
        #expect(secureField.autoCorrection == nil)
        #expect(secureField.bar.isEmpty)
    }

    // MARK: - Bugs #6, #7, #8: Contextual Accent Restoration, Unapostrophed Elisions & Glued-Word Splitting

    @Test("Bug #6: Contextual auxiliary + past participle and 'venir de' + infinitive rules")
    func contextualAccentAndVenirDeRules() {
        let engine = makeEngine()

        // Auxiliary + past participle -> prefers -é form instead of -e noun/present form
        #expect(engine.computeSuggestionBar(contextBeforeInput: "c'etait regle", layoutMode: .azerty).autoCorrection == "réglé")
        #expect(engine.computeSuggestionBar(contextBeforeInput: "c’était regle", layoutMode: .azerty).autoCorrection == "réglé")
        #expect(engine.computeSuggestionBar(contextBeforeInput: "Il a ete regle", layoutMode: .azerty).autoCorrection == "réglé")
        #expect(engine.computeSuggestionBar(contextBeforeInput: "il a verifie", layoutMode: .azerty).autoCorrection == "vérifié")

        // Non-auxiliary keeps noun/present preference or ambiguity in bar
        #expect(engine.computeSuggestionBar(contextBeforeInput: "c'est une regle", layoutMode: .azerty).autoCorrection == "règle")
        #expect(engine.computeSuggestionBar(contextBeforeInput: "faut que je verifie", layoutMode: .azerty).autoCorrection == "vérifie")

        // Ambiguous accent forms without contextual rule do NOT force auto-correction
        let eleve = engine.computeSuggestionBar(contextBeforeInput: "C'est un eleve", layoutMode: .azerty)
        #expect(eleve.autoCorrection == nil)
        let eleveTitles = Set(eleve.bar.map(\.replacementText))
        #expect(eleveTitles.contains("élevé") && eleveTitles.contains("élève"))

        // "venir de" + vowel-initial infinitive -> proposes "d'..." before accent restoration
        #expect(engine.computeSuggestionBar(contextBeforeInput: "Je viens decrire", layoutMode: .azerty).autoCorrection == "d'écrire")
        #expect(engine.computeSuggestionBar(contextBeforeInput: "Il vient darriver", layoutMode: .azerty).autoCorrection == "d'arriver")
        #expect(engine.computeSuggestionBar(contextBeforeInput: "Je viens daller", layoutMode: .azerty).autoCorrection == "d'aller")
        #expect(engine.computeSuggestionBar(contextBeforeInput: "Je viens douvrir", layoutMode: .azerty).autoCorrection == "d'ouvrir")
        #expect(engine.computeSuggestionBar(contextBeforeInput: "Je viens dentendre", layoutMode: .azerty).autoCorrection == "d'entendre")

        // Genuine French verbs starting with d + vowel after "viens" are NOT broken
        #expect(engine.computeSuggestionBar(contextBeforeInput: "Je viens dire", layoutMode: .azerty).autoCorrection == nil)
    }

    @Test("Bug #7: Generic French elision without apostrophe after subject pronouns without false positives")
    func contextualFrenchElisionWithoutApostrophe() {
        let engine = makeEngine()

        // Missing apostrophe after subject pronouns -> auto-corrected
        #expect(engine.computeSuggestionBar(contextBeforeInput: "tu mas", layoutMode: .azerty).autoCorrection == "m'as")
        #expect(engine.computeSuggestionBar(contextBeforeInput: "qu'il ma", layoutMode: .azerty).autoCorrection == "m'a")
        #expect(engine.computeSuggestionBar(contextBeforeInput: "qu’il ma", layoutMode: .azerty).autoCorrection == "m'a")
        #expect(engine.computeSuggestionBar(contextBeforeInput: "il ma", layoutMode: .azerty).autoCorrection == "m'a")
        #expect(engine.computeSuggestionBar(contextBeforeInput: "tu mavais", layoutMode: .azerty).autoCorrection == "m'avais")
        #expect(engine.computeSuggestionBar(contextBeforeInput: "il maurait", layoutMode: .azerty).autoCorrection == "m'aurait")
        #expect(engine.computeSuggestionBar(contextBeforeInput: "tu tas", layoutMode: .azerty).autoCorrection == "t'as")
        #expect(engine.computeSuggestionBar(contextBeforeInput: "je tai", layoutMode: .azerty).autoCorrection == "t'ai")
        #expect(engine.computeSuggestionBar(contextBeforeInput: "tu las", layoutMode: .azerty).autoCorrection == "l'as")
        #expect(engine.computeSuggestionBar(contextBeforeInput: "je lai", layoutMode: .azerty).autoCorrection == "l'ai")

        // "on la" offers "l'a" in bar without forcing auto-correction (preserves "on la voit")
        let onLa = engine.computeSuggestionBar(contextBeforeInput: "oui on la", layoutMode: .azerty)
        #expect(onLa.autoCorrection == nil)
        #expect(onLa.bar.contains { $0.replacementText == "l'a" })

        // False-positive guards: possessives & genuine verb conjugations must stay untouched
        #expect(engine.computeSuggestionBar(contextBeforeInput: "dans ma maison", layoutMode: .azerty).autoCorrection == nil)
        #expect(engine.computeSuggestionBar(contextBeforeInput: "c'est ma voiture", layoutMode: .azerty).autoCorrection == nil)
        #expect(engine.computeSuggestionBar(contextBeforeInput: "dans la maison", layoutMode: .azerty).autoCorrection == nil)
        #expect(engine.computeSuggestionBar(contextBeforeInput: "tu savais", layoutMode: .azerty).autoCorrection == nil)
        #expect(engine.computeSuggestionBar(contextBeforeInput: "vous savez", layoutMode: .azerty).autoCorrection == nil)
        #expect(engine.computeSuggestionBar(contextBeforeInput: "ils sont", layoutMode: .azerty).autoCorrection == nil)
        #expect(engine.computeSuggestionBar(contextBeforeInput: "vous lavez", layoutMode: .azerty).autoCorrection == nil)
    }

    @Test("Bug #8: Compound glued-word splitting proposes multi-word splits in suggestion bar")
    func gluedWordCompoundSplitting() {
        let engine = makeEngine()

        let nesgaps = engine.computeSuggestionBar(contextBeforeInput: "ce nesgaps", layoutMode: .azerty)
        #expect(nesgaps.autoCorrection == nil)
        #expect(nesgaps.bar.contains { $0.replacementText == "n'est pas" })

        let ceNestpas = engine.computeSuggestionBar(contextBeforeInput: "ce nestpas", layoutMode: .azerty)
        #expect(ceNestpas.bar.contains { $0.replacementText == "n'est pas" })

        let nestpas = engine.computeSuggestionBar(contextBeforeInput: "nestpas", layoutMode: .azerty)
        #expect(nestpas.bar.contains { $0.replacementText == "n'est pas" })

        let cestpas = engine.computeSuggestionBar(contextBeforeInput: "cestpas", layoutMode: .azerty)
        #expect(cestpas.bar.contains { $0.replacementText == "c'est pas" })

        let jenesais = engine.computeSuggestionBar(contextBeforeInput: "jenesais", layoutMode: .azerty)
        #expect(jenesais.bar.contains { $0.replacementText == "je ne sais" })

        // Proper nouns mid-sentence must still stay untouched
        let proper = engine.computeSuggestionBar(contextBeforeInput: "avec Sidestore", layoutMode: .azerty)
        #expect(proper.autoCorrection == nil)
        #expect(!proper.bar.contains { $0.replacementText.contains(" ") })
    }

    // MARK: - Performance & Memory Budget Tests

    @Test("Performance: 1000 computeSuggestionBar calls complete in well under 5 seconds")
    func performance1000CallsUnder5Seconds() {
        let engine = makeEngine()
        let samples = [
            "I think we should meet tomorow",
            "je pense que ce nest",
            "on se voit demian",
            "this is my quest",
            "we need to chekc",
            "faut que je verifie",
            "I think we should mee",
            "je déploie Ministral",
            "ou est",
            "je ",
        ]

        let start = CFAbsoluteTimeGetCurrent()
        for i in 0..<1000 {
            // Alternate cache clears periodically to measure uncached real compute cost
            if i % 50 == 0 {
                engine.clearCache()
            }
            let sample = samples[i % samples.count]
            _ = engine.computeSuggestionBar(contextBeforeInput: sample, layoutMode: .azerty)
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        #expect(elapsed < 5.0, "1000 calls took \(String(format: "%.3f", elapsed))s (budget < 5.0s)")
    }

    @Test("Memory: mmapped FR + EN dictionaries add < 8 MB of dirty/physical footprint")
    func mmappedDictionaryDirtyMemoryUnder8MB() {
        let before = Self.currentPhysicalFootprintBytes()
        let fr = CompactFrequencyDictionary.loadBundled(languageCode: "fr")
        let en = CompactFrequencyDictionary.loadBundled(languageCode: "en")
        #expect(fr != nil)
        #expect(en != nil)
        #expect((fr?.wordCount ?? 0) >= 50_000)
        #expect((en?.wordCount ?? 0) >= 50_000)

        // Exercise lookups across both dictionaries to verify clean mmap paging
        _ = fr?.symSpellCandidates(for: "bonjoir")
        _ = en?.symSpellCandidates(for: "tomorow")
        _ = fr?.completions(forPrefix: "bonj")
        _ = en?.completions(forPrefix: "mee")

        let after = Self.currentPhysicalFootprintBytes()
        if before > 0 && after >= before {
            let deltaMB = Double(after - before) / (1024.0 * 1024.0)
            #expect(deltaMB < 8.0, "Dictionary mmap dirty footprint delta was \(String(format: "%.2f", deltaMB)) MB (budget < 8 MB)")
        }
    }

    private static func currentPhysicalFootprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
        let kr: kern_return_t = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return info.phys_footprint
    }

    // MARK: - Hot-path caches

    @Test("LanguageContextModel reuses its result while the completed context words and prior are unchanged")
    func languageContextCacheSkipsRedundantEvaluation() {
        let model = LanguageContextModel()
        var lexicalCalls = 0
        let evidence: (String) -> LexicalLanguageEvidence = { token in
            lexicalCalls += 1
            return ["je", "pense", "que"].contains(token.lowercased()) ? .frenchOnly : .neither
        }

        let first = model.evaluate(contextBeforeInput: "je pense que bon", lexicalEvidence: evidence)
        let callsAfterFirst = lexicalCalls
        #expect(callsAfterFirst == 3)
        let second = model.evaluate(contextBeforeInput: "je pense que bonj", lexicalEvidence: evidence)
        #expect(second == first)
        #expect(lexicalCalls == callsAfterFirst)
        #expect(model.contextEvaluationCount == 1)

        model.updateSessionPrior(observedFrenchProbability: 0.95)
        _ = model.evaluate(contextBeforeInput: "je pense que bonjo", lexicalEvidence: evidence)
        #expect(model.contextEvaluationCount == 2)

        model.invalidateContextCache()
        _ = model.evaluate(contextBeforeInput: "je pense que bonjou", lexicalEvidence: evidence)
        #expect(model.contextEvaluationCount == 3)

        _ = model.evaluate(contextBeforeInput: "je pense que bonjour et", lexicalEvidence: evidence)
        #expect(model.contextEvaluationCount == 4)
    }

    @Test("Engine evaluates context once per word, scores spelling once per keystroke, and keeps identical results")
    func engineHotPathCachesKeepResults() {
        final class CountingBacking: SpellCheckerBacking {
            private let valid: Set<String> = ["we", "need", "to", "check", "chef", "cheek", "chick", "the", "next"]
            var validityQueries: [String] = []
            func isValidWord(_ word: String, language: BilingualLanguage) -> Bool {
                validityQueries.append("\(language.rawValue)|\(word.lowercased())")
                return language == .english && valid.contains(word.lowercased())
            }
            func guesses(for word: String, language: BilingualLanguage) -> [String] { [] }
            func completions(for prefix: String, language: BilingualLanguage) -> [String] { [] }
            func hasLearnedWord(_ word: String) -> Bool { false }
        }

        let engine = makeEngine()
        let backing = CountingBacking()
        let keystrokes = ["we need to c", "we need to ch", "we need to che", "we need to chek", "we need to chekc"]
        var cachedResults: [CorrectionResult] = []
        for context in keystrokes {
            backing.validityQueries.removeAll()
            let scoringBefore = engine.spellingScoringCount
            cachedResults.append(engine.computeSuggestionBar(contextBeforeInput: context, layoutMode: .azerty, backing: backing))
            #expect(Set(backing.validityQueries).count == backing.validityQueries.count, "Duplicate UITextChecker lookups for \(context)")
            #expect(engine.spellingScoringCount - scoringBefore <= 1)
        }
        #expect(engine.languageModel.contextEvaluationCount == 1)
        #expect(cachedResults.last?.autoCorrection == "check")

        for (index, context) in keystrokes.enumerated() {
            let fresh = makeEngine().computeSuggestionBar(contextBeforeInput: context, layoutMode: .azerty, backing: CountingBacking())
            #expect(fresh == cachedResults[index], "Cached engine diverged from a fresh engine for \(context)")
        }
    }
}
