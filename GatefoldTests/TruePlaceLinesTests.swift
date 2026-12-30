import Foundation
import GatefoldCore
import ReadiumShared
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// The lines about where he is say only what is known (anyhoo#1712): the shelf's percent and "New", the pages left in the
/// chapter, the words quoted from another device, and the days a book took.
@MainActor @Suite struct TruePlaceLinesTests {
    private static let monday = Date(timeIntervalSince1970: 1_800_000_000)
    private static let friday = monday.addingTimeInterval(4 * 86400)

    private func book(at progression: Double, opened: Date?) -> LibraryBook {
        var book = LibraryBook(id: "b", title: "B", author: "", origin: .imported, added: Self.monday)
        book.totalProgression = progression
        book.lastOpened = opened
        return book
    }

    private func place(_ progression: Double, at time: Date, from source: ReadingPosition.Source = .pocketBookNative) -> ReadingPosition {
        ReadingPosition(cfi: nil, totalProgression: progression, updated: time, source: source)
    }

    // MARK: The shelf's percent

    @Test func theShelfShowsAPlaceReadFurtherElsewhereSince() {
        var book = book(at: 0.2, opened: Self.monday)
        book.remote = place(0.7, at: Self.friday)
        #expect(book.displayPercent == 70)
    }

    /// The reader opens at this device's place in each of these, and offers no other.
    @Test func anotherPlaceTheReaderWouldNotOfferLeavesTheShelfAlone() {
        var book = book(at: 0.2, opened: Self.friday)
        book.remote = place(0.7, at: Self.monday)
        #expect(book.displayPercent == 20, "an older place")
        book.lastOpened = Self.monday
        book.remote = place(0.1, at: Self.friday)
        #expect(book.displayPercent == 20, "a place behind")
        book.remote = place(0.7, at: Self.friday, from: .gatefold)
        #expect(book.displayPercent == 20, "this app's own place, read back")
    }

    // MARK: "New"

    @Test func aBookOpenedHereIsNotNew() {
        var book = book(at: 0, opened: nil)
        #expect(book.unreadLabel == book.arrivalLabel)
        book.lastOpened = Self.monday
        #expect(book.unreadLabel == "0%")
        book.lastOpened = nil
        book.sessions = 1
        #expect(book.unreadLabel == "0%", "opened, and closed before a place was kept")
    }

    // MARK: The words quoted from another device

    @Test func aWholePercentIsNotQuoted() async throws {
        let f = try await ReaderSyncTests.make(remote: { _, _ in
            ReadingPosition(cfi: nil, totalProgression: 0.40, updated: Date(), source: .pocketBookNative)
        }, book: { $0.totalProgression = 0.05; $0.lastOpened = Date().addingTimeInterval(-600) }, startAt: 0.05)
        await f.model.load()
        for _ in 0..<200 where f.model.slip == nil { try await Task.sleep(for: .milliseconds(25)) }
        let slip = try #require(f.model.slip)
        #expect(slip.passage == nil, "quoted a sentence nobody told it: \(slip.passage ?? "")")
        #expect(slip.detail?.hasPrefix("About ") == true, "\(slip.detail ?? "nil")")
        #expect(f.model.suggestionIsNearest, "the jump would underline a sentence as his")
        f.model.close()
    }

    @Test func anExactPlaceIsStillQuoted() async throws {
        let f = try await ReaderSyncTests.make(remote: { try await ReaderSyncTests.inkPadPlace($0, $1) },
                                               book: { $0.totalProgression = 0.05; $0.lastOpened = Date().addingTimeInterval(-600) }, startAt: 0.05)
        await f.model.load()
        for _ in 0..<200 where f.model.slip == nil { try await Task.sleep(for: .milliseconds(25)) }
        let slip = try #require(f.model.slip)
        #expect(slip.passage?.isEmpty == false)
        #expect(!f.model.suggestionIsNearest)
        f.model.close()
    }

    // MARK: Days read

    private func shelf(_ change: (inout LibraryBook) -> Void = { _ in }) async throws -> (LibraryStore, String) {
        let store = LibraryStore(sync: FakeSyncService(signedIn: true, latency: .zero),
                                 root: URL.temporaryDirectory.appending(path: "true-lines-\(UUID().uuidString)"))
        await store.refresh()
        let id = try #require(store.books.first?.id)
        store.update(id) {
            $0.remote = nil; $0.lastOpened = nil; $0.started = nil; $0.sessions = nil
            $0.finished = nil; $0.otherDevice = nil; $0.otherSince = nil
            change(&$0)
        }
        return (store, id)
    }

    @Test func daysAreCountedFromTheFirstPageTurned() async throws {
        let (store, id) = try await shelf()
        store.noteSession(id, at: Self.monday)
        store.noteSession(id, at: Self.friday)
        store.noteReading(id, at: Self.friday)
        store.markFinished(id, at: Self.friday.addingTimeInterval(600))
        let book = try #require(store.book(id))
        #expect(book.shelfStory == "Read in a single day")
        #expect(book.endLeafStory(at: Self.friday) == "Devoured in one sitting")
        #expect(book.finishLine(at: Self.friday) == "Devoured in one sitting")
    }

    @Test func everyOpenHeReadInIsASitting() async throws {
        let (store, id) = try await shelf()
        for day in 0..<5 {
            let now = Self.monday.addingTimeInterval(Double(day) * 86400)
            store.noteSession(id, at: now)
            if day != 1 { store.noteReading(id, at: now) }
        }
        store.markFinished(id, at: Self.friday)
        // Read again since: the line is about the read that finished it.
        store.noteSession(id, at: Self.friday.addingTimeInterval(86400))
        store.noteReading(id, at: Self.friday.addingTimeInterval(86400))
        #expect(store.book(id)?.shelfStory == "Read over 5 days, in 4 sittings")
        #expect(store.book(id)?.endLeafStory(at: Self.friday) == "Finished · 5 days, 4 sessions")
    }

    /// Its first open is all an older version kept, and he may have read nothing that day.
    @Test func aBookOpenedBeforeReadingWasCountedClaimsNoDays() async throws {
        let (store, id) = try await shelf { $0.started = Self.monday; $0.lastOpened = Self.monday; $0.sessions = 1 }
        store.noteSession(id, at: Self.friday)
        store.noteReading(id, at: Self.friday)
        store.markFinished(id, at: Self.friday)
        #expect(store.book(id)?.shelfStory == nil)
        #expect(store.book(id)?.endLeafStory(at: Self.friday) == FinishLine.fallback)
    }

    @Test func anOpenCountsOnceAndOnlyWhenHeTurnsAPage() async throws {
        let f = try await ReaderSyncTests.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        let id = ReaderSyncTests.frankenstein.fastHash
        #expect(f.app.library.book(id)?.sittings == nil, "opening it counted as reading it")
        f.model.userTurnedPage()
        f.model.userTurnedPage()
        #expect(f.app.library.book(id)?.sittings == 1)
        #expect(f.app.library.book(id)?.readingBegan != nil)
        f.model.close()
    }

    // MARK: Days read, with another device of his

    private func open(_ store: LibraryStore, _ id: String, at now: Date, to progression: Double) {
        store.decideCountsReading(id)
        store.recordPlace(bookID: id, locatorJSON: "{}", totalProgression: progression, progression: 0, at: now)
        store.noteSession(id, at: now)
        store.noteReading(id, at: now)
    }

    /// The shelf's line and the end leaf's, once the book is finished on Friday.
    private func finish(_ store: LibraryStore, _ id: String) -> [String?] {
        store.markFinished(id, at: Self.friday)
        return [store.book(id)?.shelfStory, store.book(id)?.endLeafStory(at: Self.friday)]
    }
    private static let untold: [String?] = [nil, FinishLine.fallback]

    @Test func aBookReadOnlyHereKeepsItsLine() async throws {
        let (store, id) = try await shelf()
        open(store, id, at: Self.monday, to: 0.4)
        // Its own places, back from the Cloud: the last one, and later an old one.
        store.update(id) { $0.noteOtherDevice(place(0.4, at: Self.monday.addingTimeInterval(1), from: .gatefold)) }
        open(store, id, at: Self.friday, to: 0.99)
        store.update(id) { $0.noteOtherDevice(place(0.4, at: Self.monday, from: .gatefold)) }
        let told: [String?] = ["Read over 5 days, in 2 sittings", "Finished · 5 days, 2 sessions"]
        #expect(finish(store, id) == told)
        // Read again on another device since: the line is about the read that finished it.
        store.update(id) { $0.noteOtherDevice(place(0.3, at: Self.friday.addingTimeInterval(86400), from: .gatefold)) }
        #expect(finish(store, id) == told)
    }

    @Test func aBookAlsoReadInAnyhooElsewhereClaimsNoDays() async throws {
        let (before, a) = try await shelf()
        before.update(a) { $0.noteOtherDevice(place(0.4, at: Self.monday, from: .gatefold)) }
        open(before, a, at: Self.friday, to: 0.9)
        #expect(finish(before, a) == Self.untold, "read there before he opened it here")

        let (since, b) = try await shelf()
        open(since, b, at: Self.monday, to: 0.4)
        since.update(b) { $0.noteOtherDevice(place(0.2, at: Self.monday.addingTimeInterval(86400), from: .gatefold)) }
        #expect(finish(since, b) == Self.untold, "read there since")

        let (offline, c) = try await shelf()
        open(offline, c, at: Self.friday, to: 0.1)
        offline.update(c) { $0.noteOtherDevice(place(0.6, at: Self.monday, from: .gatefold)) }
        #expect(finish(offline, c) == Self.untold, "read there before, but heard of only after he began here offline")
    }

    @Test func aPlaceKeptBeforeReadingWasCountedClaimsNoDays() async throws {
        // A book from the watched folder: a place taken from there, and never a first open noted.
        let (store, id) = try await shelf { $0.lastOpened = Self.monday; $0.locatorJSON = "{}" }
        open(store, id, at: Self.friday, to: 0.4)
        #expect(finish(store, id) == Self.untold)
        // Finished before this version: its days were counted from the first open.
        let (old, done) = try await shelf {
            $0.started = Self.monday; $0.lastOpened = Self.friday; $0.sessions = 4; $0.finished = Self.friday
        }
        #expect(finish(old, done) == Self.untold)
    }
}

/// "Pages left in chapter" against real pages: where the web view says each chapter starts, and what the reader makes of it.
@MainActor
@Suite(.serialized, .oneHostAtATime)
struct ChapterStartsOnThePageTests {
    private final class Loaded: NSObject, WKNavigationDelegate {
        var done: CheckedContinuation<Void, Never>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done?.resume(); done = nil }
    }

    private static let body = """
    <h2 id="c1">One</h2><p>The words of the first.</p><a id="c2"></a>
    <h2 class="next">Two</h2><p>The words of the second.</p>
    <h2 id="c3">Three</h2><p>The words of the third.</p>
    <div class="next figcenter"><svg class="plate"><rect width="40" height="40"/></svg><span class="caption">a plate</span></div>
    <h2 id="c4">Four</h2><p>The words of the fourth.</p>
    """

    /// `body` laid out in 400-point columns, `per` of them on screen and scrolled `column` along, and where the script says
    /// each of `ids` starts.
    private func measure(_ body: String, _ ids: [String], per: Int = 1, rightToLeft: Bool = false, at column: Int = 0) async throws -> (ScreenPageGeometry, String) {
        let screen = 400 * per
        let html = """
        <!doctype html><html\(rightToLeft ? " dir=\"rtl\"" : "")><head><meta name="viewport" content="width=\(screen), height=400, initial-scale=1, maximum-scale=1, user-scalable=no, shrink-to-fit=no">
        <style>
        :root { height: 100vh; column-width: 400px; column-gap: 0; column-fill: auto; overflow: hidden; }
        body { margin: 0; padding: 0 12px; font: 14px/18px Menlo, monospace; }
        h2, p { margin: 0; } .next { break-before: column; } .figcenter { height: 60px; } .plate { width: 40px; height: 40px; }
        </style></head><body>\(body)</body></html>
        """
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 100, width: screen, height: 400)
        let web = WKWebView(frame: window.bounds)
        web.scrollView.contentInsetAdjustmentBehavior = .never
        window.addSubview(web)
        window.isHidden = false
        defer { window.isHidden = true }
        let loaded = Loaded()
        web.navigationDelegate = loaded
        await withCheckedContinuation { continuation in
            loaded.done = continuation
            web.loadHTMLString(html, baseURL: nil)
        }
        var width = 0
        for _ in 0..<50 where width != screen {
            width = (try? await web.evaluateJavaScript("window.innerWidth")) as? Int ?? 0
            if width != screen { try await Task.sleep(for: .milliseconds(100)) }
        }
        try #require(width == screen, "the page never laid out \(screen) wide (\(width))")
        _ = try? await web.evaluateJavaScript(ReaderJS.install)
        if column > 0 {
            _ = try await web.evaluateJavaScript("document.scrollingElement.scrollLeft = \((rightToLeft ? -400 : 400) * column); 0")
        }
        let json = try #require(try await web.evaluateJavaScript(ReaderJS.geometry(startsOf: ids)) as? String)
        struct Found: Decodable { var w: Double; var l: Double; var starts: [String: [Double?]]? }
        let found = try JSONDecoder().decode(Found.self, from: Data(json.utf8))
        let measured = (found.starts ?? [:]).compactMapValues { at -> ScreenPageGeometry.MeasuredStart? in
            at.first.flatMap { $0 }.map { .init(at: $0, after: at.last.flatMap { $0 }) }
        }
        return (ScreenPageGeometry(scrollWidth: found.w, scrollLeft: found.l, viewportWidth: Double(screen), columnsPerScreen: per, starts: measured), json)
    }

    @Test(arguments: [1, 2]) func eachChapterStartsWhereItsFirstWordsAre(per: Int) async throws {
        let (geometry, json) = try await measure(Self.body, ["c1", "c2", "c3", "c4", "gone"], per: per)
        if per == 1 { #expect(geometry.columns == 3, "\(json)") }
        #expect(geometry.starts["c1"] == .init(column: 0, isPartway: false), "\(json)")
        #expect(geometry.starts["c2"] == .init(column: 1, isPartway: false), "an empty anchor at the foot of the page before: \(json)")
        #expect(geometry.starts["c3"] == .init(column: 1, isPartway: true), "\(json)")
        #expect(geometry.starts["c4"] == .init(column: 2, isPartway: false), "a plate over its title is the chapter's own: \(json)")
        #expect(geometry.starts["gone"] == nil)
    }

    /// Each anchor stands on its chapter's title, with a page before it for what opens the chapter.
    @Test func aChapterStartsAtItsOpeningAboveItsAnchor() async throws {
        let (geometry, json) = try await measure("""
        <h2 id="c1">One</h2><p>The words of the first.</p>
        <p class="next">Chapter Two</p><p class="next"><b id="c2">The Storm</b></p><p>The words of the second.</p>
        <div class="next"><p>All the world's a stage, and all the men and women merely players.</p><h2 id="c3" class="next">Three</h2></div><p>The words of the third.</p>
        <div class="next figcenter"><svg class="plate"><rect width="40" height="40"/></svg></div><h2 id="c4" class="next">Four</h2><p>The words of the fourth.</p>
        <p class="next">Part of him knew it.</p><h2 id="c5" class="next">Five</h2><p>The words of the fifth.</p>
        """, ["c5", "c3", "c1", "c4", "c2"])
        #expect(geometry.starts["c2"] == .init(column: 1, isPartway: false), "its label: \(json)")
        #expect(geometry.starts["c3"] == .init(column: 3, isPartway: false), "its epigraph: \(json)")
        #expect(geometry.starts["c4"] == .init(column: 5, isPartway: false), "its plate: \(json)")
        #expect(geometry.starts["c5"] == .init(column: 8, isPartway: false), "the page before is the last chapter's: \(json)")
    }

    @Test(arguments: [1, 2]) func aRightToLeftBookCountsFromItsOwnFirstPage(per: Int) async throws {
        let (geometry, json) = try await measure("""
        <h2 id="c1">אחד</h2><p>המילים של הראשון.</p><p class="next">עוד מילים.</p><p class="next">עוד מילים.</p>
        <h2 id="c2" class="next">שניים</h2><p>המילים של השני.</p>
        """, ["c1", "c2"], per: per, rightToLeft: true, at: per)
        #expect(geometry.column == per, "\(json)")
        #expect(geometry.starts["c1"] == .init(column: 0, isPartway: false), "\(json)")
        #expect(geometry.starts["c2"] == .init(column: 3, isPartway: false), "\(json)")
    }

    /// Frankenstein, a file to a chapter, each anchored at its heading.
    @Test func theLabelCountsToTheNextChapter() async throws {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "pages-left-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let opening = Locator(href: try #require(AnyURL(string: publication.readingOrder[11].url().string)), mediaType: .xhtml,
                              locations: .init(progression: 0, totalProgression: 0.33))
        let page = LateLayoutPage(at: opening)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        model.pageStore = ScreenPageStore(directory: URL.temporaryDirectory.appending(path: "screen-pages-\(UUID().uuidString)"))
        await model.load()
        let anchor = try #require(model.chapterMarks.fragments(in: opening.href.string).first)
        page.starts = [anchor: .init(at: 12, after: nil)]
        await model.locationDidChange(opening)
        for _ in 0..<200 where model.pagesLeftLabel == nil {
            await model.refreshScreenNumbers()
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(model.pagesLeftLabel == "13 pages left in chapter")
        page.column = 12
        await model.refreshScreenNumbers()
        #expect(model.pagesLeftLabel == "1 page left in chapter")
        page.column = 13
        await model.refreshScreenNumbers()
        #expect(model.pagesLeftLabel == "Last page in chapter")
        model.close()
    }
}
