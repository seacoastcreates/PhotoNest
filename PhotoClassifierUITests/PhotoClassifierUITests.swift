import XCTest

/// Walks the main flow: grant access, build nests, open one, rename it, save it to Photos.
/// Needs a simulator with photos in its library.
final class PhotoClassifierUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testBuildBrowseRenameAndSaveNests() throws {
        let app = XCUIApplication()
        app.launch()

        let choose = app.buttons["Choose Photos to Nest"]
        if choose.waitForExistence(timeout: 5) {
            attach("01-welcome")
            choose.tap()
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let allow = springboard.buttons["Allow Full Access"]
            if allow.waitForExistence(timeout: 10) { allow.tap() }
        }

        let build = app.buttons["Build My Nests"]
        if build.waitForExistence(timeout: 5) { build.tap() }

        let summary = app.staticTexts.matching(NSPredicate(format: "label CONTAINS ' nests · '")).firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 600), "nests should appear after scanning")
        attach("02-nests")

        let firstNest = app.buttons.matching(NSPredicate(format: "label CONTAINS ' photos'")).firstMatch
        XCTAssertTrue(firstNest.waitForExistence(timeout: 10))
        firstNest.tap()

        let save = app.buttons["Save to Photos"]
        XCTAssertTrue(save.waitForExistence(timeout: 10), "a nest opens with the option to save it")
        attach("03-nest")

        // The actions menu offers rename, merge and hide.
        app.buttons["Nest actions"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["Merge into Another Nest…"].waitForExistence(timeout: 5))
        app.buttons["Rename"].tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText(" Test")
        app.alerts.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ENDSWITH ' Test'")).firstMatch.waitForExistence(timeout: 5))
        attach("04-renamed")

        // Saving creates an album and the button reports it.
        save.tap()
        XCTAssertTrue(app.buttons["Saved to Photos"].waitForExistence(timeout: 20), "the nest is saved as an album")
        attach("05-saved")
    }

    private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
