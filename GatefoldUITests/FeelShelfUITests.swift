import OuroFeel
import OuroFeelCore
import OuroHXTesting
import XCTest

@MainActor
final class FeelShelfUITests: XCTestCase {
    private var app: XCUIApplication!
    private var hinge: OuroDuoHinge?
    private var turned = false

    private enum Posture: String { case closed, openPortrait = "open, portrait", openLandscape = "open, on its side" }

    override func setUp() { continueAfterFailure = true }

    override func tearDown() {
        app?.terminate()
        if turned { for _ in 0..<3 { try? hinge?.rotateRight() } }
        if hinge != nil { try? hinge?.set(.closed) }
    }

    func testClosed() throws { try walk(.closed) }
    func testOpenPortrait() throws { try walk(.openPortrait) }
    func testOpenLandscape() throws { try walk(.openLandscape) }

    private func walk(_ posture: Posture) throws {
        if posture != .closed {
            guard ProcessInfo.processInfo.environment["OURO_DUO_POSTURE_DIR"] != nil else {
                throw XCTSkip("The open Duo needs the hinge: run in the duo-feel-open shard (TEST_RUNNER_OURO_DUO_POSTURE_DIR)")
            }
            let hinge = try OuroDuoHinge()
            self.hinge = hinge
            try hinge.set(.open)
            if posture == .openLandscape {
                try hinge.rotateRight()
                turned = true
            }
        }

        app = XCUIApplication()
        app.launchArguments = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                               "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldReset", "YES",
                               "-GatefoldFakeShelf", "moby-dick,pride-and-prejudice,frankenstein,dracula"]
        app.launch()
        guard app.descendants(matching: .any)["library.grid"].firstMatch.waitForExistence(timeout: 60) else {
            XCTFail("the shelf never came up (\(posture.rawValue)), so it was not checked")
            return
        }
        let row = app.descendants(matching: .any)["library.readingNow"].firstMatch
        guard row.waitForExistence(timeout: 60) else {
            XCTFail("Reading Now never came up (\(posture.rawValue)), so the shelf was not checked")
            return
        }
        let first = row.descendants(matching: .any)["book.gutenberg-moby-dick"].firstMatch
        guard first.waitForExistence(timeout: 60) else {
            XCTFail("the Reading Now cover never came up (\(posture.rawValue)), so the shelf was not checked")
            return
        }
        let before = first.frame
        row.swipeLeft()
        var moved = false, previous: CGFloat?, still = 0
        guard readsUntil({
            let x = first.exists ? first.frame.minX : nil
            moved = moved || (x.map { $0 < before.minX - 1 } ?? true)
            still = moved && x == previous ? still + 1 : 0
            previous = x
            return still >= 3
        }) else {
            XCTFail("Reading Now did not scroll past the side (\(posture.rawValue)), so the shelf was not checked")
            return
        }
        row.swipeRight()
        var settled = 0
        guard readsUntil({
            settled = first.exists && abs(first.frame.minX - before.minX) < 1 ? settled + 1 : 0
            return settled >= 3
        }) else {
            XCTFail("Reading Now did not settle back at its start (\(posture.rawValue)), so the shelf was not checked")
            return
        }

        let feel = OuroFeel(app)
        let result = feel.insideWindow(poses: [.current])
        let at = posture.rawValue
        feel.record(result, name: "inside the window, the shelf (\(at))")
        if !result.passed { XCTFail("inside the window, the shelf (\(at)):\n\(result.text)") }
        print("FEEL: \(name) inside the window, the shelf (\(at)) \(result.passed ? "passed" : "FAILED")")
    }

    private func readsUntil(_ done: () -> Bool) -> Bool {
        let guardUntil = Date().addingTimeInterval(HangGuard.seconds(reads: 40))
        for read in 0..<40 where Date() < guardUntil {
            if AppGone.ended(app, "Reading Now settling", read: read) { return false }
            if done() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return false
    }
}
