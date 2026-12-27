import Foundation
import Testing
@testable import Gatefold

/// The turn's frame watch runs on every device now (`TurnFrames` telemetry): its display link must run only while a
/// turn is under way, never while he reads.
@MainActor @Suite(.serialized) struct FrameWatchTests {
    /// A turn that ends stops its watch, and the watch hands back the turn's longest frame.
    @Test func aWatchStopsWhenItsTurnEnds() async {
        // Its cap past the guard's 2 min, so a slow first frame can't stop it.
        let watch = FrameWatch(cap: 200)
        watch.start()
        #expect(watch.isRunning)
        // Until it has counted one: a busy runner can hold frames back past any fixed wait (200 ms was one, run 52074373147).
        let guarded = HangGuard()
        while watch.frames == 0, !guarded.hasPassed { try? await Task.sleep(for: .milliseconds(20)) }
        let longest = watch.stop(counting: false)
        #expect(!watch.isRunning)
        #expect(longest != nil, "frames came while it ran")
        #expect(watch.stop(counting: false) == nil, "stopped once: nothing more to hand back")
    }

    /// A turn that never ends (the book closed mid-turn and nothing set it down) doesn't leave the display link
    /// running: the watch stops itself at its cap, and the turn isn't counted.
    @Test func aWatchWhoseTurnNeverEndsStopsAtItsCap() async {
        // Started first, with a longer cap: still running when the other stops, so that one stopped at its own.
        let longer = FrameWatch(cap: 60)
        longer.start()
        let watch = FrameWatch(cap: 0.2)
        watch.start()
        // Until it stops itself: its cap runs on its display link's frames, which a busy runner can hold back past any
        // fixed wait (600 ms was one). 2 min on the clock is only a hang guard.
        let guarded = HangGuard()
        while watch.isRunning, !guarded.hasPassed { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(!watch.isRunning, "a watch capped at 0.2 s never stopped itself")
        #expect(longer.isRunning, "a watch capped at 0.2 s ran as long as one capped at 60 s")
        _ = longer.stop(counting: false)
        #expect(watch.stop(counting: false) == nil)
    }
}
