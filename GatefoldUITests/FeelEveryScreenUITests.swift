import OuroFeel
import OuroFeelCore
import XCTest

/// Ouro Feel over every screen a reader meets, upright and on its side: no words and no control sit under the clock, a
/// bar or a floating button, and no words are cut off. `.github/workflows/feel-phones.yml` runs it on every current
/// iPhone, largest to smallest; `FeelReaderUITests` has the checks that need the reader's own rules, on the Duo.
///
/// Poopalz's screens ran under the clock and its tab rail on Ari's phone while its tests passed on another
/// (2026-12-22). One test per group of screens, so a red names where it is and one slow launch costs one group.
@MainActor
final class FeelEveryScreenUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() { continueAfterFailure = true }

    override func tearDown() {
        app?.terminate()
        XCUIDevice.shared.orientation = .portrait
    }

    private static let base = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldNoLatency", "YES"]
    private static let signedIn = base + ["-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES"]
    private static let book = signedIn + ["-GatefoldDownloadAll", "YES", "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.12"]

    func testWelcomeAndSignIn() {
        launch(Self.base)
        guard shown("welcome.signIn", "the welcome") else { return }
        check("Welcome")
        el("welcome.signIn").tap()
        guard shown("signIn.email", "the sign-in") else { return }
        check("Sign in")
    }

    func testShelfAndAddingBooks() {
        launch(Self.signedIn)
        guard shown("library.grid", "the shelf") else { return }
        check("Shelf")
        for (item, sign, name) in [("library.import.appleBooks", "appleBooks.guide", "Books from Apple Books"),
                                   ("library.import.catalogs", "catalogs.add", "Catalogs")] {
            launch(Self.signedIn)
            guard shown("library.import", "the shelf's add button") else { continue }
            el("library.import").tap()
            guard shown(item, "the add menu's \(name)") else { continue }
            el(item).tap()
            guard shown(sign, name) else { continue }
            check(name)
        }
    }

    func testEmptyShelf() {
        launch(Self.signedIn + ["-GatefoldFakeScenario", "empty"])
        guard shown("library.empty", "the empty shelf") else { return }
        check("Empty shelf")
    }

    func testReading() {
        for (mode, name) in [("curl", "Reading, paged"), ("scroll", "Reading, scrolling")] {
            guard openBook(["-GatefoldPageTurn", mode]) else { continue }
            check(name)
        }
    }

    func testReaderControls() {
        guard openBook(["-GatefoldPageTurn", "curl", "-GatefoldShowChrome", "YES"]), shown("reader.close", "the reader's controls") else { return }
        check("Reader controls")
    }

    func testReaderSheets() {
        for (sheet, sign, name) in [("contents", "contents.header", "Contents"), ("search", "", "Search"),
                                    ("appearance", "appearance.panel", "Your Page"), ("customize", "appearance.fonts", "Fine-Tune")] {
            guard openBook(["-GatefoldPageTurn", "curl", "-GatefoldSheet", sheet]) else { continue }
            if sign.isEmpty {
                guard app.searchFields.firstMatch.waitForExistence(timeout: 30) || app.textFields.firstMatch.exists else {
                    XCTFail("\(name) never came up, so it was not checked")
                    continue
                }
            } else {
                guard shown(sign, name) else { continue }
            }
            check(name)
        }
    }

    func testTheEndOfABook() {
        guard openBook(["-GatefoldPageTurn", "curl", "-GatefoldShowEnd", "YES"]), shown("endLeaf", "the end of the book") else { return }
        check("The end of a book")
    }

    // MARK: The walk

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private func launch(_ arguments: [String]) {
        XCUIDevice.shared.orientation = .portrait
        app?.terminate()
        app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
    }

    /// False, with the test failed, when the screen never came up: a screen that wasn't there was not checked.
    private func shown(_ id: String, _ what: String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        if el(id).waitForExistence(timeout: 60) { return true }
        XCTFail("\(what) never came up (\(id)), so it was not checked", file: file, line: line)
        return false
    }

    private func openBook(_ also: [String]) -> Bool {
        launch(Self.book + also)
        guard el("reader.page").waitForExistence(timeout: 120) else {
            XCTFail("the book never opened (\(also.joined(separator: " "))), so it was not checked")
            return false
        }
        let ready = el("reader.pageReady")
        for read in 0..<240 {
            if AppGone.ended(app, "the page's settle", read: read) { return false }
            if ready.exists, ready.value as? String == "1" { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        XCTFail("the page never settled (\(also.joined(separator: " "))), so it was not checked")
        return false
    }

    /// Both checks, upright and on its side, with a picture of each.
    private func check(_ screen: String, file: StaticString = #filePath, line: UInt = #line) {
        for (turned, at) in [(UIDeviceOrientation.portrait, "upright"), (.landscapeLeft, "on its side")] {
            XCUIDevice.shared.orientation = turned
            RunLoop.current.run(until: Date().addingTimeInterval(2.5))
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "\(screen), \(at)"
            shot.lifetime = .keepAlways
            add(shot)
            let feel = OuroFeel(app)
            for (result, what) in [(feel.clearOfChrome(), "clear of the chrome"), (feel.wordsAreWhole(), "words whole")] {
                feel.record(result, name: "\(screen), \(at): \(what)")
                if !result.passed { XCTFail("\(screen), \(at), \(what):\n\(result.text)", file: file, line: line) }
                print("FEEL: \(screen), \(at), \(what) \(result.passed ? "passed" : "FAILED")")
            }
        }
        XCUIDevice.shared.orientation = .portrait
    }
}
