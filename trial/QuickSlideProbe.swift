import Foundation
import Testing
import UIKit
import WebKit
@testable import Gatefold

private final class Burn: @unchecked Sendable { var on = true }

/// Scratch: do two quick Slide turns lose one (anyhoo#1551)?
@MainActor @Suite(.serialized, .oneHostAtATime) struct QuickSlideProbe {
    enum Load: String, CaseIterable, Sendable { case quiet, pageBusy, mainBusy, cpuBusy }

    private static func settled(_ host: ReaderHostController) async throws -> ScreenNow {
        let limit = ContinuousClock.now + .seconds(60)
        var last: ScreenNow?, since = ContinuousClock.now
        while ContinuousClock.now < limit {
            let now = host.screenNow()
            if now == nil || now != last || host.isTurningForTest || host.navigator.isNavigating { last = now; since = ContinuousClock.now }
            if let now, ContinuousClock.now - since > .milliseconds(1500) { return now }
            try await Task.sleep(for: .milliseconds(50))
        }
        return try #require(last, "the page never settled")
    }

    private static func index(_ s: ScreenNow) -> Double { abs(s.scrollLeft) / s.viewportWidth }
    private static func pages(_ s: ScreenNow) -> Int { Int((s.scrollWidth / s.viewportWidth).rounded()) }

    /// Readium's page, from the place it names.
    private static func named(_ host: ReaderHostController, _ s: ScreenNow) -> Double {
        guard let p = host.navigator.currentLocation?.locations.progression else { return -1 }
        return p * Double(pages(s))
    }

    /// `count` turns, each asked for the instant the app takes one. False when one wasn't taken.
    private static func turns(_ count: Int, forward: Bool, _ host: ReaderHostController, gaps: inout [Double]) async throws -> Bool {
        for n in 0..<count {
            let asked = ContinuousClock.now
            while host.isTurningForTest { await Task.yield() }
            if n > 0 { let d = (ContinuousClock.now - asked).components; gaps.append(Double(d.seconds) + Double(d.attoseconds) / 1e18) }
            _ = host.turn(forward: forward)
            if !host.isTurningForTest, !host.navigator.isNavigating { return false }
        }
        return true
    }

    @Test(.timeLimit(.minutes(60)), .noPageCount, arguments: [Load.cpuBusy, .quiet, .pageBusy, .mainBusy]) func quickSlideTurns(load: Load) async throws {
        let rig = try await LastResortHostTests.rig("quick-slide-\(load.rawValue)")
        defer { rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        rig.model.setPreferences { $0.pageTurn = .slide }
        _ = try await Self.settled(host)
        await rig.model.go(to: rig.entry)
        _ = try await Self.settled(host)

        let burn = Burn()
        defer { burn.on = false }
        if load == .cpuBusy {
            for _ in 0..<(ProcessInfo.processInfo.activeProcessorCount * 3) {
                Thread { var x = 1.0; while burn.on { x = (x * 1.0000001).squareRoot() + 1 } }.start()
            }
        }
        var timer: Timer?
        if load == .mainBusy { timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { _ in Thread.sleep(forTimeInterval: 0.3) } }
        defer { timer?.invalidate() }

        for (kind, count, rounds) in (load == .cpuBusy ? [("burst", 6, 80), ("pair", 2, 30)] : [("burst", 6, 15), ("pair", 2, 15)]) {
            var wrong = 0, untaken = 0, done = 0, crossed = 0, crossedWrong = 0, disagree = 0, askew = 0
            var gaps: [Double] = []
            var forward = true
            for round in 0..<rounds {
                if load == .pageBusy {
                    _ = await host.navigator.evaluateJavaScript("window.__busy = window.__busy || setInterval(() => { const t = performance.now(); while (performance.now() - t < 400); }, 450); 1")
                }
                let from = try await Self.settled(host)
                let start = Int(Self.index(from).rounded()), n = Self.pages(from)
                // Back again at a book's early chapters is never needed: a few rounds each way.
                if round % 8 == 7 { forward.toggle() }
                let taken: Bool
                if kind.hasPrefix("CONTROL") {
                    for _ in 0..<count {
                        while host.navigator.isNavigating { await Task.yield() }
                        _ = forward ? await host.navigator.goForward(options: .init(animated: false)) : await host.navigator.goBackward(options: .init(animated: false))
                    }
                    taken = true
                } else {
                    taken = try await Self.turns(count, forward: forward, host, gaps: &gaps)
                }
                let to = try await Self.settled(host)
                if !taken { untaken += 1; print("QUICKSLIDE \(load.rawValue) \(kind) \(round): a turn wasn't taken"); continue }
                let at = Self.index(to), want = start + (forward ? count : -count)
                let said = Self.named(host, to)
                if abs(at - at.rounded()) > 0.02 { askew += 1 }
                if abs(said - at) > 0.6 { disagree += 1 }
                var bad = false
                if want >= 0, want < n {
                    done += 1
                    bad = to.path != from.path || abs(at - Double(want)) > 0.02
                    if bad { wrong += 1 }
                } else {
                    crossed += 1
                    // Where a chapter is crossed into forward, the pages left over; back, counted from its end.
                    let expected = want >= n ? want - n : Self.pages(to) + want
                    bad = to.path == from.path || abs(at - Double(expected)) > 0.02
                    if bad { crossedWrong += 1 }
                }
                if bad || abs(said - at) > 0.6 {
                    print("QUICKSLIDE \(load.rawValue) \(kind) \(round): \(forward ? "on" : "back") from \(start) of \(n) in \(from.path.suffix(40)), wanted \(want), on screen \(at) of \(Self.pages(to)) in \(to.path.suffix(40)), Readium says \(said)")
                }
            }
            let g = gaps.sorted()
            print("QUICKSLIDE RESULT \(load.rawValue) \(kind): wrong \(wrong) of \(done) in a chapter, \(crossedWrong) of \(crossed) across chapters, untaken \(untaken), askew \(askew), Readium elsewhere \(disagree); turn seconds min \(g.first ?? 0) median \(g.isEmpty ? 0 : g[g.count / 2]) max \(g.last ?? 0)")
        }
    }
}
