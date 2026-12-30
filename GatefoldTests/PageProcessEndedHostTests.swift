import GatefoldCore
import ReadiumNavigator
import ReadiumShared
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// WebKit ends the page's web content process (under memory pressure on a device, or in a crash): the reader builds
/// its page again at once, at his place, rather than waiting on scripts the page will never answer (gatefold#1037). The
/// end is told as WebKit tells it, to the page's web view's navigation delegate (Readium's spread), which says so to the
/// reader (`SpreadLoadEvent.terminated`, ourostack/swift-toolkit#37).
@MainActor @Suite(.serialized, .oneHostAtATime) struct PageProcessEndedHostTests {
    /// The page's web view, where WebKit's navigation delegate is.
    private static func webView(in view: UIView) -> WKWebView? {
        if let web = view as? WKWebView { return web }
        for sub in view.subviews { if let web = webView(in: sub) { return web } }
        return nil
    }

    @Test(.timeLimit(.minutes(4)), .noPageCount) func aPageWhoseProcessEndsIsBuiltAgainAtOnceAtHisPlace() async throws {
        let rig = try await LastResortHostTests.rig("process-ended")
        let old = rig.host.navigator
        let place = try #require(rig.model.keeper.anchor.flatMap { rig.model.locator(for: $0) } ?? old.currentLocation, "he has a place")
        let web = try #require(Self.webView(in: old.view), "the page has a web view")
        let delegate = try #require(web.navigationDelegate, "the page's web view has a navigation delegate")

        // Every spread load has an id newer than the last (`SpreadLoad.id`): a reload of the old page would make one.
        let lastLoad = old.spreadLoads.map(\.id).max() ?? -1
        delegate.webViewWebContentProcessDidTerminate?(web)

        #expect(old.spreadLoads.filter { $0.id > lastLoad }.isEmpty, "Readium loaded the old page's spreads again as its process ended")
        // At once: the page is being built again at his place before anything else runs.
        let rebuilding = try #require(rig.host.rebuildingAt, "the page wasn't being built again at once when its process ended")
        #expect(rebuilding.href == place.href, "built again at \(rebuilding.href), not his \(place.href)")
        #expect(rebuilding.locations.progression == place.locations.progression,
                "built again at \(rebuilding.locations.progression ?? -1), not his \(place.locations.progression ?? -1)")

        // Swapped in once it has loaded. 60 s on the clock is a hang guard, not a bar.
        let guardEnds = ContinuousClock.now + .seconds(60)
        while rig.host.navigator === old, ContinuousClock.now < guardEnds { try await Task.sleep(for: .milliseconds(100)) }
        #expect(rig.host.navigator !== old, "the page built again was never swapped in")
        let shown = try #require(rig.host.navigator.currentLocation, "the page built again has a place")
        #expect(shown.href == place.href, "the page built again shows \(shown.href), not his \(place.href)")
        #expect(abs((shown.locations.progression ?? -1) - (place.locations.progression ?? -1)) < 0.05,
                "the page built again is at \(shown.locations.progression ?? -1) of its chapter, not his \(place.locations.progression ?? -1)")
        #expect(rig.host.rebuildingAt == nil, "the rebuild still says it is under way")
        // One reload, not two: the page built again, and no reload of the old page by Readium besides.
        #expect(rig.host.pageRebuilds == 1, "the page was built again \(rig.host.pageRebuilds) times")
        let reloads = old.spreadLoads.filter { $0.id > lastLoad }.count
        #expect(reloads == 0, "Readium loaded the old page's spreads again \(reloads) times, besides the page built again")
        rig.window.isHidden = true
    }

    /// The page's process ends while a recovery holds the standby slot: the rebuild doesn't take the slot from it, and
    /// is built once the recovery lets go with the dead page still in front (gatefold#829's slot, #1043).
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aPageWhoseProcessEndsUnderARecoveryIsBuiltAgainOnceItLetsGo() async throws {
        let rig = try await LastResortHostTests.rig("process-ended-slot")
        let old = rig.host.navigator
        let place = try #require(rig.model.keeper.anchor.flatMap { rig.model.locator(for: $0) } ?? old.currentLocation, "he has a place")
        let web = try #require(Self.webView(in: old.view), "the page has a web view")
        let delegate = try #require(web.navigationDelegate, "the page's web view has a navigation delegate")

        rig.host.recoverySlotHeldForTest = true
        delegate.webViewWebContentProcessDidTerminate?(web)
        #expect(rig.host.rebuildingAt == nil, "the rebuild took the standby slot from a recovery holding it")
        #expect(rig.host.pageRebuilds == 0, "the page was built again under a recovery holding the slot")

        // The recovery lets go, its page never swapped in: the dead page is still in front, and is built again.
        rig.host.recoverySlotHeldForTest = false
        let guardEnds = ContinuousClock.now + .seconds(60)
        while rig.host.navigator === old, ContinuousClock.now < guardEnds { try await Task.sleep(for: .milliseconds(100)) }
        #expect(rig.host.navigator !== old, "the page whose process ended was never built again once the slot was free")
        let shown = try #require(rig.host.navigator.currentLocation, "the page built again has a place")
        #expect(shown.href == place.href, "the page built again shows \(shown.href), not his \(place.href)")
        #expect(abs((shown.locations.progression ?? -1) - (place.locations.progression ?? -1)) < 0.05,
                "the page built again is at \(shown.locations.progression ?? -1) of its chapter, not his \(place.locations.progression ?? -1)")
        #expect(rig.host.pageRebuilds == 1, "the page was built again \(rig.host.pageRebuilds) times")
        rig.window.isHidden = true
    }

    /// The page's process ends, and the next `lost` pages built to replace it never load: how a wait that ran out while he
    /// was away ends.
    private static func endPageAndLoseItsRebuild(_ rig: LastResortHostTests.Rig, lost: Int = 1) async throws {
        rig.host.rebuildsToLoseForTest = lost
        try endPage(rig)
        let guardEnds = ContinuousClock.now + .seconds(60)
        while rig.host.rebuildOutcomesForTest.count < lost, ContinuousClock.now < guardEnds { try await Task.sleep(for: .milliseconds(5)) }
        let outcomes = rig.host.rebuildOutcomesForTest.prefix(lost)
        try #require(outcomes.count == lost && outcomes.allSatisfy { $0 == .notLoaded }, "setup: the rebuilds ended \(outcomes)")
    }

    /// The page's web content process ends, as WebKit tells Readium.
    private static func endPage(_ rig: LastResortHostTests.Rig) throws {
        let web = try #require(webView(in: rig.host.navigator.view), "the page has a web view")
        let delegate = try #require(web.navigationDelegate, "the page's web view has a navigation delegate")
        delegate.webViewWebContentProcessDidTerminate?(web)
    }

    /// Waits for a new page in front, and says whether it is at `place` and turns. 60 s is a hang guard, not a bar.
    private static func expectNewPage(_ rig: LastResortHostTests.Rig, after old: EPUBNavigatorViewController, at place: Locator) async throws {
        let guardEnds = ContinuousClock.now + .seconds(60)
        while rig.host.navigator === old, ContinuousClock.now < guardEnds { try await Task.sleep(for: .milliseconds(100)) }
        #expect(rig.host.navigator !== old, "the page whose process ended is still in front: nothing on it can turn")
        let shown = try #require(rig.host.navigator.currentLocation, "the page in front has a place")
        #expect(shown.href == place.href, "the page built again shows \(shown.href), not his \(place.href)")
        #expect(abs((shown.locations.progression ?? -1) - (place.locations.progression ?? -1)) < 0.05,
                "the page built again is at \(shown.locations.progression ?? -1) of its chapter, not his \(place.locations.progression ?? -1)")
        // Asked again until it turns: a turn asked while Readium is busy is refused.
        func at() -> String { rig.host.navigator.currentLocation.map { "\($0.href) \($0.locations.progression ?? -1)" } ?? "none" }
        let before = at(), turnEnds = ContinuousClock.now + .seconds(60)
        while at() == before, ContinuousClock.now < turnEnds {
            _ = rig.host.turn(forward: true)
            try await Task.sleep(for: .milliseconds(500))
        }
        #expect(at() != before, "the page built again doesn't turn")
    }

    /// iOS ends the page while he is away, and the wait on the page built again runs out there too: it is built again as
    /// he comes back, not left dead (gatefold#1452). Nothing is built while he is away.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aPageLostWhileHeWasAwayIsBuiltAgainAsHeComesBack() async throws {
        let rig = try await LastResortHostTests.rig("process-ended-away")
        let old = rig.host.navigator
        let place = try #require(rig.model.keeper.anchor.flatMap { rig.model.locator(for: $0) } ?? old.currentLocation, "he has a place")
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        try await Self.endPageAndLoseItsRebuild(rig)
        try await Task.sleep(for: .milliseconds(500))
        #expect(rig.host.rebuildingAt == nil, "a page is being built again while he is away")
        #expect(rig.host.navigator === old)

        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await Self.expectNewPage(rig, after: old, at: place)
        #expect(rig.host.pageRebuilds >= 2, "the page was built again \(rig.host.pageRebuilds) times")
        rig.window.isHidden = true
    }

    /// The same with him still reading: the next try needs nothing of him.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aPageWhoseRebuildNeverLoadedIsBuiltAgain() async throws {
        let rig = try await LastResortHostTests.rig("process-ended-lost")
        let old = rig.host.navigator
        let place = try #require(rig.model.keeper.anchor.flatMap { rig.model.locator(for: $0) } ?? old.currentLocation, "he has a place")
        try await Self.endPageAndLoseItsRebuild(rig)
        try await Self.expectNewPage(rig, after: old, at: place)
        #expect(rig.host.pageRebuilds >= 2, "the page was built again \(rig.host.pageRebuilds) times")
        // A page that is alive is left alone as he comes back.
        let alive = rig.host.navigator
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await Task.sleep(for: .milliseconds(500))
        #expect(rig.host.rebuildingAt == nil && rig.host.navigator === alive, "a page that is alive was built again")
        rig.window.isHidden = true
    }

    /// After three pages that never load the next waits for him, and his turn asks for it: not left dead for good.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func hisTurnAsksForAPageAgainOnceItsTriesRanOut() async throws {
        let rig = try await LastResortHostTests.rig("process-ended-tries")
        let old = rig.host.navigator
        let place = try #require(rig.model.keeper.anchor.flatMap { rig.model.locator(for: $0) } ?? old.currentLocation, "he has a place")
        try await Self.endPageAndLoseItsRebuild(rig, lost: 3)
        try await Task.sleep(for: .milliseconds(500))
        #expect(rig.host.rebuildingAt == nil && rig.host.navigator === old, "a fourth try didn't wait for him")
        _ = rig.host.turn(forward: true)
        try await Self.expectNewPage(rig, after: old, at: place)
        rig.window.isHidden = true
    }

    /// The process ends with his finger dragging the page: the new one is built once he lets go.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aPageIsBuiltAgainOnceTheTurnUnderWayEnds() async throws {
        let rig = try await LastResortHostTests.rig("process-ended-drag")
        let old = rig.host.navigator
        let place = try #require(rig.model.keeper.anchor.flatMap { rig.model.locator(for: $0) } ?? old.currentLocation, "he has a place")
        rig.host.beginDragForTest(forward: true)
        let guardEnds = ContinuousClock.now + .seconds(20)
        while !rig.host.isTurning, ContinuousClock.now < guardEnds { try await Task.sleep(for: .milliseconds(20)) }
        try #require(rig.host.isTurning, "his drag lifted a leaf")
        try Self.endPage(rig)
        #expect(rig.host.rebuildingAt == nil, "a page was built again under his turn")
        rig.host.liftDragForTest()
        try await Self.expectNewPage(rig, after: old, at: place)
        rig.window.isHidden = true
    }

    /// He turns the dead page while it is built again, as people do when a page won't turn: there is nothing to turn, and the
    /// new page still comes at once, not thrown away for a move he couldn't make.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func turningADeadPageKeepsThePageComingToReplaceIt() async throws {
        let rig = try await LastResortHostTests.rig("process-ended-turned")
        let old = rig.host.navigator
        let place = try #require(rig.model.keeper.anchor.flatMap { rig.model.locator(for: $0) } ?? old.currentLocation, "he has a place")
        let web = try #require(Self.webView(in: old.view), "the page has a web view")
        let delegate = try #require(web.navigationDelegate, "the page's web view has a navigation delegate")
        rig.host.rebuildHeldForTest = true
        defer { rig.host.rebuildHeldForTest = false }
        delegate.webViewWebContentProcessDidTerminate?(web)
        try #require(rig.host.rebuildingAt != nil, "the page wasn't being built again")
        #expect(rig.host.turn(forward: true), "his turn was passed on to something else")
        #expect(!rig.host.isTurning, "a turn began on a page whose process ended")
        rig.host.rebuildHeldForTest = false
        try await Self.expectNewPage(rig, after: old, at: place)
        #expect(rig.host.rebuildOutcomesForTest == [.swapped], "the rebuilds ended \(rig.host.rebuildOutcomesForTest)")
        rig.window.isHidden = true
    }

    /// His jump's chapter is still loading, its veil long let go, when WebKit ends that chapter's process: its go never comes
    /// back, and the page is built again where he was going, not at the page he left (anyhoo#1502). The process is really
    /// ended, so nothing of the old page can finish loading.
    @Test(.timeLimit(.minutes(5)), .noPageCount) func aPageThatEndsUnderAJumpIsBuiltAgainWhereTheJumpGoes() async throws {
        let rig = try await LastResortHostTests.rig("process-ended-jump")
        defer { BookOpener.releaseStylesheets(); rig.model.close(); rig.window.isHidden = true }
        let host = rig.host, old = host.navigator, file = "909196632077550380_1342-h-9.htm.html"
        _ = await rig.model.captureAnchor()
        let left = try #require(rig.model.keeper.anchor, "he has a place")
        try #require(!left.href.hasSuffix(file))
        BookOpener.holdStylesheets()
        Task { await rig.model.go(to: rig.entry) }
        func loading(_ view: UIView) -> WKWebView? {
            if let web = view as? WKWebView { return web.url?.lastPathComponent == file ? web : nil }
            return view.subviews.lazy.compactMap(loading).first
        }
        var guardEnds = ContinuousClock.now + .seconds(60)
        while rig.model.jumpsPastTheVeil == 0 || host.jumpUnderWay || loading(old.view) == nil, ContinuousClock.now < guardEnds {
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(rig.model.jumpsPastTheVeil == 1 && !host.jumpUnderWay && host.navigator === old, "setup: the jump is past its veil, on its first page")
        // By its process id: WebKit's own `_killWebContentProcess` is refused on some runs ("Client not entitled", run
        // 52145777975), and the page then lives on.
        let web = try #require(loading(old.view), "setup: his chapter is loading")
        let process = try #require(web.value(forKey: "_webProcessIdentifier") as? pid_t, "setup: his chapter has a process")
        try #require(process > 0 && kill(process, SIGKILL) == 0, "setup: the chapter's process \(process) wasn't ended")
        guardEnds = ContinuousClock.now + .seconds(20)
        while host.rebuildingAt == nil, ContinuousClock.now < guardEnds { try await Task.sleep(for: .milliseconds(20)) }
        let at = try #require(host.rebuildingAt, "the page wasn't being built again once its process ended")
        print("ENDEDJUMP built again at \(at.href) \(at.locations.progression ?? -1); he left \(left.href)")
        #expect(at.href.string.contains(file), "built again at \(at.href), not the chapter he chose")
        var elements: [String?] = []
        rig.model.jumpBackForTest = { [weak model = rig.model] _ in elements.append(model?.jumpElementForTest) }
        BookOpener.releaseStylesheets()
        guardEnds = ContinuousClock.now + .seconds(60)
        while host.navigator === old || rig.model.keptPlace?.href.string.hasSuffix(file) != true, ContinuousClock.now < guardEnds {
            try await Task.sleep(for: .milliseconds(100))
        }
        // Long enough for anything still on its way to have moved the page once more.
        try await Task.sleep(for: .seconds(4))
        #expect(host.navigator !== old, "the page whose process ended is still in front")
        #expect(host.screenNow()?.path.hasSuffix(file) == true, "he ended on \(host.screenNow()?.path ?? "nothing"), not the chapter he chose")
        #expect(elements.first == "pgepubid00295", "the page swapped in named \(elements), so a turn of the iPad then couldn't find the heading again")
        let kept = rig.model.keptPlace
        print("ENDEDJUMP ended on \(host.screenNow()?.path ?? "nothing"), kept \(kept?.href.string ?? "nothing") \(kept?.locations.progression ?? -1)")
        #expect(kept?.href.string.hasSuffix(file) == true, "the place kept is in \(kept?.href.string ?? "nothing")")
        #expect(rig.model.keeper.anchor?.href.hasSuffix(file) == true, "his place is in \(rig.model.keeper.anchor?.href ?? "nothing")")
        let range = await host.pageRange(), heading = await host.progression(ofFragment: "pgepubid00295")
        let shown = try #require(range), place = try #require(heading)
        #expect(shown.contains(ReadingAnchor(href: shown.href, progression: place, text: nil)), "his chapter's heading, at \(place), is off the page (\(shown.start)..\(shown.end))")
    }

    /// Two jumps into a chapter still on its way: the chapter then opens at the first's place, and he ends at the second's,
    /// as the page, its scroll view and the place kept all have it (anyhoo#1608).
    @Test(.timeLimit(.minutes(5)), .noPageCount) func twoJumpsIntoAChapterOnItsWayEndAtTheSecond() async throws {
        let rig = try await LastResortHostTests.rig("two-jumps")
        defer { BookOpener.releaseStylesheets(); rig.model.close(); rig.window.isHidden = true }
        let host = rig.host, file = "909196632077550380_1342-h-9.htm.html"
        let link = try #require(rig.publication.readingOrder.first { $0.href.hasSuffix(file) })
        func place(_ progression: Double) -> Locator {
            Locator(href: link.url().removingFragment(), mediaType: .xhtml, locations: .init(progression: progression))
        }
        _ = await rig.model.captureAnchor()
        try #require(rig.model.keeper.anchor?.href.hasSuffix(file) == false, "setup: he starts in another chapter")
        BookOpener.holdStylesheets()
        // Its held chapter stands still past 3 s, and a fresh page for that would load at the second place.
        host.stalledLoadsStayForTest = true
        Task { await rig.model.go(to: place(0.2), rememberBack: true) }
        var guardEnds = ContinuousClock.now + .seconds(60)
        while rig.model.jumpsPastTheVeil == 0 || host.jumpUnderWay, ContinuousClock.now < guardEnds { try await Task.sleep(for: .milliseconds(50)) }
        try #require(rig.model.hisJumpStands && rig.model.hisJumpsBack == 0, "setup: his jump is still on its way")
        let steps = rig.model.hisSteps
        Task { await rig.model.go(to: place(0.8), rememberBack: true) }
        guardEnds = ContinuousClock.now + .seconds(20)
        while rig.model.hisSteps == steps, ContinuousClock.now < guardEnds { try await Task.sleep(for: .milliseconds(20)) }
        try #require(rig.model.hisSteps > steps, "setup: he jumped again")
        BookOpener.releaseStylesheets()
        func holdsTheSecond(_ range: VisibleRange?) -> Bool {
            range?.href.hasSuffix(file) == true && range?.contains(ReadingAnchor(href: range?.href ?? "", progression: 0.8, text: nil)) == true
        }
        guardEnds = ContinuousClock.now + .seconds(90)
        while host.jumpUnderWay || rig.model.keptPlace?.href.string.hasSuffix(file) != true, ContinuousClock.now < guardEnds {
            try await Task.sleep(for: .milliseconds(100))
        }
        // Long enough for the first jump to have moved the page once more.
        try await Task.sleep(for: .seconds(4))
        let shown = await host.pageRange(), screen = host.screenNow(), kept = rig.model.keptPlace?.locations.progression ?? -1
        print("TWOJUMPS on \(shown?.start ?? -1)..\(shown?.end ?? -1), scroll view \(screen?.scrollLeft ?? -1) of \(screen?.scrollWidth ?? -1), kept \(kept)")
        #expect(holdsTheSecond(shown), "the page is on \(shown?.start ?? -1)..\(shown?.end ?? -1), not 0.8, where he went")
        let sees = try #require(screen, "setup: the screen can be read")
        #expect(ScreenPageGeometry.holds(progression: 0.8, scrollWidth: sees.scrollWidth, scrollLeft: sees.scrollLeft, viewportWidth: sees.viewportWidth),
                "the scroll view is at \(sees.scrollLeft) of \(sees.scrollWidth) pt")
        #expect(ScreenPageGeometry.shows(progression: kept, scrollWidth: sees.scrollWidth, scrollLeft: sees.scrollLeft, viewportWidth: sees.viewportWidth),
                "the place kept is \(kept), off the page he is on")
    }

    /// The page goes silent under his jump and is built again where the jump goes; before it is ready he jumps to another
    /// place in that chapter. The page built for the jump he gave up never comes in front (anyhoo#1502).
    @Test(.timeLimit(.minutes(5)), .noPageCount) func aSilentPageBuiltForAJumpNeverTakesHimThereOnceHeHasGoneElsewhere() async throws {
        let rig = try await LastResortHostTests.rig("silent-jump")
        defer { BookOpener.releaseStylesheets(); rig.host.rebuildHeldForTest = false; rig.model.close(); rig.window.isHidden = true }
        let host = rig.host, file = "909196632077550380_1342-h-9.htm.html"
        _ = await rig.model.captureAnchor()
        try #require(rig.model.keeper.anchor?.href.hasSuffix(file) == false, "setup: he starts in another chapter")
        BookOpener.holdStylesheets()
        host.rebuildHeldForTest = true
        // Its held chapter stands still past 3 s, and the fresh page for that would hold the slot.
        host.stalledLoadsStayForTest = true
        Task { await rig.model.go(to: rig.entry) }
        var guardEnds = ContinuousClock.now + .seconds(60)
        while rig.model.jumpsPastTheVeil == 0 || host.jumpUnderWay, ContinuousClock.now < guardEnds { try await Task.sleep(for: .milliseconds(50)) }
        try #require(rig.model.hisJumpStands && rig.model.hisJumpsBack == 0, "setup: his jump is still on its way")
        host.pageGoesSilentForTest()
        let at = try #require(host.rebuildingAt, "setup: the silent page wasn't being built again")
        #expect(at.href.string.contains(file), "built again at \(at.href), not the chapter he chose")
        // In the same chapter, so the jump isn't sent by a reload, which would take the slot the page is built in.
        let further = (at.locations.progression ?? 0) < 0.5 ? 0.8 : 0.2
        let elsewhere = at.copy(locations: { $0 = .init(progression: further) }, text: { $0 = .init() })
        let steps = rig.model.hisSteps
        Task { await rig.model.go(to: elsewhere, rememberBack: true) }
        guardEnds = ContinuousClock.now + .seconds(20)
        while rig.model.hisSteps == steps, ContinuousClock.now < guardEnds { try await Task.sleep(for: .milliseconds(20)) }
        try #require(rig.model.hisSteps > steps, "setup: he went elsewhere")
        BookOpener.releaseStylesheets()
        host.rebuildHeldForTest = false
        guardEnds = ContinuousClock.now + .seconds(90)
        while host.rebuildOutcomesForTest.isEmpty, ContinuousClock.now < guardEnds { try await Task.sleep(for: .milliseconds(20)) }
        let first = try #require(host.rebuildOutcomesForTest.first, "the page built for his first jump never ended")
        #expect(first == .unwanted, "the page built for the jump he gave up ended \(first)")
        while host.rebuildingAt != nil || host.jumpUnderWay, ContinuousClock.now < guardEnds { try await Task.sleep(for: .milliseconds(100)) }
        try await Task.sleep(for: .seconds(4))
        let range = await host.pageRange(), shown = try #require(range)
        print("SILENTJUMP outcomes \(host.rebuildOutcomesForTest), built at \(at.locations.progression ?? -1), sent to \(further), on \(shown.href) \(shown.start)..\(shown.end), kept \(rig.model.keptPlace?.locations.progression ?? -1)")
        #expect(shown.contains(ReadingAnchor(href: shown.href, progression: further, text: nil)), "he ended at \(shown.start)..\(shown.end), not \(further), where he went")
    }

    /// The page goes silent and is built again where he is; before it is ready he jumps to another chapter. It never takes
    /// him back, and the page, silent still, is built again where he went (anyhoo#1502).
    @Test(.timeLimit(.minutes(5)), .noPageCount) func aSilentPageBuiltWhereHeWasNeverTakesHimBackFromAJump() async throws {
        let rig = try await LastResortHostTests.rig("silent-then-jump")
        defer { rig.host.rebuildHeldForTest = false; rig.model.close(); rig.window.isHidden = true }
        let host = rig.host, old = host.navigator, file = "909196632077550380_1342-h-9.htm.html"
        _ = await rig.model.captureAnchor()
        host.rebuildHeldForTest = true
        // A chapter that stands still past 3 s would have its fresh page hold the slot.
        host.stalledLoadsStayForTest = true
        host.pageGoesSilentForTest()
        let at = try #require(host.rebuildingAt, "setup: the silent page wasn't being built again")
        try #require(!at.href.string.hasSuffix(file), "setup: he starts in another chapter")
        await rig.model.go(to: rig.entry)
        let guardEnds = ContinuousClock.now + .seconds(120)
        while host.jumpUnderWay || rig.model.keptPlace?.href.string.hasSuffix(file) != true, ContinuousClock.now < guardEnds {
            try await Task.sleep(for: .milliseconds(100))
        }
        host.rebuildHeldForTest = false
        while host.rebuildOutcomesForTest.count < 2, ContinuousClock.now < guardEnds { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .seconds(4))
        print("SILENTTHENJUMP outcomes \(host.rebuildOutcomesForTest), on \(host.screenNow()?.path ?? "nothing"), kept \(rig.model.keptPlace?.href.string ?? "nothing")")
        #expect(host.rebuildOutcomesForTest == [.unwanted, .swapped], "the rebuilds ended \(host.rebuildOutcomesForTest)")
        #expect(host.navigator !== old, "the silent page is still in front")
        #expect(host.screenNow()?.path.hasSuffix(file) == true, "he was taken back to \(host.screenNow()?.path ?? "nothing")")
        #expect(rig.model.keptPlace?.href.string.hasSuffix(file) == true, "the place kept is in \(rig.model.keptPlace?.href.string ?? "nothing")")
    }

    /// In slide a turn waits for the chapter in front to load. One whose load fails never will, and Readium leaves its
    /// spinner up: his next turn leaves it (anyhoo#1663). He turns to it: after a jump Readium itself takes no turn until
    /// the chapter has loaded.
    @Test(.timeLimit(.minutes(5)), .noPageCount) func inSlideATurnWaitsForAChapterUntilItsLoadFails() async throws {
        let rig = try await LastResortHostTests.rig("slide-failed-load")
        defer { BookOpener.releaseStylesheets(); rig.model.close(); rig.window.isHidden = true }
        let host = rig.host, page = host.navigator
        rig.model.setPreferences { $0.pageTurn = .slide }
        host.stalledLoadsStayForTest = true
        func inFront() -> WKWebView? { ReaderHostController.webViewOnScreen(in: page.view) }
        func loading() -> Bool { host.showsLoadingSign && page.spreadLoads.contains { $0.webView === inFront() && !$0.isLoaded } }
        let cover = inFront()
        func frontID() -> Int? { page.spreadLoads.first { $0.webView === inFront() }?.id }
        let coverID = frontID()
        BookOpener.holdStylesheets()
        var guardEnds = ContinuousClock.now + .seconds(60)
        while inFront() === cover || !loading() || page.isNavigating || host.isTurningForTest, ContinuousClock.now < guardEnds {
            if inFront() === cover, !host.isTurningForTest { _ = host.turn(forward: true) }
            try await Task.sleep(for: .milliseconds(50))
        }
        let web = try #require(inFront(), "setup: a chapter is in front")
        let id = try #require(frontID(), "setup: the chapter in front has a load")
        try #require(web !== cover && loading() && !page.isNavigating, "setup: the chapter after the cover is in front, still loading")

        _ = host.turn(forward: true)
        try await Task.sleep(for: .seconds(3))
        #expect(inFront() === web, "a turn went past the chapter while it loaded, to \(inFront()?.url?.lastPathComponent ?? "nothing")")

        web.stopLoading()
        // WebKit has said the load failed 3 to 5 s after it was stopped, on CI.
        guardEnds = ContinuousClock.now + .seconds(30)
        while !host.failedSpreads.contains(id), ContinuousClock.now < guardEnds { try await Task.sleep(for: .milliseconds(50)) }
        try #require(host.failedSpreads.contains(id) && frontID() == id, "setup: the chapter's load never failed with it in front")
        // Its laid-out page is wider than the screen, so Readium's own turn waited on it for good, and every turn after
        // that was dropped as one under way (ourostack/swift-toolkit#62).
        _ = host.turn(forward: true)
        guardEnds = ContinuousClock.now + .seconds(20)
        while frontID() == id || host.isTurningForTest, ContinuousClock.now < guardEnds { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!host.isTurningForTest, "the turn off the chapter whose load failed never ended")
        let next = frontID()
        #expect(next != nil && next != id && next != coverID, "one turn on from the chapter whose load failed didn't bring another")
    }

    /// The page goes silent in a layout change; his jump lands on it, and he turns a page. The words there can't be taken
    /// until the layout is done, so his anchor is still the place he jumped from: the page built again isn't there.
    @Test(.timeLimit(.minutes(5)), .noPageCount) func aSilentPageIsBuiltAgainWhereHeTurnedToAfterAJump() async throws {
        let rig = try await LastResortHostTests.rig("silent-jump-turn")
        defer { rig.host.rebuildHeldForTest = false; rig.model.close(); rig.window.isHidden = true }
        let host = rig.host, model = rig.model, old = host.navigator, file = "909196632077550380_1342-h-9.htm.html"
        _ = await model.captureAnchor()
        try #require(model.keeper.anchor?.href.hasSuffix(file) == false, "setup: he starts in another chapter")
        host.rebuildHeldForTest = true
        // A chapter that stands still past 3 s would have its fresh page hold the slot.
        host.stalledLoadsStayForTest = true
        model.keeper.reflowWillBegin(.rotation, move: model.hisMoves)
        host.pageGoesSilentForTest()
        try #require(host.rebuildingAt != nil, "setup: the silent page wasn't being built again")
        Task { await model.go(to: rig.entry) }
        let guardEnds = ContinuousClock.now + .seconds(150)
        while host.jumpUnderWay || model.hisJumpsBack == 0 || old.currentLocation?.href.string.hasSuffix(file) != true, ContinuousClock.now < guardEnds {
            try await Task.sleep(for: .milliseconds(100))
        }
        func at() -> Double { old.currentLocation?.locations.progression ?? -1 }
        let landed = at(), steps = model.hisSteps
        while model.hisSteps == steps, ContinuousClock.now < guardEnds {
            if !host.isTurningForTest { _ = host.turn(forward: true) }
            try await Task.sleep(for: .milliseconds(500))
        }
        while host.isTurningForTest, ContinuousClock.now < guardEnds { try await Task.sleep(for: .milliseconds(100)) }
        let turned = at()
        try #require(turned > landed && model.keeper.reflowing != nil, "setup: he turned from \(landed) to \(turned) in the layout change")
        try #require(model.keeper.anchor?.href.hasSuffix(file) == false, "setup: his anchor is still the place he jumped from")
        host.rebuildHeldForTest = false
        while host.rebuildOutcomesForTest.last != .swapped, ContinuousClock.now < guardEnds { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .seconds(4))
        let range = await host.pageRange(), shown = try #require(range)
        print("SILENTTURN outcomes \(host.rebuildOutcomesForTest), landed \(landed), turned to \(turned), on \(shown.href) \(shown.start)..\(shown.end)")
        #expect(host.navigator !== old, "the silent page is still in front")
        #expect(shown.href.hasSuffix(file), "he was taken back to \(shown.href)")
        #expect(shown.contains(ReadingAnchor(href: shown.href, progression: turned, text: nil)), "he ended at \(shown.start)..\(shown.end), not \(turned), where he turned to")
    }

    /// He jumps by Contents while the page is built again at the place he left: it doesn't take him back there.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aPageBuiltAgainNeverTakesHimBackFromWhereHeWent() async throws {
        let rig = try await LastResortHostTests.rig("process-ended-moved")
        let old = rig.host.navigator
        let left = try #require(rig.model.keeper.anchor.flatMap { rig.model.locator(for: $0) } ?? old.currentLocation, "he has a place")
        let web = try #require(Self.webView(in: old.view), "the page has a web view")
        let delegate = try #require(web.navigationDelegate, "the page's web view has a navigation delegate")
        // Held until his jump has landed, so the page built at the place he left is ready only after it.
        rig.host.rebuildHeldForTest = true
        defer { rig.host.rebuildHeldForTest = false }
        delegate.webViewWebContentProcessDidTerminate?(web)
        try #require(rig.host.rebuildingAt != nil, "the page wasn't being built again")
        await rig.model.go(to: rig.entry)
        let guardEnds = ContinuousClock.now + .seconds(90)
        while rig.host.jumpUnderWay || rig.model.keeper.anchor?.href == left.href.string, ContinuousClock.now < guardEnds {
            try await Task.sleep(for: .milliseconds(100))
        }
        rig.host.rebuildHeldForTest = false
        while rig.host.rebuildOutcomesForTest.isEmpty, ContinuousClock.now < guardEnds { try await Task.sleep(for: .milliseconds(20)) }
        let first = try #require(rig.host.rebuildOutcomesForTest.first, "the page built at the place he left never ended")
        // Refused for his move; or, on a machine slow enough for the chapter beside the page to stand still, its stall's fresh
        // page took the slot first (run 52084053182). Either way it never came in front, and the checks below say he stayed.
        #expect(first == .unwanted || first == .notInSlot, "the page built at the place he left ended \(first), not refused for his move")

        while rig.host.rebuildingAt != nil || rig.host.jumpUnderWay || rig.model.keeper.anchor?.href == left.href.string,
              ContinuousClock.now < guardEnds { try await Task.sleep(for: .milliseconds(100)) }
        let shown = try #require(rig.host.navigator.currentLocation, "the page in front has a place")
        #expect(shown.href != left.href, "he was taken back to \(left.href) from the chapter he went to")
        let his = try #require(rig.model.keeper.anchor, "he has a place")
        #expect(his.href != left.href.string, "his place is the one he left")
        rig.window.isHidden = true
    }
}
