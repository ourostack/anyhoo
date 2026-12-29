import OuroFeel
import OuroFeelCore
import OuroHXTesting
import XCTest

/// Ouro Feel over the shelf on the iPhone Duo, closed, open upright and open on its side: every control lies inside the
/// window, and a Reading Now cover that runs past the side of its scrolling row is no fault (ourostack/ouro-ui-apple#67).
/// The open postures need the hinge, as in ``FeelReaderUITests``, and their shard fails on a skip.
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
                               "-GatefoldFakeShelf", "moby-dick,pride-and-prejudice,frankenstein,dracula,emma@0.3"]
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
        // The check means something only while a cover really runs past the side, so look at that at the moment of the
        // check, with the row at rest: a row whose books all fit still bounces.
        let window = app.windows.firstMatch.frame
        let covers = row.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'book.'"))
        var frames: [CGRect] = [], still = 0
        let settles = {
            let now = covers.allElementsBoundByIndex.filter(\.exists).map(\.frame)
            still = now == frames ? still + 1 : 0
            frames = now
            return still >= 3 && !now.isEmpty
        }
        let runsPast = { frames.contains { $0.minX < window.maxX - 1 && $0.maxX > window.maxX + 1 } }
        _ = readsUntil(settles)
        if !runsPast() {
            // The open Duo upright is just as wide as four covers and their gaps, so the fifth starts out of sight.
            let from = row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: -60, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.3)
            still = 0
        }
        let pastTheSide = readsUntil { settles() && runsPast() }
        print("FEEL: \(name) window \(window), Reading Now's covers \(frames) (\(posture.rawValue))")
        guard pastTheSide else {
            XCTFail("no Reading Now cover came to rest past the side (\(posture.rawValue)), so the shelf was not checked: window \(window), covers \(frames)")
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
