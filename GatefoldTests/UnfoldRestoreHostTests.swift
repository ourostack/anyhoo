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
    private static func unfold(_ rig: LastResortHostTests.Rig, to spread: CGSize, pageTakesBack: Bool = true, screenLags: Bool = true) {
        rig.host.screenLagsPlaceForTest = screenLags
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

    /// The scroll view never has the page's length, so nothing shows which spread is on the screen, and it is a spread
    /// before his. The page's script reading his words doesn't put them on the screen (#1690).
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aScreenThatCannotBeReadIsNotCalledHisPlace() async throws {
        let rig = try await LastResortHostTests.rig("unfold-unreadable")
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = try await Self.halfWayIn(rig)

        var his: VisibleRange?
        host.beforeLateLookLooksForTest = {
            guard his == nil, let read = await host.visibleRange() else { return }
            his = VisibleRange(href: read.href, start: read.start, end: read.end, text: words)
            host.screenUnreadableForTest = true
        }
        host.lateLookReadForTest = { _, _ in his }
        defer { host.beforeLateLookLooksForTest = nil; host.lateLookReadForTest = nil }
        let placed = host.restoresPlacedForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false)

        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the unfold's restore placed the page within 90 s")
        try #require(his != nil, "setup: the late look looked at a screen it couldn't read")
        let verdict = model.anchorCheck
        #expect(verdict.hasPrefix("anchor-unread"), "the check says \(verdict) of a screen nobody could read")
    }

    /// The chapter grows before his words between the late look's read of the page and its first look at the screen. The
    /// screen is on the spread where they were by the old measure (#1690).
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aChapterLaidOutAgainBeforeTheFirstLookKeepsHisWords() async throws {
        let rig = try await LastResortHostTests.rig("unfold-relaid-first")
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = try await Self.halfWayIn(rig)

        var was: Double?, now: Double?, offHisWords = false
        host.beforeLateLookLooksForTest = {
            guard was == nil, let before = await host.progression(of: words) else { return }
            was = before
            _ = await host.navigator.evaluateJavaScript("""
            document.body.insertAdjacentHTML('afterbegin', '<p>More of the chapter, laid out late.</p>'.repeat(300)); true
            """)
            now = await host.progression(of: words)
            await host.screenTakesThePagesWidth()
            guard let scroll = ReaderHostController.webViewOnScreen(in: host.navigator.view)?.scrollView else { return }
            let x = ScreenPageGeometry.screenHolding(progression: before, scrollWidth: Double(scroll.contentSize.width),
                                                     viewportWidth: Double(scroll.bounds.width))
            scroll.setContentOffset(CGPoint(x: x, y: scroll.contentOffset.y), animated: false)
            offHisWords = await Self.screenShows(words, host) == false
        }
        defer { host.beforeLateLookLooksForTest = nil }
        let placed = host.restoresPlacedForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false, screenLags: false)

        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the unfold's restore placed the page within 90 s")
        let old = try #require(was), new = try #require(now)
        try #require(abs(old - new) > 0.05 && offHisWords, "setup: his words went from \(old) to \(new) of the chapter, off the screen \(offHisWords)")
        let holds = try await Self.screenHolds(words, host)
        #expect(holds, "his words are on the scroll view's spread")
        #expect(model.anchorCheck.hasPrefix("anchor-visible"), "his words are on the screen: \(model.anchorCheck)")
    }

    /// The page takes back the late look's first move and his drag comes down on the spread before his. Nothing moves
    /// under it; let go without a turn, his words come back, and turned, the page he turned to stays (#1690).
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: [false, true])
    func aDragOnTheWrongSpreadEndsOnHisWordsOrOnThePageHeTurnedTo(_ turns: Bool) async throws {
        let rig = try await LastResortHostTests.rig("unfold-drag-\(turns ? "turned" : "let-go")")
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        try #require(model.pageTurn == .curl || model.pageTurn == .fade, "his drag lifts a leaf: \(model.pageTurn)")
        let words = try await Self.halfWayIn(rig)

        var dragging = false, offHisWords = false
        host.afterLateLookMoveForTest = { _ in
            guard !dragging else { return }
            offHisWords = await Self.screenShows(words, host) == false
            // Back, away from his words: a turn on from the spread before his would reach them.
            host.beginDragForTest(forward: false)
            dragging = await Self.waitFor(10) { host.isLeafReadyForTest }
        }
        defer { host.afterLateLookMoveForTest = nil }
        Self.unfold(rig, to: CGSize(width: 951, height: 607))

        let dragged = await Self.waitFor(90) { dragging }
        try #require(dragged && offHisWords, "setup: his drag lifted a leaf \(dragged), his words off the screen \(offHisWords)")
        let moves = host.lateLookMovesForTest, under = host.screenNow()?.scrollLeft
        try await Task.sleep(for: .milliseconds(1300))
        #expect(host.lateLookMovesForTest == moves, "the late look moved the scroll view under his drag")
        #expect(host.screenNow()?.scrollLeft == under, "the page moved under his drag, from \(under ?? -1) to \(host.screenNow()?.scrollLeft ?? -1)")

        if turns { host.turnByDragForTest() } else { host.liftDragForTest() }
        let settled = await Self.waitFor(60) { !host.isTurningForTest && model.keeper.reflowing == nil }
        try #require(settled, "his drag ended and so did the reflow")
        if turns {
            let landed = try #require(host.screenNow()?.scrollLeft)
            try await Task.sleep(for: .seconds(2))
            #expect(host.screenNow()?.scrollLeft == landed, "the page he turned to stays")
            let shows = await Self.screenShows(words, host)
            #expect(shows == false, "he turned away from his words, and stays there")
        } else {
            let holds = await Self.waitFor(10) { await Self.screenShows(words, host) == true }
            #expect(holds, "his words are back on the scroll view's spread")
            try await Task.sleep(for: .milliseconds(1300))
            let stays = await Self.screenShows(words, host)
            #expect(stays == true, "his words stay there")
            // The look that put them back judges the page as it ends.
            let judged = await Self.waitFor(20) { model.anchorCheck.hasPrefix("anchor-visible") }
            #expect(judged, "his words are on the screen: \(model.anchorCheck)")
            #expect(model.keeper.anchor?.text?.contains(words) == true, "his place is still his words")
        }
    }

    /// In Scroll, the page slides down two screens between the late look's read and its first look at the screen: the
    /// read has his words, the screen doesn't, and nothing moved sideways to say so (#1690).
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aPageThatSlidesDownInScrollGetsHisWordsBack() async throws {
        let rig = try await LastResortHostTests.rig("unfold-scroll", inScroll: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        await model.go(to: rig.entry)
        let inChapter = await Self.waitFor(30) { host.screenNow()?.path.hasSuffix("1342-h-9.htm.html") == true && !host.isLoadingChapter }
        try #require(inChapter, "Chapter XXXVII's file is on screen")
        let chapter = try #require(host.navigator.currentLocation)
        await model.go(to: chapter.copy(locations: { $0.progression = 0.5 }, text: { $0 = Locator.Text() }), rememberBack: false)
        let along = await Self.waitFor(30) { (host.screenNow()?.down?.top ?? 0) > 2000 }
        try #require(along, "the page went half way down the chapter; screen \(String(describing: host.screenNow()))")
        try await Task.sleep(for: .seconds(1))
        let captured = await model.captureAnchor()
        let words = try #require(captured?.text?.trimmingCharacters(in: .whitespacesAndNewlines), "his anchor has words")

        /// How far his words start below the screen's top, in points, and the screen's length.
        func below() async -> (Double, Double)? {
            guard let at = await host.progression(of: words), let down = await host.screenWhenSized(within: .seconds(5))?.down else { return nil }
            return (at * down.length - down.top, down.viewport)
        }
        var slid: Double?
        host.beforeLateLookLooksForTest = {
            guard slid == nil, let scroll = ReaderHostController.webViewOnScreen(in: host.navigator.view)?.scrollView else { return }
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: scroll.contentOffset.y + 2 * scroll.bounds.height), animated: false)
            slid = await below()?.0
        }
        defer { host.beforeLateLookLooksForTest = nil }
        let placed = host.restoresPlacedForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false, screenLags: false)

        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the unfold's restore placed the page within 90 s")
        let off = try #require(slid, "setup: the late look looked at the screen")
        try #require(off < -300, "setup: the page slid until his words were \(off) pt from the screen's top")
        let measured = await below()
        let (top, viewport) = try #require(measured)
        // A line his place starts on can begin a little above the screen's top.
        #expect(top > -60 && top < viewport, "his words start \(top) pt below the screen's top, of \(viewport)")
        #expect(model.anchorCheck.hasPrefix("anchor-visible"), "his words are on the screen: \(model.anchorCheck)")
    }

    /// His place half way down Chapter XXXVII in Scroll, and its words.
    private static func halfWayDown(_ rig: LastResortHostTests.Rig, to progression: Double = 0.5) async throws -> String {
        let model = rig.model, host = rig.host
        await model.go(to: rig.entry)
        let inChapter = await Self.waitFor(30) { host.screenNow()?.path.hasSuffix("1342-h-9.htm.html") == true && !host.isLoadingChapter }
        try #require(inChapter, "Chapter XXXVII's file is on screen")
        let chapter = try #require(host.navigator.currentLocation)
        await model.go(to: chapter.copy(locations: { $0.progression = progression }, text: { $0 = Locator.Text() }), rememberBack: false)
        let along = await Self.waitFor(30) { (host.screenNow()?.down?.top ?? 0) > 2000 }
        try #require(along, "the page went half way down the chapter; screen \(String(describing: host.screenNow()))")
        try await Task.sleep(for: .seconds(1))
        let captured = await model.captureAnchor()
        return try #require(captured?.text?.trimmingCharacters(in: .whitespacesAndNewlines), "his anchor has words")
    }

    /// Whether his words start on the screen in Scroll; a line can begin a little above its top.
    private static func showsDown(_ words: String, _ host: ReaderHostController) async -> Bool? {
        guard let at = await host.progression(of: words), let down = await host.screenWhenSized(within: .seconds(5))?.down else { return nil }
        let below = at * down.length - down.top
        print("UNFOLD: his words \(below) pt below the screen's top, of \(down.viewport)")
        return below > -60 && below < down.viewport
    }

    private static func scrollView(_ host: ReaderHostController) throws -> UIScrollView {
        try #require(ReaderHostController.webViewOnScreen(in: host.navigator.view)?.scrollView)
    }

    /// His swipe in slide, either way, or in Scroll comes and goes whole during one of the late look's waits: the page he
    /// went to is his (#1690).
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: ["slide on", "slide back", "scroll"])
    func aSwipeDuringTheLateLookLeavesThePageWhereHeWent(_ way: String) async throws {
        let inScroll = way == "scroll"
        let rig = try await LastResortHostTests.rig("unfold-swipe-\(way.replacingOccurrences(of: " ", with: "-"))", inScroll: inScroll, inSlide: !inScroll)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = inScroll ? try await Self.halfWayDown(rig) : try await Self.halfWayIn(rig)

        var his: CGPoint?
        host.beforeLateLookLooksForTest = {
            guard his == nil, let scroll = try? Self.scrollView(host) else { return }
            host.fingerDownForTest(tellsTheModel: true)
            if inScroll { host.fingerDragsForTest(down: 2 * scroll.bounds.height) } else {
                host.fingerDragsForTest(across: way == "slide on" ? scroll.bounds.width : -scroll.bounds.width)
            }
            host.fingerLiftsForTest()
            his = scroll.contentOffset
        }
        defer { host.beforeLateLookLooksForTest = nil }
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false, screenLags: false)

        let done = await Self.waitFor(90) { his != nil && model.keeper.reflowing == nil }
        try #require(done, "he swiped during the late look, and the reflow ended")
        try await Task.sleep(for: .seconds(2))
        let left = try #require(his), now = try Self.scrollView(host).contentOffset
        #expect(abs(now.x - left.x) < 1 && abs(now.y - left.y) < 1, "he left the page at \(left), and it is at \(now)")
        let shows = inScroll ? await Self.showsDown(words, host) : await Self.screenShows(words, host)
        #expect(shows == false, "he swiped away from his words, and stays there")
        // The page he went to can be his place by now, and is then rightly on the screen.
        if model.keeper.anchor?.text?.contains(words) == true {
            #expect(!model.anchorCheck.hasPrefix("anchor-visible"), "the check says \(model.anchorCheck) of a page he swiped to")
        }
    }

    enum Hand: String, CaseIterable {
        /// A finger that only rests, while the page moves and is laid out again under it.
        case rests
        /// The page takes the move back during the look's last read, and his drag begins then.
        case dragsDuringTheLastRead
    }

    /// In slide, his hand comes to a page off his words and leaves without a turn: nothing of ours moves the page under it,
    /// and once it is gone his words are on the screen (#1690).
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: Hand.allCases)
    func aHandThatTurnsNothingLeavesHisWordsOnTheScreen(_ hand: Hand) async throws {
        let rig = try await LastResortHostTests.rig("unfold-hand-\(hand.rawValue)", inSlide: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = try await Self.halfWayIn(rig)

        var came = false, gone = false, movedUnderIt = false
        /// His finger, down for a second and a half, and whether anything but the test moved the page meanwhile.
        let touch: @MainActor () -> Void = {
            guard !came, let scroll = try? Self.scrollView(host) else { return }
            came = true
            host.fingerDownForTest()
            let drag: CGFloat = hand == .dragsDuringTheLastRead ? 20 : 0
            if drag > 0 { host.fingerDragsForTest(across: drag) }
            Task { @MainActor in
                if hand == .rests {
                    try? await Task.sleep(for: .milliseconds(300))
                    _ = Self.scrollBackASpread(host)
                    _ = await host.navigator.evaluateJavaScript("""
                    document.body.insertAdjacentHTML('beforeend', '<p>More of the chapter, laid out late.</p>'.repeat(300)); true
                    """)
                    // The new layout settles before the page is asked to keep still.
                    try? await Task.sleep(for: .milliseconds(1000))
                }
                let at = scroll.contentOffset.x
                try? await Task.sleep(for: .milliseconds(1500))
                movedUnderIt = abs(scroll.contentOffset.x - at) >= 1
                if drag > 0 { host.fingerDragsForTest(across: -drag) }
                host.fingerLiftsForTest()
                gone = true
            }
        }
        switch hand {
        case .rests:
            host.afterLateLookMoveForTest = { _ in if !came { _ = Self.scrollBackASpread(host); touch() } }
        case .dragsDuringTheLastRead:
            host.lateLookReadForTest = { read, _ in
                if !came { _ = Self.scrollBackASpread(host); touch() }
                return read
            }
        }
        defer {
            host.afterLateLookMoveForTest = nil
            host.lateLookReadForTest = nil
        }
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false)

        let done = await Self.waitFor(90) { gone && model.keeper.reflowing == nil }
        try #require(done, "his hand came \(came) and went \(gone), and the reflow ended")
        #expect(!movedUnderIt, "the page moved under his hand")
        let holds = await Self.waitFor(10) { await Self.screenShows(words, host) == true }
        #expect(holds, "his words are on the scroll view's spread")
        _ = await Self.waitFor(10) { model.anchorCheck.hasPrefix("anchor-visible") }
        #expect(model.anchorCheck.hasPrefix("anchor-visible"), "his words are on the screen: \(model.anchorCheck)")
    }

    /// In Scroll, the page ends on a stretch with no words, as a picture that fills the screen, or answers nothing when it is
    /// read again: his words are put back, or not said to be on the screen (#1690).
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: [false, true])
    func aScrollPageReadWithoutWordsIsNotCalledHisPlace(_ answers: Bool) async throws {
        let rig = try await LastResortHostTests.rig("unfold-scroll-\(answers ? "picture" : "silent")", inScroll: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = try await Self.halfWayDown(rig)

        var asked = false, wordless = false
        host.lateLookReadForTest = { read, _ in
            guard answers else { asked = true; return nil }
            guard !asked else { return read }
            asked = true
            _ = await host.navigator.evaluateJavaScript("""
            document.body.insertAdjacentHTML('beforeend', '<div style="height: 6000px"></div>'); true
            """)
            try? await Task.sleep(for: .milliseconds(500))
            guard let scroll = try? Self.scrollView(host) else { return read }
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: scroll.contentSize.height - 3000), animated: false)
            try? await Task.sleep(for: .milliseconds(500))
            wordless = await Self.showsDown(words, host) == false
            let now = await host.visibleRange()
            return now.map { VisibleRange(href: $0.href, start: $0.start, end: $0.end, text: nil) }
        }
        defer { host.lateLookReadForTest = nil }
        let placed = host.restoresPlacedForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false, screenLags: false)

        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the unfold's restore placed the page within 90 s")
        try #require(asked && wordless == answers, "setup: the late look read the page again, his words off the screen \(wordless)")
        if answers {
            let shows = await Self.showsDown(words, host)
            #expect(shows == true, "his words are back on the screen")
        } else {
            #expect(!model.anchorCheck.hasPrefix("anchor-visible"), "the check says \(model.anchorCheck) of a page that never answered")
        }
    }

    /// A finger that only rests on the page ends the look made in columns that landed late; once it is gone his words are put
    /// back, and that move isn't taken for his (#1690).
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aTouchDuringTheLookInLateColumnsStillEndsOnHisWords() async throws {
        let rig = try await LastResortHostTests.rig("unfold-late-touch", inSlide: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = try await Self.halfWayIn(rig)
        let placed = host.restoresPlacedForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false, screenLags: false)
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the unfold's restore placed the page within 90 s")

        var off = false
        host.beforeLateLookLooksForTest = {
            guard !off else { return }
            off = Self.scrollBackASpread(host)
            host.fingerDownForTest(tellsTheModel: true)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(200))
                host.fingerLiftsForTest()
            }
        }
        defer { host.beforeLateLookLooksForTest = nil }
        await model.lookAgainInNewColumns()
        try #require(off, "setup: the look found the scroll view a spread before his, his finger on the page")
        let holds = await Self.waitFor(15) { await Self.screenShows(words, host) == true }
        #expect(holds, "his words are on the scroll view's spread")
        try await Task.sleep(for: .milliseconds(1300))
        let stays = await Self.screenShows(words, host)
        #expect(stays == true, "his words stay there")
        #expect(model.keeper.anchor?.text?.contains(words) == true, "his place is still his words")
    }

    /// His finger stays down on a page off his words: the unfold ends and its cover lifts without waiting for it, nothing
    /// moves the page under it, and once it is gone his words come back (#1690).
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aFingerHeldDownDoesNotKeepTheUnfoldCovered() async throws {
        let rig = try await LastResortHostTests.rig("unfold-held", inSlide: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = try await Self.halfWayIn(rig)

        var down: CGFloat?
        host.afterLateLookMoveForTest = { _ in
            guard down == nil, Self.scrollBackASpread(host) else { return }
            host.fingerDownForTest()
            down = try? Self.scrollView(host).contentOffset.x
        }
        defer { host.afterLateLookMoveForTest = nil; host.fingerLiftsForTest() }
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false)

        let touched = await Self.waitFor(90) { down != nil }
        try #require(touched, "setup: his finger came down on the spread before his")
        let shown = await Self.waitFor(15) { model.keeper.reflowing == nil && !host.pageCoveredForTest }
        #expect(shown, "the unfold ended and the page is uncovered with his finger still down")
        try await Task.sleep(for: .milliseconds(1300))
        let now = try Self.scrollView(host).contentOffset.x
        #expect(abs(now - (down ?? 0)) < 1, "the page moved under his finger, from \(down ?? -1) to \(now)")
        #expect(!model.anchorCheck.hasPrefix("anchor-visible"), "the check says \(model.anchorCheck) with his words off the screen")

        host.fingerLiftsForTest()
        let holds = await Self.waitFor(15) { await Self.screenShows(words, host) == true }
        #expect(holds, "his words are back once he lets go")
        _ = await Self.waitFor(10) { model.anchorCheck.hasPrefix("anchor-visible") }
        #expect(model.anchorCheck.hasPrefix("anchor-visible"), "his words are on the screen: \(model.anchorCheck)")
        #expect(model.keeper.anchor?.text?.contains(words) == true, "his place is still his words")
    }

    /// Another look starts and ends after his swipe, while the first still runs: the first still knows he swiped, and leaves
    /// the page where he went (#1690).
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aSecondLookDoesNotMakeTheFirstForgetHisSwipe() async throws {
        let rig = try await LastResortHostTests.rig("unfold-two-looks", inSlide: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        _ = try await Self.halfWayIn(rig)
        let anchor = try #require(model.keeper.anchor)
        // Reported, the page he swiped to would be his place, and nothing would be left to count.
        host.losesReportsForTest = true
        defer { host.losesReportsForTest = false }
        let mark = host.dragMark

        var his: CGFloat?
        host.beforeLateLookLooksForTest = {
            guard his == nil, let scroll = try? Self.scrollView(host) else { return }
            host.fingerDownForTest()
            host.fingerDragsForTest(across: scroll.bounds.width)
            host.fingerLiftsForTest()
            his = scroll.contentOffset.x
            _ = await host.wordsOnScreen(anchor, stillWanted: { false })
        }
        defer { host.beforeLateLookLooksForTest = nil }
        _ = await host.wordsOnScreen(anchor, stillWanted: { true })
        let left = try #require(his, "setup: he swiped while the first look ran")
        let now = try Self.scrollView(host).contentOffset.x
        #expect(abs(now - left) < 1, "he left the page at \(left), and it is at \(now)")
        #expect(host.lookEnd == .leftToHisHand(since: mark), "the first look ended \(host.lookEnd)")
        let moved = await host.hisHandMovedThePage(since: mark, stillWanted: { true })
        #expect(moved, "his swipe moved the page")
    }

    /// The page answers nothing all through the late look, so his words aren't said to be on the screen. The layout then
    /// moves the page off them: they are put back, and his place is still theirs (#1690).
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aPageSilentThroughTheLookKeepsHisPlace() async throws {
        let rig = try await LastResortHostTests.rig("unfold-silent", inSlide: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = try await Self.halfWayIn(rig)

        var silent = false
        host.lateLookStartsForTest = {
            guard !silent else { return }
            silent = true
            host.pageIsSilentForTest = true
        }
        defer { host.lateLookStartsForTest = nil; host.pageIsSilentForTest = false }
        let placed = host.restoresPlacedForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false, screenLags: false)
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done && silent, "the unfold's restore placed the page within 90 s, silent \(silent)")
        #expect(!model.anchorCheck.hasPrefix("anchor-visible") && !model.anchorCheck.hasPrefix("anchor-lost"),
                "the check says \(model.anchorCheck) of a page that never answered")

        host.pageIsSilentForTest = false
        try #require(Self.scrollBackASpread(host), "setup: the layout moves the page a spread back")
        let holds = await Self.waitFor(20) { await Self.screenShows(words, host) == true }
        #expect(holds, "his words are back on the scroll view's spread")
        #expect(model.keeper.anchor?.text?.contains(words) == true, "his place is still his words")
    }

    /// His place is a chapter's last screen in Scroll, where the page's own scroll and the scroll view's can end apart: his
    /// words are on it, are said to be, and nothing moves (#1690).
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aChaptersLastScreenInScrollIsHisPlace() async throws {
        let rig = try await LastResortHostTests.rig("unfold-scroll-end", inScroll: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = try await Self.halfWayDown(rig, to: 1)
        let before = host.lateLookMovesForTest, placed = host.restoresPlacedForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false, screenLags: false)
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the unfold's restore placed the page within 90 s")
        let shows = await Self.showsDown(words, host)
        #expect(shows == true, "his words are on the screen")
        #expect(model.anchorCheck.hasPrefix("anchor-visible"), "his words are on the screen: \(model.anchorCheck)")
        #expect(host.lateLookMovesForTest == before, "the late look moved a page that held his words")
    }

    enum Turn: String, CaseIterable { case slide, curl, fade }

    /// An unfold ended with his words on the screen, then the page is a spread off as columns land late, his finger resting
    /// on it: nothing moves while it does, his words aren't said to be on the screen, and they come back once it is gone,
    /// though the page was reported meanwhile. In curl and fade no scroll view tells of that finger (#1690).
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: [Turn.slide, .curl])
    func aFingerRestingAsColumnsLandLateHoldsThePage(_ turn: Turn) async throws {
        let rig = try await LastResortHostTests.rig("unfold-late-rest-\(turn.rawValue)", inSlide: turn == .slide, inFade: turn == .fade)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        try #require("\(model.pageTurn)" == turn.rawValue)
        let words = try await Self.halfWayIn(rig)
        let placed = host.restoresPlacedForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false, screenLags: false)
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil && !host.pageCoveredForTest }
        try #require(done, "the unfold's restore placed the page within 90 s")
        try #require(model.anchorCheck.hasPrefix("anchor-visible"), "setup: \(model.anchorCheck)")

        // Past the moment a touch is still let go of as made while the unfold settled.
        try await Task.sleep(for: .milliseconds(1300))
        host.fingerDownForTest(tellsTheModel: true)
        defer { host.fingerLiftsForTest() }
        let scroll = try Self.scrollView(host)
        // The spread after his: read as his place, it would hold none of his words.
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x + scroll.bounds.width, y: scroll.contentOffset.y), animated: false)
        let at = scroll.contentOffset.x
        await model.lookAgainInNewColumns()
        #expect(!model.anchorCheck.hasPrefix("anchor-visible"), "the check says \(model.anchorCheck) with his words off the screen")
        try await Task.sleep(for: .seconds(1))
        let off = try #require(host.navigator.currentLocation)
        await model.locationDidChange(off)
        try await Task.sleep(for: .seconds(2))
        #expect(abs(scroll.contentOffset.x - at) < 1, "the page moved under his finger, from \(at) to \(scroll.contentOffset.x)")
        #expect(model.keeper.anchor?.text?.contains(words) == true, "his place is still his words while he holds the page")

        host.fingerLiftsForTest()
        let holds = await Self.waitFor(20) { await Self.screenShows(words, host) == true }
        #expect(holds, "his words are back once he lets go")
        _ = await Self.waitFor(10) { model.anchorCheck.hasPrefix("anchor-visible") }
        #expect(model.anchorCheck.hasPrefix("anchor-visible"), "his words are on the screen: \(model.anchorCheck)")
        #expect(model.keeper.anchor?.text?.contains(words) == true, "his place is still his words")
    }

    /// His touch in the late look is a tap that turns the page: the page he turned to stays (#1690).
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: [Turn.slide, .curl])
    func aTapThatTurnsDuringTheLateLookKeepsThePageItTurnedTo(_ turn: Turn) async throws {
        let rig = try await LastResortHostTests.rig("unfold-late-tap-\(turn.rawValue)", inSlide: turn == .slide, inFade: turn == .fade)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        try #require("\(model.pageTurn)" == turn.rawValue)
        let words = try await Self.halfWayIn(rig)
        let placed = host.restoresPlacedForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false, screenLags: false)
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil && !host.pageCoveredForTest }
        try #require(done, "the unfold's restore placed the page within 90 s")

        let scroll = try Self.scrollView(host)
        let width = scroll.bounds.width
        var turned = false, tapped: CGFloat = 0, asItTurned: CGFloat = 0
        host.beforeLateLookLooksForTest = {
            guard !turned else { return }
            turned = true
            // The columns leave the page a spread after his words as he taps.
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x + width, y: scroll.contentOffset.y), animated: false)
            tapped = scroll.contentOffset.x
            host.fingerDownForTest(tellsTheModel: true)
            try? await Task.sleep(for: .milliseconds(80))
            host.fingerLiftsForTest()
            // The page answers a tap a moment after the finger is up.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                asItTurned = scroll.contentOffset.x
                _ = host.turn(forward: true)
            }
        }
        defer { host.beforeLateLookLooksForTest = nil }
        await model.lookAgainInNewColumns()
        try #require(turned, "setup: he tapped during the look")
        let on = await Self.waitFor(20) { !host.isTurningForTest && abs(scroll.contentOffset.x - tapped - width) < width / 2 }
        #expect(on, "the turn leads on from the page he tapped, at \(tapped), to \(scroll.contentOffset.x)")
        #expect(abs(asItTurned - tapped) < 1, "the page moved before his turn, from \(tapped) to \(asItTurned)")
        try await Task.sleep(for: .seconds(2))
        #expect(abs(scroll.contentOffset.x - tapped - width) < width / 2, "the page he turned to stays, at \(scroll.contentOffset.x)")
        let shows = await Self.screenShows(words, host)
        #expect(shows == false, "the page he turned to stays")
    }

    /// Columns land late in the middle of his swipe, and the page he swipes to is slow to be reported: it stays, though the
    /// page was slow to follow his finger (#1690).
    enum Follows: CaseIterable { case onceHeLetsGo, asTheChapterGrows }

    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: Follows.allCases)
    func aSwipeUnderWayAsColumnsLandLateKeepsItsPage(_ follows: Follows) async throws {
        let rig = try await LastResortHostTests.rig("unfold-late-swipe-\(follows)", inSlide: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = try await Self.halfWayIn(rig)
        let placed = host.restoresPlacedForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false, screenLags: false)
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil && !host.pageCoveredForTest }
        try #require(done, "the unfold's restore placed the page within 90 s")
        try await Task.sleep(for: .milliseconds(1300))

        let scroll = try Self.scrollView(host)
        let width = scroll.bounds.width
        host.losesReportsForTest = true
        defer { host.losesReportsForTest = false; host.fingerLiftsForTest() }
        host.fingerDownForTest()
        let slow = follows == .onceHeLetsGo
        host.pageIsSlowToFollowForTest = slow
        host.fingerDragsForTest(across: slow ? 0 : 40)
        await model.lookAgainInNewColumns()
        if slow {
            try await Task.sleep(for: .milliseconds(400))
            host.fingerLiftsForTest(pageStillFollows: true)
            try await Task.sleep(for: .milliseconds(100))
            host.pageIsSlowToFollowForTest = false
        }
        if slow {
            host.fingerDragsForTest(across: width)
        } else {
            // The page keeps its offset, and its old place moves on by more than the drag does meanwhile.
            for _ in 0..<3 {
                try await Task.sleep(for: .milliseconds(150))
                let length = scroll.contentSize.width
                scroll.contentSize.width = length * (1 + width * 0.4 / max(scroll.contentOffset.x, width))
                host.fingerDragsForTest(across: (width - 40) / 3)
            }
        }
        // Long enough for the drag to be seen under way.
        try await Task.sleep(for: .milliseconds(150))
        let his = scroll.contentOffset.x
        host.fingerLiftsForTest()
        try await Task.sleep(for: .seconds(2))
        #expect(abs(scroll.contentOffset.x - his) < 1, "he swiped to \(his), and the page is at \(scroll.contentOffset.x)")
        let shows = await Self.screenShows(words, host)
        #expect(shows == false, "the page he swiped to stays")
    }

    /// He pulled at the page before he unfolded, and it went nowhere, so no report came: the unfold's look isn't his to
    /// stop, and says his words are on the screen (#1690).
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aPullBeforeTheUnfoldDoesNotStopItsLook() async throws {
        let rig = try await LastResortHostTests.rig("unfold-old-pull", inScroll: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = try await Self.halfWayDown(rig)
        host.fingerDownForTest(tellsTheModel: true)
        host.fingerDragsForTest()
        try await Task.sleep(for: .milliseconds(150))
        host.fingerLiftsForTest()
        try await Task.sleep(for: .seconds(1))
        try #require(model.dragsNotReported == 0, "setup: the pull moved no page, so it is no move of his")

        let placed = host.restoresPlacedForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false, screenLags: false)
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the unfold's restore placed the page within 90 s")
        #expect(host.lookEnd == .judged, "the look was left to a hand long gone")
        #expect(model.anchorCheck.hasPrefix("anchor-visible"), "his words are on the screen: \(model.anchorCheck)")
        let shows = await Self.showsDown(words, host)
        #expect(shows == true, "his words are on the screen")
    }

    enum AfterTheReport: CaseIterable {
        case rests, restsOnASecondPage, dragsOn, springsBackAndIsReported
        var first: CGFloat { self == .springsBackAndIsReported ? 0.6 : 1 }
        var then: CGFloat {
            switch self {
            case .rests, .restsOnASecondPage: 0
            case .dragsOn: 1
            case .springsBackAndIsReported: -0.6
            }
        }
    }

    /// He swiped, the page was reported, and his finger rests on the glass: he never lifted it, or, for a second page, put
    /// it back. The page he swiped to is his place: a late layout that takes it a spread back has it put back once he lifts.
    /// A page he drags to after the report stays (#1690).
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: AfterTheReport.allCases)
    func onlyWhatHisFingerMovesAfterAReportedSwipeIsHis(after: AfterTheReport) async throws {
        let rig = try await LastResortHostTests.rig("unfold-reported-swipe-\(after)", inSlide: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = try await Self.halfWayIn(rig)
        let placed = host.restoresPlacedForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false, screenLags: false)
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil && !host.pageCoveredForTest }
        try #require(done, "the unfold's restore placed the page within 90 s")
        try await Task.sleep(for: .milliseconds(1300))

        let scroll = try Self.scrollView(host)
        let width = scroll.bounds.width, start = scroll.contentOffset.x
        host.fingerDownForTest(tellsTheModel: true)
        defer { host.fingerLiftsForTest() }
        host.fingerDragsForTest(across: width * after.first)
        let goesToASecondPage = after == .restsOnASecondPage
        var his: String
        if goesToASecondPage {
            host.fingerLiftsForTest()
            let reported = await Self.waitFor(20) { model.dragsNotReported == 0 && Self.hisWords(model).map { !$0.contains(words) } == true }
            try #require(reported, "setup: the page he swiped to was reported, and its words read")
            try await Task.sleep(for: .seconds(1))
            his = try #require(Self.hisWords(model))
            host.fingerDownForTest(tellsTheModel: true)
        } else {
            // Part way, there is no page he has reached yet.
            let reported = await Self.waitFor(20) { model.namedMidDrag != nil && (after.first < 1 || model.pageHeReached != nil) }
            try #require(reported, "setup: the page under his finger was reported")
            try await Task.sleep(for: .seconds(1))
            his = try await Self.firstWords(host)
            try #require(after.first < 1 || !words.contains(his), "setup: he dragged to another page")
        }
        host.losesReportsForTest = true
        defer { host.losesReportsForTest = false }
        if goesToASecondPage {
            let first = his
            host.fingerDragsForTest(across: width)
            try await Task.sleep(for: .milliseconds(300))
            // Two reads of one page that overlap, and the answer of one begun before them.
            let earlier = host.hisPlaceIsBeingRead()
            async let one = model.captureAnchor()
            async let other = model.captureAnchor()
            let taken = await (one, other)
            try #require(taken.0 != nil && taken.1 != nil, "setup: the second page's words were taken")
            his = try #require(model.keeper.anchor?.text?.trimmingCharacters(in: .whitespacesAndNewlines))
            try #require(!his.contains(first), "setup: they are the second page's")
            // Its answer came last, and found those words on the screen.
            earlier?(false)
        }
        let rests = after.then == 0
        if rests { try #require(Self.scrollBackASpread(host), "setup: the layout moves the page a spread back") }
        if after == .dragsOn { host.fingerDragsForTest(across: width) }
        try await Task.sleep(for: .milliseconds(200))
        await model.lookAgainInNewColumns()
        if after.first < 1 { host.fingerDragsForTest(across: width * after.then) }
        try await Task.sleep(for: .milliseconds(200))
        host.fingerLiftsForTest()
        if rests {
            let holds = await Self.waitFor(20) { await Self.screenShows(his, host) == true }
            #expect(holds, "the page he swiped to is back")
        } else {
            // A pull that sprang back is told late below, once the look after he let go is over.
            try await Task.sleep(for: .seconds(after == .dragsOn ? 2 : 4))
            #expect(abs(scroll.contentOffset.x - start - width * (after.first + after.then)) < 2, "the page he dragged to stays")
            if after == .springsBackAndIsReported {
                host.losesReportsForTest = false
                try #require(model.landingChecks < 3, "setup: a report still has his words looked for")
                await model.locationDidChange(try #require(host.navigator.currentLocation))
                try await Task.sleep(for: .seconds(2))
                #expect(abs(scroll.contentOffset.x - start) < 2, "the page he let go of stays once it is reported")
            }
        }
    }

    /// How far down the chapter the words are, once its length and their place in it have stood still for a second: while it is
    /// still being laid out for the new size, it is thousands of points longer.
    private static func standsStill(_ words: String, _ host: ReaderHostController, _ scroll: UIScrollView) async -> CGFloat? {
        var last: (at: Double, length: CGFloat)?, still = 0
        _ = await waitFor(15) {
            guard let at = await host.progression(of: words) else { return false }
            let length = scroll.contentSize.height
            still = last.map { abs($0.at - at) < 0.0001 && abs($0.length - length) < 1 } == true ? still + 1 : 0
            last = (at, length)
            return still >= 10
        }
        return last.map { CGFloat($0.at) * $0.length }
    }

    enum Held: CaseIterable { case rolls, asTheLayoutNudges, liftsAsTheLayoutMoves, liftsAndIsMeasuredAsTheLayoutMoves, scrollsBack, scrollsOn }

    /// He drags down the chapter, stops, and unfolds with his finger still on the glass. The page he had reached is his
    /// place: the unfold leaves the scroll view off it, and it is there once he lifts (#1690).
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: Held.allCases)
    func aFingerStillDownFromADragBeforeTheUnfoldKeepsItsPage(finger: Held) async throws {
        let rig = try await LastResortHostTests.rig("unfold-held-drag-\(finger)", inScroll: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = try await Self.halfWayDown(rig)
        host.fingerDownForTest(tellsTheModel: true)
        defer { host.fingerLiftsForTest() }
        host.fingerDragsForTest(down: ([.scrollsBack, .scrollsOn].contains(finger) ? 4 : 2) * (try Self.scrollView(host).bounds.height))
        let reported = await Self.waitFor(20) { model.namedMidDrag != nil }
        try #require(reported, "setup: the place he dragged to was reported")
        try await Task.sleep(for: .seconds(1))
        let his = try await Self.firstWords(host)
        try #require(!words.contains(his), "setup: he dragged to another place")

        var left = false
        let placed = host.restoresPlacedForTest
        host.lateLookStartsForTest = {
            guard !left, model.keeper.reflowing != nil, let scroll = try? Self.scrollView(host) else { return }
            left = true
            var top = scroll.contentOffset.y - 2 * scroll.bounds.height
            if [.scrollsBack, .scrollsOn].contains(finger), let began = await Self.standsStill(words, host, scroll) {
                // A short scroll past the words he began at, or those words on the screen.
                top = began + (finger == .scrollsBack ? 0.3 : -0.4) * scroll.bounds.height
            }
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: top), animated: false)
        }
        defer { host.lateLookStartsForTest = nil }
        // UIKit tells of the new size first, and the words he scrolled to are read then.
        host.viewWillTransition(to: CGSize(width: 951, height: 607), with: FixedLayoutTests.Turned())
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false, screenLags: false)
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done && left, "the unfold's restore placed the page within 90 s, its scroll view moved off his words")
        let scroll = try Self.scrollView(host)
        func layoutMoves(_ down: CGFloat) {
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: scroll.contentOffset.y + down), animated: false)
        }
        if finger == .scrollsBack {
            let past = await Self.showsDown(words, host)
            try #require(past == false, "setup: the words he began at are off the screen")
            host.fingerDragsForTest(down: -0.4 * scroll.bounds.height)
        }
        if finger == .scrollsOn {
            host.fingerDragsForTest(down: 0.2 * scroll.bounds.height)
            let shown = await Self.showsDown(words, host)
            try #require(shown == true, "setup: the words he began at are on the screen")
        }
        if finger == .rolls { host.fingerDragsForTest(down: 2) }
        if finger == .asTheLayoutNudges { layoutMoves(8) }
        try await Task.sleep(for: .milliseconds(200))
        host.fingerLiftsForTest()
        if [.liftsAsTheLayoutMoves, .liftsAndIsMeasuredAsTheLayoutMoves].contains(finger) { layoutMoves(-scroll.bounds.height) }
        // One of the looks already waiting its turn measures the page before the lift's own does (#1796).
        if finger == .liftsAndIsMeasuredAsTheLayoutMoves { #expect(host.aLayoutBroughtThePage, "the layout's move isn't his") }
        // Back where he began, he has gone nowhere.
        let kept = finger == .scrollsBack ? words : his
        let holds = await Self.waitFor(20) { await Self.showsDown(kept, host) == true }
        #expect(holds, "the place he stopped at is on the screen")
        try await Task.sleep(for: .seconds(1))
        #expect(model.keeper.anchor?.text?.contains(kept) == true, "and is his place")
    }

    /// He scrolls a little just after an unfold, and the report finds his words still on the screen: that is his place, so
    /// only what he moves afterwards counts. A late layout takes the page off them, and they are back once he lifts (#1690).
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aShortScrollReportedJustAfterAnUnfoldIsHisPlace() async throws {
        let rig = try await LastResortHostTests.rig("unfold-short-scroll", inScroll: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        // However slow the machine, the report comes just after the unfold.
        model.reflowReportWindow = 60
        let words = try await Self.halfWayDown(rig)
        let placed = host.restoresPlacedForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false, screenLags: false)
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the unfold's restore placed the page within 90 s")
        host.fingerDownForTest(tellsTheModel: true)
        defer { host.fingerLiftsForTest() }
        host.fingerDragsForTest(down: -100)
        let reported = await Self.waitFor(20) { model.namedMidDrag != nil }
        try #require(reported, "setup: the short scroll was reported")
        try await Task.sleep(for: .seconds(1))
        let his = try #require(model.keeper.anchor?.text?.trimmingCharacters(in: .whitespacesAndNewlines))
        try #require(his == words, "setup: the report kept the words still on the screen")
        host.losesReportsForTest = true
        defer { host.losesReportsForTest = false }
        let scroll = try Self.scrollView(host)
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: scroll.contentOffset.y - 2 * scroll.bounds.height), animated: false)
        try await Task.sleep(for: .milliseconds(200))
        await model.lookAgainInNewColumns()
        try await Task.sleep(for: .milliseconds(200))
        host.fingerLiftsForTest()
        let holds = await Self.waitFor(20) { await Self.showsDown(words, host) == true }
        #expect(holds, "his words are back on the screen")
    }

    /// Just after an unfold he pulls the page part of the way back, and its report finds his words still on the screen: his
    /// place is still their page. Let spring back, a late layout having moved the page, they are on the screen; pulled all
    /// the way, the page he went to stays (#1690).
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: [true, false])
    func aPartWayPullReportedJustAfterAnUnfoldCountsFromHisWordsPage(springsBack: Bool) async throws {
        let rig = try await LastResortHostTests.rig("unfold-part-way-\(springsBack)", inSlide: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        model.reflowReportWindow = 60
        let words = try await Self.halfWayIn(rig)
        let placed = host.restoresPlacedForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false, screenLags: false)
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil && !host.pageCoveredForTest }
        try #require(done, "the unfold's restore placed the page within 90 s")

        let scroll = try Self.scrollView(host)
        let width = scroll.bounds.width, start = scroll.contentOffset.x
        host.fingerDownForTest(tellsTheModel: true)
        defer { host.fingerLiftsForTest() }
        host.fingerDragsForTest(across: -0.3 * width)
        let reported = await Self.waitFor(20) { model.namedMidDrag != nil }
        try #require(reported, "setup: the part-way pull was reported")
        try await Task.sleep(for: .seconds(1))
        try #require(model.keeper.anchor?.text?.trimmingCharacters(in: .whitespacesAndNewlines) == words,
                     "setup: the report kept the words still on the screen")
        if springsBack {
            host.losesReportsForTest = true
            try #require(Self.scrollBackASpread(host), "setup: the layout moves the page a spread back")
            try await Task.sleep(for: .milliseconds(200))
            await model.lookAgainInNewColumns()
            host.fingerDragsForTest(across: 0.3 * width)
        } else {
            model.reflowReportWindow = 0
            host.fingerDragsForTest(across: -0.7 * width)
        }
        defer { host.losesReportsForTest = false }
        try await Task.sleep(for: .milliseconds(200))
        host.fingerLiftsForTest()
        if springsBack {
            let holds = await Self.waitFor(20) { await Self.screenShows(words, host) == true }
            #expect(holds, "his words are back on the screen")
            try await Task.sleep(for: .milliseconds(1300))
            #expect(model.keeper.anchor?.text?.contains(words) == true, "and are still his place")
            let stay = await Self.screenShows(words, host)
            #expect(stay == true, "and stay there")
        } else {
            try await Task.sleep(for: .seconds(2))
            #expect(abs(scroll.contentOffset.x - (start - width)) < 2, "the page he went to stays")
        }
    }

    /// In a right-to-left book the next page comes in at the screen's left edge, where the words are read: swiped most of the
    /// way there and reported, it is his place. Finishing the swipe takes him no farther, so once a late layout has taken
    /// the page a spread back it is put back (#1690).
    @Test(.timeLimit(.minutes(4)), .noPageCount) func inARightToLeftBookFinishingAReportedSwipeKeepsItsPage() async throws {
        let book = try await BookOpener.shared.open(try RightToLeftBook.write(numbered: true))
        let rig = try await LastResortHostTests.rig("unfold-rtl-swipe", of: book, inSlide: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        try #require(host.navigator.settings.readingProgression == .rtl, "setup: the book reads right to left")
        let chapter = try #require(host.navigator.currentLocation)
        await model.go(to: chapter.copy(locations: { $0.progression = 0.5 }, text: { $0 = Locator.Text() }), rememberBack: false)
        let along = await Self.waitFor(30) { (host.screenNow()?.scrollLeft ?? 0) > 2 * 466 }
        try #require(along, "setup: the page went half way into the chapter")
        try await Task.sleep(for: .seconds(1))
        let captured = await model.captureAnchor()
        try #require(captured?.text != nil, "setup: his place has words")
        let placed = host.restoresPlacedForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false, screenLags: false)
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil && !host.pageCoveredForTest }
        try #require(done, "the unfold's restore placed the page within 90 s")
        try await Task.sleep(for: .milliseconds(1300))

        let scroll = try Self.scrollView(host)
        let width = scroll.bounds.width, start = scroll.contentOffset.x
        let before = model.keeper.anchor?.text
        host.fingerDownForTest(tellsTheModel: true)
        defer { host.fingerLiftsForTest() }
        host.fingerDragsForTest(across: -0.6 * width)
        host.fingerLiftsForTest()
        let reported = await Self.waitFor(20) { model.dragsNotReported == 0 && model.keeper.anchor?.text != before }
        try #require(reported, "setup: the page coming in was reported, and its words read")
        try await Task.sleep(for: .seconds(1))
        try #require(abs(scroll.contentOffset.x - (start - 0.6 * width)) < 2, "setup: the page is still on its way")
        host.fingerDownForTest(tellsTheModel: true)
        host.losesReportsForTest = true
        defer { host.losesReportsForTest = false }
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x + width, y: scroll.contentOffset.y), animated: false)
        try await Task.sleep(for: .milliseconds(200))
        await model.lookAgainInNewColumns()
        host.fingerDragsForTest(across: -0.4 * width)
        try await Task.sleep(for: .milliseconds(200))
        host.fingerLiftsForTest()
        let back = await Self.waitFor(20) { abs(scroll.contentOffset.x - (start - width)) < 2 }
        #expect(back, "the page he swiped to is back: at \(scroll.contentOffset.x), not \(start - width)")
    }

    /// He pulls the page a little way back, holds it there and unfolds. The unfold puts back his place, so that pull is
    /// over: with the scroll view a spread off, his words are on the screen once he lifts (#1690). From a page 607 pt wide,
    /// so what is left of the page he pulled is more than half of the unfolded one.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aPullHeldThroughTheUnfoldIsOver() async throws {
        let rig = try await LastResortHostTests.rig("unfold-held-pull", inSlide: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = try await Self.halfWayIn(rig)
        let narrow = host.restoresPlacedForTest
        Self.unfold(rig, to: CGSize(width: 607, height: 951), pageTakesBack: false, screenLags: false)
        let ready = await Self.waitFor(90) { host.restoresPlacedForTest > narrow && model.keeper.reflowing == nil && !host.pageCoveredForTest }
        try #require(ready, "setup: the 607 pt page is placed")
        try await Task.sleep(for: .milliseconds(1300))
        host.losesReportsForTest = true
        defer { host.losesReportsForTest = false }
        host.fingerDownForTest(tellsTheModel: true)
        defer { host.fingerLiftsForTest() }
        host.fingerDragsForTest(across: -0.1 * (try Self.scrollView(host).bounds.width))
        try await Task.sleep(for: .milliseconds(300))

        var left = false
        let placed = host.restoresPlacedForTest
        host.lateLookStartsForTest = {
            guard !left, model.keeper.reflowing != nil else { return }
            left = Self.scrollBackASpread(host)
        }
        defer { host.lateLookStartsForTest = nil }
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false, screenLags: false)
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done && left, "the unfold's restore placed the page within 90 s, its scroll view moved off his words")
        try await Task.sleep(for: .milliseconds(200))
        host.fingerLiftsForTest()
        let holds = await Self.waitFor(20) { await Self.screenShows(words, host) == true }
        #expect(holds, "his words are on the screen")
    }

    /// A swipe of his, reported already, is still settling as he unfolds. The unfold's look isn't left to it: his page is
    /// put on the screen, though the scroll view was a spread off (#1690).
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aSwipeStillSettlingAsHeUnfoldsDoesNotStopTheLook() async throws {
        let rig = try await LastResortHostTests.rig("unfold-settling", inSlide: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = try await Self.halfWayIn(rig)
        host.fingerDownForTest(tellsTheModel: true)
        defer { host.fingerLiftsForTest() }
        host.fingerDragsForTest(across: try Self.scrollView(host).bounds.width)
        host.fingerLiftsForTest()
        let reported = await Self.waitFor(20) {
            model.dragsNotReported == 0 && model.keeper.anchor?.text.map { !$0.contains(words) } == true
        }
        try #require(reported, "setup: the page he swiped to was reported, and its words read")
        let his = try #require(model.keeper.anchor?.text?.trimmingCharacters(in: .whitespacesAndNewlines))
        // The swipe just reported, not another one: the model hears of no new touch.
        host.fingerDownForTest()
        host.fingerDragsForTest()
        host.fingerLiftsForTest(pageStillFollows: true)
        let placed = host.restoresPlacedForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false)
        let began = await Self.waitFor(20) { model.keeper.reflowing != nil || host.restoresPlacedForTest > placed }
        try #require(began, "the unfold's reflow began")
        host.fingerLiftsForTest()
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the unfold's restore placed the page within 90 s")
        #expect(model.anchorCheck.hasPrefix("anchor-visible"), "the look was left to a swipe already over: \(model.anchorCheck)")
        let shows = await Self.screenShows(his, host)
        #expect(shows == true, "the page he swiped to is on the screen")
    }

    enum InVerticalText: String, CaseIterable { case slides, stays, folds, slidesUnspaced }

    /// Vertical text scrolls sideways, and its words are read there as anywhere: a page that slides two screens on before
    /// the late look looks at it gets his words back, and one that stays is left where it is. A fold, to one page, has no late look (#1709).
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: InVerticalText.allCases)
    func anUnfoldKeepsHisWordsOnScreenInVerticalText(_ page: InVerticalText) async throws {
        let small = CGSize(width: 466, height: 678), large = CGSize(width: 951, height: 607)
        let slides = page == .slides || page == .slidesUnspaced
        let (rig, words) = try await Self.halfWayAcross("vertical-\(page.rawValue)", spaced: page != .slidesUnspaced)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        if page == .folds {
            let placed = host.restoresPlacedForTest
            Self.unfold(rig, to: large, pageTakesBack: false, screenLags: false)
            let open = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
            try #require(open, "setup: the unfold's restore placed the page within 90 s")
            try await Task.sleep(for: .seconds(1))
        }

        var lookedAt: CGFloat?, left: CGFloat?, strayed: CGFloat = 0, watch: NSKeyValueObservation?
        defer { watch?.invalidate() }
        host.beforeLateLookLooksForTest = {
            guard lookedAt == nil, let scroll = try? Self.scrollView(host) else { return }
            if slides {
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x - 2 * scroll.bounds.width, y: scroll.contentOffset.y), animated: false)
            }
            let stood = Self.into(scroll)
            left = stood
            watch = scroll.observe(\.contentOffset) { scroll, _ in
                MainActor.assumeIsolated { strayed = max(strayed, abs(Self.into(scroll) - stood)) }
            }
            lookedAt = await Self.across(words, host)
        }
        defer { host.beforeLateLookLooksForTest = nil }
        let placed = host.restoresPlacedForTest
        Self.unfold(rig, to: page == .folds ? small : large, pageTakesBack: false, screenLags: false)

        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the restore placed the page within 90 s")
        let scroll = try Self.scrollView(host)
        if page != .folds { try #require(lookedAt != nil, "setup: the late look looked at the screen") }
        if slides, let off = lookedAt {
            try #require(off < -scroll.bounds.width, "setup: the page slid until his words were \(off) pt across the screen")
        } else if let stood = left {
            #expect(strayed < 2, "a page already on his words, \(stood) pt in, moved by \(strayed) pt")
        }
        let measured = await Self.across(words, host)
        let start = try #require(measured)
        let letter = try await Self.letterWidth(host)
        #expect(start > -letter && start < scroll.bounds.width, "his words start \(start) pt across the screen, of \(scroll.bounds.width)")
        #expect(model.anchorCheck.hasPrefix("anchor-visible"), "his words are on the screen: \(model.anchorCheck)")
    }

    /// The page slides off his words as his thumb comes to rest on vertical text: it stays where it is under the thumb, and
    /// his words are back once he lifts it (#1709).
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aThumbRestingOnVerticalTextHoldsThePageAndThenHasHisWords() async throws {
        let (rig, words) = try await Self.halfWayAcross("vertical-thumb")
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        var held: CGFloat?
        host.beforeLateLookLooksForTest = {
            guard held == nil, let scroll = try? Self.scrollView(host) else { return }
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x - 2 * scroll.bounds.width, y: scroll.contentOffset.y), animated: false)
            host.fingerDownForTest(tellsTheModel: true)
            held = Self.into(scroll)
        }
        defer { host.beforeLateLookLooksForTest = nil; host.fingerLiftsForTest() }
        let placed = host.restoresPlacedForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false, screenLags: false)
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the unfold's restore ended within 90 s with his thumb down")
        let stood = try #require(held, "setup: his thumb came down in the late look")
        try await Task.sleep(for: .seconds(2))
        let scroll = try Self.scrollView(host)
        #expect(abs(Self.into(scroll) - stood) < 2, "the page moved under his thumb, from \(stood) to \(Self.into(scroll)) pt in")
        #expect(!model.anchorCheck.hasPrefix("anchor-visible"), "the check says \(model.anchorCheck) with his words off the screen")

        let letter = try await Self.letterWidth(host)
        host.fingerLiftsForTest()
        let back = await Self.waitFor(20) {
            guard let start = await Self.across(words, host) else { return false }
            return start > -letter && start < scroll.bounds.width
        }
        let start = await Self.across(words, host)
        #expect(back, "his words start \(String(describing: start)) pt across the screen, of \(scroll.bounds.width)")
        _ = await Self.waitFor(10) { model.anchorCheck.hasPrefix("anchor-visible") }
        #expect(model.anchorCheck.hasPrefix("anchor-visible"), "his words are on the screen: \(model.anchorCheck)")
    }

    /// The page never tells its scroll view's place: the look still ends, and words off the screen aren't called on it (#1709).
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aVerticalPageThatNeverHearsOfAMoveIsNotCalledHisPlace() async throws {
        let (rig, words) = try await Self.halfWayAcross("vertical-deaf")
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        var slid = false
        host.beforeLateLookLooksForTest = {
            guard !slid, let scroll = try? Self.scrollView(host) else { return }
            slid = true
            _ = await host.navigator.evaluateJavaScript(Self.deaf("scrollX"))
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x - 2 * scroll.bounds.width, y: scroll.contentOffset.y), animated: false)
        }
        defer { host.beforeLateLookLooksForTest = nil }
        let placed = host.restoresPlacedForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false, screenLags: false)
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the unfold's restore placed the page within 90 s")
        try #require(slid, "setup: the late look looked at the screen")
        let measured = await Self.across(words, host)
        let letter = try await Self.letterWidth(host)
        let start = try #require(measured), width = try Self.scrollView(host).bounds.width, shows = start > -letter && start < width
        #expect(shows || !model.anchorCheck.hasPrefix("anchor-visible"), "his words are \(start) pt across the screen: \(model.anchorCheck)")
    }

    /// A chapter in a book of vertical text is judged the way it scrolls: from its right, from its left, or down, with a
    /// table wider than the screen or none (#1709).
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: RightToLeftBook.Page.allCases)
    func aVerticalBooksPageAgreesTheWayItScrolls(_ page: RightToLeftBook.Page) async throws {
        let book = try await BookOpener.shared.open(try RightToLeftBook.writeVertical(page: page))
        let rig = try await LastResortHostTests.rig("vertical-agrees-\(page.rawValue)", of: book, inScroll: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        try #require(host.navigator.settings.verticalText, "setup: the book is set in vertical text")
        let scroll = try Self.scrollView(host), runsDown = page == .down || page == .downWithAWideTable
        let long = await Self.waitFor(30) {
            runsDown ? scroll.contentSize.height > 3 * scroll.bounds.height : scroll.contentSize.width > 3 * scroll.bounds.width
        }
        try #require(long, "setup: the chapter is \(scroll.contentSize) on a screen of \(scroll.bounds.size)")
        if page == .downWithAWideTable {
            try #require(scroll.contentSize.width > scroll.bounds.width + 1, "setup: the table is wider than the screen")
        }
        let web = try #require(ReaderHostController.webViewOnScreen(in: host.navigator.view))
        let still = await host.scrollsAgreeForTest(web)
        #expect(still.heardByThePage == true && still.heardByTheScrollView == true, "a still page at its start: \(still)")

        let axis = runsDown ? "scrollY" : "scrollX"
        let was = try await web.evaluateJavaScript(Self.deaf(axis)) as? Double
        let by = scroll.bounds.width * (page == .fromItsRight ? -1 : 1)
        let to = runsDown ? CGPoint(x: scroll.contentOffset.x, y: scroll.contentOffset.y + scroll.bounds.height)
            : CGPoint(x: scroll.contentOffset.x + by, y: scroll.contentOffset.y)
        scroll.setContentOffset(to, animated: false)
        let apart = await host.scrollsAgreeForTest(web)
        #expect(apart.heardByThePage == false, "a page a screen off its scroll view was said to agree")
        let now = try await web.evaluateJavaScript(Self.hears(axis)) as? Double
        try #require(now != nil && now != was, "setup: the page tells its own scroll again, \(String(describing: now))")
        let together = await host.scrollsAgreeForTest(web)
        #expect(together.heardByThePage == true && together.heardByTheScrollView == true, "a page that heard of its move: \(together)")
    }

    /// The page goes on answering `axis` as it is now, as a page does that has yet to hear of its scroll view's move.
    private static func deaf(_ axis: String) -> String {
        """
        (() => { const was = window.\(axis); window.gatefoldHears = Object.getOwnPropertyDescriptor(window, '\(axis)');
        Object.defineProperty(window, '\(axis)', { get: () => was, configurable: true }); return was; })()
        """
    }
    private static func hears(_ axis: String) -> String {
        "(() => { Object.defineProperty(window, '\(axis)', window.gatefoldHears); return window.\(axis); })()"
    }

    /// A book of vertical text half way into its chapter, and his words there.
    private static func halfWayAcross(_ name: String, spaced: Bool = true) async throws -> (LastResortHostTests.Rig, String) {
        let book = try await BookOpener.shared.open(try RightToLeftBook.writeVertical(spaced: spaced))
        let rig = try await LastResortHostTests.rig(name, of: book, inScroll: true)
        let model = rig.model, host = rig.host
        try #require(host.navigator.settings.verticalText, "setup: the book is set in vertical text")
        let chapter = try #require(host.navigator.currentLocation)
        await model.go(to: chapter.copy(locations: { $0.progression = 0.5 }, text: { $0 = Locator.Text() }), rememberBack: false)
        let along = await waitFor(30) { (try? scrollView(host)).map { into($0) > 2 * 466 } == true }
        try #require(along, "setup: the page went half way into the chapter")
        try await Task.sleep(for: .seconds(1))
        let captured = await model.captureAnchor()
        let words = try #require(captured?.text?.trimmingCharacters(in: .whitespacesAndNewlines), "his anchor has words")
        let measured = await across(words, host)
        let start = try #require(measured)
        let letter = try await letterWidth(host)
        try #require(start > -letter && start < 60, "his place is on the first line he sees, not \(start) pt across the screen, a letter being \(letter) pt wide")
        return (rig, words)
    }

    /// How far the screen's right side, where he starts reading, is into a chapter of vertical text.
    private static func into(_ scroll: UIScrollView) -> CGFloat { scroll.contentSize.width - scroll.bounds.width - scroll.contentOffset.x }

    /// How far his words start from the screen's right side, by the scroll view itself.
    private static func across(_ words: String, _ host: ReaderHostController) async -> CGFloat? {
        guard let at = await host.progression(of: words), let scroll = try? scrollView(host) else { return nil }
        return at * scroll.contentSize.width - into(scroll)
    }

    /// How wide a letter of the page's vertical text is. The screen's edge can cut a line: a word is on the screen while any
    /// of its first letter is.
    private static func letterWidth(_ host: ReaderHostController) async throws -> CGFloat {
        let web = try #require(ReaderHostController.webViewOnScreen(in: host.navigator.view))
        let width = try await web.evaluateJavaScript("""
        (() => { const r = document.createRange(), n = document.querySelector('p').firstChild;
        r.setStart(n, 0); r.setEnd(n, 1); return r.getBoundingClientRect().width; })()
        """) as? Double
        return CGFloat(try #require(width, "the page has a letter to measure"))
    }

    /// The reader names each book's language to Readium, which then sets a Japanese one across and left to right.
    private static func setInVerticalText(_ host: ReaderHostController) async -> Bool {
        var preferences = host.preferences
        preferences.readingProgression = .rtl
        preferences.verticalText = true
        host.navigator.submitPreferences(preferences)
        try? await Task.sleep(for: .seconds(1))
        return await waitFor(30) {
            host.navigator.settings.verticalText && !host.isLoadingChapter && host.navigator.currentLocation != nil
        }
    }

    /// A page of vertical text scrolls freely sideways, whatever turns his pages. A drag of less than half a screen takes
    /// it to another place, and a finger that only rests there doesn't (#1690).
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: [true, false])
    func aDragAcrossVerticalTextIsAMoveOfHis(_ drags: Bool) async throws {
        let book = try await BookOpener.shared.open(try RightToLeftBook.writeVertical())
        let rig = try await LastResortHostTests.rig("vertical-drag-\(drags)", of: book, inScroll: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let vertical = await Self.setInVerticalText(host)
        try #require(vertical, "setup: the book is set in vertical text")
        let chapter = try #require(host.navigator.currentLocation)
        await model.go(to: chapter.copy(locations: { $0.progression = 0.5 }, text: { $0 = Locator.Text() }), rememberBack: false)
        let along = await Self.waitFor(30) {
            (try? Self.scrollView(host)).map { $0.contentSize.width - $0.bounds.width - $0.contentOffset.x > 2 * 466 } == true
        }
        try #require(along, "setup: the page went half way into the chapter")
        try await Task.sleep(for: .seconds(1))

        // A report would make the place he scrolled to his own, with nothing left to count.
        host.losesReportsForTest = true
        defer { host.losesReportsForTest = false }
        let mark = host.dragMarkForALook
        host.fingerDownForTest()
        if drags { host.fingerDragsForTest(across: -0.4 * (try Self.scrollView(host).bounds.width)) }
        host.fingerLiftsForTest()
        let moved = await host.hisHandMovedThePage(since: mark, stillWanted: { true })
        #expect(moved == drags, "a finger that \(drags ? "scrolled 0.4 of a screen" : "only rested") was \(moved ? "" : "not ")taken for a move of his")
    }

    /// A Japanese picture book's fixed pages can be read, though Readium calls the book vertical text. The layout leaves
    /// another page on the screen under his resting thumb: it stays while he holds it, and his is back once he lifts (#1690).
    @Test(.timeLimit(.minutes(4)), .noPageCount)
    func aThumbLiftedFromAFixedJapanesePageHasHisPageBack() async throws {
        let book = try await BookOpener.shared.open(try FacingPagesBook.write(language: "ja", rightToLeft: true))
        let rig = try await LastResortHostTests.rig("fixed-japanese", of: book, inSlide: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let vertical = await Self.setInVerticalText(host)
        try #require(book.metadata.layout == .fixed && vertical, "setup: fixed pages, in a book set in vertical text")
        func page(_ number: Int) throws -> Locator {
            Locator(href: try #require(AnyURL(string: book.readingOrder[number].url().string)), mediaType: .xhtml, locations: .init(progression: 0))
        }
        let his = try page(3), another = try page(6)
        await model.go(to: his, rememberBack: false)
        let read = await Self.waitFor(30) { model.keeper.anchor?.text?.contains("page 3") == true && host.currentLocation?.href.string == his.href.string }
        try #require(read, "setup: his page was read, not \(model.keeper.anchor?.text ?? "nothing")")
        try await Task.sleep(for: .seconds(1))

        host.losesReportsForTest = true
        defer { host.losesReportsForTest = false }
        _ = await host.navigator.go(to: another, options: .init(animated: false))
        let left = await Self.waitFor(20) { await host.liveVisibleRange()?.text?.contains("page 6") == true }
        try #require(left, "setup: another page is on the screen")
        defer { host.fingerLiftsForTest() }
        host.fingerDownForTest()
        await model.lookAgainInNewColumns()
        try await Task.sleep(for: .milliseconds(500))
        let underHisThumb = await host.liveVisibleRange()?.text
        #expect(underHisThumb?.contains("page 6") == true, "the page moved under his thumb")
        host.fingerLiftsForTest()
        let back = await Self.waitFor(20) { await host.liveVisibleRange()?.text?.contains("page 3") == true }
        #expect(back, "his page is back once he lifts")
    }

    private static func unfoldAndSettle(_ rig: LastResortHostTests.Rig, to size: CGSize = CGSize(width: 951, height: 607)) async throws {
        let placed = rig.host.restoresPlacedForTest
        unfold(rig, to: size, pageTakesBack: false, screenLags: false)
        let done = await waitFor(90) {
            rig.host.restoresPlacedForTest > placed && rig.model.keeper.reflowing == nil && !rig.host.pageCoveredForTest
        }
        try #require(done, "the unfold's restore placed the page within 90 s")
    }

    private static func hisWords(_ model: ReaderModel) -> String? {
        model.keeper.anchor?.text?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The place saved for him comes to hold `words`. Just after a layout change a page is saved by where it is, without its
    /// words: then it is where his words are, which one saved part way through a pull is not.
    private static func saves(_ words: String?, _ model: ReaderModel) async -> Bool {
        guard let words else { return false }
        return await waitFor(10) {
            guard let kept = model.keptPlace else { return false }
            guard let saved = kept.text.highlight.map(ReaderJS.normalize)?.trimmingCharacters(in: .whitespacesAndNewlines), !saved.isEmpty else {
                guard hisWords(model) == words, let his = model.keeper.anchor, his.href == kept.href.string, let at = kept.locations.progression else { return false }
                return abs(at - his.progression) < 0.003
            }
            return words.contains(saved) || saved.contains(words)
        }
    }

    /// The first words of the page on the screen.
    private static func firstWords(_ host: ReaderHostController) async throws -> String {
        let read = await host.visibleRange()?.text
        let shown = try #require(read)
        let words = String(ReaderJS.normalize(shown).trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        try #require(words.count == 40, "setup: the page on the screen has words")
        return words
    }

    /// The layout moves the page this far, with no hand of his.
    private static func layoutMoves(_ host: ReaderHostController, across: CGFloat = 0, down: CGFloat = 0) throws {
        let scroll = try scrollView(host)
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x + across, y: scroll.contentOffset.y + down), animated: false)
    }

    /// Readium names the page on the screen.
    private static func reports(_ rig: LastResortHostTests.Rig) async throws {
        await rig.model.locationDidChange(try #require(rig.host.navigator.currentLocation))
    }

    /// The same, once Readium knows the page has moved from `before`: it hears of a page only once that has come to rest.
    private static func reportsOnceMoved(_ rig: LastResortHostTests.Rig, from before: Locator?) async throws {
        let moved = await waitFor(10) { rig.host.navigator.currentLocation?.locations.progression != before?.locations.progression }
        try #require(moved, "setup: Readium names the page on the screen")
        try await reports(rig)
    }

    /// His finger drags a page, rests while it is reported, and drags another without leaving the glass: the second page is
    /// his place too (#1726).
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: zip([true, false], [false, true]))
    func aSecondPageDraggedByTheSameFingerIsHisPlace(inSlide: Bool, justAfterTheUnfold: Bool) async throws {
        let rig = try await LastResortHostTests.rig("unfold-same-finger-\(inSlide)-\(justAfterTheUnfold)", inScroll: !inSlide, inSlide: inSlide)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        model.reflowReportWindow = justAfterTheUnfold ? 60 : 0
        let words = inSlide ? try await Self.halfWayIn(rig) : try await Self.halfWayDown(rig)
        try await Self.unfoldAndSettle(rig)
        host.fingerDownForTest(tellsTheModel: true)
        defer { host.fingerLiftsForTest() }
        let bounds = try Self.scrollView(host).bounds
        func dragsAPage() { host.fingerDragsForTest(across: inSlide ? bounds.width : 0, down: inSlide ? 0 : bounds.height) }
        func along() throws -> CGFloat { let at = try Self.scrollView(host).contentOffset; return inSlide ? at.x : at.y }
        let start = try along()
        dragsAPage()
        // Long enough for Readium to name the page he rests on.
        try await Task.sleep(for: .seconds(1))
        dragsAPage()
        try await Task.sleep(for: .seconds(1))
        host.fingerLiftsForTest()
        let second = await Self.waitFor(20) { model.dragsNotReported == 0 && Self.hisWords(model).map { $0 != words } == true }
        #expect(second, "the page he stopped at is his place")
        try await Task.sleep(for: .milliseconds(1300))
        #expect(abs(try along() - start - 2 * (inSlide ? bounds.width : bounds.height)) < 2, "he is two pages on")
        let now = try #require(Self.hisWords(model))
        let shows = inSlide ? await Self.screenShows(now, host) : await Self.showsDown(now, host)
        #expect(now != words && shows == true, "they are the words on the screen")
        let saved = await Self.saves(now, model)
        #expect(saved, "and the place saved")
    }

    /// The same, with the layout moving the page a spread on before the second page is reported: the page he ends on is his
    /// (#1726).
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aSecondPageTheLayoutMovesOnIsStillHis() async throws {
        let rig = try await LastResortHostTests.rig("unfold-same-finger-moved", inSlide: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        model.reflowReportWindow = 0
        let words = try await Self.halfWayIn(rig)
        try await Self.unfoldAndSettle(rig)
        let width = try Self.scrollView(host).bounds.width
        host.fingerDownForTest(tellsTheModel: true)
        defer { host.fingerLiftsForTest() }
        let start = try Self.scrollView(host).contentOffset.x
        host.fingerDragsForTest(across: width)
        // Long enough for Readium to name the page he rests on.
        try await Task.sleep(for: .seconds(1))
        host.losesReportsForTest = true
        defer { host.losesReportsForTest = false }
        host.fingerDragsForTest(across: width)
        try await Task.sleep(for: .milliseconds(300))
        try Self.layoutMoves(host, across: width)
        try await Task.sleep(for: .milliseconds(500))
        try await Self.reports(rig)
        host.fingerLiftsForTest()
        let second = await Self.waitFor(20) { Self.hisWords(model).map { $0 != words } == true }
        #expect(second, "the page he ended on is his place")
        try await Task.sleep(for: .milliseconds(1300))
        #expect(abs(try Self.scrollView(host).contentOffset.x - start - 3 * width) < 2, "he is still on it")
        let now = try #require(Self.hisWords(model))
        let onScreen = await Self.screenShows(now, host)
        #expect(onScreen == true, "its words are on the screen")
        let saved = await Self.saves(now, model)
        #expect(saved, "and are the place saved")
    }

    /// He pulls the page a little, unfolds with his finger still down, and the unfold leaves another page on the screen. Its
    /// report is the layout's: his words are back once he lifts, and still his place (#1727).
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: zip([true, false], [true, false]))
    func aPageReportedUnderAPullFromBeforeTheUnfoldIsNotHis(inSlide: Bool, justAfterTheUnfold: Bool) async throws {
        let rig = try await LastResortHostTests.rig("unfold-pull-reported-\(inSlide)-\(justAfterTheUnfold)", inScroll: !inSlide, inSlide: inSlide)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        model.reflowReportWindow = justAfterTheUnfold ? 60 : 0
        let words = inSlide ? try await Self.halfWayIn(rig) : try await Self.halfWayDown(rig)
        host.losesReportsForTest = true
        defer { host.losesReportsForTest = false }
        host.fingerDownForTest(tellsTheModel: true)
        defer { host.fingerLiftsForTest() }
        host.fingerDragsForTest(across: inSlide ? -0.1 * (try Self.scrollView(host).bounds.width) : 0, down: inSlide ? 0 : -12)
        try await Task.sleep(for: .milliseconds(300))
        try await Self.unfoldAndSettle(rig)
        let scroll = try Self.scrollView(host)
        if inSlide { try #require(Self.scrollBackASpread(host), "setup: the layout moves the page a spread back") } else {
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: scroll.contentOffset.y - 2 * scroll.bounds.height), animated: false)
        }
        try await Task.sleep(for: .milliseconds(500))
        try await Self.reports(rig)
        try await Task.sleep(for: .seconds(1))
        #expect(Self.hisWords(model) == words, "the layout's page isn't his place")
        host.fingerLiftsForTest()
        let holds = await Self.waitFor(20) { (inSlide ? await Self.screenShows(words, host) : await Self.showsDown(words, host)) == true }
        #expect(holds, "his words are on the screen")
        #expect(Self.hisWords(model) == words, "and still his place")
        let saved = await Self.saves(words, model)
        #expect(saved, "and the place saved")
    }

    enum ShortScroll: String, CaseIterable { case asItUnfolds, liftingBetween, touchingAgainAtOnce, namedAfterHeLifts, afterResting, beforeItIsNamed, rollingAfterResting }

    /// In Scroll his finger moves the page a line or a few, as the phone unfolds or after, and the layout takes it screens
    /// away. The page it brings isn't his (#1727, #1728).
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: ShortScroll.allCases)
    func aPageReportedUnderAShortScrollIsNotHis(_ scrolls: ShortScroll) async throws {
        let rig = try await LastResortHostTests.rig("unfold-short-scroll-\(scrolls)", inScroll: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        model.reflowReportWindow = scrolls == .namedAfterHeLifts ? 60 : 0
        // His finger has dragged nothing since he opened the book.
        let rests = [.afterResting, .beforeItIsNamed, .rollingAfterResting].contains(scrolls)
        let words = try await Self.halfWayDown(rig)
        host.losesReportsForTest = true
        defer { host.losesReportsForTest = false; host.fingerLiftsForTest() }
        if scrolls == .asItUnfolds {
            host.fingerDownForTest(tellsTheModel: true)
            host.fingerDragsForTest(down: -12)
            try await Task.sleep(for: .milliseconds(300))
        }
        let placed = host.restoresPlacedForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false, screenLags: false)
        if scrolls == .asItUnfolds {
            let began = await Self.waitFor(20) { model.keeper.reflowing != nil }
            try #require(began, "setup: the unfold began")
            host.fingerDragsForTest(down: -24)
        }
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil && !host.pageCoveredForTest }
        try #require(done, "the unfold's restore placed the page within 90 s")
        if scrolls != .asItUnfolds {
            try await Task.sleep(for: .milliseconds(1300))
            host.fingerDownForTest(tellsTheModel: true)
            if !rests { host.fingerDragsForTest(down: -60) }
        }
        try await Task.sleep(for: .milliseconds(300))
        try Self.layoutMoves(host, down: -2 * (try Self.scrollView(host).bounds.height))
        try await Task.sleep(for: .milliseconds(500))
        if scrolls != .beforeItIsNamed { try await Self.reports(rig) }
        if scrolls == .rollingAfterResting {
            // A look for his words waits for him to let go.
            await model.lookAgainInNewColumns()
            try #require(model.hisWordsAreBeingPlaced, "setup: the look waits for his hand")
            // Far enough to be measured, and no farther than it takes to tell a drag.
            host.fingerDragsForTest(down: -20)
        } else if scrolls != .asItUnfolds {
            for step in [-8, -20, -20] {
                if [.liftingBetween, .touchingAgainAtOnce].contains(scrolls) {
                    host.fingerLiftsForTest()
                    // At once: too soon for the page to be seen at rest with his hand off it.
                    if scrolls == .liftingBetween { try await Task.sleep(for: .milliseconds(100)) } else { await Task.yield() }
                    host.fingerDownForTest(tellsTheModel: true)
                }
                host.fingerDragsForTest(down: CGFloat(step))
                try await Task.sleep(for: .milliseconds(300))
                try await Self.reports(rig)
            }
        }
        try await Task.sleep(for: .seconds(1))
        #expect(Self.hisWords(model) == words, "the layout's page isn't his place")
        if scrolls == .namedAfterHeLifts { host.fingerDragsForTest(down: -20) }
        host.fingerLiftsForTest()
        if scrolls == .namedAfterHeLifts {
            try await Task.sleep(for: .milliseconds(300))
            try await Self.reports(rig)
        }
        let holds = await Self.waitFor(20) { await Self.showsDown(words, host) == true }
        #expect(holds, "his words are on the screen")
        #expect(Self.hisWords(model) == words, "and still his place")
        let saved = await Self.saves(words, model)
        #expect(saved, "and the place saved")
    }

    /// The layout takes the page away under a short scroll of his. He touches it again at once and scrolls more than half a
    /// screen the other way: where that scroll ends is his place, whatever the short one took off it.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aLongScrollBackAfterAShortOneIsHis() async throws {
        let rig = try await LastResortHostTests.rig("unfold-long-scroll-back", inScroll: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        model.reflowReportWindow = 0
        let words = try await Self.halfWayDown(rig)
        host.losesReportsForTest = true
        defer { host.losesReportsForTest = false; host.fingerLiftsForTest() }
        try await Self.unfoldAndSettle(rig)
        try await Task.sleep(for: .milliseconds(1300))
        let height = try Self.scrollView(host).bounds.height
        host.fingerDownForTest(tellsTheModel: true)
        host.fingerDragsForTest(down: -0.2 * height)
        try await Task.sleep(for: .milliseconds(300))
        try Self.layoutMoves(host, down: -2 * height)
        try await Task.sleep(for: .milliseconds(500))
        try await Self.reports(rig)
        #expect(Self.hisWords(model) == words, "the layout's page isn't his place")
        host.fingerLiftsForTest()
        await Task.yield()
        host.fingerDownForTest(tellsTheModel: true)
        host.fingerDragsForTest(down: 0.6 * height)
        try await Task.sleep(for: .milliseconds(300))
        try await Self.reports(rig)
        let his = try await Self.firstWords(host)
        try #require(!words.contains(his), "setup: he scrolled to other words")
        host.fingerLiftsForTest()
        let kept = await Self.waitFor(20) { Self.hisWords(model)?.contains(his) == true }
        #expect(kept, "where he scrolled to is his place")
        try await Task.sleep(for: .milliseconds(1300))
        let stays = await Self.showsDown(his, host)
        #expect(stays == true, "and stays on the screen")
    }

    enum ScrollAsTheyComeBack: String, CaseIterable { case asThePictureFades, touchedAsThePictureFades, asTheScreenIsRead, asTheyAreMeasured }

    /// In Scroll the layout takes the page away under a short scroll of his, and his words are put back once he lifts. A short
    /// scroll he makes from them at once, before the look that put them back has ended, is his.
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: zip(ScrollAsTheyComeBack.allCases, [true, false, true, false]))
    func aShortScrollMadeAsHisWordsComeBackIsHis(_ scrolls: ScrollAsTheyComeBack, twoPages: Bool) async throws {
        let rig = try await LastResortHostTests.rig("unfold-scroll-as-back-\(scrolls)-\(twoPages)", inScroll: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        model.reflowReportWindow = 0
        let words = try await Self.halfWayDown(rig)
        try await Self.unfoldAndSettle(rig, to: twoPages ? CGSize(width: 951, height: 607) : CGSize(width: 607, height: 951))
        try #require(host.showsTwoPages == twoPages, "setup: the layout's pages")
        try await Task.sleep(for: .milliseconds(1300))
        host.losesReportsForTest = true
        defer { host.losesReportsForTest = false; host.pictureFadesForTest = nil; host.beforeLateLookLooksForTest = nil; host.hisWordsAreMeasuredForTest = nil; host.fingerLiftsForTest() }
        host.fingerDownForTest(tellsTheModel: true)
        host.fingerDragsForTest(down: -60)
        try await Task.sleep(for: .milliseconds(300))
        try Self.layoutMoves(host, down: -2 * (try Self.scrollView(host).bounds.height))
        try await Task.sleep(for: .milliseconds(500))
        try await Self.reports(rig)
        try #require(Self.hisWords(model) == words, "setup: the layout's page isn't his place")
        var scrolledTo: CGFloat?, asTheyCameBack = false, wereUp = false
        func scrollsOn() async {
            guard scrolledTo == nil, let scroll = try? Self.scrollView(host) else { return }
            // Only the scroll he makes meanwhile is in question here, and not how soon the scroll view follows.
            wereUp = await Self.waitFor(scrolls == .asTheyAreMeasured ? 5 : 0) { await Self.showsDown(words, host) == true }
            asTheyCameBack = model.hisWordsAreBeingPlaced
            scrolledTo = scroll.contentOffset.y + 0.4 * scroll.bounds.height
            host.fingerDownForTest(tellsTheModel: true)
            if scrolls == .touchedAsThePictureFades { return }
            host.fingerDragsForTest(down: 0.4 * scroll.bounds.height)
            if scrolls == .asTheyAreMeasured { return }
            try? await Task.sleep(for: .milliseconds(300))
            try? await Self.reports(rig)
            host.fingerLiftsForTest()
        }
        switch scrolls {
        case .asTheScreenIsRead: host.beforeLateLookLooksForTest = scrollsOn
        case .asTheyAreMeasured: host.hisWordsAreMeasuredForTest = scrollsOn
        default: host.pictureFadesForTest = scrollsOn
        }
        host.fingerLiftsForTest()
        let scrolled = await Self.waitFor(20) { scrolledTo != nil }
        try #require(scrolled && asTheyCameBack, "setup: he scrolls while his words are being put back")
        #expect(wereUp, "his words are on the screen as he scrolls on from them")
        if scrolls == .touchedAsThePictureFades {
            try await Task.sleep(for: .milliseconds(500))
            host.fingerDragsForTest(down: 0.4 * (try Self.scrollView(host).bounds.height))
        }
        if [.touchedAsThePictureFades, .asTheyAreMeasured].contains(scrolls) {
            try await Task.sleep(for: .milliseconds(300))
            try await Self.reports(rig)
            host.fingerLiftsForTest()
        }
        let taken = await Self.waitFor(20) { Self.hisWords(model).map { $0 != words } == true }
        #expect(taken, "the words he scrolled to are his place")
        try await Task.sleep(for: .milliseconds(1300))
        let now = try #require(Self.hisWords(model)), at = try Self.scrollView(host).contentOffset.y, his = try #require(scrolledTo)
        #expect(abs(at - his) < 2, "the page stays where he scrolled it")
        let onScreen = await Self.showsDown(now, host)
        #expect(onScreen == true, "its words are on the screen")
        let saved = await Self.saves(now, model)
        #expect(saved, "and are the place saved")
    }

    /// In Scroll he drags a screen on as the phone unfolds, and that page is saved. The layout then moves it part of a screen
    /// with no hand of his: the page he scrolled to stays his place (#1727).
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aLayoutsPageAfterAScrollMadeInTheUnfoldIsNotHis() async throws {
        let rig = try await LastResortHostTests.rig("unfold-scroll-inside", inScroll: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        model.reflowReportWindow = 0
        let words = try await Self.halfWayDown(rig)
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false, screenLags: false)
        let began = await Self.waitFor(20) { model.keeper.reflowing != nil }
        try #require(began, "setup: the unfold began")
        host.fingerDownForTest(tellsTheModel: true)
        defer { host.fingerLiftsForTest() }
        host.fingerDragsForTest(down: 2 * (try Self.scrollView(host).bounds.height))
        try await Task.sleep(for: .milliseconds(100))
        try await Self.reports(rig)
        host.fingerLiftsForTest()
        let saved = await Self.waitFor(90) {
            model.keeper.reflowing == nil && !host.pageCoveredForTest && model.dragsNotReported == 0 && Self.hisWords(model).map { $0 != words } == true
        }
        try #require(saved, "setup: the page he scrolled to is his place")
        try await Task.sleep(for: .milliseconds(1300))
        let his = try #require(Self.hisWords(model))
        try Self.layoutMoves(host, down: 0.4 * (try Self.scrollView(host).bounds.height))
        try await Task.sleep(for: .milliseconds(500))
        try await Self.reports(rig)
        let holds = await Self.waitFor(20) { await Self.showsDown(his, host) == true }
        #expect(holds, "the words he scrolled to are on the screen")
        try await Task.sleep(for: .milliseconds(1300))
        #expect(Self.hisWords(model) == his, "and still his place")
    }

    /// Just after an unfold he pulls the page part of the way back, and the layout takes it a spread back. That page is
    /// reported, before he lets the pull spring back or after: it isn't his (#1728).
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: zip([(ofAPage: 0.3, beforeHeLifts: true), (ofAPage: 0.6, beforeHeLifts: true), (ofAPage: 0.6, beforeHeLifts: false)], [true, false, true]))
    func aLayoutsPageReportedUnderAPullThatSpringsBackIsNotHis(_ pull: (ofAPage: Double, beforeHeLifts: Bool), justAfterTheUnfold: Bool) async throws {
        let beforeHeLifts = pull.beforeHeLifts
        let rig = try await LastResortHostTests.rig("unfold-layouts-page-\(pull.ofAPage)-\(beforeHeLifts)-\(justAfterTheUnfold)", inSlide: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        model.reflowReportWindow = justAfterTheUnfold ? 60 : 0
        let words = try await Self.halfWayIn(rig)
        try await Self.unfoldAndSettle(rig)
        try await Task.sleep(for: .milliseconds(1300))
        host.losesReportsForTest = true
        defer { host.losesReportsForTest = false }
        let width = try Self.scrollView(host).bounds.width
        host.fingerDownForTest(tellsTheModel: true)
        defer { host.fingerLiftsForTest() }
        host.fingerDragsForTest(across: -pull.ofAPage * width)
        try await Task.sleep(for: .milliseconds(200))
        try #require(Self.scrollBackASpread(host), "setup: the layout moves the page a spread back")
        try await Task.sleep(for: .milliseconds(500))
        if beforeHeLifts {
            try await Self.reports(rig)
            // Named again a little farther on, by the same finger.
            host.fingerDragsForTest(across: -0.1 * width)
            try await Task.sleep(for: .milliseconds(200))
            try await Self.reports(rig)
            try await Task.sleep(for: .milliseconds(500))
            #expect(Self.hisWords(model) == words, "the layout's page isn't his place, named twice")
            host.fingerDragsForTest(across: 0.1 * width)
        }
        host.fingerDragsForTest(across: pull.ofAPage * width)
        try await Task.sleep(for: .milliseconds(200))
        host.fingerLiftsForTest()
        if !beforeHeLifts { try await Self.reports(rig) }
        let holds = await Self.waitFor(20) { await Self.screenShows(words, host) == true }
        #expect(holds, "his words are back on the screen")
        try await Task.sleep(for: .milliseconds(1300))
        #expect(Self.hisWords(model) == words, "and are still his place")
        let saved = await Self.saves(words, model)
        #expect(saved, "and the place saved")
    }

    /// He swipes a page, which is saved, then pulls it a little and lets it spring back as the layout takes it a spread back:
    /// the page he swiped to is on the screen, and his place (#1729).
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aPullThatSpringsBackAfterASavedSwipeKeepsTheSwipesPage() async throws {
        let rig = try await LastResortHostTests.rig("unfold-swipe-then-pull", inSlide: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        model.reflowReportWindow = 60
        let words = try await Self.halfWayIn(rig)
        try await Self.unfoldAndSettle(rig)
        let width = try Self.scrollView(host).bounds.width
        host.fingerDownForTest(tellsTheModel: true)
        defer { host.fingerLiftsForTest() }
        host.fingerDragsForTest(across: width)
        try await Task.sleep(for: .milliseconds(200))
        host.fingerLiftsForTest()
        let saved = await Self.waitFor(20) { model.dragsNotReported == 0 && Self.hisWords(model).map { $0 != words } == true }
        try #require(saved, "setup: the page he swiped to is his place")
        try await Task.sleep(for: .milliseconds(1300))
        let his = try #require(Self.hisWords(model))
        host.fingerDownForTest(tellsTheModel: true)
        host.fingerDragsForTest(across: -0.3 * width)
        // Long enough for Readium to name the page under the pull.
        try await Task.sleep(for: .seconds(1))
        try #require(Self.hisWords(model) == his, "setup: the words he swiped to are still his place")
        try #require(Self.scrollBackASpread(host), "setup: the layout moves the page a spread back")
        try await Task.sleep(for: .milliseconds(200))
        host.fingerDragsForTest(across: 0.3 * width)
        try await Task.sleep(for: .milliseconds(200))
        host.fingerLiftsForTest()
        let holds = await Self.waitFor(20) { await Self.screenShows(his, host) == true }
        #expect(holds, "the page he swiped to is on the screen")
        try await Task.sleep(for: .milliseconds(1300))
        #expect(Self.hisWords(model) == his, "and is still his place")
        let keeps = await Self.saves(his, model)
        #expect(keeps, "and the place saved")
    }

    /// He swipes back a page, then forward again in two drags, a report of the layout's having spent their touch: the page he
    /// returned to is his place (#1729).
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aSwipeInTwoDragsBackToThePageHeLeftIsHis() async throws {
        let rig = try await LastResortHostTests.rig("unfold-two-drags", inSlide: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        model.reflowReportWindow = 60
        let words = try await Self.halfWayIn(rig)
        try await Self.unfoldAndSettle(rig)
        let width = try Self.scrollView(host).bounds.width
        func drags(_ screens: CGFloat) async throws {
            host.fingerDownForTest(tellsTheModel: true)
            host.fingerDragsForTest(across: screens * width)
            try await Task.sleep(for: .milliseconds(200))
        }
        defer { host.fingerLiftsForTest() }
        try await drags(-1)
        host.fingerLiftsForTest()
        let back = await Self.waitFor(20) { model.dragsNotReported == 0 && Self.hisWords(model).map { $0 != words } == true }
        try #require(back, "setup: the page he swiped back to is his place")
        try await Task.sleep(for: .milliseconds(1300))
        let left = try #require(Self.hisWords(model))
        host.losesReportsForTest = true
        defer { host.losesReportsForTest = false }
        try await drags(0.7)
        host.fingerLiftsForTest()
        try await drags(0.3)
        // The layout names the page he left, as its own late report.
        await model.locationDidChange(try #require(model.lastReport))
        host.fingerLiftsForTest()
        try await Self.reports(rig)
        let taken = await Self.waitFor(20) { Self.hisWords(model).map { $0 != left } == true }
        #expect(taken, "the page he returned to is his place")
        let now = try #require(Self.hisWords(model))
        let shows = await Self.screenShows(now, host)
        #expect(shows == true, "its words are the ones on the screen")
        let saved = await Self.saves(now, model)
        #expect(saved, "and the place saved")
    }

    /// A drag while the loading sign is up moves nothing: the place the layout then brings isn't his.
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: [true, false])
    func aDragOnTheLoadingSignBringsNoPage(inSlide: Bool) async throws {
        let rig = try await LastResortHostTests.rig("unfold-loading-drag-\(inSlide)", inScroll: !inSlide, inSlide: inSlide)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        model.reflowReportWindow = 0
        _ = inSlide ? try await Self.halfWayIn(rig) : try await Self.halfWayDown(rig)
        try await Self.unfoldAndSettle(rig)
        try await Task.sleep(for: .milliseconds(1300))
        host.losesReportsForTest = true
        defer { host.losesReportsForTest = false }
        host.holdLoadingSignForTest(true)
        host.fingerDownForTest(tellsTheModel: true)
        host.fingerDragsForTest()
        try await Task.sleep(for: .milliseconds(200))
        host.fingerLiftsForTest()
        host.holdLoadingSignForTest(false)
        await model.locationDidChange(try #require(model.lastReport))
        try await Task.sleep(for: .seconds(1))
        // That report can read the same page's words from its top.
        let words = try #require(Self.hisWords(model))
        let bounds = try Self.scrollView(host).bounds
        try Self.layoutMoves(host, across: inSlide ? -bounds.width : 0, down: inSlide ? 0 : -2 * bounds.height)
        try await Task.sleep(for: .milliseconds(500))
        try await Self.reports(rig)
        let holds = await Self.waitFor(20) { (inSlide ? await Self.screenShows(words, host) : await Self.showsDown(words, host)) == true }
        #expect(holds, "his words are on the screen")
        #expect(Self.hisWords(model) == words, "and still his place")
        let saved = await Self.saves(words, model)
        #expect(saved, "and the place saved")
    }

    /// The layout brings a page under his finger, and he drags on to one of his own without lifting it: that one is his place.
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: [true, false])
    func aPageHeDragsToAfterALayoutsPageIsHis(inSlide: Bool) async throws {
        let rig = try await LastResortHostTests.rig("unfold-on-from-layouts-\(inSlide)", inScroll: !inSlide, inSlide: inSlide)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        model.reflowReportWindow = 0
        let words = inSlide ? try await Self.halfWayIn(rig) : try await Self.halfWayDown(rig)
        try await Self.unfoldAndSettle(rig)
        try await Task.sleep(for: .milliseconds(1300))
        host.losesReportsForTest = true
        defer { host.losesReportsForTest = false }
        let bounds = try Self.scrollView(host).bounds
        func drags(_ part: CGFloat) async throws {
            host.fingerDragsForTest(across: inSlide ? part * bounds.width : 0, down: inSlide ? 0 : part * bounds.height)
            try await Task.sleep(for: .milliseconds(300))
        }
        host.fingerDownForTest(tellsTheModel: true)
        defer { host.fingerLiftsForTest() }
        try await drags(0.3)
        try Self.layoutMoves(host, across: inSlide ? 2 * bounds.width : 0, down: inSlide ? 0 : 2 * bounds.height)
        try await Task.sleep(for: .milliseconds(500))
        try await Self.reports(rig)
        try await Task.sleep(for: .milliseconds(500))
        #expect(Self.hisWords(model) == words, "the layout's page isn't his place")
        // Down a chapter, in steps that each go less than half a screen.
        for part in inSlide ? [0.7] : [0.15, 0.15, 0.1] {
            try await drags(part)
            try await Self.reports(rig)
        }
        host.fingerLiftsForTest()
        let taken = await Self.waitFor(20) { Self.hisWords(model).map { $0 != words } == true }
        #expect(taken, "the page he dragged to is his place")
        let now = try #require(Self.hisWords(model))
        let onScreen = inSlide ? await Self.screenShows(now, host) : await Self.showsDown(now, host)
        #expect(onScreen == true, "its words are on the screen")
        let saved = await Self.saves(now, model)
        #expect(saved, "and are the place saved")
    }

    /// Just after an unfold he drags to a page, which is named, and the layout takes the page on under his finger, which
    /// drifts a little there: the page he reached is his place, and not the layout's.
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: [true, false])
    func aLayoutsPageAfterThePageHeReachedIsNotHis(inSlide: Bool) async throws {
        let rig = try await LastResortHostTests.rig("unfold-reached-then-layouts-\(inSlide)", inScroll: !inSlide, inSlide: inSlide)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        model.reflowReportWindow = 60
        let words = inSlide ? try await Self.halfWayIn(rig) : try await Self.halfWayDown(rig)
        try await Self.unfoldAndSettle(rig)
        host.losesReportsForTest = true
        defer { host.losesReportsForTest = false }
        let bounds = try Self.scrollView(host).bounds
        let unfolded = host.navigator.currentLocation
        host.fingerDownForTest(tellsTheModel: true)
        defer { host.fingerLiftsForTest() }
        host.fingerDragsForTest(across: inSlide ? bounds.width : 0, down: inSlide ? 0 : bounds.height)
        try await Self.reportsOnceMoved(rig, from: unfolded)
        let reached = await Self.waitFor(20) { model.pageHeReached != nil }
        try #require(reached, "setup: the words of the page he reached were read")
        let named = host.navigator.currentLocation
        let his = try await Self.firstWords(host)
        try #require(!words.contains(his), "setup: he dragged to another page")
        try Self.layoutMoves(host, across: inSlide ? 2 * bounds.width : 0, down: inSlide ? 0 : 2 * bounds.height)
        try await Self.reportsOnceMoved(rig, from: named)
        host.fingerDragsForTest(across: inSlide ? 0.1 * bounds.width : 0, down: inSlide ? 0 : 8)
        try await Task.sleep(for: .milliseconds(300))
        // Down the chapter Readium hasn't named where he drifted to, and the page is watched longer once he lifts.
        if inSlide { try await Self.reports(rig) }
        host.fingerDragsForTest(across: inSlide ? -0.1 * bounds.width : 0)
        host.fingerLiftsForTest()
        let holds = await Self.waitFor(20) { (inSlide ? await Self.screenShows(his, host) : await Self.showsDown(his, host)) == true }
        #expect(holds, "the words of the page he reached are on the screen")
        try await Task.sleep(for: .milliseconds(1300))
        #expect(Self.hisWords(model)?.contains(his) == true, "and are his place")
        let saved = await Self.saves(Self.hisWords(model), model)
        #expect(saved, "and the place saved")
    }

    /// A page is named on the way of a pull that he takes back before he lifts. What a layout brings afterwards isn't the rest
    /// of that pull, nor is the page he only passed put back in place of his own (#1728).
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: [0.6, 1])
    func aLayoutsPageAfterAPullTakenBackIsNotHis(pages: Double) async throws {
        let rig = try await LastResortHostTests.rig("unfold-taken-back-\(pages)", inSlide: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        model.reflowReportWindow = 0
        let words = try await Self.halfWayIn(rig)
        try await Self.unfoldAndSettle(rig)
        try await Task.sleep(for: .milliseconds(1300))
        let width = try Self.scrollView(host).bounds.width
        host.fingerDownForTest(tellsTheModel: true)
        defer { host.fingerLiftsForTest() }
        host.fingerDragsForTest(across: pages * width)
        let named = await Self.waitFor(20) { model.namedMidDrag != nil && (pages < 1 || model.pageHeReached != nil) }
        try #require(named, "setup: the page under his finger was named")
        host.losesReportsForTest = true
        defer { host.losesReportsForTest = false }
        host.fingerDragsForTest(across: -pages * width)
        try await Task.sleep(for: .milliseconds(300))
        host.fingerLiftsForTest()
        try await Task.sleep(for: .milliseconds(1300))
        try #require(Self.hisWords(model) == words, "setup: the pull he took back left his place alone")
        if pages == 1 {
            host.fingerDownForTest(tellsTheModel: true)
            host.fingerDragsForTest(across: 0.2 * width)
            try await Task.sleep(for: .milliseconds(200))
            try Self.layoutMoves(host, across: 2 * width)
            try await Task.sleep(for: .milliseconds(300))
            host.fingerDragsForTest(across: -0.2 * width)
            host.fingerLiftsForTest()
        } else {
            try Self.layoutMoves(host, across: 2 * width)
        }
        try await Task.sleep(for: .milliseconds(500))
        try await Self.reports(rig)
        let holds = await Self.waitFor(20) { await Self.screenShows(words, host) == true }
        #expect(holds, "his words are on the screen")
        try await Task.sleep(for: .milliseconds(1300))
        #expect(Self.hisWords(model) == words, "and still his place")
        let saved = await Self.saves(words, model)
        #expect(saved, "and the place saved")
    }

    /// He scrolls as the phone unfolds, and on to another place with the same finger. A layout takes the page from under it: the
    /// place he reached last is his, not the one he unfolded at (#1726).
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aPlaceReachedAfterTheUnfoldInOneScrollIsHis() async throws {
        let rig = try await LastResortHostTests.rig("unfold-one-scroll", inScroll: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = try await Self.halfWayDown(rig)
        host.fingerDownForTest(tellsTheModel: true)
        defer { host.fingerLiftsForTest() }
        host.fingerDragsForTest(down: 2 * (try Self.scrollView(host).bounds.height))
        let named = await Self.waitFor(20) { model.namedMidDrag != nil }
        try #require(named, "setup: the place he dragged to was reported")
        try await Self.unfoldAndSettle(rig)
        try await Task.sleep(for: .seconds(1))
        let atTheUnfold = try await Self.firstWords(host)
        host.losesReportsForTest = true
        defer { host.losesReportsForTest = false }
        let height = try Self.scrollView(host).bounds.height
        host.fingerDragsForTest(down: height)
        try await Task.sleep(for: .milliseconds(300))
        try await Self.reports(rig)
        let reached = await Self.waitFor(20) { model.pageHeReached != nil }
        try #require(reached, "setup: the words of the place he reached were read")
        let his = try await Self.firstWords(host)
        try #require(his != atTheUnfold && !words.contains(his), "setup: he scrolled on")
        try Self.layoutMoves(host, down: 2 * height)
        try await Task.sleep(for: .milliseconds(500))
        try await Self.reports(rig)
        host.fingerLiftsForTest()
        let holds = await Self.waitFor(20) { await Self.showsDown(his, host) == true }
        #expect(holds, "the place he reached last is on the screen")
        try await Task.sleep(for: .milliseconds(1300))
        #expect(Self.hisWords(model)?.contains(his) == true, "and is his place")
    }
}
