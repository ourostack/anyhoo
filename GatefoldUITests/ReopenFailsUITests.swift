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
        let picture = any["reader.reopenPicture"].firstMatch
        // iOS takes its time over the clock, as on a loaded iPad, and what is measured until then isn't the shelf's place.
        reopenThatWillFail(app) { _ in ["-GatefoldClockBackLate", "1.5"] }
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
        XCTAssertTrue(picture.waitForNonExistence(timeout: 10), "the picture of the page is gone")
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

        // The next launch's shelf is in its place from the start, so it never drops in view.
        let next = shelfTopAtAnOrdinaryLaunch(app)
        XCTAssertNotNil(ordinaryDrops.first, "the shelf's header was never placed")
        XCTAssertEqual(ordinaryDrops.first, ordinaryDrops.last, "the shelf dropped into place in view: \(ordinaryDrops)")

        // Where the shelf always stands, from nothing saved: what the launches above saved would be taken for it. Measured
        // last: in all four Duo runs that began with this launch, no app came up within 90 s of the second (anyhoo#1732).
        let usual = shelfTopAtAnOrdinaryLaunch(app, extra: ["-GatefoldReset", "YES"])
        XCTAssertEqual(top, usual, accuracy: 1, "the shelf stood elsewhere than at an ordinary launch")
        // What it measured with the clock hidden wasn't kept.
        XCTAssertEqual(next, usual, accuracy: 1, "the next launch's shelf stood elsewhere")

        // On its side the closed Duo's camera stands in the header's row, so there the place is one to keep: measured at the
        // first launch, and the next one's shelf starts from it. Upright, a place never saved reads the same as this one.
        if UIDevice.current.userInterfaceIdiom == .phone {
            addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
            XCUIDevice.shared.orientation = .landscapeLeft
            _ = shelfTopAtAnOrdinaryLaunch(app)
            let measured = ordinaryDrops.last.flatMap { Int($0) } ?? 0
            XCTAssertGreaterThan(measured, 0, "the camera wasn't in the header's row, so nothing here needs saving: \(ordinaryDrops)")
            _ = shelfTopAtAnOrdinaryLaunch(app)
            XCTAssertEqual(ordinaryDrops.first, "\(measured)", "the shelf's place wasn't kept for the next launch: \(ordinaryDrops)")
            XCTAssertEqual(ordinaryDrops.last, "\(measured)", "the shelf dropped into place in view: \(ordinaryDrops)")
        }
    }

    /// Each drop the shelf's header was given in the last ordinary launch.
    private var ordinaryDrops: [String] = []

    /// Where the shelf's Add stands once an ordinary launch has settled.
    private func shelfTopAtAnOrdinaryLaunch(_ app: XCUIApplication, extra: [String] = []) -> CGFloat {
        app.launchArguments = Self.common + extra
        app.launch()
        let add = app.descendants(matching: .any)["library.import"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 30), "the shelf never came up")
        sleep(3)
        let top = add.frame.minY
        ordinaryDrops = (app.descendants(matching: .any)["library.reopenAway"].firstMatch.value as? String ?? "").split(separator: " ").map(String.init)
        print("REOPENFAILS ordinary launch: Add at \(top), its drops \(ordinaryDrops)")
        app.quit()
        return top
    }

    /// The reopen fails while Notification Center is over the app: the picture stands until he is back, and the shelf is in
    /// its place when he first sees it. Its place saved for this width is a wrong one here, so a shelf shown before it is
    /// measured moves in view (anyhoo#1732). On the Duo, whose camera the shelf always measures; an iPad keeps the saved
    /// place while nothing stands in its way.
    func testAReopenThatFailsWhileHeIsAwayShowsTheShelfInItsPlace() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the shelf measures its place only below a camera")
        let app = XCUIApplication()
        let any = app.descendants(matching: .any)
        // Saved by the safe width, which a camera at the side makes narrower than the window.
        reopenThatWillFail(app) { app in (0...120).flatMap { ["-GatefoldHeaderDrop3-\(Int(app.frame.width) - $0)", "90"] } }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let over = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0))
        over.press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.9)))
        // The open fails 15 s in; looked at well after.
        sleep(20)
        let away = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        away.name = "reopen-fails-away"; away.lifetime = .keepAlways
        add(away)
        print("REOPENFAILS away: the app's state \(app.state.rawValue)")
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99))
            .press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)))
        app.activate()
        XCTAssertTrue(any["library.trouble"].firstMatch.waitForExistence(timeout: 60), "the shelf says the book couldn't be opened")
        XCTAssertTrue(any["reader.reopenPicture"].firstMatch.waitForNonExistence(timeout: 10), "the picture of the page is gone")
        sleep(3)
        let told = (any["library.reopenAway"].firstMatch.value as? String ?? "").split(separator: " ")
        let tops = any["library.tops"].firstMatch.value as? String ?? ""
        print("REOPENFAILS away: tops \(tops)")
        print("REOPENFAILS away: seconds, clock, then the shelf's drops: \(told)")
        // Longer than the wait lasts with him here, so it was still standing for him.
        XCTAssertGreaterThanOrEqual(told.first.flatMap { Int($0) } ?? 0, 4, "the picture didn't wait for him, or he was never away")
        XCTAssertEqual(told.dropFirst().first, "no-clock", "iOS's clock stood over the picture while he was away")
        XCTAssertTrue(told.dropFirst(2).contains("90"), "the shelf never started from the wrong place")
        XCTAssertEqual(tops.split(separator: " ").first, "clock", "iOS says its clock is hidden over the shelf")
        XCTAssertEqual(tops.split(separator: " ").count, 2, "the shelf moved in view: its title's top was \(tops)")
        app.quit()
    }

    private static let common = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                                 "-GatefoldSignedIn", "YES"]

    /// A page read and left, then the app launched to reopen it and unable to, 15 s in: its picture stands meanwhile.
    /// `extra`: more launch arguments for the reopen, asked for while the page is up.
    private func reopenThatWillFail(_ app: XCUIApplication, extra: (XCUIApplication) -> [String] = { _ in [] }) {
        let any = app.descendants(matching: .any)
        let common = Self.common + ["-GatefoldAllowReopen", "YES"]
        let picture = any["reader.reopenPicture"].firstMatch
        // A quit soon after leaving can come before the picture is written: reading and leaving is done again then.
        var stood = false
        for attempt in 1...3 where !stood {
            // Reading, then away: the picture of the page is kept, once the page is ready to be drawn.
            app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31"]
            app.launch()
            XCTAssertNotNil(CoverLift.lifted(app, "REOPENFAILS attempt \(attempt)"), "the page never came up")
            let more = extra(app)
            XCUIApplication(bundleIdentifier: "com.apple.Preferences").activate()
            sleep(6)
            app.quit()

            // Back at launch, and the book can't be read, found out late: his page's picture stands alone meanwhile.
            app.launchArguments = common + ["-GatefoldOpenFails", "YES", "-GatefoldHoldReopenOpen", "15"] + more
            app.launch()
            stood = picture.waitForExistence(timeout: 15)
            if !stood { print("REOPENFAILS attempt \(attempt): no picture was kept") }
        }
        XCTAssertTrue(stood, "his page's picture never showed")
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
