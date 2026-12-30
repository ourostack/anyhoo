import OuroFeel
import XCTest

/// Saves the app's main pages, on made-up books, for Ouro Feel's review of a build that's out (feel-phones.yml). It judges nothing.
@MainActor
final class PagesUITests: XCTestCase {
    private let app = XCUIApplication()

    func testSaveThePages() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OURO_FEEL_PAGES"] == "1", "feel-phones.yml runs this once a build is out")
        continueAfterFailure = true
        let feel = OuroFeel(app)
        func save(_ page: String, once id: String) {
            guard el(id).waitForExistence(timeout: 120) else { return XCTFail("\(page) never came up (\(id)), so it was not saved") }
            if id != "library.grid", el("reader.page").exists, !bookIsReady() { return XCTFail("\(page): the book never settled, so it was not saved") }
            // The e-reader's offer to catch up folds into a tab over the page. Saved half way, it would look like a page that grew.
            if ["Main job 2: Reading", "Your Page", "Fine-Tune"].contains(page) {
                XCTAssertTrue(el("banner.tab").waitForExistence(timeout: 120), "\(page): the e-reader's offer never folded into its tab")
            }
            // A chapter shows its page once the book is measured up to it, which takes longer on a slow Mac.
            if page == "Contents" {
                let measured = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Chapter XV, '")).firstMatch
                XCTAssertTrue(measured.waitForExistence(timeout: 120), "Contents: the chapters never got their page numbers")
            }
            feel.expect(feel.savePage(page))
        }
        let base = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldNoLatency", "YES"]
        let shelf = base + ["-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldPageTurn", "curl",
                            "-GatefoldOfferFoldSeconds", "0"]
        let book = "gutenberg-pride-and-prejudice"

        launch(base)
        save("First run 1: Welcome", once: "welcome.signIn")
        el("welcome.signIn").tap()
        save("First run 2: Sign in", once: "signIn.email")

        for (sheet, id, page) in [("contents", "contents.header", "Contents"), ("appearance", "appearance.panel", "Your Page"),
                                  ("customize", "appearance.fonts", "Fine-Tune")] {
            // At the book's start, where Contents opens at its top whether or not the book got there first.
            launch(shelf + ["-GatefoldOpenBook", book, "-GatefoldSheet", sheet])
            save(page, once: id)
        }
        launch(shelf + ["-GatefoldOpenBook", book, "-GatefoldShowEnd", "YES"])
        save("The end of a book", once: "endLeaf")

        // What people open Anyhoo to do, a page at a time, so the review can count the taps. Last, because the review
        // then goes back to the shelf from where this ends and looks at it again.
        launch(shelf)
        save("Main job 1: The shelf", once: "library.grid")
        el("book.\(book)").tap()
        save("Main job 2: Reading", once: "reader.page")
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private func bookIsReady() -> Bool {
        let ready = el("reader.pageReady")
        for read in 0..<240 {
            if AppGone.ended(app, "the page's settle", read: read) { return false }
            if ready.exists, ready.value as? String == "1" { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        return false
    }

    private func launch(_ arguments: [String]) {
        XCUIDevice.shared.orientation = .portrait
        app.terminate()
        app.launchArguments = arguments
        app.launch()
    }
}
