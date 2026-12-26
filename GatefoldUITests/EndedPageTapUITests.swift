import XCTest

/// WebKit's page process crashed under the open page, and for the 7.7 s until the page built again was in, the old page
/// stayed on screen and a tap on it did nothing: the controls stayed up (gatefold#1441, App run 51923795964). Here the
/// first tap ends the process for real (`-GatefoldEndPageProcess`), and the page built again waits until the controls
/// are down, so the next tap always lands on the page that ended. Judged in reads; `HangGuard` only catches a hang.
@MainActor
final class EndedPageTapUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private func until(reads: Int = 40, _ done: () -> Bool) -> Bool {
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: reads))
        for read in 1...reads {
            if AppGone.ended(app, "until", read: read) { return false }
            if done() { return true }
            if Date() > guardEnds { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return false
    }

    private var pageProcess: String { (el("reader.pageProcess").value as? String) ?? "not ended" }

    func testATapPutsTheControlsDownWhileAnEndedPageIsBuiltAgain() {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
            "-GatefoldSignedIn", "YES", "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31",
            "-GatefoldEndPageProcess", "YES",
        ]
        app.launch()
        XCTAssertNotNil(ReaderReads.opened(app, "the book") { print("ENDEDPAGE \($0)") }, "the book opened")
        _ = ReaderReads.settle(app, "the opened page") { print("ENDEDPAGE \($0)") }

        let contents = app.buttons["reader.contents"]
        // In the app's own window, not found through the page: the page's process is gone at the second tap.
        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.tap()
        XCTAssertTrue(until { contents.exists }, "a tap brings up the controls")
        XCTAssertTrue(until { pageProcess == "ended" }, "the page's process ended; it reads \(pageProcess)")

        middle.tap()
        XCTAssertTrue(until { !contents.exists }, "a tap on the page whose process ended didn't put the controls down")

        XCTAssertTrue(until { pageProcess == "built again" }, "the page was built again; it reads \(pageProcess)")
        middle.tap()
        XCTAssertTrue(until { contents.exists }, "a tap on the page built again brings up the controls")
    }
}
