import Foundation
import Testing
@testable import Gatefold

/// A touch on the reopen picture turns by the live page's rules, and only the first is kept.
@MainActor
struct ReopenTurnTests {
    private let width: CGFloat = 400

    @Test func edgeTapsTurnThatWay() {
        #expect(ReopenTurn.forward(start: CGPoint(x: 380, y: 300), translation: .zero, width: width) == true)
        #expect(ReopenTurn.forward(start: CGPoint(x: 20, y: 300), translation: .zero, width: width) == false)
    }

    /// The Duo unfolded on the reopen picture: a tap on the left page's text wakes nothing and turns
    /// nothing (it turned back in build 20, a quarter of the whole spread being half a page).
    @Test func aTapOnASpreadsTextTurnsNothing() {
        #expect(ReopenTurn.forward(start: CGPoint(x: 200, y: 300), translation: .zero, width: 1100, spread: true) == nil)
        #expect(ReopenTurn.forward(start: CGPoint(x: 30, y: 300), translation: .zero, width: 1100, spread: true) == false)
    }

    @Test func aTapInTheMiddleTurnsNothing() {
        #expect(ReopenTurn.forward(start: CGPoint(x: 200, y: 300), translation: .zero, width: width) == nil)
    }

    /// Between the turn zones a tap asks for the controls; a tap in a margin, or a finger that moved, doesn't (gatefold#107).
    @Test func aTapInTheMiddleAsksForTheControls() {
        func asks(_ x: CGFloat, _ moved: CGSize = .zero) -> Bool {
            ReopenTurn.isMiddleTap(start: CGPoint(x: x, y: 300), translation: moved, width: width)
        }
        #expect(asks(200))
        #expect(!asks(20))
        #expect(!asks(380))
        #expect(!asks(200, CGSize(width: 0, height: 60)))
        #expect(!asks(200, CGSize(width: 20, height: 0)))
    }

    /// With the controls up, a tap at the edge puts them down and turns nothing, as on the page; a swipe still turns.
    @Test func aTapWithTheControlsUpOnlyPutsThemDown() {
        func answer(_ x: CGFloat, _ moved: CGSize = .zero, up: Bool) -> ReopenTurn.Answer {
            ReopenTurn.answer(start: CGPoint(x: x, y: 300), translation: moved, width: width, controlsUp: up)
        }
        #expect(answer(380, up: true) == .controls)
        #expect(answer(20, up: true) == .controls)
        #expect(answer(380, up: false) == .turn(forward: true))
        #expect(answer(20, up: false) == .turn(forward: false))
        #expect(answer(200, up: false) == .controls)
        #expect(answer(300, CGSize(width: -80, height: 6), up: true) == .turn(forward: true))
    }

    @Test func swipesTurnAgainstTheirDirection() {
        #expect(ReopenTurn.forward(start: CGPoint(x: 300, y: 300), translation: CGSize(width: -80, height: 6), width: width) == true)
        #expect(ReopenTurn.forward(start: CGPoint(x: 100, y: 300), translation: CGSize(width: 80, height: -6), width: width) == false)
    }

    @Test func aVerticalDragTurnsNothing() {
        #expect(ReopenTurn.forward(start: CGPoint(x: 380, y: 300), translation: CGSize(width: 10, height: 120), width: width) == nil)
    }

    @Test func theHeldCornerBreathesALittle() {
        let corner = CGPoint(x: 466, y: 631), lifted = CGPoint(x: 373, y: 536)
        let settled = ReopenTurn.breath(lifted: lifted, corner: corner, leafWidth: 466, height: 631)
        // Back towards the corner, but only a few points: still clearly lifted.
        #expect(settled.x > lifted.x && settled.x < lifted.x + 20)
        #expect(settled.y > lifted.y && settled.y < lifted.y + 20)
    }

    @Test func onlyTheFirstTurnIsKept() {
        let app = AppModel(sync: StubSync(), libraryRoot: URL.temporaryDirectory.appending(path: "reopen-turn-\(UUID().uuidString)"))
        #expect(app.queueReopenTurn(forward: true))
        #expect(!app.queueReopenTurn(forward: false))
        #expect(app.reopenQueuedTurn == true)
    }
}
