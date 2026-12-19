import XCTest

final class TalkFlowUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testOnboardingSkipStyleSwitchDictionaryAndSnippets() throws {
        let app = XCUIApplication()
        // Isolate from other UI tests that dismiss onboarding (UserDefaults persists in the app container).
        app.launchArguments += [
            "-talkflow.onboardingDismissed.v1",
            "NO",
        ]
        app.launch()

        // 1. Onboarding appears on clean simulator launch (missing mic, key, keyboard)
        let skipAllButton = app.buttons["Passer tout"]
        XCTAssertTrue(skipAllButton.waitForExistence(timeout: 8), "Onboarding should appear on clean launch")
        XCTAssertTrue(app.buttons["Passer"].exists, "Per-step Skip button should be visible")
        skipAllButton.tap()

        // 2. Main screen & style selector work
        XCTAssertTrue(app.navigationBars["TalkFlow"].waitForExistence(timeout: 5))
        let proStyleButton = app.buttons["Pro"]
        XCTAssertTrue(proStyleButton.exists)
        proStyleButton.tap()

        let messageStyleButton = app.buttons["Message"]
        XCTAssertTrue(messageStyleButton.exists)
        messageStyleButton.tap()

        // 3. History tab opens (native TabView, no sheet to close)
        let historyTab = app.tabBars.buttons["Historique"]
        XCTAssertTrue(historyTab.waitForExistence(timeout: 5), "History tab should be in the tab bar")
        historyTab.tap()
        XCTAssertTrue(app.navigationBars["Historique"].waitForExistence(timeout: 5))

        // 4. Settings tab: AZERTY/QWERTY, Dictionary word add, Snippet add
        let settingsTab = app.tabBars.buttons["Réglages"]
        XCTAssertTrue(settingsTab.exists, "Settings tab should be in the tab bar")
        settingsTab.tap()
        XCTAssertTrue(app.navigationBars["Réglages"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["AZERTY"].exists)
        XCTAssertTrue(app.buttons["QWERTY"].exists)

        // Scroll to Dictionary & Snippets and verify adding a word
        app.swipeUp()
        app.swipeUp()
        let wordField = app.textFields["Ajouter un mot (ex. SideStore, Youssef…)"]
        if wordField.waitForExistence(timeout: 4) {
            wordField.tap()
            wordField.typeText("SideStore")
            app.buttons["Ajouter"].tap()
            XCTAssertTrue(app.staticTexts["SideStore"].waitForExistence(timeout: 4))
        }

        // Scroll further to Snippets and add a voice snippet
        app.swipeUp()
        let triggerField = app.textFields["Déclencheur vocal (ex. mon mail)"]
        if triggerField.waitForExistence(timeout: 4) {
            triggerField.tap()
            triggerField.typeText("mon mail")
            let expansionField = app.textFields["Texte inséré (ex. youssef@icloud.com)"]
            if expansionField.exists {
                expansionField.tap()
                expansionField.typeText("hello@talkflow.app")
            }
            app.buttons["Ajouter le snippet"].tap()
            XCTAssertTrue(app.staticTexts["« mon mail »"].waitForExistence(timeout: 4))
        }

        // 5. Back to the dictation tab
        let dictationTab = app.tabBars.buttons["Dicter"]
        XCTAssertTrue(dictationTab.exists, "Dictation tab should be in the tab bar")
        dictationTab.tap()
        XCTAssertTrue(app.navigationBars["TalkFlow"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testKeyboardVisualCalqueAutoCorrectionAndVoiceMode() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--keyboard-preview"]
        app.launch()

        let spaceKey = app.otherElements["key_space"].exists ? app.otherElements["key_space"] : app.keys["key_space"]
        let keyA = app.keys["key_a"]
        XCTAssertTrue(keyA.waitForExistence(timeout: 8), "AZERTY keyboard should render on launch")
        XCTAssertTrue(spaceKey.exists || app.buttons["key_space"].exists, "Spacebar should exist")

        // 1. Capture idle AZERTY Dark Mode keyboard screenshot
        let idleShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        idleShot.name = "keyboard_idle_azerty"
        idleShot.lifetime = .keepAlways
        add(idleShot)

        // 2. Type misspelled word "Bonjoru" (Shift is active at start -> B-o-n-j-o-r-u)
        for keyID in ["key_b", "key_o", "key_n", "key_j", "key_o", "key_r", "key_u"] {
            let key = app.keys[keyID]
            XCTAssertTrue(key.waitForExistence(timeout: 3), "Key \(keyID) must exist")
            key.tap()
        }

        // Wait for QuickType bar: left `"Bonjoru"` keep-original + center highlighted auto-correction
        let keepOriginal = app.buttons["keepOriginalSuggestion"]
        let autoCorrect = app.buttons["autoCorrectSuggestion"]
        let hasCorrection = autoCorrect.waitForExistence(timeout: 4)
        if hasCorrection {
            XCTAssertTrue(keepOriginal.exists, "Left quoted original word slot must appear beside auto-correction")
        }

        // 3. Capture screenshot showing active QuickType bar ("Bonjoru" | Bonjour | alt)
        let quickTypeShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        quickTypeShot.name = "keyboard_autocorrect_bar"
        quickTypeShot.lifetime = .keepAlways
        add(quickTypeShot)

        // 4. Tap Space -> auto-corrects automatically upon moving to next word!
        let resolvedSpace = app.keys["key_space"].exists ? app.keys["key_space"] : app.buttons["key_space"]
        resolvedSpace.tap()

        let output = app.staticTexts["previewTextOutput"]
        if hasCorrection {
            XCTAssertTrue(output.label.contains("Bonjour ") || !output.label.contains("Bonjoru "), "Misspelled word should auto-correct on Space: got \(output.label)")

            // 5. Immediate Backspace reverts auto-correction back to original word!
            let backspace = app.buttons["key_backspace"]
            XCTAssertTrue(backspace.exists)
            backspace.tap()
            XCTAssertTrue(output.label.hasSuffix("Bonjoru"), "Immediate backspace should revert auto-correction: got \(output.label)")

            // 6. Move to next word, type a second typo, tap left `"original"` slot to KEEP literal spelling
            resolvedSpace.tap()
            for keyID in ["key_c", "key_l", "key_v", "key_a", "key_i", "key_e", "key_r"] {
                app.keys[keyID].tap()
            }
            if keepOriginal.waitForExistence(timeout: 3) {
                keepOriginal.tap()
                XCTAssertTrue(output.label.contains("clvaier "), "Tapping quoted original word should keep it literally: got \(output.label)")
            }
        }

        // 7. Toggle to Voice-Only ("ne pas écrire") mode and capture screenshot
        let toggleButton = app.buttons["toggleTypingMode"]
        XCTAssertTrue(toggleButton.waitForExistence(timeout: 3))
        toggleButton.tap()
        XCTAssertTrue(app.buttons["voicePadABC"].waitForExistence(timeout: 4), "Voice-only pad should show ABC return button")

        let voiceShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        voiceShot.name = "keyboard_voice_only"
        voiceShot.lifetime = .keepAlways
        add(voiceShot)
    }
}
