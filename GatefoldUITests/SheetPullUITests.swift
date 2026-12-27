import XCTest

/// Every sheet that offers a pull down goes away on one (gatefold#112): the highlight's card, the note editor and the
/// shelf's two ways to sign in again. Contents has its own tests (`ContentsCloseUITests`, `SheetDismissPlaceUITests`).
/// Each pull waits until the sheet has landed, judged in reads of its frame, never seconds.
@MainActor
final class SheetPullUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
    }

    private let shelf = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldSkipWelcome", "YES",
                         "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES"]

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    /// Reads until `done`, each at least 0.2 s apart; the hang guard only catches a hang.
    private func readsUntil(_ what: String, reads: Int, _ done: () -> Bool) -> Bool {
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: reads))
        for read in 1...reads {
            if AppGone.ended(app, what, read: read) { return false }
            if done() { return true }
            if Date() > guardEnds { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return false
    }

    /// Pulls a sheet down by `grab`, once it has landed, and expects it gone. `sign` is something only the sheet has.
    private func pullAway(_ name: String, sign: XCUIElement, by grab: XCUIElement) {
        XCTAssertTrue(readsUntil("\(name) coming up", reads: 300) { sign.exists && grab.exists }, "\(name) never came up")
        var last = CGRect.null, same = 0
        let landed = readsUntil("\(name) landing", reads: 100) {
            let now = grab.exists ? grab.frame : .null
            same = !now.isNull && now == last ? same + 1 : 0
            last = now
            return same >= 5
        }
        XCTAssertTrue(landed, "\(name) never held still, so its pull was not checked")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "\(name), before its pull"
        shot.lifetime = .keepAlways
        add(shot)
        let window = app.windows.firstMatch.frame
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: last.midX, dy: last.midY))
            .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: last.midX, dy: window.maxY - 8)))
        XCTAssertTrue(readsUntil("\(name) going", reads: 60) { !sign.exists }, "one pull down left \(name) up")
    }

    private func openBook(sheet: String) {
        app.launchArguments = shelf + ["-GatefoldDownloadAll", "YES", "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldSheet", sheet]
        app.launch()
    }

    func testTheHighlightsCardPullsAway() {
        openBook(sheet: "highlight")
        pullAway("the highlight's card", sign: el("highlight.editNote"), by: el("highlight.provenance"))
        XCTAssertTrue(el("reader.page").exists, "the page is under the card")
    }

    func testTheNoteEditorPullsAway() {
        openBook(sheet: "note")
        pullAway("the note editor", sign: el("note.text"), by: app.staticTexts["A Note in the Margin"].firstMatch)
        XCTAssertTrue(el("reader.page").exists, "the page is under the note")
    }

    func testTheShelfsSignInPullsAway() {
        // Two books from Files, since the shelf's line shows only over books and a refused Cloud lists none.
        app.launchArguments = shelf + ["-GatefoldFakeScenario", "expired", "-GatefoldArrive", "emma,dracula", "-GatefoldHoldNotes", "YES"]
        app.launch()
        // Words only the sheet has: the shelf's own button says "Sign In" too, and Back would close the sheet at a tap.
        let words = app.staticTexts["Your PocketBook Cloud email: the same one your e-reader knows you by."].firstMatch
        let ask = app.buttons["library.reconnect"]
        XCTAssertTrue(readsUntil("the shelf's ask", reads: 300) { ask.exists }, "the shelf never asked him to sign in again")
        ask.tap()
        pullAway("sign-in from the shelf's line", sign: el("signIn.email"), by: words)
        XCTAssertTrue(ask.exists, "the shelf still asks")

        el("library.account").tap()
        let again = app.buttons["Sign In Again"]
        XCTAssertTrue(readsUntil("the account menu", reads: 60) { again.exists }, "the account menu offers to sign in again")
        again.tap()
        pullAway("sign-in from the account menu", sign: el("signIn.email"), by: words)
    }
}
