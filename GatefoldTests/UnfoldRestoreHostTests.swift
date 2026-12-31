import GatefoldCore
import ReadiumShared
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// An unfold's restore ends with his words on the screen, the scroll view's, not only on the page as its script reads
/// it. On Real unfold (main runs 47602411844, 47661572439 and 47667449232) the late look brought the scroll view to his
/// words' spread, and the page, which had not heard of the move, put its own old scroll back: the scroll view followed it
/// to the spread before his, and the restore called the page placed there, his words off the screen.
@MainActor @Suite(.serialized, .oneHostAtATime) struct UnfoldRestoreHostTests {
    private static func waitFor(_ seconds: Int, _ done: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            if await done() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return await done()
    }

    /// His place half way into Chapter XXXVII on one page, and the words his place is anchored to.
    private static func halfWayIn(_ rig: LastResortHostTests.Rig) async throws -> String {
        let model = rig.model, host = rig.host
        // His place: a few pages into Chapter XXXVII, so the restore can leave the scroll view a spread before his.
        await model.go(to: rig.entry)
        let file = "909196632077550380_1342-h-9.htm.html"
        let inChapter = await Self.waitFor(30) { host.screenNow()?.path.hasSuffix(file) == true && !host.isLoadingChapter }
        try #require(inChapter, "Chapter XXXVII's file is on screen")
        let chapter = try #require(host.navigator.currentLocation)
        await model.go(to: chapter.copy(locations: { $0.progression = 0.5 }, text: { $0 = Locator.Text() }), rememberBack: false)
        let along = await Self.waitFor(30) { (host.screenNow()?.scrollLeft ?? 0) > 2 * 466 }
        try #require(along, "the page went half way into the chapter; screen \(String(describing: host.screenNow()))")
        try await Task.sleep(for: .seconds(1))
        let captured = await model.captureAnchor()
        let anchor = try #require(captured, "his place has an anchor")
        return try #require(anchor.text?.trimmingCharacters(in: .whitespacesAndNewlines), "his anchor has words")
    }

    /// The page's answer from before the late look's move.
    private static func spreadBefore(_ read: VisibleRange) -> VisibleRange {
        let start = max(0, read.start - (read.end - read.start))
        return VisibleRange(href: read.href, start: start, end: read.start, text: "The spread before his.")
    }

    /// A native scroll takes the screen to the spread before; false when there is none.
    private static func scrollBackASpread(_ host: ReaderHostController) -> Bool {
        guard let scroll = ReaderHostController.webViewOnScreen(in: host.navigator.view)?.scrollView,
              scroll.contentOffset.x >= scroll.bounds.width else { return false }
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x - scroll.bounds.width, y: scroll.contentOffset.y), animated: false)
        return true
    }

    /// Whether the scroll view shows the spread `words` are on, as the page is laid out now.
    private static func screenHolds(_ words: String, _ host: ReaderHostController) async throws -> Bool {
        let shows = await screenShows(words, host)
        return try #require(shows, "his words are in the page on screen, and the scroll view has its length")
    }

    /// As `screenHolds`; nil while the page or its scroll view can't say.
    private static func screenShows(_ words: String, _ host: ReaderHostController) async -> Bool? {
        guard let at = await host.progression(of: words),
              let screen = await host.screenWhenSized(within: .seconds(5)) else { return nil }
        print("UNFOLD: his words at \(at) of \(screen.scrollWidth) pt, the scroll view at \(screen.scrollLeft), \(screen.viewportWidth) wide")
        return ScreenPageGeometry.holds(progression: at, scrollWidth: screen.scrollWidth, scrollLeft: screen.scrollLeft,
                                        viewportWidth: screen.viewportWidth)
    }

    /// Unfolded to a spread: the scroll view is a spread before his as the late look looks at the screen, and once the
    /// late look has brought it to his words' spread, the page takes the move back.
    private static func unfold(_ rig: LastResortHostTests.Rig, to spread: CGSize, pageTakesBack: Bool = true) {
        rig.host.screenLagsPlaceForTest = true
        rig.host.pageTakesBackTheMoveForTest = pageTakesBack
        rig.model.updateLayout(ReaderLayoutResolver.resolve(LayoutInput(containerSize: spread)), reason: .posture)
        rig.window.frame = CGRect(origin: .zero, size: spread)
        rig.window.rootViewController?.view.frame = rig.window.bounds
        rig.host.view.frame = rig.window.bounds
        rig.window.layoutIfNeeded()
    }

    @Test(.timeLimit(.minutes(4)), .noPageCount) func whenThePageTakesBackTheLateLooksMoveHisWordsAreStillOnScreenOnceTheUnfoldIsPlaced() async throws {
        let rig = try await LastResortHostTests.rig("unfold-stale-scroll")
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = try await Self.halfWayIn(rig)

        let placed = host.restoresPlacedForTest, moves = host.lateLookMovesForTest
        let spread = CGSize(width: 951, height: 607)
        Self.unfold(rig, to: spread)

        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the unfold's restore placed the page within 90 s")
        try #require(host.lateLookMovesForTest > moves, "setup: the late look found the scroll view off his spread and moved it")
        #expect(!host.pageTakesBackTheMoveForTest, "the page took back the late look's move")
        // The screen as he sees it: the scroll view's spread, judged by where his words are in the page now.
        let progression = await host.progression(of: words)
        let at = try #require(progression, "his words are in the page on screen")
        let screen = try #require(host.screenNow())
        print("UNFOLD: his words at \(at) of \(screen.scrollWidth) pt, the scroll view at \(screen.scrollLeft), \(screen.viewportWidth) wide")
        #expect(abs(screen.viewportWidth - Double(spread.width)) < 1, "the page is a spread, \(screen.viewportWidth) wide")
        #expect(ScreenPageGeometry.holds(progression: at, scrollWidth: screen.scrollWidth, scrollLeft: screen.scrollLeft,
                                         viewportWidth: screen.viewportWidth),
                "his words at \(Int(at * screen.scrollWidth)) pt, the scroll view at \(Int(screen.scrollLeft)) pt")
    }

    /// The late look's last read can be the page's answer from before its move: the scroll view was on his words' spread,
    /// the page answered the spread before, and the restore called his words lost (#1682, App run 52635158329).
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aPageThatHearsTheLateLooksMoveLateDoesNotLoseHisWords() async throws {
        let rig = try await LastResortHostTests.rig("unfold-late-read")
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        _ = try await Self.halfWayIn(rig)

        var stale = 0
        host.lateLookReadForTest = { read, reads in
            guard reads <= 2, let read else { return read }
            stale += 1
            return Self.spreadBefore(read)
        }
        defer { host.lateLookReadForTest = nil }
        let placed = host.restoresPlacedForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false)

        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the unfold's restore placed the page within 90 s")
        try #require(stale > 0, "setup: the late look's last read was of the spread before his")
        #expect(model.anchorCheck.hasPrefix("anchor-visible"), "his words are on the screen: \(model.anchorCheck)")
    }

    /// The scroll view can leave his words while the page is read: the read has them, the screen doesn't.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aScrollThatLandsDuringTheLateLooksReadIsBroughtBack() async throws {
        let rig = try await LastResortHostTests.rig("unfold-late-scroll")
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = try await Self.halfWayIn(rig)

        var left = false
        host.lateLookReadForTest = { read, _ in
            if !left { left = Self.scrollBackASpread(host) }
            return read
        }
        defer { host.lateLookReadForTest = nil }
        let placed = host.restoresPlacedForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false)

        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the unfold's restore placed the page within 90 s")
        try #require(left, "setup: the scroll view left his words' spread during the late look's read")
        let holds = try await Self.screenHolds(words, host)
        #expect(holds, "his words are on the scroll view's spread")
        #expect(model.anchorCheck.hasPrefix("anchor-visible"), "his words are on the screen: \(model.anchorCheck)")
    }

    /// A screen that leaves his words at every read is let stand after the late look's moves, and never called his place
    /// because the page's script still reads them.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aScreenThatNeverKeepsHisWordsIsNotCalledHisPlace() async throws {
        let rig = try await LastResortHostTests.rig("unfold-never-stays")
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = try await Self.halfWayIn(rig)

        var his: VisibleRange?, left = 0
        host.lateLookReadForTest = { read, _ in
            if his == nil { his = read }
            if Self.scrollBackASpread(host) { left += 1 }
            return his
        }
        defer { host.lateLookReadForTest = nil }
        let placed = host.restoresPlacedForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false)

        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the unfold's restore placed the page within 90 s")
        try #require(left >= 3, "setup: the scroll view left his words' spread after each move, \(left) times")
        let verdict = model.anchorCheck
        let holds = try await Self.screenHolds(words, host)
        #expect(holds || !verdict.hasPrefix("anchor-visible"), "the check says \(verdict) of a screen without his words")
    }

    /// The chapter is laid out again while the page is read: longer after his words, which stay on the screen at another
    /// progression, or longer before them, which takes them off it.
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: ["beforeend", "afterbegin"])
    func aChapterLaidOutAgainDuringTheLateLooksReadKeepsHisWords(_ longer: String) async throws {
        let rig = try await LastResortHostTests.rig("unfold-relaid-\(longer)")
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = try await Self.halfWayIn(rig)

        var before: Double?, after: Double?
        host.lateLookReadForTest = { read, _ in
            guard before == nil else { return read }
            before = await host.progression(of: words)
            _ = await host.navigator.evaluateJavaScript("""
            document.body.insertAdjacentHTML('\(longer)', '<p>More of the chapter, laid out late.</p>'.repeat(300)); true
            """)
            after = await host.progression(of: words)
            return read
        }
        defer { host.lateLookReadForTest = nil }
        let placed = host.restoresPlacedForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false)

        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the unfold's restore placed the page within 90 s")
        let was = try #require(before), now = try #require(after)
        try #require(abs(was - now) > 0.05, "setup: his words went from \(was) to \(now) of the chapter")
        let holds = try await Self.screenHolds(words, host)
        #expect(holds, "his words are on the scroll view's spread")
        #expect(model.anchorCheck.hasPrefix("anchor-visible"), "his words are on the screen: \(model.anchorCheck)")
    }

    /// His drag takes the page as the late look reads it from before its move: nothing moves against him, and let go
    /// without a turn, his words are where they were and not called lost.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aDragBegunDuringTheLateLooksReadDoesNotLoseHisWords() async throws {
        let rig = try await LastResortHostTests.rig("unfold-drag-read")
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        try #require(model.pageTurn == .curl || model.pageTurn == .fade, "his drag lifts a leaf: \(model.pageTurn)")
        let words = try await Self.halfWayIn(rig)

        var dragging = false, movesAtDrag = 0
        host.lateLookReadForTest = { read, _ in
            if !dragging {
                movesAtDrag = host.lateLookMovesForTest
                host.beginDragForTest(forward: true)
                dragging = await Self.waitFor(10) { host.isTurningForTest }
            }
            return read.map(Self.spreadBefore)
        }
        defer { host.lateLookReadForTest = nil }
        let ended = host.lateLooksEndedForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false)

        let looked = await Self.waitFor(90) { host.lateLooksEndedForTest > ended }
        try #require(looked, "the unfold's late look ended within 90 s")
        try #require(dragging, "his drag lifted a leaf")
        #expect(host.lateLookMovesForTest == movesAtDrag, "the late look moved the scroll view under his drag")
        host.liftDragForTest()
        let settled = await Self.waitFor(30) { !host.isTurningForTest && model.keeper.reflowing == nil }
        try #require(settled, "his drag let go and the reflow ended")
        // The page is laid back after the turn is over, up to 650 ms later on CI's iPad (`remeasureLaidBack`).
        let holds = await Self.waitFor(10) { await Self.screenShows(words, host) == true }
        #expect(holds, "his words are back on the scroll view's spread")
        #expect(!model.anchorCheck.hasPrefix("anchor-lost"), "his words are on the screen: \(model.anchorCheck)")
    }

    /// His drag comes down in the late look's last read, on a screen that left his words after every move: they are off
    /// the screen, and his hand on the page doesn't make them visible.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aDragOnAScreenWithoutHisWordsIsNotCalledHisPlace() async throws {
        let rig = try await LastResortHostTests.rig("unfold-drag-off")
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        try #require(model.pageTurn == .curl || model.pageTurn == .fade, "his drag lifts a leaf: \(model.pageTurn)")
        _ = try await Self.halfWayIn(rig)

        var left = 0, dragging = false, movesAtDrag = 0
        host.afterLateLookMoveForTest = { _ in if Self.scrollBackASpread(host) { left += 1 } }
        host.lateLookReadForTest = { read, _ in
            if !dragging {
                movesAtDrag = host.lateLookMovesForTest
                host.beginDragForTest(forward: true)
                dragging = await Self.waitFor(10) { host.isTurningForTest }
            }
            return read
        }
        defer { host.afterLateLookMoveForTest = nil; host.lateLookReadForTest = nil }
        let ended = host.lateLooksEndedForTest, before = host.lateLookMovesForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false)

        let looked = await Self.waitFor(90) { host.lateLooksEndedForTest > ended }
        try #require(looked, "the unfold's late look ended within 90 s")
        try #require(dragging, "his drag lifted a leaf")
        try #require(left >= 3 && movesAtDrag - before == 3, "setup: the screen left his words \(left) times, his drag begun after \(movesAtDrag - before) moves")
        #expect(host.lateLookMovesForTest == movesAtDrag, "the late look moved the scroll view under his drag")
        // Judged under his drag, or once he lets go if the restore waits for that.
        var judged = await Self.waitFor(15) { model.anchorCheck.hasPrefix("anchor-") }
        let underHisDrag = model.anchorCheck
        host.liftDragForTest()
        if !judged { judged = await Self.waitFor(30) { model.anchorCheck.hasPrefix("anchor-") } }
        let verdict = underHisDrag.hasPrefix("anchor-") ? underHisDrag : model.anchorCheck
        try #require(judged, "the reflow was judged: \(verdict)")
        #expect(!verdict.hasPrefix("anchor-visible"), "the check says \(verdict) of a screen without his words")
    }

    /// The late look never fights him: once his drag has the page, it moves the scroll view no more, though the page
    /// took its move back, and leaves his place to his drag.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aDragBegunBetweenTheLateLooksMovesStopsItsMoves() async throws {
        let rig = try await LastResortHostTests.rig("unfold-drag")
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        try #require(model.pageTurn == .curl || model.pageTurn == .fade, "his drag lifts a leaf: \(model.pageTurn)")
        _ = try await Self.halfWayIn(rig)

        // After the late look's first move, which the page takes back, his finger goes down and drags the page.
        var dragging = false
        host.afterLateLookMoveForTest = { moves in
            guard moves == 1 else { return }
            host.beginDragForTest(forward: true)
            dragging = await Self.waitFor(10) { host.isTurningForTest }
        }
        defer { host.afterLateLookMoveForTest = nil }
        let ended = host.lateLooksEndedForTest, before = host.lateLookMovesForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607))

        let looked = await Self.waitFor(90) { host.lateLooksEndedForTest > ended }
        try #require(looked, "the unfold's late look ended within 90 s")
        try #require(host.lateLookMovesForTest > before, "setup: the late look found the scroll view off his spread and moved it")
        try #require(dragging, "his drag lifted a leaf")
        #expect(!host.pageTakesBackTheMoveForTest, "the page took back the late look's move")
        #expect(host.lateLookMovesForTest - before == 1, "the late look moved the scroll view \(host.lateLookMovesForTest - before) times, his drag begun after the first")

        // He lets go without turning; the reflow ends.
        host.liftDragForTest()
        let settled = await Self.waitFor(30) { !host.isTurningForTest && model.keeper.reflowing == nil }
        #expect(settled, "his drag let go and the reflow ended")
    }

    /// Folded to one page: nothing of the unfold's own faults, which would move the screen for these tests.
    private static func fold(_ rig: LastResortHostTests.Rig, to page: CGSize) {
        unfold(rig, to: page, pageTakesBack: false)
        rig.host.screenLagsPlaceForTest = false
    }
    private static let onePage = CGSize(width: 466, height: 678), spread = CGSize(width: 951, height: 607)

    /// Open on a spread with his words on it, ready to fold.
    private static func openOnASpread(_ rig: LastResortHostTests.Rig) async throws {
        let placed = rig.host.restoresPlacedForTest
        fold(rig, to: spread)
        let open = await waitFor(90) { rig.host.restoresPlacedForTest > placed && rig.model.keeper.reflowing == nil }
        try #require(open, "setup: the unfold's restore placed the page within 90 s")
        try await Task.sleep(for: .seconds(1))
    }

    /// anyhoo#1708: the scroll view is a page before his as a fold's restore ends, his words still read by the page.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aFoldThatLeavesTheScreenAPageOffBringsHisWordsBack() async throws {
        let rig = try await LastResortHostTests.rig("fold-page-off")
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = try await Self.halfWayIn(rig)
        try await Self.openOnASpread(rig)

        var off = false
        host.beforeOnePageLookForTest = { if !off { off = Self.scrollBackASpread(host) } }
        defer { host.beforeOnePageLookForTest = nil }
        let placed = host.restoresPlacedForTest
        Self.fold(rig, to: Self.onePage)
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the fold's restore placed the page within 90 s")
        try #require(off, "setup: the scroll view was left a page before his")
        let holds = try await Self.screenHolds(words, host)
        #expect(holds, "his words are on the screen once the fold is placed")
        #expect(model.anchorCheck.hasPrefix("anchor-visible"), "the check says \(model.anchorCheck)")
    }

    /// His words can be in the chapter twice. A page that shows his isn't moved to the others.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aFoldOntoWordsTheChapterHoldsTwiceStaysOnHis() async throws {
        let rig = try await LastResortHostTests.rig("fold-words-twice")
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = try await Self.halfWayIn(rig)
        try await Self.openOnASpread(rig)

        var placedAt: CGFloat?, twice = 0
        host.beforeOnePageLookForTest = {
            guard placedAt == nil, let scroll = ReaderHostController.webViewOnScreen(in: host.navigator.view)?.scrollView,
                  let json = try? String(decoding: JSONEncoder().encode([words]), as: UTF8.self) else { return }
            // At the chapter's start and out of the flow, so nothing else in it moves.
            _ = await host.navigator.evaluateJavaScript("""
            (() => { const p = document.createElement('p'); p.textContent = \(json)[0];
              p.style.cssText = 'position: absolute; top: 0; left: 0; width: 200px;'; document.body.prepend(p); return true; })()
            """)
            twice = await host.progressions(of: words)?.count ?? 0
            placedAt = scroll.contentOffset.x
        }
        defer { host.beforeOnePageLookForTest = nil }
        let placed = host.restoresPlacedForTest
        Self.fold(rig, to: Self.onePage)
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the fold's restore placed the page within 90 s")
        try #require(twice == 2, "setup: his words are in the chapter twice, found \(twice)")
        let was = try #require(placedAt)
        let now = try #require(ReaderHostController.webViewOnScreen(in: host.navigator.view)?.scrollView.contentOffset.x)
        #expect(abs(now - was) < 1, "the page stayed at \(was): \(now)")
        #expect(model.anchorCheck.hasPrefix("anchor-visible"), "the check says \(model.anchorCheck)")
    }

    /// The same in Scroll, where a page off is a screen up the chapter.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aFoldInScrollThatLeavesTheScreenAPageUpBringsHisWordsBack() async throws {
        let rig = try await LastResortHostTests.rig("fold-scroll-off", inScroll: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        await model.go(to: rig.entry)
        let there = await Self.waitFor(30) { host.screenNow()?.path.hasSuffix("909196632077550380_1342-h-9.htm.html") == true && !host.isLoadingChapter }
        try #require(there, "Chapter XXXVII's file is on screen")
        let chapter = try #require(host.navigator.currentLocation)
        await model.go(to: chapter.copy(locations: { $0.progression = 0.5 }, text: { $0 = Locator.Text() }), rememberBack: false)
        try await Task.sleep(for: .seconds(2))
        let captured = await model.captureAnchor()
        let anchor = try #require(captured, "his place has an anchor")
        try await Self.openOnASpread(rig)

        var off: CGFloat?
        host.beforeOnePageLookForTest = {
            guard off == nil, let scroll = ReaderHostController.webViewOnScreen(in: host.navigator.view)?.scrollView,
                  scroll.contentOffset.y > 2 * scroll.bounds.height else { return }
            let y = scroll.contentOffset.y - 1.5 * scroll.bounds.height
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: false)
            off = y
        }
        defer { host.beforeOnePageLookForTest = nil }
        let placed = host.restoresPlacedForTest
        Self.fold(rig, to: Self.onePage)
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the fold's restore placed the page within 90 s")
        let offAt = try #require(off, "setup: the scroll view was left a screen up the chapter")
        let y = try #require(ReaderHostController.webViewOnScreen(in: host.navigator.view)?.scrollView.contentOffset.y)
        #expect(y > offAt + 100, "the screen came down from \(offAt) to his words, at \(y)")
        // The page's script hears the scroll view late: read once it has had time to.
        try await Task.sleep(for: .seconds(1))
        let shown = await host.liveVisibleRange()
        #expect(shown?.verdict(for: anchor) == .visible, "his words are on the screen once the fold is placed")
        #expect(model.anchorCheck.hasPrefix("anchor-visible"), "the check says \(model.anchorCheck)")
    }

    /// Held with a leaf up as the fold's restore ends, the page isn't moved nor called his; let go, his words come back.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aPageOffUnderHisFingerIsPutRightOnceHeLetsGo() async throws {
        let rig = try await LastResortHostTests.rig("fold-page-held")
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        try #require(model.pageTurn == .curl || model.pageTurn == .fade, "his drag lifts a leaf: \(model.pageTurn)")
        let words = try await Self.halfWayIn(rig)
        try await Self.openOnASpread(rig)

        var off = false, dragging = false
        host.beforeOnePageLookForTest = {
            guard !off else { return }
            off = Self.scrollBackASpread(host)
            host.beginDragForTest(forward: true)
            dragging = await Self.waitFor(10) { host.isTurningForTest }
        }
        defer { host.beforeOnePageLookForTest = nil }
        let placed = host.restoresPlacedForTest, moves = host.lateLookMovesForTest
        Self.fold(rig, to: Self.onePage)
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the fold's restore ended within 90 s")
        try #require(off && dragging, "setup: a page off \(off), his leaf up \(dragging)")
        #expect(!model.anchorCheck.hasPrefix("anchor-visible"), "under his finger the check says \(model.anchorCheck)")
        try await Task.sleep(for: .seconds(1))
        #expect(host.lateLookMovesForTest == moves, "the page was moved under his finger")

        host.liftDragForTest()
        let back = await Self.waitFor(20) { model.anchorCheck.hasPrefix("anchor-visible") }
        #expect(back, "once he let go the check says \(model.anchorCheck)")
        let holds = try await Self.screenHolds(words, host)
        #expect(holds, "his words are on the screen once he let go")
    }

    /// A finger that only rests on the page lifts no leaf, so no drag or turn ends to look again.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aPageOffUnderAFingerAtRestIsPutRightOnceItLifts() async throws {
        let rig = try await LastResortHostTests.rig("fold-page-rest")
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = try await Self.halfWayIn(rig)
        try await Self.openOnASpread(rig)

        var off = false
        host.beforeOnePageLookForTest = {
            guard !off else { return }
            off = Self.scrollBackASpread(host)
            host.fingerRestsForTest = true
        }
        defer { host.beforeOnePageLookForTest = nil }
        let placed = host.restoresPlacedForTest, moves = host.lateLookMovesForTest
        Self.fold(rig, to: Self.onePage)
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the fold's restore ended within 90 s")
        try #require(off, "setup: the scroll view was left a page before his")
        #expect(!model.anchorCheck.hasPrefix("anchor-visible"), "under his finger the check says \(model.anchorCheck)")
        try await Task.sleep(for: .seconds(1))
        #expect(host.lateLookMovesForTest == moves, "the page was moved under his finger")
        let stillOff = try await Self.screenHolds(words, host)
        #expect(!stillOff, "the page moved under his finger")

        host.fingerRestsForTest = false
        let back = await Self.waitFor(20) { model.anchorCheck.hasPrefix("anchor-visible") }
        #expect(back, "once it lifted the check says \(model.anchorCheck)")
        let holds = try await Self.screenHolds(words, host)
        #expect(holds, "his words are on the screen once it lifted")
    }

    /// Pictures, each a page of its own, at the chapter's end: enough that a spread of them holds nothing else.
    private static func addPictures(_ host: ReaderHostController) async {
        _ = await host.navigator.evaluateJavaScript("""
        document.body.insertAdjacentHTML('beforeend', '<div style="break-before: column; break-after: column; height: 90vh;"><svg xmlns="http://www.w3.org/2000/svg" style="display: block; width: 100%; height: 100%;"><rect width="100%" height="100%" fill="gray"></rect></svg></div>'.repeat(6)); true
        """)
    }

    /// The third picture's place across the chapter, in points from its start.
    private static func thirdPicture(_ host: ReaderHostController) async -> Double? {
        guard case let .success(x) = await host.navigator.evaluateJavaScript("(() => { const all = document.querySelectorAll('body > div > svg'); return all[all.length - 4].getBoundingClientRect().left + window.scrollX; })()") else { return nil }
        return (x as? NSNumber)?.doubleValue
    }

    private static func showsOnlyAPicture(_ host: ReaderHostController) async -> Bool {
        guard let read = await host.liveVisibleRange(), read.text == nil else { return false }
        return await host.pictureMeasure() == true
    }

    private static func turning(_ style: PageTurnStyle, _ rig: LastResortHostTests.Rig) async throws {
        guard rig.model.pageTurn != style else { return }
        rig.model.setPreferences { $0.pageTurn = style }
        let set = await waitFor(30) { rig.model.pageTurn == style && rig.model.keeper.reflowing == nil }
        try #require(set, "setup: the book turns with \(style)")
        try await Task.sleep(for: .seconds(1))
    }

    /// anyhoo#1706: the page slips to a spread of pictures as the unfold's restore ends.
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: [PageTurnStyle.slide, .curl])
    func anUnfoldThatLeavesAPictureOnTheScreenBringsHisWordsBack(_ style: PageTurnStyle) async throws {
        let rig = try await LastResortHostTests.rig("unfold-picture-\(style)")
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        try await Self.turning(style, rig)
        let words = try await Self.halfWayIn(rig)

        var slipped = false
        host.beforeSpreadLookForTest = {
            guard !slipped, let scroll = ReaderHostController.webViewOnScreen(in: host.navigator.view)?.scrollView else { return }
            await Self.addPictures(host)
            guard let at = await Self.thirdPicture(host) else { return }
            let width = scroll.bounds.width, x = (CGFloat(at) / width).rounded(.down) * width
            _ = await Self.waitFor(10) { scroll.contentSize.width >= x + width }
            scroll.setContentOffset(CGPoint(x: x, y: scroll.contentOffset.y), animated: false)
            slipped = await Self.waitFor(10) { await Self.showsOnlyAPicture(host) }
        }
        defer { host.beforeSpreadLookForTest = nil }
        let placed = host.restoresPlacedForTest
        Self.fold(rig, to: Self.spread)
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the unfold's restore placed the page within 90 s")
        try #require(slipped, "setup: the screen was left on a picture and no words")
        let holds = try await Self.screenHolds(words, host)
        #expect(holds, "his words are on the screen once the unfold is placed")
        #expect(model.anchorCheck.hasPrefix("anchor-visible"), "the check says \(model.anchorCheck)")
    }

    /// A page of pictures he went to is his place, and an unfold leaves him on it.
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: [PageTurnStyle.slide, .curl])
    func aPictureHeWentToStaysOnTheScreen(_ style: PageTurnStyle) async throws {
        let rig = try await LastResortHostTests.rig("unfold-his-picture-\(style)")
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        try await Self.turning(style, rig)
        _ = try await Self.halfWayIn(rig)
        await Self.addPictures(host)
        try await Task.sleep(for: .seconds(1))
        let found = await Self.thirdPicture(host)
        let at = try #require(found), long = try #require(host.screenNow()?.scrollWidth)
        let here = try #require(host.navigator.currentLocation)
        await model.go(to: here.copy(locations: { $0.progression = (at + 1) / long }, text: { $0 = Locator.Text() }), rememberBack: false)
        let there = await Self.waitFor(20) { await Self.showsOnlyAPicture(host) }
        try #require(there, "setup: he is on a picture")
        try await Task.sleep(for: .seconds(1))

        let placed = host.restoresPlacedForTest
        Self.fold(rig, to: Self.spread)
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the unfold's restore placed the page within 90 s")
        let still = await Self.waitFor(5) { await Self.showsOnlyAPicture(host) }
        #expect(still, "he is still on a picture")
    }

    /// A page whose words couldn't be read isn't one without words, though a picture is drawn on it: it is left where it is.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aPageThatCouldNotBeReadIsNotTakenForAPicture() async throws {
        let rig = try await LastResortHostTests.rig("unread-picture")
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = try await Self.halfWayIn(rig)
        let anchor = try #require(model.keeper.anchor)
        try #require(anchor.text != nil, "setup: his place has words")
        let off = Self.scrollBackASpread(host) && Self.scrollBackASpread(host)
        try #require(off, "setup: the page was left two before his")
        // Along the whole chapter, so it is on this page wherever the page's script has it.
        let drawn = await host.navigator.evaluateJavaScript("""
        window.gatefold.visibleText = () => null;
        document.body.insertAdjacentHTML('beforeend', '<svg xmlns="http://www.w3.org/2000/svg" style="position: absolute; left: 0; top: 0; max-width: none; width: ' + document.documentElement.scrollWidth + 'px; height: 50vh;"><rect width="100%" height="100%" fill="gray"></rect></svg>'); true
        """)
        let unread = await Self.waitFor(10) { await Self.showsOnlyAPicture(host) }
        if !unread {
            let read = await host.liveVisibleRange(), picture = await host.pictureMeasure()
            Issue.record("setup: a picture is drawn (\(String(describing: picture))) and the words can't be read (\(read?.text?.count ?? -1) characters); the script answered \(drawn)")
            return
        }

        let shown = await host.wordsOnScreen(anchor, stillWanted: { true })
        #expect(shown?.text == nil, "a page that couldn't be read was called one without words")
        let moved = try await Self.screenHolds(words, host)
        #expect(!moved, "a page that couldn't be read was moved")
    }

    /// Unfolded to a spread in his chapter, and where the next one starts.
    private static func unfoldedBeforeTheNextChapter(_ rig: LastResortHostTests.Rig, _ style: PageTurnStyle) async throws -> (words: String, next: Locator) {
        try await turning(style, rig)
        let words = try await halfWayIn(rig)
        try await openOnASpread(rig)
        let holds = try await screenHolds(words, rig.host)
        try #require(holds, "setup: his words are on the screen once unfolded")
        let here = try #require(rig.host.navigator.currentLocation), order = rig.model.readingOrderHrefs
        let at = try #require(order.firstIndex(of: here.href.string))
        try #require(at + 1 < order.count, "setup: there is a chapter after his")
        let next = try #require(AnyURL(string: order[at + 1]))
        return (words, Locator(href: next, mediaType: here.mediaType, locations: .init(progression: 0)))
    }

    private static func isInChapter(_ chapter: Locator, _ host: ReaderHostController) -> Bool {
        host.screenNow().map { ScreenPageGeometry.document($0.path, isChapter: chapter.href.string) } == true
    }

    /// anyhoo#1758: after the unfold is placed the page goes to the next chapter with no move of his.
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: [PageTurnStyle.slide, .curl])
    func anotherChapterLeftOnTheScreenAfterAnUnfoldGivesWayToHisWords(_ style: PageTurnStyle) async throws {
        let rig = try await LastResortHostTests.rig("unfold-other-chapter-\(style)")
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let (words, next) = try await Self.unfoldedBeforeTheNextChapter(rig, style)
        let anchor = try #require(model.keeper.anchor)

        // Watched from before the jump: his words can be back by the time it returns.
        let leaves = Task { await Self.waitFor(20) { Self.isInChapter(next, host) } }
        _ = await host.navigator.go(to: next, options: .init(animated: false))
        let left = await leaves.value
        try #require(left, "setup: the screen shows the next chapter")
        let back = await Self.waitFor(20) {
            guard host.screenNow().map({ ScreenPageGeometry.document($0.path, isChapter: anchor.href) }) == true else { return false }
            return await Self.screenShows(words, host) == true
        }
        #expect(back, "his words came back; the screen shows \(host.screenNow()?.path ?? "nothing")")
        #expect(model.keeper.anchor == anchor, "his place is still his words")
    }

    /// A chapter he swiped to is his page, though its words are still being read as the late look comes.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aChapterHeSwipedToStaysWhileItsWordsAreRead() async throws {
        let rig = try await LastResortHostTests.rig("unfold-swiped-chapter")
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let (_, next) = try await Self.unfoldedBeforeTheNextChapter(rig, .slide)
        let anchor = try #require(model.keeper.anchor)

        var held = true, reading = false
        host.beforeWordsAreReadForTest = {
            reading = true
            while held, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
        }
        defer { held = false; host.beforeWordsAreReadForTest = nil }
        model.noteInteraction()
        model.noteDrag()
        _ = await host.navigator.go(to: next, options: .init(animated: false))
        let there = await Self.waitFor(20) { reading && Self.isInChapter(next, host) }
        try #require(there, "setup: he is in the next chapter, its words not read yet")
        try #require(model.keeper.anchor == anchor, "setup: his place still has the words before")

        let look = await host.keepWordsOnPage(anchor, placing: true, stillWanted: { true })
        #expect(look == nil, "the late look took his page for one the layout left")
        try await Task.sleep(for: .seconds(1))
        #expect(Self.isInChapter(next, host), "he is still in the chapter he swiped to")
    }

    /// Dragged out and back as he let go, the page is where the layout left it, with no page of his to stay on.
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: [PageTurnStyle.scroll, .slide])
    func aDragThatEndsWhereItBeganBringsHisWordsBack(_ style: PageTurnStyle) async throws {
        let rig = try await LastResortHostTests.rig("fold-dragged-back-\(style)", inScroll: style == .scroll)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        if style != .scroll {
            model.setPreferences { $0.pageTurn = style }
            let set = await Self.waitFor(30) { model.pageTurn == style && model.keeper.reflowing == nil }
            try #require(set, "setup: the book turns with \(style)")
        }
        await model.go(to: rig.entry)
        let there = await Self.waitFor(30) { host.screenNow()?.path.hasSuffix("909196632077550380_1342-h-9.htm.html") == true && !host.isLoadingChapter }
        try #require(there, "Chapter XXXVII's file is on screen")
        let chapter = try #require(host.navigator.currentLocation)
        await model.go(to: chapter.copy(locations: { $0.progression = 0.5 }, text: { $0 = Locator.Text() }), rememberBack: false)
        try await Task.sleep(for: .seconds(2))
        let captured = await model.captureAnchor()
        let anchor = try #require(captured, "his place has an anchor")
        try await Self.openOnASpread(rig)

        var off = false
        host.beforeOnePageLookForTest = {
            guard !off, let scroll = ReaderHostController.webViewOnScreen(in: host.navigator.view)?.scrollView else { return }
            if style == .scroll {
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: scroll.contentOffset.y - 1.5 * scroll.bounds.height), animated: false)
                off = true
            } else { off = Self.scrollBackASpread(host) }
            host.fingerRestsForTest = true
        }
        defer { host.beforeOnePageLookForTest = nil }
        let placed = host.restoresPlacedForTest
        Self.fold(rig, to: Self.onePage)
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done && off, "setup: the fold left the page off his words under his finger")
        // Any report of the page the fold left is in by now.
        try await Task.sleep(for: .seconds(1))
        try #require(!model.anchorCheck.hasPrefix("anchor-visible"), "setup: the check doesn't find his words")
        let before = await host.liveVisibleRange()
        try #require(before?.text != nil && before?.contains(anchor) == false, "setup: his words are off the page")
        model.noteInteraction()
        model.noteDrag()
        try await Task.sleep(for: .milliseconds(300))
        host.fingerRestsForTest = false
        let back = await Self.waitFor(20) { model.anchorCheck.hasPrefix("anchor-visible") }
        #expect(back, "once he let go the check says \(model.anchorCheck)")
        #expect(model.keeper.anchor == anchor, "his place is still his words")
        let shown = await host.liveVisibleRange()
        #expect(shown?.verdict(for: anchor) == .visible, "his words are on the screen once he let go")
    }

    /// Touched again before the look after his first touch has ended, the page waits for him again.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aSecondTouchDuringTheLookStillBringsHisWordsBack() async throws {
        let rig = try await LastResortHostTests.rig("fold-touched-twice")
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = try await Self.halfWayIn(rig)
        try await Self.openOnASpread(rig)

        var off = false, again = false
        var underHim: CGPoint?
        host.beforeOnePageLookForTest = {
            guard !off else { return }
            off = Self.scrollBackASpread(host)
            host.fingerRestsForTest = true
        }
        host.afterLateLookMoveForTest = { _ in
            guard off, !again else { return }
            again = Self.scrollBackASpread(host)
            underHim = ReaderHostController.webViewOnScreen(in: host.navigator.view)?.scrollView.contentOffset
            host.fingerRestsForTest = true
            model.noteInteraction()
        }
        defer { host.beforeOnePageLookForTest = nil; host.afterLateLookMoveForTest = nil }
        let placed = host.restoresPlacedForTest
        Self.fold(rig, to: Self.onePage)
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done && off, "setup: the fold left the page off his words under his finger")
        host.fingerRestsForTest = false
        let touched = await Self.waitFor(20) { again }
        try #require(touched, "setup: he touched the page again during the look")
        try await Task.sleep(for: .seconds(1))
        #expect(!model.anchorCheck.hasPrefix("anchor-visible"), "under his finger the check says \(model.anchorCheck)")
        let scroll = try #require(ReaderHostController.webViewOnScreen(in: host.navigator.view)?.scrollView)
        #expect(scroll.contentOffset == underHim, "the page stays still under his finger")

        host.fingerRestsForTest = false
        let back = await Self.waitFor(20) { model.anchorCheck.hasPrefix("anchor-visible") }
        #expect(back, "once it lifted the check says \(model.anchorCheck)")
        let holds = try await Self.screenHolds(words, host)
        #expect(holds, "his words are on the screen once it lifted")
    }
}
