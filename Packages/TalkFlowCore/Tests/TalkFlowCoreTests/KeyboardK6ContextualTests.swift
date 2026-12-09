import Foundation
import Testing
@testable import TalkFlowCore

@Suite("Keyboard K6 Contextual Extras (K6.1–K6.9)")
@MainActor
struct KeyboardK6ContextualTests {
    // MARK: - K6.1: Contextual Layouts & TLD Callout

    @Test("K6.1: Field contexts produce exact bottom-row tokens, TLD variants, and locale decimal separators")
    func contextualLayoutsAndTLDs() {
        // Standard with emoji key (no globe) vs with globe
        #expect(
            KeyboardLayoutEngine.bottomRowTokens(for: .standard, needsGlobe: false, includeEmojiKey: true)
                == ["123", "emoji", "space", "return"]
        )
        #expect(
            KeyboardLayoutEngine.bottomRowTokens(for: .standard, needsGlobe: true, includeEmojiKey: true)
                == ["123", "globe", "space", "return"]
        )

        // URL: NO wide space bar, `/` and `.` directly in bottom row
        #expect(
            KeyboardLayoutEngine.bottomRowTokens(for: .url, needsGlobe: false)
                == ["123", "/", ".", "return"]
        )
        #expect(KeyboardFieldContext.url.showsSpaceBar == false)

        // WebSearch: space + `.`
        #expect(
            KeyboardLayoutEngine.bottomRowTokens(for: .webSearch, needsGlobe: false)
                == ["123", "space", ".", "return"]
        )

        // Email & Twitter
        #expect(
            KeyboardLayoutEngine.bottomRowTokens(for: .emailAddress, needsGlobe: false)
                == ["123", "space", "@", ".", "return"]
        )
        #expect(
            KeyboardLayoutEngine.bottomRowTokens(for: .twitter, needsGlobe: false)
                == ["123", "space", "@", "#", "return"]
        )

        // numbersAndPunctuation opens directly on 123
        #expect(KeyboardFieldContext.numbersAndPunctuation.startsOnNumbersPage == true)
        #expect(KeyboardFieldContext.standard.startsOnNumbersPage == false)

        // TLD long-press variants
        let urlTLDs = KeyboardLayoutEngine.tldLongPressVariants(for: .url)
        #expect(urlTLDs.contains(".com"))
        #expect(urlTLDs.contains(".fr"))
        #expect(urlTLDs.contains(".io"))
        #expect(urlTLDs.contains(".edu"))
        #expect(KeyboardLayoutEngine.tldLongPressVariants(for: .standard).isEmpty)

        let emailBE = KeyboardLayoutEngine.tldLongPressVariants(for: .emailAddress, locale: Locale(identifier: "fr_BE"))
        #expect(emailBE.contains(".be"))
        let emailUK = KeyboardLayoutEngine.tldLongPressVariants(for: .emailAddress, locale: Locale(identifier: "en_GB"))
        #expect(emailUK.contains(".co.uk"))

        // webSearch & twitter allow normal word correction while P4 still protects domains / @handles / #tags
        let webTraits = KeyboardFieldTraits(inputProfile: .webSearch)
        #expect(webTraits.shouldSuppressAutoCorrection == false)
        let engine = BilingualCorrectionEngine()
        let plainSearch = engine.computeSuggestionBar(
            contextBeforeInput: "je cherche bonjoir",
            layoutMode: .azerty,
            fieldTraits: webTraits
        )
        #expect(plainSearch.autoCorrection == "bonjour")
        let domainSearch = engine.computeSuggestionBar(
            contextBeforeInput: "github.com",
            layoutMode: .azerty,
            fieldTraits: webTraits
        )
        #expect(domainSearch.autoCorrection == nil)

        let twitterTraits = KeyboardFieldTraits(inputProfile: .twitter)
        #expect(twitterTraits.shouldSuppressAutoCorrection == false)
        let mention = engine.computeSuggestionBar(
            contextBeforeInput: "@bonjoir",
            layoutMode: .azerty,
            fieldTraits: twitterTraits
        )
        #expect(mention.autoCorrection == nil)
    }

    // MARK: - K6.2: Return Key FR/EN Titles & Action Prominence

    @Test("K6.2: Return key returns localized FR and EN labels and prominent style for all non-default types")
    func returnKeyLocalizedTitles() {
        let fr = Locale(identifier: "fr_FR")
        let en = Locale(identifier: "en_US")

        #expect(KeyboardReturnKeyStyle.go.localizedTitle(locale: fr) == "Aller")
        #expect(KeyboardReturnKeyStyle.go.localizedTitle(locale: en) == "Go")
        #expect(KeyboardReturnKeyStyle.send.localizedTitle(locale: fr) == "Envoyer")
        #expect(KeyboardReturnKeyStyle.send.localizedTitle(locale: en) == "Send")
        #expect(KeyboardReturnKeyStyle.search.localizedTitle(locale: fr) == "Rechercher")
        #expect(KeyboardReturnKeyStyle.search.localizedTitle(locale: en) == "Search")
        #expect(KeyboardReturnKeyStyle.done.localizedTitle(locale: fr) == "OK")
        #expect(KeyboardReturnKeyStyle.done.localizedTitle(locale: en) == "Done")
        #expect(KeyboardReturnKeyStyle.default.isProminentAction == false)
        #expect(KeyboardReturnKeyStyle.next.isProminentAction == true)
        #expect(KeyboardReturnKeyStyle.continue.isProminentAction == true)
    }

    // MARK: - K6.3: Smart Punctuation

    @Test("K6.3: Smart quotes FR/EN, smart apostrophe, smart em-dash, optional FR NBSP, and smart spacing")
    func smartPunctuationRules() {
        let frProbs = LanguageProbabilities(french: 0.90)
        let enProbs = LanguageProbabilities(french: 0.10)
        let standard = KeyboardFieldTraits.standard

        // EN opening & closing double quotes
        let enOpen = SmartPunctuationEngine.transformTypedCharacter("\"", contextBeforeInput: "He said ", traits: standard, languageProbabilities: enProbs)
        #expect(enOpen.insertText == "\u{201C}")
        let enClose = SmartPunctuationEngine.transformTypedCharacter("\"", contextBeforeInput: "He said \u{201C}hello", traits: standard, languageProbabilities: enProbs)
        #expect(enClose.insertText == "\u{201D}")

        // FR opening & closing guillemets with U+00A0
        let frOpen = SmartPunctuationEngine.transformTypedCharacter("\"", contextBeforeInput: "Il dit ", traits: standard, languageProbabilities: frProbs)
        #expect(frOpen.insertText == "«\u{00A0}")
        let frClose = SmartPunctuationEngine.transformTypedCharacter("\"", contextBeforeInput: "Il dit «\u{00A0}salut", traits: standard, languageProbabilities: frProbs)
        #expect(frClose.insertText == "\u{00A0}»")

        // Smart apostrophe
        let apos = SmartPunctuationEngine.transformTypedCharacter("'", contextBeforeInput: "c", traits: standard, languageProbabilities: frProbs)
        #expect(apos.insertText == "\u{2019}")

        // Smart em-dash: "--" -> "—"
        let dash = SmartPunctuationEngine.transformTypedCharacter("-", contextBeforeInput: "wait -", traits: standard, languageProbabilities: enProbs)
        #expect(dash.deleteCount == 1)
        #expect(dash.insertText == "—")

        // Disabled smart quotes/dashes respected
        let noSmart = KeyboardFieldTraits(smartQuotesEnabled: false, smartDashesEnabled: false)
        #expect(SmartPunctuationEngine.transformTypedCharacter("\"", contextBeforeInput: "", traits: noSmart, languageProbabilities: frProbs).insertText == "\"")
        #expect(SmartPunctuationEngine.transformTypedCharacter("-", contextBeforeInput: "-", traits: noSmart, languageProbabilities: frProbs).deleteCount == 0)

        // Optional FR non-breaking space before ? ! : ; (OFF by default, ON when enabled)
        let qOff = SmartPunctuationEngine.transformTypedCharacter("?", contextBeforeInput: "Salut", traits: standard, languageProbabilities: frProbs, frenchSpaceBeforePunctuation: false)
        #expect(qOff.insertText == "?")
        let qOn = SmartPunctuationEngine.transformTypedCharacter("?", contextBeforeInput: "Salut", traits: standard, languageProbabilities: frProbs, frenchSpaceBeforePunctuation: true)
        #expect(qOn.insertText == "\u{00A0}?")

        // Smart trailing space trim before comma right after suggestion insertion
        let commaTrim = SmartPunctuationEngine.transformTypedCharacter(",", contextBeforeInput: "bonjour ", traits: standard, languageProbabilities: frProbs, justInsertedTrailingSpace: true)
        #expect(commaTrim.deleteCount == 1)
        #expect(commaTrim.insertText == ",")
    }

    // MARK: - K6.4: Homemade AutoFill ("Mes infos")

    @Test("K6.4: UserProfileAutofillEngine suggests profile values on focus, prefix matches, contact names, and persists")
    func homemadeAutofill() {
        let profile = UserProfileInfo(
            givenName: "Youssef",
            familyName: "Ait El Ourf",
            nickname: "Youss",
            emails: ["youssef@example.com", "pro@talkflow.app"],
            phones: ["+33 6 12 34 56 78"],
            streetLine1: "10 Rue de la Paix",
            postalCode: "75002",
            city: "Paris",
            country: "France",
            organization: "TalkFlow"
        )

        // Empty email field -> immediate email suggestions on focus
        let emailSugs = UserProfileAutofillEngine.suggestions(contentType: .emailAddress, typedPrefix: nil, profile: profile)
        #expect(emailSugs.count == 2)
        #expect(emailSugs[0].replacementText == "youssef@example.com")
        #expect(emailSugs[0].isAutofill == true)
        #expect(emailSugs[0].sfSymbolName == "envelope.fill")

        // Empty street address field -> immediate full address suggestion
        let addrSugs = UserProfileAutofillEngine.suggestions(contentType: .fullStreetAddress, typedPrefix: "", profile: profile)
        #expect(addrSugs.first?.replacementText == "10 Rue de la Paix, 75002 Paris, France")

        // Without textContentType: >= 3-char exact prefix of email triggers suggestion; 2 chars does not
        let shortPrefix = UserProfileAutofillEngine.suggestions(contentType: .none, typedPrefix: "yo", profile: profile)
        #expect(shortPrefix.isEmpty)
        let prefixMatch = UserProfileAutofillEngine.suggestions(contentType: .none, typedPrefix: "yous", profile: profile)
        let prefixTexts = prefixMatch.map(\.replacementText)
        #expect(prefixTexts.contains("youssef@example.com"))
        #expect(prefixTexts.contains("Youssef Ait El Ourf"))

        // Contact names from UILexicon suggested in name fields
        let contactSugs = UserProfileAutofillEngine.suggestions(
            contentType: .name,
            typedPrefix: "Mar",
            profile: profile,
            contactNames: ["Marie", "Marc"]
        )
        let contactTexts = contactSugs.map(\.replacementText)
        #expect(contactTexts.contains("Marie"))

        // Round-trip persistence via SharedTranscriptionBridge
        let suite = "talkflow.test.k6.profile.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let bridge = SharedTranscriptionBridge(defaults: defaults)
        bridge.saveUserProfile(profile)
        #expect(bridge.readUserProfile() == profile)
    }

    // MARK: - K6.5: Empty-Field Sentence Starters & Punctuation Predictions

    @Test("K6.5: Empty field proposes sentence starters by dominant language and comma proposes clause continuations")
    func emptyFieldAndClausePredictions() {
        let engine = BilingualCorrectionEngine()

        // Empty field in FR session -> French starters
        engine.languageModel.reset(resetSessionPrior: false)
        engine.languageModel.updateSessionPrior(observedFrenchProbability: 0.90)
        let frStart = engine.computeSuggestionBar(contextBeforeInput: "", layoutMode: .azerty)
        let frWords = frStart.bar.map(\.replacementText)
        #expect(frWords == ["Je", "Le", "Bonjour"])

        // Comma continuation in English
        let enComma = engine.computeSuggestionBar(contextBeforeInput: "I think we should go, ", layoutMode: .azerty)
        let enClauseWords = enComma.bar.map(\.replacementText)
        #expect(enClauseWords == ["and", "but", "I"])
    }

    // MARK: - K6.8 & K6.9: One-Handed Mode & Emoji Catalog

    @Test("K6.8 & K6.9: One-handed mode persists and emoji catalog supports FR/EN search & MRU recents")
    func oneHandedAndEmojiCatalog() {
        let suite = "talkflow.test.k6.extras.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let bridge = SharedTranscriptionBridge(defaults: defaults)
        bridge.saveOneHandedMode(.right)
        bridge.saveFrenchSpaceBeforePunctuation(true)
        #expect(bridge.readOneHandedMode() == .right)
        #expect(bridge.readFrenchSpaceBeforePunctuation() == true)

        // FR and EN emoji keyword search
        let frHearts = EmojiCatalog.search("coeur")
        let enHearts = EmojiCatalog.search("heart")
        #expect(frHearts.contains("❤️"))
        #expect(enHearts.contains("❤️"))
        #expect(EmojiCatalog.search("cafe").contains("☕"))

        // Persisted MRU recents
        let recents = EmojiRecentsStore(defaults: defaults, maxCount: 10)
        recents.record("🚀")
        recents.record("🔥")
        recents.record("🚀") // promoted back to top
        #expect(recents.recents.prefix(2) == ["🚀", "🔥"])

        let reloaded = EmojiRecentsStore(defaults: defaults, maxCount: 10)
        #expect(reloaded.recents.prefix(2) == ["🚀", "🔥"])
    }
}
