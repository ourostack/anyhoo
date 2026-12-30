import GatefoldCore
import ReadiumShared
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// The reflow's check against the screen itself (anyhoo#1711): content that comes into the page after an unfold has
/// settled moves his words, often with no report from Readium, and the check has to say what is on the screen then.
@MainActor @Suite(.serialized, .oneHostAtATime) struct SettledCheckHostTests {
    private static func waitFor(_ seconds: Int, _ done: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            if await done() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return await done()
    }

    /// Whether `words` are on the screen, by where they are in the page and where its scroll view is; nil when either
    /// can't say.
    private static func onScreen(_ words: String, _ host: ReaderHostController) async -> Bool? {
        guard let at = await host.progression(of: words), let screen = host.screenNow() else { return nil }
        guard let down = screen.down else {
            return ScreenPageGeometry.holds(progression: at, scrollWidth: screen.scrollWidth, scrollLeft: screen.scrollLeft,
                                            viewportWidth: screen.viewportWidth)
        }
        let y = at * down.length
        return y >= down.top - 1 && y < down.top + down.viewport - 1
    }

    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: [false, true])
    func contentThatArrivesLateIsJudgedAsItLeavesTheScreen(inScroll: Bool) async throws {
        let rig = try await LastResortHostTests.rig("settled-check-\(inScroll ? "scroll" : "pages")", inScroll: inScroll)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host

        // Half way into a chapter, his place anchored to the words there.
        await model.go(to: rig.entry)
        let file = "909196632077550380_1342-h-9.htm.html"
        let inChapter = await Self.waitFor(30) { host.screenNow()?.path.hasSuffix(file) == true && !host.isLoadingChapter }
        try #require(inChapter, "Chapter XXXVII's file is on screen")
        let chapter = try #require(host.navigator.currentLocation)
        await model.go(to: chapter.copy(locations: { $0.progression = 0.5 }, text: { $0 = Locator.Text() }), rememberBack: false)
        let along = await Self.waitFor(30) {
            guard let screen = host.screenNow() else { return false }
            return (screen.down?.top ?? screen.scrollLeft) > 2 * (screen.down?.viewport ?? screen.viewportWidth)
        }
        try #require(along, "the page went half way into the chapter; screen \(String(describing: host.screenNow()))")
        try await Task.sleep(for: .seconds(1))
        let captured = await model.captureAnchor()
        let words = try #require(captured?.text?.trimmingCharacters(in: .whitespacesAndNewlines), "his anchor has words")

        // Unfolded, and settled with his words on the screen.
        let placed = host.restoresPlacedForTest, spread = CGSize(width: 951, height: 607)
        model.updateLayout(ReaderLayoutResolver.resolve(LayoutInput(containerSize: spread)), reason: .posture)
        rig.window.frame = CGRect(origin: .zero, size: spread)
        rig.window.rootViewController?.view.frame = rig.window.bounds
        host.view.frame = rig.window.bounds
        rig.window.layoutIfNeeded()
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the unfold's restore placed the page within 90 s")
        let settled = await Self.waitFor(20) {
            let shows = await Self.onScreen(words, host)
            return model.anchorCheck.hasPrefix("anchor-visible") && shows == true
        }
        try #require(settled, "setup: the unfold settled on \(model.anchorCheck)")

        // Three screens of content at the chapter's end, which move nothing before them.
        let web = try #require(ReaderHostController.webViewOnScreen(in: host.navigator.view))
        _ = try await web.evaluateJavaScript("""
        for (let i = 0; i < 3; i++) {
          const late = document.createElement("div");
          late.className = "late";
          late.style.cssText = "height: 90vh; break-inside: avoid;";
          document.body.append(late);
        }
        1
        """)
        try await Task.sleep(for: .seconds(2))
        let still = await Self.waitFor(20) {
            let shows = await Self.onScreen(words, host)
            return model.anchorCheck.hasPrefix("anchor-visible") && shows == true
        }
        try #require(still, "setup: content after his words left the check at \(model.anchorCheck)")

        // Now they come before his words, and push them on: the chapter is as long as it was, so only the page itself can
        // say that anything moved.
        let length = host.screenNow().map { $0.down?.length ?? $0.scrollWidth } ?? 0
        _ = try await web.evaluateJavaScript("document.querySelectorAll('div.late').forEach((late) => document.body.prepend(late)); 1")
        var left = await Self.onScreen(words, host)
        let soon = ContinuousClock.now + .seconds(2)
        while left != false, ContinuousClock.now < soon {
            try await Task.sleep(for: .milliseconds(20))
            left = await Self.onScreen(words, host)
        }
        let grew = (host.screenNow().map { $0.down?.length ?? $0.scrollWidth } ?? 0) - length
        print("SETTLED CHECK: his words left the screen \(left == false), the chapter \(grew) points longer")
        try #require(left == false, "setup: the content never pushed his words off the screen")

        // The check and the screen agree, and go on agreeing for a second.
        var agreed = 0, last = ""
        let deadline = ContinuousClock.now + .seconds(20)
        while agreed < 5, ContinuousClock.now < deadline {
            let shows = await Self.onScreen(words, host)
            let check = model.anchorCheck
            let agrees = shows == true ? check.hasPrefix("anchor-visible") : shows == false && check.hasPrefix("anchor-lost")
            agreed = agrees ? agreed + 1 : 0
            last = "his words on screen: \(shows.map(String.init) ?? "unknown"), the check: \(check)"
            try await Task.sleep(for: .milliseconds(200))
        }
        print("SETTLED CHECK: \(last)")
        #expect(agreed == 5, "\(last)")
    }
}
