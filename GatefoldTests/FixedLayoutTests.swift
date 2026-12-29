import Foundation
import GatefoldCore
import ReadiumNavigator
import ReadiumShared
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// gatefold#75: a fixed-layout book, shown two pages at a time in a window wider than it is tall, on the real reader.
/// Readium names only the first page of a pair, and the app's own scripts never ran on either.
@MainActor @Suite(.serialized, .oneHostAtATime) struct FixedLayoutTests {
    @MainActor private struct Shown {
        let window: UIWindow
        let model: ReaderModel
        let host: ReaderHostController
        func page(_ n: Int) throws -> Locator {
            let link = model.publication.readingOrder[n - 1]
            return Locator(href: link.url(), mediaType: link.mediaType ?? .xhtml, locations: .init(progression: 0))
        }
        func anchor(_ n: Int, at progression: Double = 0) throws -> ReadingAnchor {
            ReadingAnchor(href: try page(n).href.string, progression: progression, text: nil)
        }
        /// The page kept for the next open, as its file.
        var saved: String? { model.keptPlace?.href.string }
        var pages: [String] { host.navigator.viewport?.resources.map(\.href.string) ?? [] }
        func end() {
            model.close()
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
            window.isHidden = true
        }
    }

    /// A rotation as UIKit tells a view controller of it, already over.
    @MainActor private final class Turned: NSObject, UIViewControllerTransitionCoordinator {
        let isAnimated = false, isInterruptible = false, isInteractive = false, initiallyInteractive = false, isCancelled = false
        let presentationStyle = UIModalPresentationStyle.none, completionCurve = UIView.AnimationCurve.linear
        let transitionDuration: TimeInterval = 0, percentComplete: CGFloat = 1, completionVelocity: CGFloat = 1
        let targetTransform = CGAffineTransform.identity, containerView = UIView()
        func viewController(forKey key: UITransitionContextViewControllerKey) -> UIViewController? { nil }
        func view(forKey key: UITransitionContextViewKey) -> UIView? { nil }
        func animate(alongsideTransition animation: ((any UIViewControllerTransitionCoordinatorContext) -> Void)?,
                     completion: ((any UIViewControllerTransitionCoordinatorContext) -> Void)? = nil) -> Bool {
            animation?(self)
            completion?(self)
            return true
        }
        func animateAlongsideTransition(in view: UIView?, animation: ((any UIViewControllerTransitionCoordinatorContext) -> Void)?,
                                        completion: ((any UIViewControllerTransitionCoordinatorContext) -> Void)? = nil) -> Bool {
            animate(alongsideTransition: animation, completion: completion)
        }
        func notifyWhenInteractionEnds(_ handler: @escaping (any UIViewControllerTransitionCoordinatorContext) -> Void) {}
        func notifyWhenInteractionChanges(_ handler: @escaping (any UIViewControllerTransitionCoordinatorContext) -> Void) {}
    }

    /// The searches Contents jumps have started for their entry's place inside the file.
    @MainActor private final class Searches { var count = 0 }

    private func shown(_ size: CGSize, rightToLeft: Bool = false, leftAt saved: Locator? = nil) async throws -> Shown {
        let file = URL.temporaryDirectory.appending(path: "fixed-\(UUID().uuidString).epub")
        try FixedLayoutBook.epub(rightToLeft: rightToLeft).write(to: file)
        let publication = try await BookOpener.shared.open(file)
        try #require(publication.metadata.layout == .fixed)
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        let app = AppModel(sync: FakeSyncService(), libraryRoot: URL.temporaryDirectory.appending(path: "fixed-\(UUID().uuidString)"))
        await app.library.merge([CloudBook(fastHash: "fixed", name: "fixed.epub", title: "Fixed")])
        if let saved {
            let json = try saved.jsonString()
            app.library.update("fixed") { $0.locatorJSON = json }
        }
        let model = ReaderModel(book: try #require(app.library.book("fixed")), publication: publication, app: app)
        let host = try #require(model.hostController)
        root.addChild(host)
        host.view.frame = root.view.bounds
        root.view.addSubview(host.view)
        host.didMove(toParent: root)
        // A reopen keeps its cover until the window's layout has come and his place is on screen, which waits for the load.
        if saved != nil {
            model.updateLayout(ReaderLayoutResolver.resolve(.init(containerSize: size)), reason: .posture)
            Task { await model.load() }
        }
        let up = HangGuard()
        while !model.pageReady, !up.hasPassed { try await Task.sleep(for: .milliseconds(100)) }
        try #require(model.pageReady, "the book's first page came up")
        return Shown(window: window, model: model, host: host)
    }

    /// The page read until it holds `anchor`, or 40 reads: Readium's report follows its go by a beat.
    private func range(_ shown: Shown, holding anchor: ReadingAnchor) async throws -> VisibleRange? {
        var range: VisibleRange?
        for _ in 0..<40 {
            range = await shown.host.pageRange()
            if range?.contains(anchor) == true { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        return range
    }

    /// A Contents entry that names an element inside `page`, as many books' do.
    private func entry(_ shown: Shown, inside page: Int) -> TOCEntry {
        let file = shown.model.publication.readingOrder[page - 1]
        return TOCEntry(id: 900, title: "Inside page \(page)", level: 0, link: ReadiumShared.Link(href: file.href + "#words", mediaType: file.mediaType), progression: 0)
    }

    private func go(_ shown: Shown, to page: Int) async throws {
        let to = try shown.page(page), sent = HangGuard()
        // Readium refuses a go while its navigator is busy.
        while await !shown.host.go(to: to), !sent.hasPassed { try await Task.sleep(for: .milliseconds(100)) }
    }

    /// A jump to the right-hand page of a pair has landed once the pair is on screen, wherever in the page it was aimed.
    @Test func aRightHandPageOnScreenHoldsItsPlace() async throws {
        let shown = try await shown(CGSize(width: 1200, height: 800))
        defer { shown.end() }
        try await go(shown, to: 5)
        let range = try await range(shown, holding: shown.anchor(5))
        let named = shown.host.navigator.currentLocation?.href.string, his = shown.host.currentLocation?.href.string
        let (three, four, five, six) = (try shown.anchor(3), try shown.anchor(4), try shown.anchor(5), try shown.anchor(6))
        let inside = try shown.anchor(5, at: 0.6)
        #expect(named == four.href, "Readium names the left page")
        #expect(his == five.href, "his page is the one the jump landed on")
        #expect(range?.contains(five) == true, "the right-hand page, \(String(describing: range))")
        #expect(range?.contains(inside) == true, "a place inside the right-hand page")
        #expect(range?.contains(four) == true, "the left-hand page")
        #expect(range?.contains(three) != true, "the page before the pair")
        #expect(range?.contains(six) != true, "the page after the pair")
    }

    /// An entry inside a painted page is that page, on screen as soon as it is up. The jump looked for the entry's place in
    /// the page Readium names, the left one, so to a right-hand page it searched until its reads ran out.
    @Test(arguments: [false, true]) func aContentsEntryInsideAPageIsThatPage(onItsSide: Bool) async throws {
        let shown = try await shown(onItsSide ? CGSize(width: 1200, height: 800) : CGSize(width: 800, height: 1200))
        defer { shown.end() }
        let searches = Searches()
        shown.model.entrySearchForTest = { searches.count += 1 }
        await shown.model.go(to: entry(shown, inside: 5))
        let range = try await range(shown, holding: shown.anchor(5))
        let five = try shown.anchor(5)
        #expect(range?.contains(five) == true, "on screen: \(String(describing: range))")
        #expect(searches.count == 0, "the jump looked for a place in the page")
    }

    /// One page at a time, a page holds its own places and its partner's is off screen.
    @Test func aPageOnItsOwnHoldsOnlyItsOwnPlaces() async throws {
        let shown = try await shown(CGSize(width: 800, height: 1200))
        defer { shown.end() }
        try await go(shown, to: 5)
        let range = try await range(shown, holding: shown.anchor(5))
        let (partner, inside) = (try shown.anchor(4), try shown.anchor(5, at: 0.6))
        #expect(range?.contains(inside) == true, "\(String(describing: range))")
        #expect(range?.contains(partner) != true)
    }

    /// The app's helpers run on a fixed-layout page: Readium quotes a script inside a JavaScript template there, where
    /// the `${` in one of them ended every script in a syntax error.
    @Test func theAppsHelpersRunOnThesePages() async throws {
        let shown = try await shown(CGSize(width: 800, height: 1200))
        defer { shown.end() }
        let went = await shown.host.navigator.evaluateJavaScript(ReaderJS.install)
        if case let .failure(error) = went { Issue.record("the helpers didn't run: \(error)") }
        let words = await shown.host.visibleRange()?.text
        #expect(words?.contains("A red door") == true, "the page's words are read, not \(words ?? "nothing")")
        // The page is painted in its place: no blank page or break goes into it.
        var pushed: [Int] = []
        for script in [ReaderJS.toggleVerso, ReaderJS.pinPage("A red door at the end"), ReaderJS.pinToTop("A red door at the end")] {
            let answer = try await shown.host.navigator.answer(script)
            pushed.append((answer as? NSNumber)?.intValue ?? -1)
        }
        #expect(pushed == [0, 0, 0])
    }

    /// A page drawn at another scale than its scroll view's points never has the scroll view's width, so a jump doesn't
    /// wait for it to (2 s and more on every jump and every open, run 52052252859).
    @Test func noJumpWaitsForAWidthThesePagesNeverTake() async throws {
        let shown = try await shown(CGSize(width: 1200, height: 800))
        defer { shown.end() }
        let began = ContinuousClock.now
        _ = await shown.host.screenWhenSized(within: .seconds(20))
        #expect(ContinuousClock.now - began < .seconds(15))
    }

    /// A window turned back upright held its cover 8 s more than the page took (run 52105056318): the restore waited for
    /// the reader's columns, at the window's width, and a painted page keeps the width it was drawn at.
    @Test func noTurnWaitsForColumnsThesePagesNeverTake() async throws {
        let shown = try await shown(CGSize(width: 800, height: 1200))
        defer { shown.end() }
        let late = await shown.host.columnsLandedLate(generation: -2)
        #expect(!late, "the restore takes the page to be on its way to other columns")
    }

    /// The app's own swipe turns the pages, so the page's scroll view has no pan, until he zooms in: then the pan is its
    /// own, and a drag looks round the page (it did nothing, run 52060351634).
    @Test func aZoomedPageHasItsPanUntilHeZoomsOut() async throws {
        let shown = try await shown(CGSize(width: 800, height: 1200))
        defer { shown.end() }
        let scroll = try #require(ReaderHostController.webViewOnScreen(in: shown.host.navigator.view)).scrollView
        shown.host.disablePanningIfNeeded()
        #expect(!scroll.panGestureRecognizer.isEnabled)
        scroll.setZoomScale(scroll.minimumZoomScale * 2, animated: false)
        shown.host.pageZoomed(scroll)
        #expect(scroll.panGestureRecognizer.isEnabled)
        shown.host.disablePanningIfNeeded()
        #expect(scroll.panGestureRecognizer.isEnabled, "a look at every page's pan leaves the zoomed one's")
        scroll.setZoomScale(scroll.minimumZoomScale, animated: false)
        shown.host.pageZoomed(scroll)
        #expect(!scroll.panGestureRecognizer.isEnabled)
    }

    /// The page files loaded now, on screen and beside it, read from the web views themselves.
    private func loadedPages(_ shown: Shown) async -> [Int] {
        var pages: [Int] = []
        for load in shown.host.navigator.spreadLoads where load.isLoaded {
            let files = try? await load.webView.evaluateJavaScript("Array.from(document.querySelectorAll('iframe')).map(f => f.src).join(' ')") as? String
            pages += (1...8).filter { files?.contains("page\($0).xhtml") == true }
        }
        return pages.sorted()
    }

    /// Each page is a file, whose place always reads as its start: the page ahead is kept ready all the same, so a turn
    /// never waits for it to load (3 to 5 s a turn, run 52060354792), and the page behind stays ready beside it.
    @Test(arguments: [false, true]) func thePagesEitherSideAreKeptReady(onItsSide: Bool) async throws {
        let shown = try await shown(onItsSide ? CGSize(width: 1200, height: 800) : CGSize(width: 800, height: 1200))
        defer { shown.end() }
        try await go(shown, to: 4)
        let wanted = onItsSide ? [2, 3, 4, 5, 6, 7] : [3, 4, 5]
        let ready = HangGuard()
        var loaded = await loadedPages(shown)
        while loaded != wanted, !ready.hasPassed {
            shown.host.prepareNextChapter()
            try await Task.sleep(for: .milliseconds(100))
            loaded = await loadedPages(shown)
        }
        #expect(loaded == wanted)
    }

    /// A jump to the page or pair beside, as Contents makes one, is a turn to the navigator, which then keeps only what it
    /// left: with no turn of the app's to ask again, the pair ahead took 8 to 12 s to come after 8 s on the page
    /// (run 52092428391). Nothing here asks after the jump.
    @Test(arguments: [false, true]) func aJumpToTheNextPagesKeepsBothSidesReadyToo(onItsSide: Bool) async throws {
        let shown = try await shown(onItsSide ? CGSize(width: 1200, height: 800) : CGSize(width: 800, height: 1200))
        defer { shown.end() }
        try await go(shown, to: 4)
        let before = onItsSide ? [2, 3, 4, 5, 6, 7] : [3, 4, 5]
        let asked = HangGuard()
        while await loadedPages(shown) != before, !asked.hasPassed {
            shown.host.prepareNextChapter()
            try await Task.sleep(for: .milliseconds(100))
        }
        try await go(shown, to: onItsSide ? 6 : 5)
        let wanted = onItsSide ? [4, 5, 6, 7, 8] : [4, 5, 6]
        let ready = HangGuard()
        var loaded = await loadedPages(shown)
        while loaded != wanted, !ready.hasPassed {
            try await Task.sleep(for: .milliseconds(100))
            loaded = await loadedPages(shown)
        }
        #expect(loaded == wanted)
    }

    /// In slide a turn waits for the page in front to load. Nothing watches a fixed page's load, so one that stands still
    /// holds him 13 s and no longer (anyhoo#1663).
    @Test(.timeLimit(.minutes(4))) func inSlideAPageThatNeverLoadsLetsHimGo() async throws {
        let shown = try await shown(CGSize(width: 800, height: 1200))
        defer { BookOpener.unansweredChapterForTest.withLock { $0 = nil }; shown.end() }
        shown.model.setPreferences { $0.pageTurn = .slide }
        let host = shown.host
        func inFront() -> WKWebView? { ReaderHostController.webViewOnScreen(in: host.navigator.view) }
        let first = inFront()
        BookOpener.unansweredChapterForTest.withLock { $0 = "page6.xhtml" }
        Task { try await go(shown, to: 6) }
        let sent = HangGuard()
        func loading() -> Bool {
            host.showsLoadingSign && host.navigator.spreadLoads.contains { $0.webView === inFront() && !$0.isLoaded }
        }
        while inFront() === first || !loading(), !sent.hasPassed { try await Task.sleep(for: .milliseconds(50)) }
        try #require(inFront() !== first && loading(), "setup: the sixth page is in front, loading")
        let page = inFront(), came = ContinuousClock.now

        _ = host.turn(forward: true)
        try await Task.sleep(for: .seconds(3))
        #expect(inFront() === page, "a turn went past the page while it loaded")

        try await Task.sleep(until: came + .seconds(14), clock: .continuous)
        try #require(inFront() === page && loading(), "setup: the page is still in front, loading")
        _ = host.turn(forward: true)
        let left = HangGuard()
        while inFront() === page, !left.hasPassed { try await Task.sleep(for: .milliseconds(50)) }
        #expect(inFront() !== page, "a turn never left the page that doesn't load")
    }

    // MARK: Which page of a pair is his

    private static let side = CGSize(width: 1200, height: 800), upright = CGSize(width: 800, height: 1200)

    /// `shown`, laid out as the reader's screen does it, with Contents read and the opening layout settled.
    private func settled(_ size: CGSize, rightToLeft: Bool = false, leftAt saved: Locator? = nil) async throws -> Shown {
        let shown = try await shown(size, rightToLeft: rightToLeft, leftAt: saved)
        shown.model.updateLayout(ReaderLayoutResolver.resolve(.init(containerSize: size)), reason: .posture)
        if saved == nil { await shown.model.load() }
        let opened = HangGuard()
        while shown.model.keeper.reflowing != nil || shown.model.toc.isEmpty, !opened.hasPassed { try await Task.sleep(for: .milliseconds(100)) }
        try #require(shown.model.keeper.reflowing == nil && !shown.model.toc.isEmpty, "the opening layout settled")
        return shown
    }

    /// The page kept, once it is `page`'s: a place is written a beat after its move, and a turn to a page still loading
    /// took over 6 s on a busy Mac (run 52190563285).
    private func saved(_ shown: Shown, reaching page: Int) async throws -> String? {
        let wanted = try shown.page(page).href.string
        let written = HangGuard()
        while shown.saved != wanted, !written.hasPassed { try await Task.sleep(for: .milliseconds(100)) }
        return shown.saved
    }

    private func pick(_ page: Int, in shown: Shown) async throws {
        let file = try shown.page(page).href.string
        await shown.model.go(to: try #require(shown.model.toc.first { $0.link.url().string == file }))
    }

    enum Way: CaseIterable { case contents, link, bookmark, scrubber, back }

    private func jump(_ way: Way, to page: Int, in shown: Shown) async throws {
        let link = shown.model.publication.readingOrder[page - 1]
        switch way {
        case .contents: try await pick(page, in: shown)
        case .link: await shown.model.follow(link)
        case .bookmark:
            var marks = BookmarkList()
            _ = marks.toggle(at: try shown.anchor(page), visible: VisibleRange(href: link.url().string, start: 0, end: 1), title: "", totalProgression: Double(page - 1) / 8)
            await shown.model.go(to: try #require(marks.items.first))
        case .scrubber: await shown.model.go(toProgression: (Double(page) - 0.5) / 8, rememberBack: true)
        case .back:
            try await pick(page, in: shown)
            _ = try await saved(shown, reaching: page)
            try await pick(1, in: shown)
            _ = try await saved(shown, reaching: 1)
            await shown.model.goBack()
        }
    }

    /// Whatever sent him to the second page of a pair, that page is kept: the first was (run 52142178468). A later report of
    /// the same pair, which names the first, changes nothing.
    @Test(arguments: Way.allCases, [false, true]) func aJumpToAPairsSecondPageKeepsThatPage(way: Way, rightToLeft: Bool) async throws {
        let shown = try await settled(Self.side, rightToLeft: rightToLeft)
        defer { shown.end() }
        try await jump(way, to: 5, in: shown)
        let (four, five) = (try shown.page(4).href.string, try shown.page(5).href.string)
        let kept = try await saved(shown, reaching: 5)
        #expect(kept == five)
        #expect(shown.pages == [four, five], "the pair is on screen")
        #expect(shown.model.keeper.anchor?.href == five, "the next layout puts back his page")
        let named = try #require(shown.host.navigator.currentLocation)
        #expect(named.href.string == four, "setup: Readium names the first")
        shown.host.navigator(shown.host.navigator, locationDidChange: named)
        try await Task.sleep(for: .seconds(1))
        #expect(shown.saved == five, "after the pair is reported again")
    }

    /// Readium reports nothing for a jump to the other page of the pair on screen.
    @Test func aJumpWithinThePairOnScreenKeepsItsPage() async throws {
        let shown = try await settled(Self.side)
        defer { shown.end() }
        for page in [4, 5, 4] {
            try await jump(.link, to: page, in: shown)
            let (kept, wanted) = (try await saved(shown, reaching: page), try shown.page(page).href.string)
            #expect(kept == wanted)
        }
    }

    /// He turns on and back: he reads the pair from its first page again.
    @Test(arguments: [false, true]) func aTurnOnAndBackKeepsThePairsFirstPage(rightToLeft: Bool) async throws {
        let shown = try await settled(Self.side, rightToLeft: rightToLeft)
        defer { shown.end() }
        try await pick(5, in: shown)
        let (jumped, five) = (try await saved(shown, reaching: 5), try shown.page(5).href.string)
        #expect(jumped == five)
        for (forward, page) in [(true, 6), (false, 4)] {
            let ready = HangGuard()
            while !shown.host.turn(forward: forward), !ready.hasPassed { try await Task.sleep(for: .milliseconds(100)) }
            let (kept, wanted) = (try await saved(shown, reaching: page), try shown.page(page).href.string)
            #expect(kept == wanted, "turned \(forward ? "on" : "back")")
        }
    }

    /// Turned to one page at a time on page 5 of a pair, the page he sees next is his: page 4 loaded first, under the
    /// cover, and his only after it.
    @Test func aPairTurnedUprightGoesStraightToHisPage() async throws {
        let shown = try await settled(Self.side)
        defer { shown.end() }
        try await pick(5, in: shown)
        _ = try await saved(shown, reaching: 5)
        let (four, five) = (try shown.page(4).href.string, try shown.page(5).href.string)
        try #require(shown.pages == [four, five], "setup: the pair is on screen")
        // The jump's own cover is down, so its page is his to put back.
        let still = HangGuard()
        while shown.host.pageCoveredForTest, !still.hasPassed { try await Task.sleep(for: .milliseconds(50)) }
        shown.model.updateLayout(ReaderLayoutResolver.resolve(.init(containerSize: Self.upright)), reason: .rotation)
        // UIKit's word of the rotation, which has Readium pair its pages again and no frame set here sends.
        shown.host.navigator.viewWillTransition(to: Self.upright, with: Turned())
        shown.window.frame = CGRect(origin: .zero, size: Self.upright)
        shown.host.view.frame = CGRect(origin: .zero, size: Self.upright)
        try #require(shown.model.keeper.reflowing != nil, "setup: the turn lays the book out again")
        var seen: Set<[String]> = []
        let ended = HangGuard()
        while shown.model.keeper.reflowing != nil || shown.pages != [five], !ended.hasPassed {
            seen.insert(shown.pages)
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(shown.pages == [five], "his page is there alone")
        #expect(!seen.contains([four]), "page 4 was loaded first: \(seen)")
        #expect(shown.saved == five)
    }

    /// Left on page 5 of a pair, the book opens on page 5: alone upright, and still his in the pair.
    @Test(arguments: [false, true]) func aBookLeftOnAPairsSecondPageOpensThere(onItsSide: Bool) async throws {
        let first = try await settled(Self.side)
        try await pick(5, in: first)
        _ = try await saved(first, reaching: 5)
        let kept = first.model.keptPlace
        first.end()
        let again = try await settled(onItsSide ? Self.side : Self.upright, leftAt: try #require(kept))
        defer { again.end() }
        let (four, five) = (try again.page(4).href.string, try again.page(5).href.string)
        #expect(again.pages == (onItsSide ? [four, five] : [five]))
        #expect(again.host.currentLocation?.href.string == five)
        #expect(again.saved == five)
    }

    /// A bookmark set on a pair marks his page, and the page opens there. No page of a pair is named by its web view, so none
    /// was set.
    @Test func aBookmarkOnAPairMarksHisPage() async throws {
        let shown = try await settled(Self.side)
        defer { shown.end() }
        try await pick(5, in: shown)
        _ = try await saved(shown, reaching: 5)
        await shown.model.toggleBookmark()
        let five = try shown.page(5).href.string
        #expect(shown.model.bookmarks.items.map(\.anchor.href) == [five])
        #expect(shown.model.bookmarks.items.first?.totalProgression == 0.5)
        await shown.model.toggleBookmark()
        #expect(shown.model.bookmarks.items.isEmpty)
    }

    /// The ribbon lights for his own page's bookmark only, so a tap on it unlit marks his page and leaves the other's.
    @Test func aBookmarkOnThePairsOtherPageStays() async throws {
        let shown = try await settled(Self.side)
        defer { shown.end() }
        let (four, five) = (try shown.page(4).href.string, try shown.page(5).href.string)
        // Contents lists no page 4.
        try await jump(.bookmark, to: 4, in: shown)
        let first = try await saved(shown, reaching: 4)
        try #require(first == four, "setup: page 4 is his")
        await shown.model.toggleBookmark()
        try await pick(5, in: shown)
        _ = try await saved(shown, reaching: 5)
        await shown.model.toggleBookmark()
        #expect(shown.model.bookmarks.items.map(\.anchor.href) == [four, five])
        await shown.model.toggleBookmark()
        #expect(shown.model.bookmarks.items.map(\.anchor.href) == [four])
    }

    /// Page 5 chosen twice, and then Slide's own swipes on and back, which count no turn: the pair is kept by its first page.
    @Test func aPageChosenTwiceIsLeftByASwipe() async throws {
        let shown = try await settled(Self.side)
        defer { shown.end() }
        shown.model.setPreferences { $0.pageTurn = .slide }
        let (four, five) = (try shown.page(4).href.string, try shown.page(5).href.string)
        try await pick(5, in: shown)
        _ = try await saved(shown, reaching: 5)
        try await pick(5, in: shown)
        try #require(shown.host.currentLocation?.href.string == five, "setup: page 5 is his")
        for (forward, left) in [(true, 6), (false, 4)] {
            let wanted = try shown.page(left).href.string, there = HangGuard()
            // Asked again only when refused: Readium names the page once it has loaded, and a second ask goes past it.
            while !there.hasPassed {
                let taken = forward ? await shown.host.navigator.goForward(options: .init(animated: false))
                    : await shown.host.navigator.goBackward(options: .init(animated: false))
                if taken { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            while shown.pages.first != wanted, !there.hasPassed { try await Task.sleep(for: .milliseconds(100)) }
            try #require(shown.pages.first == wanted, "setup: the swipe \(forward ? "on" : "back") came")
            // Its report has come too, before the swipe back.
            if forward { _ = try await saved(shown, reaching: left) }
        }
        #expect(shown.host.currentLocation?.href.string == four)
    }

    /// Readium answers no script for a pair, so its words are never read: a restore waited 3 s for them, and 4 s more after
    /// its jump, until the 12 s watchdog began it again (22 s and 33 s to turn a book, run 52142178468).
    @Test func noRestoreWaitsForWordsAPairNeverGives() async throws {
        let shown = try await settled(Self.side)
        defer { shown.end() }
        try await pick(5, in: shown)
        let five = try shown.anchor(5), began = ContinuousClock.now
        let range = await shown.host.laidOutRange(within: .seconds(20))
        #expect(ContinuousClock.now - began < .seconds(15))
        #expect(range?.contains(five) == true)
    }

    @MainActor private final class Jumped { var landed = false }

    /// The reader picks page 5 from Contents just after the window turns on its side: the turn's restore gives way to him.
    @Test func aJumpMadeAsTheBookIsTurnedHolds() async throws { try await jumpAndTurn(turnFirst: true) }

    /// The same to an entry inside the page, in both orders: nothing waits for the page to be in the reader's columns, which a
    /// painted page never is (25 reads on each layout).
    @Test(arguments: [false, true]) func aJumpInsideAPageAsTheBookIsTurnedHolds(turnFirst: Bool) async throws {
        try await jumpAndTurn(turnFirst: turnFirst, inside: true)
    }

    /// A painted page answers that it has no columns to be in, not that it isn't in them yet, which its callers wait on.
    /// One page up: Readium's script answers nothing at all for a pair.
    @Test func aPaintedPageHasNoColumnsToBeIn() async throws {
        let shown = try await shown(CGSize(width: 800, height: 1200))
        defer { shown.end() }
        let answer = await shown.host.inItsColumns()
        #expect(answer == nil)
    }

    /// anyhoo#1476's order: the jump is still out as the window turns.
    @Test func aJumpStillOutAsTheBookIsTurnedHolds() async throws { try await jumpAndTurn(turnFirst: false) }

    /// A Contents jump to page 5, and the window turned on its side, one straight after the other. Nothing is sent again.
    private func jumpAndTurn(turnFirst: Bool, inside: Bool = false) async throws {
        let upright = CGSize(width: 800, height: 1200), side = CGSize(width: 1200, height: 800)
        let shown = try await shown(upright)
        defer { shown.end() }
        shown.model.updateLayout(ReaderLayoutResolver.resolve(.init(containerSize: upright)), reason: .rotation)
        await shown.model.load()
        let opened = HangGuard()
        while shown.model.keeper.reflowing != nil || shown.model.toc.isEmpty, !opened.hasPassed { try await Task.sleep(for: .milliseconds(100)) }
        let whole = try #require(shown.model.toc.first { $0.link.url().string.hasSuffix("page5.xhtml") })
        let entry = inside ? self.entry(shown, inside: 5) : whole
        let searches = Searches()
        shown.model.entrySearchForTest = { searches.count += 1 }
        func turn() {
            shown.window.frame = CGRect(origin: .zero, size: side)
            shown.host.view.frame = CGRect(origin: .zero, size: side)
            shown.model.updateLayout(ReaderLayoutResolver.resolve(.init(containerSize: side)), reason: .rotation)
        }
        let moves = shown.model.hisMoves
        let jumped = Jumped()
        if turnFirst {
            turn()
            #expect(shown.model.keeper.reflowing != nil, "setup: the turn lays the book out again")
        }
        let jump = Task { await shown.model.go(to: entry); jumped.landed = true }
        if !turnFirst {
            while shown.model.hisMoves == moves { await Task.yield() }
            #expect(!jumped.landed, "setup: the jump is still out as the window turns")
            turn()
        }
        let ended = HangGuard()
        while !jumped.landed || shown.model.keeper.reflowing != nil, !ended.hasPassed { try await Task.sleep(for: .milliseconds(100)) }
        #expect(jumped.landed && shown.model.keeper.reflowing == nil, "the jump and the turn both ended")
        #expect(searches.count == 0, "the jump looked for a place in the page, and waited for its columns")
        // A restore running late would move it now.
        try await Task.sleep(for: .seconds(4))
        let pages = (shown.host.navigator.viewport?.resources ?? []).map(\.href.string)
        // Readium pairs pages when UIKit tells it of a rotation, which no frame set here does: page 5 can be alone. The pair
        // is the UI test's (`testAJumpAsItTurns`).
        #expect(pages.contains(try shown.page(5).href.string), "on screen: \(pages)")
        let kept = shown.model.keeper.anchor?.href
        let five = try shown.page(5).href.string
        #expect(kept == five, "the next turn would put back \(kept ?? "nothing")")
        #expect(shown.saved == five, "kept for the next open: \(shown.saved ?? "nothing")")
        await jump.value
    }

    /// Each file is a page, numbered at once: laid out to be counted, a pair's never settled, and three hidden web views
    /// spent a minute on it (run 52060354792).
    @Test(arguments: [false, true]) func everyFileIsOnePage(onItsSide: Bool) async throws {
        let size = onItsSide ? CGSize(width: 1200, height: 800) : CGSize(width: 800, height: 1200)
        let shown = try await shown(size)
        defer { shown.end() }
        // What the reader's screen does as it opens: the book's files, and the window's layout.
        shown.model.updateLayout(ReaderLayoutResolver.resolve(.init(containerSize: size)), reason: .posture)
        await shown.model.load()
        // Sent before the opening layout has settled, page 5 was taken off the screen again (run 52092428391): `go` is the
        // host's own, which counts no move of the reader's. A reader's jump can be lost that way too, which is anyhoo#1476's
        // to fix, not this test's to hide: it waits for the layout and goes once.
        let settled = HangGuard()
        while shown.model.keeper.reflowing != nil, !settled.hasPassed { try await Task.sleep(for: .milliseconds(100)) }
        #expect(shown.model.keeper.reflowing == nil, "the opening layout settled")
        try await go(shown, to: 5)
        let two = shown.model.layout.columns == .two
        let wanted: [Int?] = two ? [4, 5] : [onItsSide ? 4 : 5]
        let numbered = HangGuard()
        while shown.model.screenNumbers != wanted, !numbered.hasPassed {
            await shown.model.refreshScreenNumbers()
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(shown.model.screenNumbers == wanted, "at \(String(describing: shown.host.currentLocation?.href.string)), \(shown.host.pagesOnScreen) on screen")
        #expect(shown.model.screenPages?.total == 8)
        #expect(shown.model.pagesLeftLabel == nil)
        #expect(shown.host.countersMadeForTest == 0)
    }
}
