import OuroFeel
import XCTest

/// Saves the app's pages, on made-up books, for Ouro Feel's review of a build that's out (feel-phones.yml). It judges nothing.
@MainActor
final class PagesUITests: XCTestCase {
    private let app = XCUIApplication()

    func testSaveThePages() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OURO_FEEL_PAGES"] == "1", "feel-phones.yml runs this once a build is out")
        continueAfterFailure = true
        let feel = OuroFeel(app)
        func save(_ page: String, once id: String) {
            guard el(id).waitForExistence(timeout: 120) else { return XCTFail("\(page) never came up (\(id)), so it was not saved") }
            feel.expect(feel.savePage(page))
        }
        let base = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldNoLatency", "YES"]
        let shelf = base + ["-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES", "-GatefoldDownloadAll", "YES"]
        let book = "gutenberg-pride-and-prejudice"

        // What people open Anyhoo to do, a page at a time, so the review can count the taps.
        launch(shelf)
        save("Main job 1: The shelf", once: "library.grid")
        el("book.\(book)").tap()
        save("Main job 2: Reading", once: "reader.page")

        launch(base)
        save("First run 1: Welcome", once: "welcome.signIn")
        el("welcome.signIn").tap()
        save("First run 2: Sign in", once: "signIn.email")

        for (sheet, id, page) in [("contents", "contents.header", "Contents"), ("appearance", "appearance.panel", "Your Page"),
                                  ("customize", "appearance.fonts", "Fine-Tune")] {
            launch(shelf + ["-GatefoldOpenBook", book, "-GatefoldGoTo", "0.12", "-GatefoldSheet", sheet])
            save(page, once: id)
        }
        launch(shelf + ["-GatefoldOpenBook", book, "-GatefoldShowEnd", "YES"])
        save("The end of a book", once: "endLeaf")
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private func launch(_ arguments: [String]) {
        app.terminate()
        app.launchArguments = arguments
        app.launch()
    }
}
