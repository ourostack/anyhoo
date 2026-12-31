import XCTest

/// anyhoo#1712: photographs the lines about his place, on whichever version this was built with.
@MainActor
final class PanelCaptureUITests: XCTestCase {
    private var app: XCUIApplication!
    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways
        add(a)
    }
    private func say(_ what: String, _ words: [String]) {
        for q in [app.staticTexts, app.buttons, app.otherElements] {
            for e in q.allElementsBoundByIndex.prefix(80) {
                let s = "\(e.label) | \((e.value as? String) ?? "")"
                if words.contains(where: { s.localizedCaseInsensitiveContains($0) }), s.count < 400 { print("LINE \(what): \(s)") }
            }
        }
    }
    private func open(_ book: String, _ more: [String]) {
        app = XCUIApplication()
        app.launchArguments = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                               "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldTheme", "daylight",
                               "-GatefoldFakeShelf", "pride-and-prejudice,alice-in-wonderland,emma",
                               "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldPageTurn", "slide",
                               "-GatefoldOpenBook", "gutenberg-\(book)"] + more
        app.launch()
        XCTAssertTrue(el("reader.page").waitForExistence(timeout: 300))
        _ = ReaderReads.settle(app, "lines") { print("LINES \($0)") }
        sleep(2)
    }
    private func controlsUp() {
        for _ in 0..<4 where !app.buttons["reader.contents"].exists {
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap(); sleep(3)
        }
    }
    private func closeOntoShelf() {
        controlsUp()
        let close = app.buttons["reader.close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 20), "Close Book is there")
        close.tap()
        XCTAssertTrue(el("library.grid").waitForExistence(timeout: 60), "the shelf came back")
        sleep(10)
    }

    func test1PagesLeftInAChapter() {
        continueAfterFailure = true
        for (i, place) in ["0.58", "0.31", "0.75"].enumerated() {
            open("pride-and-prejudice", ["-GatefoldGoTo", place])
            controlsUp()
            sleep(12)
            say("pages left at \(place)", ["chapter", "page "])
            shot("pages-left-\(i + 1)")
            app.terminate()
        }
    }
    func test2AnotherDeviceIsAhead() {
        continueAfterFailure = true
        open("alice-in-wonderland", ["-GatefoldGoTo", "0.12", "-GatefoldRemoteAheadAfter", "15", "-GatefoldRemoteAheadTo", "0.4"])
        XCTAssertTrue(el("banner").waitForExistence(timeout: 90), "the offer came")
        sleep(2)
        say("offer", ["reader", "ahead", "inkpad", "stopped"])
        shot("offer")
        closeOntoShelf()
        say("shelf after the other device read on", ["alice", "%", "percent"])
        shot("shelf-another-device-ahead")
    }
    func test3OpenedAtItsFirstPage() {
        continueAfterFailure = true
        open("emma", [])
        closeOntoShelf()
        say("shelf after opening Emma", ["emma", "new", "%", "percent"])
        shot("shelf-opened-at-the-start")
    }
}
