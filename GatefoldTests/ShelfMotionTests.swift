import Foundation
import Testing
@testable import Gatefold

/// The second and third books opened ahead of a tap wait while he scrolls the shelf (gatefold#313).
@MainActor struct ShelfMotionTests {
    private let row = UUID()

    @Test func aShelfNeverMovedIsStill() async {
        let shelf = ShelfMotion()
        #expect(shelf.stillIn() == .zero)
        let began = ContinuousClock.now
        await shelf.untilStill()
        #expect(ContinuousClock.now - began < ShelfMotion.still, "a shelf at rest holds nothing back")
    }

    @Test func aMovingShelfIsNotStillUntilASecondAfterItStops() throws {
        let shelf = ShelfMotion()
        shelf.changed(row, moving: true)
        #expect(shelf.stillIn(now: .now + .seconds(60)) == nil, "still under his finger")
        shelf.changed(row, moving: false)
        let left = try #require(shelf.stillIn())
        #expect(left > .zero && left <= ShelfMotion.still)
        #expect(shelf.stillIn(now: .now + ShelfMotion.still) == .zero)
    }

    @Test(.timeLimit(.minutes(1))) func theNextBookWaitsForTheShelfToStop() async throws {
        let shelf = ShelfMotion()
        shelf.changed(row, moving: true)
        var opened: ContinuousClock.Instant?
        let next = Task { @MainActor in await shelf.untilStill(); opened = .now }
        try await Task.sleep(for: .milliseconds(1500))
        #expect(opened == nil, "a book opened while the shelf was scrolling")
        let stopped = ContinuousClock.now
        shelf.changed(row, moving: false)
        await next.value
        let at = try #require(opened)
        #expect(at - stopped >= ShelfMotion.still - .milliseconds(20))
    }

    @Test(.timeLimit(.minutes(1))) func aCancelledWaitEndsUnderAMovingShelf() async {
        let shelf = ShelfMotion()
        shelf.changed(row, moving: true)
        let next = Task { @MainActor in await shelf.untilStill() }
        next.cancel()
        await next.value
        #expect(shelf.isMoving)
    }

    /// A row flicked just before the shelf itself is dragged comes to rest first; his finger is still on the shelf.
    @Test func aRowComingToRestLeavesTheShelfMoving() {
        let shelf = ShelfMotion(), whole = UUID()
        shelf.changed(row, moving: true)
        shelf.changed(whole, moving: true)
        shelf.changed(row, moving: false)
        #expect(shelf.stillIn() == nil, "a row at rest called the moving shelf still")
        shelf.changed(whole, moving: false)
        #expect(!shelf.isMoving)
    }
}
