import GatefoldCore
import XCTest

/// A book reopened at launch that can't be read says so on the shelf, over nothing, and the picture of its page goes:
/// nothing opens over the screen that the reader didn't ask for (anyhoo#1352). Until then the picture stands as the page
/// does, with no clock over it, and the clock is back with the shelf (anyhoo#1732).
@MainActor
final class ReopenFailsUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testABookThatCannotReopenIsSaidOnTheShelf() throws {
        let app = XCUIApplication()
        let any = app.descendants(matching: .any)
        let common = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                      "-GatefoldSignedIn", "YES", "-GatefoldAllowReopen", "YES"]
        let picture = any["reader.reopenPicture"].firstMatch
        // A quit soon after leaving can come before the picture is written: reading and leaving is done again then.
        var stood = false
        for attempt in 1...3 where !stood {
            // Reading, then away: the picture of the page is kept, once the page is ready to be drawn.
            app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31"]
            app.launch()
            XCTAssertNotNil(CoverLift.lifted(app, "REOPENFAILS attempt \(attempt)"), "the page never came up")
            XCUIApplication(bundleIdentifier: "com.apple.Preferences").activate()
            sleep(6)
            app.quit()

            // Back at launch, and the book can't be read, found out late: his page's picture stands alone meanwhile.
            app.launchArguments = common + ["-GatefoldOpenFails", "YES", "-GatefoldHoldReopenOpen", "15"]
            app.launch()
            stood = picture.waitForExistence(timeout: 15)
            if !stood { print("REOPENFAILS attempt \(attempt): no picture was kept") }
        }
        XCTAssertTrue(stood, "his page's picture never showed")
        let clockOver = clock("page", until: { $0 == 0 }, within: 3)
        XCTAssertTrue(picture.exists, "the picture went before the clock could be judged")
        XCTAssertEqual(clockOver, 0, "iOS's clock and battery stand over his page's picture")
        // On a slow run the picture may lift meanwhile, and the clock belongs over the shelf.
        let clockLater = clockOver == 0 ? clock("page-later", until: { $0 > 0 }, within: 4) : 0
        if picture.exists { XCTAssertEqual(clockLater, 0, "iOS's clock and battery came back over his page's picture") }
        let trouble = any["library.trouble"].firstMatch
        XCTAssertTrue(trouble.waitForExistence(timeout: 60), "the shelf says the book couldn't be opened")
        XCTAssertTrue(app.staticTexts["Couldn't open that book"].firstMatch.exists, "in words")
        XCTAssertEqual(app.alerts.count, 0, "nothing opens over the shelf")
        XCTAssertFalse(any["reader.reopenPicture"].firstMatch.exists, "the picture of the page is gone")
        XCTAssertTrue(any["library.import"].firstMatch.isHittable, "the shelf can be used")
        XCTAssertGreaterThan(clock("shelf", until: { $0 > 0 }, within: 5), 0, "the clock is back over the shelf")
        XCTAssertGreaterThan(clock("shelf-later", until: { $0 == 0 }, within: 2), 0, "the clock left the shelf again")
        // The shelf's own words would be ink there too, were it still laid out for a screen with no clock.
        let top = any["library.import"].firstMatch.frame.minY
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCTAssertGreaterThanOrEqual(top, CGFloat(InkBlock.statusBar), "the shelf stands where the clock goes")
        }
        // It took its place under the picture: once in view it never moved.
        let tops = any["library.tops"].firstMatch.value as? String ?? ""
        print("REOPENFAILS shelf: tops \(tops), Add at \(top)")
        let told = tops.split(separator: " ")
        XCTAssertEqual(told.first, "clock", "iOS says its clock is hidden over the shelf")
        XCTAssertEqual(told.count, 2, "the shelf moved in view: its title's top was \(tops)")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "couldnt-reopen"; shot.lifetime = .keepAlways
        add(shot)

        trouble.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(trouble.waitForNonExistence(timeout: 5), "Close takes it away")
        app.quit()
    }

    /// The ink of iOS's clock and battery on the screen, looked at until `done` or for `seconds`, kept as last seen.
    private func clock(_ name: String, until done: (Int) -> Bool, within seconds: TimeInterval) -> Int {
        let start = Date()
        while true {
            let shot = XCUIScreen.main.screenshot()
            let ink = ReopenPictureTurnUITests.statusBarInk(shot.image) ?? -1
            guard done(ink) || Date().timeIntervalSince(start) >= seconds else { continue }
            print("REOPENFAILS clock: \(ink) points of ink where it stands")
            if let dir = ProcessInfo.processInfo.environment["GATEFOLD_PROOF_SHOTS"] {
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                let name = "reopen-fails-\(name)-clock-\(ink).jpg"
                try? shot.image.jpegData(compressionQuality: 0.8)?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
            }
            return ink
        }
    }
}
