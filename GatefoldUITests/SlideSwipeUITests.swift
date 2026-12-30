import XCTest

/// In slide the swipe is Readium's own scrolling of a row with one screen for a chapter still loading, and its last screen
/// for the book's last page. So each swipe under the loading sign went past a whole chapter (anyhoo#1663), and a swipe on
/// past the last page did nothing (anyhoo#1664).
@MainActor
final class SlideSwipeUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
    }

    override func tearDown() { app?.terminate() }

    private func value(_ id: String) -> String { app.descendants(matching: .any)[id].firstMatch.valueText() }
    private var endPageIsUp: Bool { app.descendants(matching: .any)["endLeaf"].firstMatch.exists }
    private var page: XCUIElement { app.descendants(matching: .any)["reader.page"].firstMatch }

    private func readsUntil(reads: Int, _ done: () -> Bool) -> Bool {
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: reads))
        for _ in 0..<reads {
            if AppGone.ended(app, "readsUntil") { return false }
            if done() { return true }
            if Date() > guardEnds { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return false
    }

    private func launch(_ arm: [String]) {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldSkipWelcome", "YES",
            "-GatefoldSignedIn", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldCounters", "0",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldForcePosture", "single", "-GatefoldPageTurn", "slide",
        ] + arm
        app.launch()
        XCTAssertTrue(readsUntil(reads: 600) { value("reader.pageReady") == "1" }, "the page came up")
    }

    /// He swipes off the cover into a chapter 45 s late, and goes on swiping and pressing the arrow at its blank page.
    /// Three reads and a tap have taken 18.6 s on CI (`HangGuard`), so two swipes and two keys fit the wait.
    func testSwipesAtALoadingChapterStayInIt() {
        launch(["-GatefoldSlowChapterSeconds", "45", "-GatefoldStalledLoadsStay", "YES"])
        page.swipeLeft()
        XCTAssertTrue(readsUntil(reads: 25) { value("reader.pageLoading") == "1" }, "the swipe off the cover met a chapter still loading")
        shoot("a chapter still loading")
        // A move counts only when the chapter was still loading after it.
        var swipes = 0, keys = 0
        while value("reader.pageLoading") == "1", swipes + keys < 4 {
            let swipe = swipes <= keys
            if swipe { page.swipeLeft() } else { app.typeKey(.rightArrow, modifierFlags: []) }
            guard value("reader.pageLoading") == "1" else { break }
            if swipe { swipes += 1 } else { keys += 1 }
        }
        _ = ReaderReads.settle(app, "the chapter, once loaded") { print("SLIDESWIPE \($0)") }
        let shown = value("reader.shownPlace")
        shoot("the chapter once loaded")
        print("SLIDESWIPE \(swipes) swipes and \(keys) keys while it loaded; shown \(shown)")
        XCTAssertGreaterThan(swipes, 0, "no swipe was made while the chapter loaded, so this proves nothing")
        XCTAssertGreaterThan(keys, 0, "no key was pressed while the chapter loaded, so this proves nothing")
        XCTAssertTrue(shown.contains("-h-0.htm"), "the page left the chapter he swiped into, the one after the cover: \(shown)")

        page.swipeLeft()
        XCTAssertTrue(readsUntil(reads: 50) { value("reader.shownPlace") != shown }, "the first swipe after the load turns the page")
        XCTAssertTrue(value("reader.shownPlace").contains("-h-0.htm"), "and only the page: \(value("reader.shownPlace"))")
    }

    /// Swipes to the book's end bring the end page, as taps do; a short, slow drag brings it from no page, the last included.
    func testASwipePastTheLastPageBringsTheEndPage() {
        launch(["-GatefoldGoTo", "0.993"])
        _ = ReaderReads.settle(app, "near the end") { print("SLIDESWIPE \($0)") }
        var swipes = 0
        while swipes < 40, !endPageIsUp {
            let at = { (x: Double) in self.page.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)) }
            at(0.55).press(forDuration: 0.05, thenDragTo: at(0.49), withVelocity: .slow, thenHoldForDuration: 0.4)
            XCTAssertFalse(readsUntil(reads: 3) { endPageIsUp }, "a short drag brought the end page, after \(swipes) swipes")
            shoot("the last page")
            page.swipeLeft()
            swipes += 1
            _ = readsUntil(reads: 8) { endPageIsUp }
        }
        print("SLIDESWIPE end page after \(swipes) swipes; shown \(value("reader.shownPlace"))")
        XCTAssertTrue(endPageIsUp, "\(swipes) swipes on never brought the end page; the page is \(value("reader.shownPlace"))")
        shoot("the end page")
    }

    /// A trackpad's two fingers scroll the page and put none on the glass (anyhoo#1670). Under the loading sign they turn
    /// nothing; once the chapter is loaded they turn its pages.
    func testTrackpadSwipesAtALoadingChapterStayInIt() {
        launch(["-GatefoldSlowChapterSeconds", "45", "-GatefoldStalledLoadsStay", "YES"])
        page.swipeLeft()
        XCTAssertTrue(readsUntil(reads: 25) { value("reader.pageLoading") == "1" }, "the swipe off the cover met a chapter still loading")
        // A scroll counts only when the chapter was still loading after it.
        var scrolls = 0
        while value("reader.pageLoading") == "1", scrolls < 3 {
            trackpadForward()
            guard value("reader.pageLoading") == "1" else { break }
            scrolls += 1
        }
        _ = ReaderReads.settle(app, "the chapter, once loaded") { print("SLIDESWIPE \($0)") }
        let shown = value("reader.shownPlace")
        shoot("the chapter once loaded, by trackpad")
        print("SLIDESWIPE \(scrolls) trackpad swipes while it loaded; shown \(shown)")
        XCTAssertGreaterThan(scrolls, 0, "no trackpad swipe was made while the chapter loaded, so this proves nothing")
        XCTAssertTrue(shown.contains("-h-0.htm"), "the page left the chapter he swiped into, the one after the cover: \(shown)")

        trackpadForward()
        XCTAssertTrue(readsUntil(reads: 50) { value("reader.shownPlace") != shown }, "the first trackpad swipe after the load turns the page")
        XCTAssertTrue(value("reader.shownPlace").contains("-h-0.htm"), "and only the page: \(value("reader.shownPlace"))")
    }

    /// Trackpad swipes turn the book's last pages, and one past the last brings the end page.
    func testATrackpadSwipePastTheLastPageBringsTheEndPage() {
        launch(["-GatefoldGoTo", "0.993"])
        _ = ReaderReads.settle(app, "near the end") { print("SLIDESWIPE \($0)") }
        var shown = value("reader.shownPlace"), scrolls = 0, turned = 0
        while scrolls < 15, !endPageIsUp {
            trackpadForward()
            scrolls += 1
            _ = readsUntil(reads: 8) { endPageIsUp }
            let now = value("reader.shownPlace")
            if !endPageIsUp, now != shown { turned += 1; shown = now }
        }
        print("SLIDESWIPE end page after \(scrolls) trackpad swipes, \(turned) of them page turns; shown \(value("reader.shownPlace"))")
        XCTAssertGreaterThan(turned, 0, "no trackpad swipe turned a page, so this proves nothing about the last one")
        XCTAssertTrue(endPageIsUp, "\(scrolls) trackpad swipes on never brought the end page; the page is \(value("reader.shownPlace"))")
        shoot("the end page, by trackpad")
    }

    /// A positive delta goes forward, a negative one back.
    private func trackpadForward() { page.scroll(byDeltaX: page.frame.width * 0.7, deltaY: 0) }

    private func shoot(_ name: String) {
        let picture = app.screenshot()
        let shot = XCTAttachment(screenshot: picture)
        shot.name = "slide-swipe \(name)"
        shot.lifetime = .keepAlways
        add(shot)
        // Kept with the shard's logs too, for the pull request's pictures: a passing shard uploads no result bundle.
        if let dir = ProcessInfo.processInfo.environment["GATEFOLD_PROOF_SHOTS"] {
            let file = "slide-swipe-" + name.replacingOccurrences(of: " ", with: "-") + ".png"
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? picture.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(file))
        }
    }
}
