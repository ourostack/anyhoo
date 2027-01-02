import Foundation
import GatefoldCloud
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

    private func place(_ progression: Double, at time: Date, pointer: String? = nil, from source: PositionSource = .pocketBookNative) -> ReadingPosition {
        ReadingPosition(cfi: nil, pointer: pointer, totalProgression: progression, updated: time, source: source)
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
            $0.finished = nil; $0.otherDevice = nil; $0.otherSince = nil; $0.otherIsKnown = nil; $0.countsReading = nil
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
        // Read again here since: the line is about the read that finished it.
        store.update(id) { $0.noteOtherDevice(place(0.3, at: Self.friday.addingTimeInterval(86400), from: .gatefold)) }
        #expect(finish(store, id) == told)
    }

    /// What the Cloud hands back for a place, by who wrote it: PocketBook's own apps write the first form as this app does,
    /// and only an e-reader writes the second.
    private nonisolated static let anyones = "pbr:/external##epubcfi(/6/8!/4/2/1:0)", eReaders = "pbr:/webkit?##epubcfi(/6/8!/4/2/1:0)"

    private func began(on device: String, _ told: [String?], _ why: Comment? = nil) {
        #expect(told[0] == "Started on \(device)", why)
        let line = told[1] ?? ""
        #expect(line.hasPrefix("Started on \(device), finished here on your ") && !line.contains("Read"), why)
    }

    @Test(arguments: [TruePlaceLinesTests.anyones, nil]) func aPlaceNobodySignedNamesNoDeviceAndNoDays(pointer: String?) async throws {
        let (before, a) = try await shelf()
        before.update(a) { $0.noteOtherDevice(place(0.4, at: Self.monday, pointer: pointer)) }
        open(before, a, at: Self.friday, to: 0.9)
        began(on: "another device", finish(before, a))

        let (offline, b) = try await shelf()
        open(offline, b, at: Self.friday, to: 0.1)
        offline.update(b) { $0.noteOtherDevice(place(0.6, at: Self.monday, pointer: pointer)) }
        began(on: "another device", finish(offline, b), "read there before, but heard of only after he began here offline")

        let (since, c) = try await shelf()
        open(since, c, at: Self.monday, to: 0.4)
        since.update(c) { $0.noteOtherDevice(place(0.6, at: Self.monday.addingTimeInterval(86400), pointer: pointer)) }
        open(since, c, at: Self.friday, to: 0.9)
        #expect(finish(since, c) == Self.untold, "he can have read there before he began here")

        let (offline2, e) = try await shelf()
        open(offline2, e, at: Self.monday, to: 0.9)
        _ = finish(offline2, e)
        offline2.update(e) { $0.noteOtherDevice(place(0.6, at: Self.friday.addingTimeInterval(86400), pointer: pointer)) }
        #expect(finish(offline2, e) == Self.untold, "offline until after the end, when the Cloud had only a later place")

        let (again, f) = try await shelf()
        open(again, f, at: Self.monday, to: 0.9)
        _ = finish(again, f)
        again.update(f) { $0.noteOtherDevice(place(0.01, at: Self.friday.addingTimeInterval(86400), pointer: pointer)) }
        #expect(finish(again, f) == Self.untold, "begun again there, on the first pages")

        for percent in [0, 0.01] {
            let (looked, g) = try await shelf()
            looked.update(g) { $0.noteOtherDevice(place(percent, at: Self.monday, pointer: pointer)) }
            open(looked, g, at: Self.friday, to: 0.9)
            #expect(finish(looked, g) == Self.untold, "only looked in there: the Cloud's percent for the first pages, rounded up")
        }

        let (never, d) = try await shelf()
        never.update(d) { $0.noteOtherDevice(place(0.4, at: .distantPast, pointer: pointer)) }
        open(never, d, at: Self.friday, to: 0.9)
        #expect(finish(never, d) == Self.untold, "a place with no time")
    }

    @Test func aPlaceOnlyAnEReaderWritesKeepsItsStory() async throws {
        let (store, id) = try await shelf()
        // An earlier version called every place from elsewhere an e-reader's.
        store.update(id) { $0.otherDevice = "e-reader"; $0.otherSince = Self.monday }
        open(store, id, at: Self.friday, to: 0.9)
        #expect(finish(store, id) == Self.untold, "nor kept how far in it was, which can be the first pages")
        store.update(id) { $0.noteOtherDevice(place(0.01, at: Self.monday, pointer: Self.eReaders)) }
        #expect(finish(store, id) == Self.untold)
        store.update(id) { $0.noteOtherDevice(place(0.4, at: Self.monday, pointer: Self.eReaders)) }
        store.update(id) { $0.noteOtherDevice(place(0.4, at: Self.monday, pointer: nil)) }
        began(on: "your e-reader", finish(store, id), "and that place is only its last: he can have begun there weeks before")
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
    private func measure(_ body: String, _ ids: [String], listed: Bool = false, per: Int = 1, rightToLeft: Bool = false, at column: Int = 0) async throws -> (ScreenPageGeometry, String) {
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
        let answer = try await web.evaluateJavaScript(ReaderJS.geometry(startsOf: ids, fileIsListed: listed)) as? String
        let json = try #require(answer)
        struct Found: Decodable { var w: Double; var l: Double; var starts: [String: [Double?]]? }
        let found = try JSONDecoder().decode(Found.self, from: Data(json.utf8))
        let measured = (found.starts ?? [:]).compactMapValues { ScreenPageGeometry.MeasuredStart($0) }
        return (ScreenPageGeometry(scrollWidth: found.w, scrollLeft: found.l, viewportWidth: Double(screen), columnsPerScreen: per, starts: measured), json)
    }

    @Test(arguments: [1, 2]) func eachChapterStartsWhereItsFirstWordsAre(per: Int) async throws {
        let (geometry, json) = try await measure(Self.body, ["c1", "c2", "c3", "c4", "gone"], per: per)
        if per == 1 { #expect(geometry.columns == 3, "\(json)") }
        #expect(geometry.starts["c1"] == .init(column: 0, isPartway: false), "\(json)")
        #expect(geometry.starts["c2"] == .init(column: 1, isPartway: false), "an empty anchor at the foot of the page before: \(json)")
        #expect(geometry.starts["c3"] == .init(column: 1, isPartway: true), "\(json)")
        #expect(geometry.starts["c4"] == .init(column: 2, isPartway: true, earliest: .init(column: 2, isPartway: false)), "a plate over its title: \(json)")
        #expect(geometry.starts["gone"] == nil)
    }

    /// Each anchor stands on its chapter's title, with a page before it for what opens the chapter.
    @Test func aChapterStartsAtItsOpeningAboveItsAnchor() async throws {
        let (geometry, json) = try await measure("""
        <h2 id="c1">One</h2><p>The words of the first.</p>
        <p class="next">Chapter Two</p><p class="next"><b id="c2">The Storm</b></p><p>The words of the second.</p>
        <blockquote class="next epigraph"><p>all the world's a stage, and all the men and women merely players.</p></blockquote><h2 id="c3" class="next">Three</h2><p>The words of the third.</p>
        <div class="next figcenter"><svg class="plate"><rect width="40" height="40"/></svg></div><h2 id="c4" class="next">Four</h2><p>The words of the fourth.</p>
        <p class="next">Part of him knew it.</p><h2 id="c5" class="next">Five</h2><p>The words of the fifth.</p>
        """, ["c5", "c3", "c1", "c4", "c2"])
        #expect(geometry.starts["c2"] == .init(column: 1, isPartway: false), "its label: \(json)")
        #expect(geometry.starts["c3"] == .init(column: 3, isPartway: false), "its epigraph: \(json)")
        #expect(geometry.starts["c4"] == .init(column: 6, isPartway: false, earliest: .init(column: 5, isPartway: false)),
                "a plate on a page of its own: \(json)")
        #expect(geometry.starts["c5"] == .init(column: 8, isPartway: false, earliest: .init(column: 7, isPartway: false)),
                "a new page of words over its title, unmarked: \(json)")
    }

    /// What stands on the page before the first anchor of a file: the chapter's own opening, or words that can be the last
    /// chapter's.
    @Test(arguments: [
        ("<p>chapter one</p>", true),
        ("<p class=\"epigraph\">it was so.</p>", true),
        ("<div class=\"chapter\"><svg class=\"plate\"><rect width=\"40\" height=\"40\"/></svg>", true),
        ("<svg class=\"plate\"><rect width=\"40\" height=\"40\"/></svg>", false),
        ("<p style=\"text-align: center\">The End of the First Day</p>", false),
        ("<blockquote><p>\(String(repeating: "it was so. ", count: 60))</p></blockquote>", false),
        ("<p>AND SO HE DIED</p>", false),
        ("<p>and so he died.</p>", false),
    ]) func theTopOfAFileIsAChaptersOnlyWhenTheBookShowsIt(above: String, isShown: Bool) async throws {
        let (geometry, json) = try await measure("\(above)<h2 id=\"c2\" class=\"next\">Two</h2><p>The words of the second.</p>", ["c2"])
        #expect(geometry.starts["c2"] == (isShown ? .init(column: 0, isPartway: false)
            : .init(column: 1, isPartway: false, earliest: .init(column: 0, isPartway: false))), "\(json)")
    }

    @Test func aPlateAfterAPictureInTheContentsIsNobodysForSure() async throws {
        let plate = "<svg class=\"plate\"><rect width=\"40\" height=\"40\"/></svg>"
        let (geometry, json) = try await measure("""
        <div id="map">\(plate)</div><div class="next">\(plate)</div><h2 id="c1" class="next">One</h2><p>The words of the first.</p>
        """, ["map", "c1"])
        #expect(geometry.starts["c1"] == .init(column: 2, isPartway: false, earliest: .init(column: 1, isPartway: false)), "\(json)")
    }

    @Test func aPictureOnTheTitlesPageOpensAFilesFirstChapter() async throws {
        let (geometry, json) = try await measure("""
        <div><svg class="plate"><rect width="40" height="40"/></svg></div><h2 id="c1">One</h2><p>The words of the first.</p>
        """, ["c1"])
        #expect(geometry.starts["c1"] == .init(column: 0, isPartway: false), "\(json)")
    }

    /// The title didn't fit under the plate, and nothing in the book parts them.
    @Test func aPlateThatFillsThePageBeforeATitleIsNobodysForSure() async throws {
        let (geometry, json) = try await measure("""
        <div><svg style="display: block; width: 300px; height: 395px"><rect width="300" height="395"/></svg></div><h2 id="c1">One</h2><p>The words of the first.</p>
        """, ["c1"])
        #expect(geometry.starts["c1"] == .init(column: 1, isPartway: false, earliest: .init(column: 0, isPartway: false)), "\(json)")
    }

    /// Neither did the page-high plate fit under the first, and the title stands lower on its page than that one does.
    @Test(arguments: [1, 2]) func picturesOnThePagesBeforeATitleAreNobodysForSure(per: Int) async throws {
        func plate(_ height: Int) -> String { "<div><svg style=\"display: block; width: 300px; height: \(height)px\"><rect width=\"300\" height=\"\(height)\"/></svg></div>" }
        let (geometry, json) = try await measure("""
        \(plate(40))\(plate(395))<h2 id="c1" style="padding-top: 60px">One</h2><p>The words of the first.</p>
        """, ["c1"], per: per)
        #expect(geometry.starts["c1"] == .init(column: 2, isPartway: false, earliest: .init(column: 0, isPartway: false)), "\(json)")
    }

    /// A letter that ends Chapter One, or an epigraph of Chapter Two's, inside a file.
    @Test func aQuotationAboveATitleIsNobodysForSure() async throws {
        func start(_ quote: String) async throws -> (ScreenPageGeometry.ChapterStart?, String) {
            let (geometry, json) = try await measure("""
            <h2 id="c1">One</h2><p>The words of the first.</p>\(quote)<h2 id="c2" class="next">Two</h2><p>The words of the second.</p>
            """, ["c1", "c2"])
            return (geometry.starts["c2"], json)
        }
        let (short, a) = try await start("<blockquote><p>Yours, Jane.</p></blockquote>")
        #expect(short == .init(column: 1, isPartway: false, earliest: .init(column: 0, isPartway: true)), "\(a)")
        let (onItsOwn, b) = try await start("<blockquote class=\"next\"><p>Yours, Jane.</p></blockquote>")
        #expect(onItsOwn == .init(column: 2, isPartway: false, earliest: .init(column: 1, isPartway: false)), "\(b)")
        for closing in ["<p class=\"next\" style=\"text-align: center\">The End of the First Day</p>", "<div class=\"next\"><svg class=\"plate\"><rect width=\"40\" height=\"40\"/></svg></div>"] {
            let (alone, d) = try await start(closing)
            #expect(alone == .init(column: 2, isPartway: false, earliest: .init(column: 1, isPartway: false)), "\(d)")
            // On the title's own page.
            let (headpiece, e) = try await measure("""
            <h2 id="c1">One</h2><p>The words of the first.</p>\(closing)<h2 id="c2">Two</h2><p>The words of the second.</p>
            """, ["c1", "c2"])
            #expect(headpiece.starts["c2"] == .init(column: 1, isPartway: true, earliest: .init(column: 1, isPartway: false)), "\(e)")
        }
        let (long, c) = try await start("<blockquote><p>\(String(repeating: "It rained again. ", count: 200))</p></blockquote>")
        #expect(long?.earliest == nil && long?.isPartway == false && (long?.column ?? 0) > 1, "pages of it end the first: \(c)")
    }

    @Test func allOfAChaptersOwnBoxIsItsOpening() async throws {
        let (geometry, json) = try await measure("""
        <div class="chapter"><p>it was so.</p><h2 id="c2" class="next">Two</h2><p>The words of the second.</p></div>
        """, ["c2"])
        #expect(geometry.starts["c2"] == .init(column: 0, isPartway: false), "\(json)")
    }

    /// The contents list the file and an anchor in it: a chapter that opens the file, and the next one.
    @Test func wordsAtTheTopOfAFileListedByItselfAreThatEntrys() async throws {
        let (geometry, json) = try await measure("""
        <h2>One</h2><p>The words of the first.</p><h2 id="c2">Two</h2><p>The words of the second.</p>
        """, ["c2"], listed: true)
        #expect(geometry.starts["c2"] == .init(column: 0, isPartway: true), "\(json)")
    }

    @Test(arguments: [1, 2]) func aRightToLeftBookCountsFromItsOwnFirstPage(per: Int) async throws {
        let (geometry, json) = try await measure("""
        <h2 id="c1">אחד</h2><p>המילים של הראשון.</p><p class="next">עוד מילים.</p><p class="next">עוד מילים.</p>
        <h2 id="c2" class="next">שניים</h2><p>המילים של השני.</p>
        """, ["c1", "c2"], per: per, rightToLeft: true, at: per)
        #expect(geometry.column == per, "\(json)")
        #expect(geometry.starts["c1"] == .init(column: 0, isPartway: false), "\(json)")
        #expect(geometry.starts["c2"] == .init(column: 3, isPartway: false, earliest: .init(column: 2, isPartway: false)), "\(json)")
    }

    /// Frankenstein, a file to a chapter, each anchored at its heading.
    @Test func theLabelCountsToTheNextChapter() async throws {
        try await labels { _ in 11 }
    }

    /// The licence is a file of its own, with a paragraph above the heading its contents point to.
    @Test func theLastChapterCountsToTheLicence() async throws {
        try await labels { model in
            #expect(model.chapterMarks.entries.last?.fragment == "pg-footer")
            let last = model.chapterMarks.entries.dropLast().last
            return model.readingOrderHrefs.firstIndex { ContentsIndex.sameResource($0, last?.href ?? "") } ?? 0
        }
    }

    private func labels(inFile pick: (ReaderModel) -> Int) async throws {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "pages-left-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        func top(of file: Int) throws -> Locator {
            Locator(href: try #require(AnyURL(string: publication.readingOrder[file].url().string)), mediaType: .xhtml,
                    locations: .init(progression: 0, totalProgression: 0.33))
        }
        let page = LateLayoutPage(at: try top(of: 11))
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        model.pageStore = ScreenPageStore(directory: URL.temporaryDirectory.appending(path: "screen-pages-\(UUID().uuidString)"))
        await model.load()
        // The contents' places are read from the book's files once it is open.
        for _ in 0..<200 where model.chapterMarks.entries.last?.fragment != "pg-footer" { try await Task.sleep(for: .milliseconds(25)) }
        let opening = try top(of: pick(model))
        page.currentLocation = opening
        let anchor = try #require(model.chapterMarks.fragments(in: opening.href.string).first)
        page.starts = [anchor: .init(at: 12, after: nil)]
        await model.locationDidChange(opening)
        for _ in 0..<200 where model.pagesLeftLabel == nil {
            await model.refreshScreenNumbers()
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(model.pagesLeftLabel == "13 pages left in chapter")
        page.column = 6
        await model.refreshScreenNumbers()
        #expect(model.pagesLeftLabel == "7 pages left in chapter")
        page.column = 12
        await model.refreshScreenNumbers()
        #expect(model.pagesLeftLabel == "1 page left in chapter")
        page.column = 13
        await model.refreshScreenNumbers()
        #expect(model.pagesLeftLabel == "Last page in chapter")
        model.close()
    }
}
