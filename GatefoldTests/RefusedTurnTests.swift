import Foundation
import ReadiumNavigator
import Testing
import UIKit
@testable import Gatefold

/// Readium answers false to a turn at the book's end and to one made while it is busy. The app took both for the end:
/// a turn swiped on the reopen picture while a move was still under way beneath it marked the book finished and put up
/// the end leaf, wherever he was in it (gatefold#1457).
@MainActor @Suite(.serialized, .oneHostAtATime) struct RefusedTurnTests {
    @Test(.timeLimit(.minutes(5))) func aTurnReadiumIsTooBusyForFinishesNoBook() async throws {
        let rig = try await LastResortHostTests.rig("refused-turn")
        defer { rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        let idle = ContinuousClock.now + .seconds(30)
        while host.navigator.isNavigating, ContinuousClock.now < idle { try await Task.sleep(for: .milliseconds(20)) }
        let away = try #require(rig.model.toc.first { $0.link.href.contains("pgepubid00295") }?.link)

        // A move still under way beneath the picture as his turn lands on the live page: animated, so it spans frames.
        let move = Task { await host.navigator.go(to: away, options: .init(animated: true)) }
        let busy = ContinuousClock.now + .seconds(10)
        while !host.navigator.isNavigating, ContinuousClock.now < busy { await Task.yield() }
        try #require(host.navigator.isNavigating, "Readium was never busy: the test proves nothing")

        // Nothing of the app's own holds the turn off: only Readium refuses it.
        try #require(!host.jumpUnderWay && !host.isTurning, "the app held the turn off itself: the test proves nothing")
        let leaf = CurlModel()
        leaf.size = host.navigator.view.bounds.size
        let turned = await host.landLiftedTurn(forward: true, curl: leaf)
        _ = await move.value

        try #require(!turned, "Readium took the turn: the test proves nothing")
        #expect(rig.model.endLeaf == nil, "the end leaf came up in the middle of the book")
    }
}
