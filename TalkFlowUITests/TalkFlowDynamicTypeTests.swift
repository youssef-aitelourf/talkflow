import XCTest

/// Accessibility regression tests for Dynamic Type on the iPhone app.
///
/// `testDictationPrimaryActionsReachableAtAccessibilityXXXL` currently FAILS and documents two
/// real layout bugs in the "Dicter" tab at Accessibility XXXL:
/// - the record button is pushed below the screen (fixed, non-scrollable `VStack` in `DictationView`),
/// - the logged-out "Ouvrir" CTA wraps vertically over several lines.
final class TalkFlowDynamicTypeTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testDictationPrimaryActionsReachableAtAccessibilityXXXL() throws {
        let app = XCUIApplication()
        app.launchArguments += [
            "-UIPreferredContentSizeCategoryName",
            "UICTContentSizeCategoryAccessibilityXXXL",
        ]
        app.launch()

        let skipAll = app.buttons["Passer tout"]
        if skipAll.waitForExistence(timeout: 3) {
            skipAll.tap()
        }
        XCTAssertTrue(app.navigationBars["TalkFlow"].waitForExistence(timeout: 8))

        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "dynamic_type_xxxl_dicter"
        shot.lifetime = .keepAlways
        add(shot)

        let recordButton = app.buttons["Démarrer la dictée"]
        XCTAssertTrue(recordButton.exists, "Record button should exist at Dynamic Type XXXL")
        XCTAssertTrue(
            recordButton.isHittable,
            "Record button must stay reachable at Dynamic Type XXXL (frame: \(recordButton.frame))"
        )

        let openButton = app.buttons["Ouvrir"]
        XCTAssertTrue(openButton.exists, "Logged-out CTA button should exist at Dynamic Type XXXL")
        XCTAssertLessThan(
            openButton.frame.height,
            72,
            "Logged-out CTA button label should stay on one line at XXXL (frame: \(openButton.frame))"
        )
    }
}
