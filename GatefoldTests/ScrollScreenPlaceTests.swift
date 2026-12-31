import GatefoldCloud
import GatefoldCore
import ReadiumNavigator
import ReadiumShared
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// gatefold#152 on a real page: in Scroll the reader reads where the screen is down a chapter off the scroll view, and it
/// agrees with the page's own scroll. A place Readium names elsewhere in the chapter gives way to it.
@MainActor @Suite(.serialized, .oneHostAtATime) struct ScrollScreenPlaceTests {
    private static func webViews(in view: UIView) -> [WKWebView] {
        if let web = view as? WKWebView { return [web] }
        return view.subviews.flatMap(webViews)
    }

    private static func number(_ web: WKWebView, _ script: String) async -> Double? {
        ((try? await web.evaluateJavaScript(script)) as? NSNumber)?.doubleValue
    }

    /// The page moves while his words are read, with Readium still naming the chapter's start: his place is where the read
    /// began, neither that start nor the page going by.
    @Test func aPageMovedUnderTheReadIsJudgedByWhereItBegan() throws {
        func screen(_ top: Double) -> ScreenNow {
            ScreenNow(path: "/c1.xhtml", scrollLeft: 0, scrollWidth: 400, viewportWidth: 400, down: .init(length: 10_000, top: top, viewport: 800))
        }
        let nudged = try #require(ReaderHostController.screenReadDown(before: screen(5000), after: screen(5001))?.down)
        #expect(nudged.placeAsShown(named: 0, inShownFile: true) == 0.5)
        let flicked = try #require(ReaderHostController.screenReadDown(before: screen(5000), after: screen(7000))?.down)
        #expect(flicked.placeAsShown(named: 0, inShownFile: true) == 0.5)
        #expect(flicked.placeAsShown(named: 0.5, inShownFile: true) == nil, "the place he stopped at stands")
        let late = try #require(ReaderHostController.screenReadDown(before: nil, after: screen(5000))?.down)
        #expect(late.placeAsShown(named: 0, inShownFile: true) == 0.5)
        #expect(ReaderHostController.screenReadDown(before: nil, after: nil) == nil)
    }

    @Test func theScreensPlaceDownAChapterIsThePagesOwn() async throws {
        let publication = try await HighlightTests.publication()
        let order = publication.readingOrder
        try #require(order.count > 12, "the book has long chapters")
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 466, height: 678)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }
        let app = AppModel(sync: FakeSyncService(), libraryRoot: URL.temporaryDirectory.appending(path: "scroll-place-\(UUID().uuidString)"))
        await app.library.merge([CloudBook(fastHash: "scroll-place", name: "pride-and-prejudice.epub", title: "Pride and Prejudice")])
        let entry = try #require(app.library.book("scroll-place"))
        // Before the reader is made: its page is laid out with the settings it opens with, and a change before it is on
        // screen reaches no page (unit run 52065880535 opened in pages).
        app.preferences.update(entry.id) { $0.pageTurn = .scroll }
        let model = ReaderModel(book: entry, publication: publication, app: app)
        let host = try #require(model.hostController)
        root.addChild(host)
        host.view.frame = root.view.bounds
        root.view.addSubview(host.view)
        host.didMove(toParent: root)
        defer {
            model.close()
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
        }
        // 2 min is only a hang guard, kept on the clock (gatefold#751).
        var deadline = ContinuousClock.now + .seconds(120)
        while !model.pageReady, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
        try #require(model.pageReady, "the reader finished opening its first page")
        let chapter = order[10]
        let name = (chapter.href as NSString).lastPathComponent
        _ = await host.navigator.go(to: chapter, options: .init(animated: false))

        var found: WKWebView?
        deadline = ContinuousClock.now + .seconds(120)
        while found == nil, ContinuousClock.now < deadline {
            if let screen = host.screenNow(), screen.path.hasSuffix(name), screen.down != nil {
                found = Self.webViews(in: host.navigator.view).first {
                    $0.window != nil && !$0.isHidden && $0.url?.lastPathComponent == name
                        && $0.convert($0.bounds, to: host.navigator.view).intersects(host.navigator.view.bounds)
                }
            }
            if found == nil { try await Task.sleep(for: .milliseconds(100)) }
        }
        let web = try #require(found, "the chapter came up in Scroll with its screen measured")
        let measured = await Self.number(web, "document.scrollingElement.scrollHeight")
        let length = try #require(measured)
        try #require(length >= 5 * Double(web.bounds.height), "the chapter is at least 5 screens long")

        // The page scrolls itself halfway down.
        _ = try await web.evaluateJavaScript("window.scrollTo(0, \(Int(length / 2))); true")
        var page = -1.0, down: ScreenPageGeometry.Down?
        deadline = ContinuousClock.now + .seconds(120)
        while ContinuousClock.now < deadline {
            page = await Self.number(web, "window.scrollY") ?? -1
            down = host.screenNow()?.down
            if page > length / 4, let down, abs(down.top - page) <= 1 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let screen = try #require(down, "the screen wasn't measured down the chapter")
        #expect(abs(screen.top - page) <= 1, "the screen is \(screen.top) pt down, the page's own scroll \(page)")
        #expect(abs(screen.length - length) <= 1, "the chapter is \(screen.length) pt long off the scroll view, \(length) by the page")

        // The page and its scroll view agree where it is, asked each way, this far from the chapter's top (gatefold#1478).
        let agreed = await host.scrollsAgreeForTest(web)
        #expect(agreed.heardByThePage == true, "the page never reached where its scroll view is")
        #expect(agreed.heardByTheScrollView == true, "the scroll view never reached where the page is")

        let here = try #require(host.navigator.currentLocation).copy(locations: { $0.progression = 0; $0.position = nil })
        try #require(here.href.string.hasSuffix(name), "Readium names another chapter")
        let shown = try #require(model.placeAsShown(naming: here), "the chapter's start was taken as the screen's place")
        #expect(abs((shown.locations.progression ?? -1) - page / length) < 0.001, "the place is \(shown.locations.progression ?? -1), the page \(page / length)")
        let there = here.copy(locations: { $0.progression = page / length })
        #expect(model.placeAsShown(naming: there) == nil, "a place on the screen was taken as off it")

        // At the chapter's very end, its last line clear of the bottom inset, and at its top, they agree too.
        let scroll = web.scrollView
        let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
        for (place, offset) in [("end", bottom), ("top", -scroll.adjustedContentInset.top)] {
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: offset), animated: false)
            let agreed = await host.scrollsAgreeForTest(web)
            let page = await Self.number(web, "window.scrollY") ?? -1
            #expect(agreed.heardByThePage == true && agreed.heardByTheScrollView == true,
                    "at the chapter's \(place) the scroll view is at \(scroll.contentOffset.y), asked for \(offset), the page at \(page); insets \(scroll.adjustedContentInset)")
        }

        // From the top, the screen is put on a place down the chapter and back at its start, clear of the status bar (anyhoo#1608).
        let resting = -scroll.adjustedContentInset.top
        for (at, offset) in [(there, CGFloat(page)), (here, resting)] {
            let came = await host.bringScreen(to: at)
            #expect(came, "the screen never came to \(at.locations.progression ?? -1)")
            #expect(abs(scroll.contentOffset.y - offset) <= 1, "the screen was put at \(scroll.contentOffset.y) pt, not \(offset)")
            let agreed = await host.scrollsAgreeForTest(web)
            #expect(agreed.heardByThePage == true && agreed.heardByTheScrollView == true, "the page didn't follow the screen to \(offset) pt")
        }

        // A scroll of his since the place was read is never taken back, though his finger is up.
        let came = await host.bringScreen(to: there, from: Double(resting) - 40)
        #expect(!came, "the screen came though he had scrolled")
        #expect(abs(scroll.contentOffset.y - resting) <= 1, "his scroll was taken back, to \(scroll.contentOffset.y) pt")

        // The last resort's look and move bring his words between the insets, never under the status bar or the bottom one
        // (gatefold#1497): his words already there, 10 pt from the screen's top and so under the bar, in the last 40 pt of a
        // whole screen from the chapter's top, and the chapter's first and last.
        let insets = scroll.adjustedContentInset, height = scroll.bounds.height
        try #require(insets.top > 10, "nothing covers the screen's top, so this shows nothing")
        let answer = try await web.evaluateJavaScript("[...document.querySelectorAll('p')].filter((p) => p.getClientRects().length).map((p, i) => { p.id = p.id || 'words-' + i; return [p.id, String(p.getBoundingClientRect().top + window.scrollY)]; })")
        let words = try #require(answer as? [[String]], "the page's paragraphs weren't read").compactMap { p in Double(p[1]).map { (id: p[0], top: CGFloat($0)) } }
        // Words the page doesn't draw have no place to go to.
        _ = try await web.evaluateJavaScript("(() => { const p = document.createElement('p'); p.id = 'undrawn-for-test'; p.style.display = 'none'; document.body.append(p); return true; })()")
        let undrawn = await host.bringAnchorForTest(web, id: "undrawn-for-test", chapter: name)
        #expect(undrawn.before == nil, "words the page doesn't draw were found \(String(describing: undrawn.before)) screens off")
        let middle = try #require(words.first { $0.top > scroll.contentSize.height / 2 }, "no words halfway down")
        let low = try #require(words.first { $0.top > 2 * height && ($0.top + insets.top).truncatingRemainder(dividingBy: height) > height - 40 },
                               "no words in the last 40 pt of a screen")
        let first = try #require(words.first), last = try #require(words.last)
        for (which, id, from, moves) in [("already clear", middle.id, middle.top - insets.top - 10, false),
                                         ("under the status bar", middle.id, middle.top - 10, true),
                                         ("low on a screen", low.id, -insets.top, true),
                                         ("the chapter's first", first.id, scroll.contentSize.height / 2, true),
                                         ("the chapter's last", last.id, -insets.top, true)] {
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: from), animated: false)
            let look = await host.bringAnchorForTest(web, id: id, chapter: name)
            let top = try #require(words.first { $0.id == id }).top - scroll.contentOffset.y
            #expect(((look.before ?? 0) != 0) == moves, "\(which): the first look said \(String(describing: look.before))")
            #expect(look.after == 0, "\(which): the look after its move said \(String(describing: look.after))")
            #expect(top >= insets.top - 0.5 && top < height - insets.bottom, "\(which): \(top) pt down a screen of \(height), insets \(insets)")
        }

        // Words whose top is just above the bottom inset, their line under it, are brought up.
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: middle.top - height + insets.bottom + 4), animated: false)
        let half = await host.bringAnchorForTest(web, id: middle.id, chapter: name)
        #expect(half.before == 1 && half.after == 0, "a line half under the bottom bar: \(half)")

        // A chapter shorter than the screen: the page and the scroll view agree on its length, so a look answers at once,
        // and its words are clear where it stands, at its top.
        _ = try await web.evaluateJavaScript("""
        (() => { const few = ['A few words.', 'A few more.'].map((words) => { const p = document.createElement('p'); p.textContent = words; return p; });
          document.body.replaceChildren(...few); few[1].id = 'short-for-test'; return true; })()
        """)
        deadline = ContinuousClock.now + .seconds(120)
        while scroll.contentSize.height > height, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        let lengths = (page: await Self.number(web, "document.scrollingElement.scrollHeight") ?? -1, scroll: Double(scroll.contentSize.height))
        let asked = ContinuousClock.now
        let short = await host.bringAnchorForTest(web, id: "short-for-test", chapter: name)
        let took = ContinuousClock.now - asked
        let boxTop = await Self.number(web, "document.getElementById('short-for-test').getBoundingClientRect().top + window.scrollY") ?? -1
        let shortTop = boxTop - Double(scroll.contentOffset.y)
        print("SHORT a chapter \(lengths.page) pt long by the page, \(lengths.scroll) by the scroll view, on a screen of \(height): \(short) in \(took), the scroll view at \(scroll.contentOffset.y), his words \(shortTop) pt down")
        #expect(lengths.scroll <= Double(height), "the page didn't become a short one")
        #expect(short.after == 0, "a chapter shorter than the screen: \(short)")
        #expect(shortTop >= Double(insets.top) - 0.5 && shortTop < Double(height - insets.bottom), "his words are \(shortTop) pt down")
        #expect(abs(lengths.page - lengths.scroll) <= 1, "the page is \(lengths.page) pt long, the scroll view's \(lengths.scroll): each look waits for them to agree")
    }
}
