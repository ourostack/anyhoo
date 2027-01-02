import OuroFeel
import OuroFeelCore
import OuroHXTesting
import XCTest

// No feel.picturesMoveOn: a cover arrives over a made-up one or a blank board, and the page's own turns have the place checks.

/// Ouro Feel over the shelf on the iPhone Duo, closed, open upright and open on its side: every control lies inside the
/// window, and a Reading Now cover past the side of its scrolling row is no fault (ourostack/ouro-ui-apple#67).
/// The open postures need the hinge, as in ``FeelReaderUITests``, and their shard fails on a skip.
@MainActor
final class FeelShelfUITests: XCTestCase {
    private var app: XCUIApplication!
    private var hinge: OuroDuoHinge?
    private var turned = false

    private enum Posture: String { case closed, openPortrait = "open, portrait", openLandscape = "open, on its side"
        /// The hinge answers once it has asked, whether or not the Duo then opened or turned, so the window tells.
        func isShown(in window: CGRect) -> Bool {
            switch self {
            case .closed: window.width < 600
            case .openPortrait: window.width > window.height && window.height > 600
            case .openLandscape: window.height > window.width && window.width > 600
            }
        }
    }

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
        // The check means something only while a cover lies past the side, so look at that at the moment of the check, with
        // the row at rest: a row whose books all fit still bounces. The open Duo upright is just as wide as four covers and
        // their gaps, and the row rests only on whole covers, so there the fifth lies past the side entirely.
        var window = CGRect.zero
        let covers = row.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'book.'"))
        var frames: [CGRect] = [], still = 0
        let readyToCheck = readsUntil {
            window = app.windows.firstMatch.frame
            let now = covers.allElementsBoundByIndex.filter(\.exists).map(\.frame)
            still = now == frames ? still + 1 : 0
            frames = now
            return still >= 3 && posture.isShown(in: window) && now.contains { $0.maxX > window.maxX + 1 }
        }
        print("FEEL: \(name) window \(window), Reading Now's covers \(frames) (\(posture.rawValue))")
        guard posture.isShown(in: window) else {
            XCTFail("the Duo isn't \(posture.rawValue), so the shelf was not checked: window \(window)")
            return
        }
        guard readyToCheck else {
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
