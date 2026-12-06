import XCTest

final class TalkFlowUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testOnboardingSkipStyleSwitchDictionaryAndSnippets() throws {
        let app = XCUIApplication()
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

        // 3. History sheet opens and closes cleanly
        app.buttons["Historique"].tap()
        XCTAssertTrue(app.navigationBars["Historique"].waitForExistence(timeout: 5))
        app.buttons["Fermer"].tap()

        // 4. Settings sheet: AZERTY/QWERTY, Dictionary word add, Snippet add
        app.buttons["Réglages"].tap()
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

        app.buttons["Fermer"].tap()
        XCTAssertTrue(app.navigationBars["TalkFlow"].waitForExistence(timeout: 5))
    }
}
