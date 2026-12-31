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
        try await Task.sleep(for: .seconds(2))
        #expect(host.lateLookMovesForTest == moves, "the late look moved the scroll view under his drag")
        #expect(host.screenNow()?.scrollLeft == under, "the page moved under his drag, from \(under ?? -1) to \(host.screenNow()?.scrollLeft ?? -1)")

        if turns { host.turnByDragForTest() } else { host.liftDragForTest() }
        let settled = await Self.waitFor(60) { !host.isTurningForTest && model.keeper.reflowing == nil }
        try #require(settled, "his drag ended and so did the reflow")
        if turns {
            let landed = try #require(host.screenNow()?.scrollLeft)
            try await Task.sleep(for: .seconds(3))
            #expect(host.screenNow()?.scrollLeft == landed, "the page he turned to stays")
            let shows = await Self.screenShows(words, host)
            #expect(shows == false, "he turned away from his words, and stays there")
        } else {
            let holds = await Self.waitFor(10) { await Self.screenShows(words, host) == true }
            #expect(holds, "his words are back on the scroll view's spread")
            try await Task.sleep(for: .seconds(2))
            let stays = await Self.screenShows(words, host)
            #expect(stays == true, "his words stay there")
            #expect(model.anchorCheck.hasPrefix("anchor-visible"), "his words are on the screen: \(model.anchorCheck)")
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
        try await Task.sleep(for: .seconds(3))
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
        /// A drag past half the screen that springs back.
        case springsBack
        /// A finger that only rests, while the page moves and is laid out again under it.
        case rests
        /// The page takes the move back during the look's last read, and his drag begins then.
        case dragsDuringTheLastRead
        /// His finger comes down in the waits before the scroll view is moved.
        case landsBeforeTheMove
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
            let drag: CGFloat = hand == .springsBack ? 0.6 * scroll.bounds.width : hand == .dragsDuringTheLastRead ? 20 : 0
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
        case .springsBack, .rests:
            host.afterLateLookMoveForTest = { _ in if !came { _ = Self.scrollBackASpread(host); touch() } }
        case .dragsDuringTheLastRead:
            host.lateLookReadForTest = { read, _ in
                if !came { _ = Self.scrollBackASpread(host); touch() }
                return read
            }
        case .landsBeforeTheMove:
            host.beforeLateLookLooksForTest = { host.afterTheScreenTookThePagesWidthForTest = touch }
        }
        defer {
            host.afterLateLookMoveForTest = nil
            host.lateLookReadForTest = nil
            host.beforeLateLookLooksForTest = nil
            host.afterTheScreenTookThePagesWidthForTest = nil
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
        try await Task.sleep(for: .seconds(2))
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
        try await Task.sleep(for: .seconds(2))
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
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: Turn.allCases)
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
        try await Task.sleep(for: .seconds(2))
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
        try await Task.sleep(for: .seconds(3))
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
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: Turn.allCases)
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
        try await Task.sleep(for: .seconds(4))
        #expect(abs(scroll.contentOffset.x - tapped - width) < width / 2, "the page he turned to stays, at \(scroll.contentOffset.x)")
        let shows = await Self.screenShows(words, host)
        #expect(shows == false, "the page he turned to stays")
    }

    /// Columns land late in the middle of his swipe, and the page he swipes to is slow to be reported: it stays, though the
    /// page was slow to follow his finger (#1690).
    enum Follows: CaseIterable { case atOnce, late, onceHeLetsGo, asTheChapterGrows }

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
        try await Task.sleep(for: .seconds(2))

        let scroll = try Self.scrollView(host)
        let width = scroll.bounds.width
        host.losesReportsForTest = true
        defer { host.losesReportsForTest = false; host.fingerLiftsForTest() }
        host.fingerDownForTest()
        let slow = follows == .late || follows == .onceHeLetsGo
        host.pageIsSlowToFollowForTest = slow
        host.fingerDragsForTest(across: slow ? 0 : 40)
        await model.lookAgainInNewColumns()
        if slow {
            try await Task.sleep(for: .milliseconds(400))
            if follows == .onceHeLetsGo {
                host.fingerLiftsForTest(pageStillFollows: true)
                try await Task.sleep(for: .milliseconds(100))
            }
            host.pageIsSlowToFollowForTest = false
        }
        if follows == .asTheChapterGrows {
            // The page keeps its offset, and its old place moves on by more than the drag does meanwhile.
            for _ in 0..<3 {
                try await Task.sleep(for: .milliseconds(150))
                let length = scroll.contentSize.width
                scroll.contentSize.width = length * (1 + width * 0.4 / max(scroll.contentOffset.x, width))
                host.fingerDragsForTest(across: (width - 40) / 3)
            }
        } else {
            host.fingerDragsForTest(across: slow ? width : width - 40)
        }
        // Long enough for the drag to be seen under way.
        try await Task.sleep(for: .milliseconds(150))
        let his = scroll.contentOffset.x
        host.fingerLiftsForTest()
        try await Task.sleep(for: .seconds(4))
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
        try #require(model.dragsNotReported == 1, "setup: the pull brought no report")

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
        case rests, restsAfterOverlappingReads, restsAfterAnEarlierRead, restsOnASecondPage, dragsOn, finishesTheSwipe, finishesFromLess, springsBack, springsBackAndIsReported
        var first: CGFloat {
            switch self {
            case .rests, .restsAfterOverlappingReads, .restsAfterAnEarlierRead, .restsOnASecondPage, .dragsOn: 1
            case .finishesTheSwipe, .springsBack, .springsBackAndIsReported: 0.6
            case .finishesFromLess: 0.4
            }
        }
        var then: CGFloat {
            switch self {
            case .rests, .restsAfterOverlappingReads, .restsAfterAnEarlierRead, .restsOnASecondPage: 0
            case .dragsOn: 1
            case .finishesTheSwipe: 0.4
            case .finishesFromLess: 0.6
            case .springsBack, .springsBackAndIsReported: -0.6
            }
        }
    }

    /// He swiped, the page was reported, and his finger never left the glass. The page he swiped to is his place: a late
    /// layout that takes it a spread back has it put back once he lifts. A page he drags to after the report stays (#1690).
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
        try await Task.sleep(for: .seconds(2))

        let scroll = try Self.scrollView(host)
        let width = scroll.bounds.width, start = scroll.contentOffset.x
        host.fingerDownForTest(tellsTheModel: true)
        defer { host.fingerLiftsForTest() }
        host.fingerDragsForTest(across: width * after.first)
        // Part way, the words read can still be the page's he is leaving.
        let reported = await Self.waitFor(20) {
            model.dragsNotReported == 0 && (after.first < 1 || model.keeper.anchor?.text.map { !$0.contains(words) } == true)
        }
        try #require(reported, "setup: the page he swiped to was reported, and its words read")
        try await Task.sleep(for: .seconds(1))
        var his = try #require(model.keeper.anchor?.text?.trimmingCharacters(in: .whitespacesAndNewlines))
        host.losesReportsForTest = true
        defer { host.losesReportsForTest = false }
        if [.restsOnASecondPage, .restsAfterOverlappingReads, .restsAfterAnEarlierRead].contains(after) {
            let first = his
            host.fingerDragsForTest(across: width)
            try await Task.sleep(for: .milliseconds(300))
            let earlier = after == .restsAfterAnEarlierRead ? host.hisPlaceIsBeingRead() : nil
            async let one: ReadingAnchor? = model.captureAnchor()
            async let other: ReadingAnchor? = after == .restsAfterOverlappingReads ? model.captureAnchor() : nil
            let taken = await (one, other)
            try #require(taken.0 != nil && (after != .restsAfterOverlappingReads || taken.1 != nil), "setup: the second page's words were taken")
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
            try await Task.sleep(for: .seconds(4))
            #expect(abs(scroll.contentOffset.x - start - width * (after.first + after.then)) < 2, "the page he dragged to stays")
            if after == .springsBackAndIsReported {
                // Told late, once the look after he let go is over.
                host.losesReportsForTest = false
                try #require(model.landingChecks < 3, "setup: a report still has his words looked for")
                await model.locationDidChange(try #require(host.navigator.currentLocation))
                try await Task.sleep(for: .seconds(3))
                #expect(abs(scroll.contentOffset.x - start) < 2, "the page he let go of stays once it is reported")
            }
        }
    }

    enum Held: CaseIterable { case still, rolls, asTheLayoutNudges, liftsAsTheLayoutMoves }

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
        host.fingerDragsForTest(down: 2 * (try Self.scrollView(host).bounds.height))
        let reported = await Self.waitFor(20) {
            model.dragsNotReported == 0 && model.keeper.anchor?.text.map { !$0.contains(words) } == true
        }
        try #require(reported, "setup: the place he dragged to was reported, and its words read")
        let his = try #require(model.keeper.anchor?.text?.trimmingCharacters(in: .whitespacesAndNewlines))

        var left = false
        let placed = host.restoresPlacedForTest
        host.lateLookStartsForTest = {
            guard !left, model.keeper.reflowing != nil, let scroll = try? Self.scrollView(host) else { return }
            left = true
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: scroll.contentOffset.y - 2 * scroll.bounds.height), animated: false)
        }
        defer { host.lateLookStartsForTest = nil }
        Self.unfold(rig, to: CGSize(width: 951, height: 607), pageTakesBack: false, screenLags: false)
        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done && left, "the unfold's restore placed the page within 90 s, its scroll view moved off his words")
        let scroll = try Self.scrollView(host)
        func layoutMoves(_ down: CGFloat) {
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: scroll.contentOffset.y + down), animated: false)
        }
        if finger == .rolls { host.fingerDragsForTest(down: 2) }
        if finger == .asTheLayoutNudges { layoutMoves(8) }
        try await Task.sleep(for: .milliseconds(200))
        host.fingerLiftsForTest()
        if finger == .liftsAsTheLayoutMoves { layoutMoves(-scroll.bounds.height) }
        let holds = await Self.waitFor(20) { await Self.showsDown(his, host) == true }
        #expect(holds, "the place he dragged to is on the screen")
        #expect(model.keeper.anchor?.text?.contains(his.prefix(40)) == true, "and is still his place")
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
        let reported = await Self.waitFor(20) { model.dragsNotReported == 0 }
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
        let reported = await Self.waitFor(20) { model.dragsNotReported == 0 }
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
            try await Task.sleep(for: .seconds(2))
            #expect(model.keeper.anchor?.text?.contains(words) == true, "and are still his place")
            let stay = await Self.screenShows(words, host)
            #expect(stay == true, "and stay there")
        } else {
            try await Task.sleep(for: .seconds(4))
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
        try await Task.sleep(for: .seconds(2))

        let scroll = try Self.scrollView(host)
        let width = scroll.bounds.width, start = scroll.contentOffset.x
        let before = model.keeper.anchor?.text
        host.fingerDownForTest(tellsTheModel: true)
        defer { host.fingerLiftsForTest() }
        host.fingerDragsForTest(across: -0.6 * width)
        let reported = await Self.waitFor(20) { model.dragsNotReported == 0 && model.keeper.anchor?.text != before }
        try #require(reported, "setup: the page coming in was reported, and its words read")
        try await Task.sleep(for: .seconds(1))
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
        try await Task.sleep(for: .seconds(2))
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
        let reported = await Self.waitFor(20) {
            model.dragsNotReported == 0 && model.keeper.anchor?.text.map { !$0.contains(words) } == true
        }
        try #require(reported, "setup: the page he swiped to was reported, and its words read")
        let his = try #require(model.keeper.anchor?.text?.trimmingCharacters(in: .whitespacesAndNewlines))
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
    /// the late look looks at it gets his words back, and one that stays is left where it is (#1709).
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
        let off = try #require(lookedAt, "setup: the late look looked at the screen")
        let scroll = try Self.scrollView(host)
        if slides {
            try #require(off < -scroll.bounds.width, "setup: the page slid until his words were \(off) pt across the screen")
        } else {
            let stood = try #require(left)
            #expect(strayed < 2, "a page already on his words, \(stood) pt in, moved by \(strayed) pt")
        }
        let measured = await Self.across(words, host)
        let start = try #require(measured)
        #expect(start > -20 && start < scroll.bounds.width, "his words start \(start) pt across the screen, of \(scroll.bounds.width)")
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

        host.fingerLiftsForTest()
        let back = await Self.waitFor(20) {
            guard let start = await Self.across(words, host) else { return false }
            return start > -20 && start < scroll.bounds.width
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
        let start = try #require(measured), shows = start > -20 && start < (try Self.scrollView(host)).bounds.width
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
        try #require(start > -20 && start < 60, "his place is on the first line he sees, not \(start) pt across the screen")
        return (rig, words)
    }

    /// How far the screen's right side, where he starts reading, is into a chapter of vertical text.
    private static func into(_ scroll: UIScrollView) -> CGFloat { scroll.contentSize.width - scroll.bounds.width - scroll.contentOffset.x }

    /// How far his words start from the screen's right side, by the scroll view itself.
    private static func across(_ words: String, _ host: ReaderHostController) async -> CGFloat? {
        guard let at = await host.progression(of: words), let scroll = try? scrollView(host) else { return nil }
        return at * scroll.contentSize.width - into(scroll)
    }

    /// A page of vertical text scrolls freely sideways, whatever turns his pages. A drag of less than half a screen takes
    /// it to another place, and a finger that only rests there doesn't (#1690).
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: [true, false])
    func aDragAcrossVerticalTextIsAMoveOfHis(_ drags: Bool) async throws {
        let book = try await BookOpener.shared.open(try RightToLeftBook.writeVertical())
        let rig = try await LastResortHostTests.rig("vertical-drag-\(drags)", of: book, inScroll: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        try #require(host.navigator.settings.verticalText, "setup: the book is set in vertical text")
        let chapter = try #require(host.navigator.currentLocation)
        await model.go(to: chapter.copy(locations: { $0.progression = 0.5 }, text: { $0 = Locator.Text() }), rememberBack: false)
        let along = await Self.waitFor(30) {
            (try? Self.scrollView(host)).map { $0.contentSize.width - $0.bounds.width - $0.contentOffset.x > 2 * 466 } == true
        }
        try #require(along, "setup: the page went half way into the chapter")
        try await Task.sleep(for: .seconds(1))

        let mark = host.dragMarkForALook
        host.fingerDownForTest()
        if drags { host.fingerDragsForTest(across: -0.4 * (try Self.scrollView(host).bounds.width)) }
        host.fingerLiftsForTest()
        let moved = await host.hisHandMovedThePage(since: mark, stillWanted: { true })
        #expect(moved == drags, "a finger that \(drags ? "scrolled 0.4 of a screen" : "only rested") was \(moved ? "" : "not ")taken for a move of his")
    }

    /// A Japanese picture book's fixed pages can be read, though Readium calls the book vertical text. The layout leaves
    /// another page on the screen under his resting thumb: it stays while he holds it, and his is back once he lifts (#1690).
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: [false, true])
    func aThumbLiftedFromAFixedJapanesePageHasHisPageBack(duringTheLook: Bool) async throws {
        let book = try await BookOpener.shared.open(try FacingPagesBook.write(language: "ja", rightToLeft: true))
        let rig = try await LastResortHostTests.rig("fixed-japanese-\(duringTheLook)", of: book, inSlide: true)
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        try #require(book.metadata.layout == .fixed && host.navigator.settings.verticalText, "setup: fixed pages, in a book set in vertical text")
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
        if duringTheLook {
            let look = Task { await model.lookAgainInNewColumns() }
            await Task.yield()
            host.fingerDownForTest(tellsTheModel: true)
            await look.value
        } else {
            host.fingerDownForTest()
            await model.lookAgainInNewColumns()
        }
        try await Task.sleep(for: .milliseconds(500))
        let underHisThumb = await host.liveVisibleRange()?.text
        #expect(underHisThumb?.contains("page 6") == true, "the page moved under his thumb")
        host.fingerLiftsForTest()
        let back = await Self.waitFor(20) { await host.liveVisibleRange()?.text?.contains("page 3") == true }
        #expect(back, "his page is back once he lifts")
    }
}
