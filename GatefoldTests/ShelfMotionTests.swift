import Foundation
import Testing
@testable import Gatefold

/// The second and third books opened ahead of a tap wait while he scrolls the shelf (gatefold#313).
@MainActor struct ShelfMotionTests {
    @Test func aShelfNeverMovedIsStill() async {
        let shelf = ShelfMotion()
        #expect(shelf.stillIn() == .zero)
        let began = ContinuousClock.now
        await shelf.untilStill()
        #expect(ContinuousClock.now - began < ShelfMotion.still, "a shelf at rest holds nothing back")
    }

    @Test func aMovingShelfIsNotStillUntilASecondAfterItStops() throws {
        let shelf = ShelfMotion()
        shelf.changed(moving: true)
        #expect(shelf.stillIn(now: .now + .seconds(60)) == nil, "still under his finger")
        shelf.changed(moving: false)
        let left = try #require(shelf.stillIn())
        #expect(left > .zero && left <= ShelfMotion.still)
        #expect(shelf.stillIn(now: .now + ShelfMotion.still) == .zero)
    }

    @Test(.timeLimit(.minutes(1))) func theNextBookWaitsForTheShelfToStop() async throws {
        let shelf = ShelfMotion()
        shelf.changed(moving: true)
        var opened: ContinuousClock.Instant?
        let next = Task { @MainActor in await shelf.untilStill(); opened = .now }
        try await Task.sleep(for: .milliseconds(1500))
        #expect(opened == nil, "a book opened while the shelf was scrolling")
        let stopped = ContinuousClock.now
        shelf.changed(moving: false)
        await next.value
        let at = try #require(opened)
        #expect(at - stopped >= ShelfMotion.still - .milliseconds(20))
    }

    @Test(.timeLimit(.minutes(1))) func aCancelledWaitEndsUnderAMovingShelf() async {
        let shelf = ShelfMotion()
        shelf.changed(moving: true)
        let next = Task { @MainActor in await shelf.untilStill() }
        next.cancel()
        await next.value
        #expect(shelf.isMoving)
    }
}
