import XCTest

/// A book reopened at launch that can't be read says so on the shelf, over nothing, and the picture of its page goes:
/// nothing opens over the screen that the reader didn't ask for (anyhoo#1352).
@MainActor
final class ReopenFailsUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testABookThatCannotReopenIsSaidOnTheShelf() throws {
        let app = XCUIApplication()
        let any = app.descendants(matching: .any)
        let common = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                      "-GatefoldSignedIn", "YES", "-GatefoldAllowReopen", "YES"]
        // Reading, then away: the picture of the page is kept.
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31"]
        app.launch()
        XCTAssertTrue(any["reader.page"].firstMatch.waitForExistence(timeout: 90), "the page never came up")
        sleep(3)
        XCUIApplication(bundleIdentifier: "com.apple.Preferences").activate()
        sleep(3)
        app.quit()

        // Back at launch, and the book can't be read.
        app.launchArguments = common + ["-GatefoldOpenFails", "YES"]
        app.launch()
        let trouble = any["library.trouble"].firstMatch
        XCTAssertTrue(trouble.waitForExistence(timeout: 60), "the shelf says the book couldn't be opened")
        XCTAssertTrue(app.staticTexts["Couldn't open that book"].firstMatch.exists, "in words")
        XCTAssertEqual(app.alerts.count, 0, "nothing opens over the shelf")
        XCTAssertFalse(any["reader.reopenPicture"].firstMatch.exists, "the picture of the page is gone")
        XCTAssertTrue(any["library.import"].firstMatch.isHittable, "the shelf can be used")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "couldnt-reopen"; shot.lifetime = .keepAlways
        add(shot)

        trouble.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(trouble.waitForNonExistence(timeout: 5), "Close takes it away")
        app.quit()
    }
}
