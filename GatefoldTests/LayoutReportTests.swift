import Foundation
import GatefoldCore
import ReadiumShared
import Testing
@testable import Gatefold

/// A page whose words on screen and whose reported place can part: Readium can report a new page
/// boundary after the layout shifts (page numbers coming on, a number replacing "Counting pages…")
/// while the words he is reading stay where they were.
@MainActor
final class DriftingPage: ReaderPage {
    var currentLocation: Locator?
    /// The words at the top of the page on screen.
    var words: String

    init(at location: Locator, words: String) {
        currentLocation = location
        self.words = words
    }

    /// Whether Readium's loading sign is up.
    var loadingChapter = false
    var showsLoadingSign: Bool { loadingChapter }
    /// The page's file while it says it didn't load.
    var fileThatDidntLoad: String?
    /// The screen as the web view's scroll view has it, when a test needs it read.
    var screen: ScreenNow?
    func screenNow() -> ScreenNow? { screen }

    @discardableResult func go(to locator: Locator) async -> Bool { currentLocation = locator; return true }
    func go(to link: ReadiumShared.Link) async {}

    func visibleRange() async -> VisibleRange? {
        guard let here = currentLocation else { return nil }
        let start = here.locations.progression ?? 0
        return VisibleRange(href: here.href.string, start: start, end: min(1, start + 0.03), text: words + " and on down the page")
    }

    func progression(of quote: String) async -> Double? { currentLocation?.locations.progression }

    func currentAnchor() async -> (ReadingAnchor, Locator)? {
        guard let here = currentLocation else { return nil }
        let anchor = ReadingAnchor(href: here.href.string, progression: here.locations.progression ?? 0, text: ReaderJS.normalize(words))
        return (anchor, here.copy(text: { $0 = Locator.Text(highlight: self.words) }))
    }

    /// The words the model asked the page to look for again after a late layout (`keepWordsOnPage`).
    var lookedForWords: [ReadingAnchor] = []
    /// Whether each of those looks may place his words as a restore does.
    var placingLooks: [Bool] = []
    func keepWordsOnPage(_ anchor: ReadingAnchor, placing: Bool, stillWanted: @escaping @MainActor () -> Bool) async -> VisibleRange? {
        lookedForWords.append(anchor)
        placingLooks.append(placing)
        return nil
    }
}

/// His place is the page he sees. A report that only the layout brought (after a tap that only
/// showed or hid the controls) never moves the saved place, the running head or "here".
@MainActor @Suite(.serialized) struct LayoutReportTests {
    struct Fixture {
        let model: ReaderModel
        let page: DriftingPage
        let app: AppModel
        let publication: Publication
    }

    static let hisWords = "these are the words at the top of the page he is reading now"
    static let nextWords = "a different page of words that a swipe brought onto the screen"

    /// Frankenstein opened fresh in the middle of one chapter, with no place of the Cloud's.
    static func open() async throws -> Fixture {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "layout-report-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let href = publication.readingOrder[10].url().string
        let start = Locator(href: try #require(AnyURL(string: href)), mediaType: .xhtml,
                            locations: .init(progression: 0.4, totalProgression: 0.30))
        let page = DriftingPage(at: start, words: hisWords)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        await model.load()
        // Readium's first report: the page the book opened on.
        await model.locationDidChange(start)
        try await Task.sleep(for: .milliseconds(300))
        return Fixture(model: model, page: page, app: app, publication: publication)
    }

    /// Readium's report of the next chapter's first page: a different boundary, a different file.
    static func nextChapter(_ f: Fixture) throws -> Locator {
        let href = f.publication.readingOrder[11].url().string
        return Locator(href: try #require(AnyURL(string: href)), mediaType: .xhtml,
                       locations: .init(progression: 0, totalProgression: 0.33))
    }

    @Test func aLayoutReportAfterATapThatShowedTheControlsKeepsHisPage() async throws {
        let f = try await Self.open()
        let head = f.model.runningHead
        let here = f.model.totalProgression
        let saved = f.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON

        // He taps the middle of the page: the touch, then the controls come up. Nothing turns.
        f.model.noteInteraction()
        f.model.controlsTapped(visible: true)
        // Page numbers come on; the layout shifts and Readium reports a boundary in the next chapter
        // while his words stay on screen.
        f.page.currentLocation = try Self.nextChapter(f)
        await f.model.locationDidChange(f.page.currentLocation!)
        try await Task.sleep(for: .milliseconds(300))

        let after = f.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON
        #expect(after == saved, "a report the layout brought was saved as his place")
        #expect(f.model.runningHead == head, "the running head followed Readium's report, not his page")
        #expect(abs(f.model.totalProgression - here) < 0.0001, "here followed Readium's report, not his page")
        f.model.close()
    }

    @Test func aLayoutReportWithNoTouchKeepsTheRunningHeadOnHisPage() async throws {
        let f = try await Self.open()
        let head = f.model.runningHead
        let here = f.model.totalProgression
        f.page.currentLocation = try Self.nextChapter(f)
        await f.model.locationDidChange(f.page.currentLocation!)
        try await Task.sleep(for: .milliseconds(300))
        #expect(f.model.runningHead == head, "the running head followed Readium's report, not his page")
        #expect(abs(f.model.totalProgression - here) < 0.0001, "here followed Readium's report, not his page")
        f.model.close()
    }

    /// gatefold#482: after a move of his, a reflow's restore puts his words on screen; then Readium lays the page out
    /// again in the new columns and reports its own place, another page with other words, with no move of his. His
    /// words stay his, and the page is asked to put them back: inside the restore's 1.2 s window, and after it (on
    /// CI's loaded iPad the report came 2 s late, and his words were read again from the wrong page).
    @Test(arguments: [false, true]) func aLayoutReportAfterARestoreLooksForHisWordsAgain(late: Bool) async throws {
        let f = try await Self.open()
        // His move: a swipe brings his page.
        f.model.noteInteraction()
        let his = try Self.nextChapter(f)
        f.page.words = Self.nextWords
        f.page.currentLocation = his
        await f.model.locationDidChange(his)
        try await Task.sleep(for: .milliseconds(300))
        let anchor = try #require(f.model.keeper.anchor)
        try #require(anchor.text == ReaderJS.normalize(Self.nextWords), "the swipe's page is his")
        // The iPad turns: a reflow whose restore finds his words on screen.
        f.model.keeper.reflowWillBegin(.rotation)
        f.model.reflowDidBegin()
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())
        if late { try await Task.sleep(for: .milliseconds(1300)) }
        // Readium lays the page out again and keeps its own place: the page after his.
        let after = Locator(href: his.href, mediaType: .xhtml, locations: .init(progression: 0.1, totalProgression: 0.335))
        f.page.words = "the words that start the page after his in the new columns"
        f.page.currentLocation = after
        await f.model.locationDidChange(after)
        for _ in 0..<40 where f.page.lookedForWords.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
        #expect(f.model.keeper.anchor == anchor, "his words were read again from the page the layout moved to")
        #expect(f.page.lookedForWords == [anchor], "his words weren't looked for again on the page the layout moved")
        #expect(f.page.placingLooks == [true], "the look after the restore couldn't place his words as the restore would")
        f.model.close()
    }

    /// How he moves to another page just after a reflow has put his page back.
    enum Move: String, CaseIterable { case turns, swipes, swipesAfterALateReport, jumps, jumpsBeforeItSettles, jumpsBeforeItSettlesAndALateReport, jumpsBackBeforeItSettles, opensFromContents }

    /// He moves in the 1.2 s after an unfold, while a report is still taken for the restore's: the page he moved to is
    /// his, and the next fold keeps it. The words kept were those of the page he had left, and the next fold put that
    /// page back (probe run 52061864793: a Duo folded and unfolded in Chapter XVIII came back on the book's cover).
    @Test(arguments: Move.allCases) func aMoveJustAfterAReflowIsThePageTheNextOneKeeps(_ move: Move) async throws {
        let f = try await Self.open()
        f.model.setPreferences { $0.pageTurn = move == .swipes || move == .swipesAfterALateReport ? .slide : .curl }
        try #require(f.model.keeper.anchor?.text == ReaderJS.normalize(Self.hisWords), "the page he opened on isn't his")
        f.model.reflowReportWindow = 60
        f.model.keeper.reflowWillBegin(.posture)
        f.model.reflowDidBegin()
        let left = f.page.currentLocation, next = try Self.nextChapter(f)
        // Its landing is reported only once the reflow has settled.
        if [.jumpsBeforeItSettles, .jumpsBeforeItSettlesAndALateReport, .jumpsBackBeforeItSettles].contains(move) { await f.model.go(toProgression: 0.7, rememberBack: true) }
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())
        /// Readium names the page he moved to, once it is on screen.
        func shows(_ page: Locator?, hisMove: Bool = false) async {
            f.page.words = Self.nextWords
            f.page.currentLocation = page
            if let page { await f.model.locationDidChange(page, hisMove: hisMove) }
        }
        switch move {
        case .turns:
            f.page.words = Self.nextWords
            f.page.currentLocation = next
            f.model.userTurnedPage()
        case .swipes, .swipesAfterALateReport:
            f.model.noteInteraction()
            f.model.noteDrag()
            // The layout's own late report, of the page still on screen, uses up his touch.
            if move == .swipesAfterALateReport, let left { await f.model.locationDidChange(left) }
            await shows(next)
        case .jumps:
            // The page moves only after the jump has read the words it left, as it did in that run.
            await f.model.go(toProgression: 0.7, rememberBack: true)
            await shows(f.page.currentLocation)
        case .jumpsBeforeItSettles: await shows(f.page.currentLocation)
        case .jumpsBeforeItSettlesAndALateReport:
            // The layout's own late report, of the page still on screen, comes before the landing's.
            let landing = f.page.currentLocation
            f.page.currentLocation = left
            if let left { await f.model.locationDidChange(left) }
            try await Task.sleep(for: .milliseconds(100))
            await shows(landing)
        // The app names the page itself, as Back's landing does.
        case .jumpsBackBeforeItSettles: await shows(f.page.currentLocation, hisMove: true)
        case .opensFromContents:
            await f.model.go(to: TOCEntry(id: 900, title: "The next chapter", level: 0, link: f.publication.readingOrder[11], progression: 0.33))
            await shows(next)
        }
        let here = try #require(f.page.currentLocation)
        try #require(here.href.string != left?.href.string, "\(move): he never left the page")
        for _ in 0..<40 where f.model.keeper.anchor?.text != ReaderJS.normalize(Self.nextWords) { try await Task.sleep(for: .milliseconds(25)) }
        #expect(f.model.keeper.anchor?.text == ReaderJS.normalize(Self.nextWords), "\(move): the words kept are still those of the page he left")
        // Where a move like this saves its page, that is still the one a reopen comes back to.
        let saves = [.turns, .jumps, .jumpsBeforeItSettlesAndALateReport, .opensFromContents].contains(move)
        func savedHere() -> Bool {
            let saved = f.model.keptPlace
            return saved?.href.string == here.href.string && saved?.locations.progression == here.locations.progression
        }
        for _ in 0..<40 where saves && !savedHere() { try await Task.sleep(for: .milliseconds(25)) }
        #expect(!saves || savedHere(), "\(move): the place saved isn't the page he moved to")
        // The layout names another boundary, his new words still on screen: nothing of his changes. (A turn looks again at
        // the page after 700 ms, and would take this one.)
        if move != .turns {
            f.page.words = "a line or two from before them, then " + Self.nextWords
            f.page.currentLocation = here.copy(locations: { $0.progression = max(0, ($0.progression ?? 0) + 0.01) })
            await f.model.locationDidChange(f.page.currentLocation!)
            try await Task.sleep(for: .milliseconds(200))
            #expect(!saves || savedHere(), "\(move): the layout's page was saved over his")
            #expect(f.model.keeper.anchor?.text == ReaderJS.normalize(Self.nextWords), "\(move): the layout's page took the place of his words")
        }
        // The next fold's restore asks for the page he moved to, already on screen: nothing to put back.
        f.model.keeper.reflowWillBegin(.posture)
        let shown = await f.page.visibleRange()
        let visible = try #require(shown)
        #expect(f.model.keeper.reflowDidSettle(visible: visible) == .none, "\(move): the next fold puts back the page he left")
        f.model.close()
    }

    /// The ways he leaves for another chapter as the device folds that name no place on the way there, and two jumps in a
    /// row, the first reported or not when he makes the second.
    enum FarJump: String, CaseIterable { case goesBack, followsAFootnote, opensFromContentsInScroll, jumpsTwice, jumpsTwiceTheFirstReported }

    /// anyhoo#1525: his jump is back while the device folds, and the layout then names the page he left, its boundary moved,
    /// before the jump's own report, as the fold runs or after it. The page he left is neither saved nor put back by the
    /// next fold.
    @Test(arguments: FarJump.allCases, [false, true])
    func aFoldsLateReportOfThePageHeLeftIsNeverHisJumps(_ jump: FarJump, asTheFoldRuns: Bool) async throws {
        let f = try await Self.open()
        defer { f.model.close() }
        f.model.setPreferences { $0.pageTurn = jump == .opensFromContentsInScroll ? .scroll : .curl }
        let opened = try #require(f.page.currentLocation)
        func savedAt(_ place: Locator) -> Bool {
            let saved = f.model.keptPlace
            return saved?.href.string == place.href.string && saved?.locations.progression == place.locations.progression
        }
        if jump == .goesBack {
            await f.model.go(toProgression: 0.7, rememberBack: true)
            let far = try #require(f.page.currentLocation)
            await f.model.locationDidChange(far)
            for _ in 0..<40 where !savedAt(far) { try await Task.sleep(for: .milliseconds(25)) }
            try #require(savedAt(far), "setup: the page he goes Back from isn't his place")
        }
        f.model.reflowReportWindow = 60
        f.model.keeper.reflowWillBegin(.posture)
        f.model.reflowDidBegin()
        var left = try #require(f.page.currentLocation)
        let inNext = try Self.nextChapter(f).copy(locations: { $0.progression = 0.35 })
        let landing: Locator
        switch jump {
        case .goesBack:
            await f.model.goBack()
            landing = try #require(f.page.currentLocation)
            try #require(landing.href == opened.href, "setup: Back never went")
        case .followsAFootnote:
            await f.model.follow(ReadiumShared.Link(href: inNext.href.string + "#note-3"))
            landing = inNext
        case .opensFromContentsInScroll:
            await f.model.go(to: TOCEntry(id: 900, title: "Partway in", level: 0,
                                          link: ReadiumShared.Link(href: inNext.href.string + "#part-2"), progression: 0.33))
            landing = inNext
        case .jumpsTwice, .jumpsTwiceTheFirstReported:
            await f.model.go(toProgression: 0.7, rememberBack: true)
            left = try #require(f.page.currentLocation)
            if jump == .jumpsTwiceTheFirstReported { await f.model.locationDidChange(left) }
            await f.model.go(toProgression: 0.95, rememberBack: true)
            landing = try #require(f.page.currentLocation)
        }
        try #require(landing.href != left.href, "setup: \(jump) stayed in its chapter")
        // Readium still names the page he left, as the new layout cuts it.
        let relaid = left.copy(locations: { $0.progression = ($0.progression ?? 0) + 0.004 })
        f.page.words = "a line the new layout put at the top of the page he left"
        f.page.currentLocation = relaid
        if asTheFoldRuns { await f.model.locationDidChange(relaid) }
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())
        if !asTheFoldRuns { await f.model.locationDidChange(relaid) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!savedAt(relaid), "\(jump): the page he left was saved as his place")
        // Then the page he went to.
        f.page.words = Self.nextWords
        f.page.currentLocation = landing
        await f.model.locationDidChange(landing)
        for _ in 0..<40 where !savedAt(landing) || f.model.keeper.anchor?.text != ReaderJS.normalize(Self.nextWords) {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(savedAt(landing), "\(jump): the place saved isn't the page he went to")
        #expect(f.model.keeper.anchor?.text == ReaderJS.normalize(Self.nextWords), "\(jump): the next fold puts back the page he left")
    }

    /// A link into another chapter hangs through a fold, and he swipes on in the page still shown: that page is his, with
    /// its words, so the next fold puts it back and not the one before it.
    @Test func aSwipeOnThePageAJumpNeverLeftKeepsItsWords() async throws {
        let f = try await Self.open()
        defer { f.model.close() }
        f.model.reflowReportWindow = 0
        f.model.keeper.reflowWillBegin(.posture)
        f.model.reflowDidBegin()
        await f.model.follow(ReadiumShared.Link(href: try Self.nextChapter(f).href.string + "#note-3"))
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())
        try await Task.sleep(for: .milliseconds(200))
        let swiped = try #require(f.page.currentLocation).copy(locations: { $0.progression = 0.5 })
        f.model.noteInteraction()
        f.page.words = Self.nextWords
        f.page.currentLocation = swiped
        await f.model.locationDidChange(swiped)
        for _ in 0..<40 where f.model.keptPlace?.locations.progression != 0.5 { try await Task.sleep(for: .milliseconds(25)) }
        #expect(f.model.keptPlace?.locations.progression == 0.5, "the page he swiped to isn't his place")
        #expect(f.model.keeper.anchor?.text == ReaderJS.normalize(Self.nextWords), "the next fold puts back the page before his swipe")
    }

    /// A Contents entry partway into another chapter never gets there through a fold, and he opens Contents again: the page
    /// still shown is his, as the new layout cuts it, not a report of a page he left.
    @Test func thePageHeTakesBackFromAContentsJumpIsHis() async throws {
        let f = try await Self.open()
        defer { f.model.close() }
        f.model.setPreferences { $0.pageTurn = .curl }
        f.model.reflowReportWindow = 60
        f.model.keeper.reflowWillBegin(.posture)
        f.model.reflowDidBegin()
        let link = ReadiumShared.Link(href: try Self.nextChapter(f).href.string + "#part-2")
        let jump = Task { await f.model.go(to: TOCEntry(id: 900, title: "Partway in", level: 0, link: link, progression: 0.33)) }
        try await Task.sleep(for: .milliseconds(200))
        let relaid = try #require(f.page.currentLocation).copy(locations: { $0.progression = 0.404 })
        f.page.words = "a line the new layout put at the top of his page"
        f.page.currentLocation = relaid
        // The screen shows it: the 41st of its chapter's 100 pages.
        f.page.screen = ScreenNow(path: "/" + relaid.href.string, scrollLeft: 16_000, scrollWidth: 40_000, viewportWidth: 400)
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())
        f.model.contentsOpened()
        await jump.value
        // Before any report, which could take the words itself.
        #expect(f.model.keeper.anchor?.text == ReaderJS.normalize(f.page.words), "its words aren't his")
        await f.model.locationDidChange(relaid)
        for _ in 0..<40 where f.model.keptPlace?.locations.progression != 0.404 { try await Task.sleep(for: .milliseconds(25)) }
        #expect(f.model.keptPlace?.href.string == relaid.href.string && f.model.keptPlace?.locations.progression == 0.404,
                "the page he took back isn't his place")
    }

    /// He swipes just after a fold, and the page's script still answers with the page he left as Readium names the next:
    /// nobody puts the old words back over the page he is swiping to.
    @Test func aSwipeJustAfterAReflowIsNotPulledBack() async throws {
        let f = try await Self.open()
        f.model.setPreferences { $0.pageTurn = .slide }
        f.model.reflowReportWindow = 60
        f.model.keeper.reflowWillBegin(.posture)
        f.model.reflowDidBegin()
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())
        f.model.noteInteraction()
        f.model.noteDrag()
        f.page.currentLocation = try Self.nextChapter(f)
        await f.model.locationDidChange(f.page.currentLocation!)
        try await Task.sleep(for: .milliseconds(300))
        #expect(f.page.lookedForWords.isEmpty, "the words of the page he left were put back under his swipe")
        f.model.close()
    }

    /// He swipes just after a fold, and the layout then moves the page off his new words: the words kept stay
    /// those of the page he swiped to.
    @Test func aLayoutReportJustAfterASwipeLeavesItsWordsKept() async throws {
        let f = try await Self.open()
        f.model.setPreferences { $0.pageTurn = .slide }
        f.model.reflowReportWindow = 60
        f.model.keeper.reflowWillBegin(.posture)
        f.model.reflowDidBegin()
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())
        f.model.noteInteraction()
        f.model.noteDrag()
        let here = try Self.nextChapter(f)
        f.page.words = Self.nextWords
        f.page.currentLocation = here
        await f.model.locationDidChange(here)
        for _ in 0..<40 where f.model.keeper.anchor?.href != here.href.string { try await Task.sleep(for: .milliseconds(25)) }
        try #require(f.model.keeper.anchor?.text == ReaderJS.normalize(Self.nextWords), "the swipe's words were never kept")
        f.page.words = "words the layout put on the page in the new columns"
        f.page.currentLocation = here.copy(locations: { $0.progression = ($0.progression ?? 0) + 0.1 })
        await f.model.locationDidChange(f.page.currentLocation!)
        try await Task.sleep(for: .milliseconds(300))
        #expect(f.model.keeper.anchor?.text == ReaderJS.normalize(Self.nextWords), "the layout's page took the place of his words")
        f.model.close()
    }

    /// He jumps as the fold lays the page out, his new words are read once it has, and the layout then moves the page off
    /// them: they stay kept.
    @Test func aLayoutReportJustAfterAJumpUnderAReflowLeavesItsWordsKept() async throws {
        let f = try await Self.open()
        f.model.reflowReportWindow = 60
        f.model.keeper.reflowWillBegin(.posture)
        f.model.reflowDidBegin()
        await f.model.go(toProgression: 0.7, rememberBack: true)
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())
        f.page.words = Self.nextWords
        _ = await f.model.captureAnchor()
        try #require(f.model.keeper.anchor?.text == ReaderJS.normalize(Self.nextWords), "the jump's words were never kept")
        let here = try #require(f.page.currentLocation)
        f.page.words = "words the layout put on the page in the new columns"
        f.page.currentLocation = here.copy(locations: { $0.progression = max(0, ($0.progression ?? 0) - 0.1) })
        await f.model.locationDidChange(f.page.currentLocation!)
        try await Task.sleep(for: .milliseconds(300))
        #expect(f.model.keeper.anchor?.text == ReaderJS.normalize(Self.nextWords), "the layout's page took the place of his jump's words")
        // A swipe from there is his next page.
        f.model.setPreferences { $0.pageTurn = .slide }
        f.model.noteInteraction()
        f.model.noteDrag()
        f.page.words = "the page he swiped to from where his jump landed"
        f.page.currentLocation = here.copy(locations: { $0.progression = ($0.progression ?? 0) + 0.1 })
        await f.model.locationDidChange(f.page.currentLocation!)
        try await Task.sleep(for: .milliseconds(300))
        #expect(f.model.keeper.anchor?.text == ReaderJS.normalize(f.page.words), "the words kept are still his jump's, not the page he swiped to")
        f.model.close()
    }

    /// He takes the Cloud's place just after a fold, and the layout then moves the page off its words: that is no move of
    /// his, and the words kept stay those he was taken to.
    @Test func aLayoutReportJustAfterALandingOfOursLeavesItsWordsKept() async throws {
        let f = try await ReaderSyncTests.make(remote: { pub, mapper in
            try await ReaderSyncTests.inkPadPlace(pub, mapper, index: 12, percent: 40)
        }, book: { $0.totalProgression = 0.05; $0.lastOpened = Date().addingTimeInterval(-600) }, startAt: 0.05)
        await f.model.load()
        try #require(f.model.suggestion != nil, "the Cloud's place is offered")
        f.model.reflowReportWindow = 60
        f.model.keeper.reflowWillBegin(.posture)
        f.model.reflowDidBegin()
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())
        await f.model.acceptSuggestion()
        try await Task.sleep(for: .milliseconds(300))
        f.page.anchorText = "the words at the place he was taken to"
        f.page.setWords("the words at the place he was taken to")
        _ = await f.model.captureAnchor()
        let landed = try #require(f.model.keeper.anchor, "the landing kept no words")
        f.page.anchorText = "words the layout put on the page in the new columns"
        f.page.setWords("words the layout put on the page in the new columns")
        let here = try #require(f.page.currentLocation)
        f.page.currentLocation = here.copy(locations: { $0.progression = max(0, ($0.progression ?? 0) - 0.1) })
        await f.model.locationDidChange(f.page.currentLocation!)
        try await Task.sleep(for: .milliseconds(300))
        #expect(f.model.keeper.anchor == landed, "the layout's page took the place of the words he was taken to")
        f.model.close()
    }

    /// What he did round a fold: a turn just before it, whose second look (700 ms on) comes after the fold's restore, or a
    /// drag that moved no page: before it, just after, or after it under Readium's loading sign.
    enum Before: String, CaseIterable { case turns, dragsAndMovesNothing, dragsAfterItAndMovesNothing, dragsUnderTheLoadingSign }

    /// Nothing he did moved the page after it: the page the new layout names then is not his, and his words stay
    /// kept, or folds one after another would walk his place backward.
    @Test(arguments: Before.allCases) func aMoveJustBeforeAReflowLeavesHisWordsKept(_ before: Before) async throws {
        let f = try await Self.open()
        f.model.setPreferences { $0.pageTurn = before == .turns ? .curl : .slide }
        f.model.reflowReportWindow = 60
        var his = Self.hisWords
        if before == .turns {
            his = Self.nextWords
            f.page.words = his
            f.page.currentLocation = try Self.nextChapter(f)
            f.model.userTurnedPage()
            for _ in 0..<40 where f.model.keeper.anchor?.text != ReaderJS.normalize(his) { try await Task.sleep(for: .milliseconds(10)) }
        } else if before == .dragsAndMovesNothing {
            f.model.noteInteraction()
            f.model.noteDrag()
        }
        try #require(f.model.keeper.anchor?.text == ReaderJS.normalize(his), "the page before the fold isn't his")
        f.model.keeper.reflowWillBegin(.posture)
        f.model.reflowDidBegin()
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())
        // The new layout's page doesn't hold his words yet. After a drag that could have moved it they are still on screen,
        // though Readium even names the next chapter.
        let here = try #require(f.page.currentLocation)
        f.page.words = "words from a little before his that start the page in the new columns, then "
            + (before == .dragsAfterItAndMovesNothing ? his : "none of his")
        f.page.loadingChapter = before == .dragsUnderTheLoadingSign
        if before == .dragsAfterItAndMovesNothing || before == .dragsUnderTheLoadingSign {
            f.model.noteInteraction()
            f.model.noteDrag()
        }
        f.page.currentLocation = Locator(href: here.href, mediaType: .xhtml, locations: .init(progression: 0.2, totalProgression: 0.29))
        if before == .dragsAfterItAndMovesNothing { f.page.currentLocation = try Self.nextChapter(f) }
        if before == .turns {
            try await Task.sleep(for: .milliseconds(1200))
        } else {
            await f.model.locationDidChange(f.page.currentLocation!)
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(f.model.keeper.anchor?.text == ReaderJS.normalize(his), "\(before): the layout's page took the place of his words")
        f.model.close()
    }

    enum Loads: CaseIterable { case atItsStart, asAnotherChapter, whereHeWas }
    /// He swipes on a page that says it didn't load, while a reflow waits for it. The chapter's first page, once it loads, is no
    /// move of his; another chapter's page is where his swipe went (anyhoo#345).
    @Test(arguments: Loads.allCases) func aSwipeOnAPageThatDidntLoadIsHisOnlyOffIt(loads: Loads) async throws {
        let f = try await Self.open()
        f.model.setPreferences { $0.pageTurn = .scroll }
        func saved() -> Locator? {
            f.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
        }
        let his = try #require(f.page.currentLocation).copy(locations: { $0.progression = 0.5; $0.totalProgression = 0.31 })
        f.model.noteInteraction()
        f.model.noteDrag()
        f.page.currentLocation = his
        await f.model.locationDidChange(his)
        for _ in 0..<200 where saved()?.locations.progression != 0.5 { try await Task.sleep(for: .milliseconds(25)) }
        try #require(saved()?.locations.progression == 0.5, "setup: his place wasn't saved")

        f.model.keeper.reflowWillBegin(.posture)
        f.model.reflowDidBegin()
        f.page.fileThatDidntLoad = his.href.string.split(separator: "/").last.map(String.init)
        f.model.noteInteraction()
        f.model.noteDrag()
        // The page that didn't load is named again first, unmoved: that settles nothing.
        await f.model.locationDidChange(his)
        f.page.fileThatDidntLoad = nil
        if loads == .whereHeWas {
            f.model.keeper.restoreDidComplete()
            f.model.reflowDidFinish(visible: await f.page.visibleRange())
            await f.model.locationDidChange(his)
            // With no touch since, the layout names the chapter beside it.
            let beside = try Self.nextChapter(f)
            f.page.currentLocation = beside
            await f.model.locationDidChange(beside)
            try await Task.sleep(for: .milliseconds(500))
            #expect(saved()?.locations.progression == 0.5, "a swipe that went nowhere made the layout's page his")
            f.model.close()
            return
        }
        let toAnotherChapter = loads == .asAnotherChapter
        let shown = toAnotherChapter ? try Self.nextChapter(f) : his.copy(locations: { $0.progression = 0; $0.totalProgression = 0.29 })
        f.page.words = Self.nextWords
        f.page.currentLocation = shown
        await f.model.locationDidChange(shown)
        if toAnotherChapter { f.model.keeper.restoreGaveWay() } else { f.model.keeper.restoreDidComplete() }
        f.model.reflowDidFinish(visible: await f.page.visibleRange())
        for _ in 0..<(toAnotherChapter ? 200 : 20) where saved()?.href != shown.href || !toAnotherChapter { try await Task.sleep(for: .milliseconds(25)) }
        let place = try #require(saved())
        #expect(place.href == (toAnotherChapter ? shown : his).href)
        #expect(place.locations.progression == (toAnotherChapter ? 0 : 0.5), "the place saved isn't the page he was on")
        f.model.close()
    }

    /// What his finger does round a turn of the iPad, and whether the page after it is his move.
    enum Finger: String, CaseIterable {
        case tapsBefore, tapsDuring, curlsAndSpringsBack, dragsUnderTheLoadingSign, holdsThenSwipes
        /// Once the page has settled: before the page is reported; between that report and one naming the same page
        /// again (build 146, run 52096461480: 0.3 s after it settled); before a report that comes late, the time for the
        /// reflow's own reports over; in slide too; and a swipe, which is his.
        case tapsAfter, tapsAfterItsReport, tapsBeforeALateReport, tapsAfterInSlide, swipesAfter
        var moves: Bool { self == .holdsThenSwipes || self == .swipesAfter }
        var turning: PageTurnStyle {
            switch self {
            case .holdsThenSwipes, .dragsUnderTheLoadingSign, .tapsAfterInSlide, .swipesAfter: .slide
            default: .curl
            }
        }
        var comesAfter: Bool { [.tapsAfter, .tapsAfterItsReport, .tapsBeforeALateReport, .tapsAfterInSlide, .swipesAfter].contains(self) }
    }

    /// He taps the page, which moves nothing, as the iPad turns: Readium's report of the page it laid out is no move of
    /// his, and the saved place stays on his words (anyhoo#1376, main run 51743479747). Nor is a curl that springs back,
    /// nor a drag under Readium's loading sign, where the page has nothing to scroll (anyhoo#1443).
    /// In slide, a finger down as the iPad turns that then swipes is a move, and its page is kept.
    @Test(arguments: Finger.allCases) func aTapAsTheIPadTurnsIsNotAMove(_ finger: Finger) async throws {
        let f = try await Self.open()
        f.model.setPreferences { $0.pageTurn = finger.turning }
        func saved() -> Locator? {
            f.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
        }
        // His move: a swipe brings his page, and its place is saved.
        f.model.noteInteraction()
        let his = try Self.nextChapter(f)
        f.page.words = Self.nextWords
        f.page.currentLocation = his
        await f.model.locationDidChange(his)
        for _ in 0..<200 where saved()?.href != his.href { try await Task.sleep(for: .milliseconds(25)) }
        try #require(saved()?.href == his.href, "his turn kept no place")

        // A tap that brings neither the controls nor a report: one that lets a jump's veil go, say.
        if finger != .tapsDuring, !finger.comesAfter { f.model.noteInteraction() }
        if finger == .dragsUnderTheLoadingSign {
            f.page.loadingChapter = true
            f.model.noteDrag()
            f.page.loadingChapter = false
        }
        f.model.reflowReportWindow = 60
        f.model.keeper.reflowWillBegin(.rotation)
        f.model.reflowDidBegin()
        switch finger {
        case .tapsBefore, .dragsUnderTheLoadingSign, .tapsAfter, .tapsAfterItsReport, .tapsBeforeALateReport, .tapsAfterInSlide,
             .swipesAfter: break
        case .tapsDuring: f.model.noteInteraction()
        case .curlsAndSpringsBack:
            f.model.noteDrag()
            f.model.dragDidNotTurn()
        case .holdsThenSwipes: f.model.noteDrag()
        }
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())
        let after = Locator(href: his.href, mediaType: .xhtml, locations: .init(progression: 0.1, totalProgression: 0.335))
        f.page.currentLocation = after
        if finger == .tapsAfterItsReport { await f.model.locationDidChange(after) }
        if finger.comesAfter { f.model.noteInteraction() }
        if finger == .swipesAfter { f.model.noteDrag() }
        if finger == .tapsBeforeALateReport { f.model.reflowReportWindow = 0 }
        await f.model.locationDidChange(after)
        for _ in 0..<40 where saved()?.locations.progression != after.locations.progression { try await Task.sleep(for: .milliseconds(25)) }
        let kept = saved()?.locations.progression
        if finger.moves {
            #expect(kept == after.locations.progression, "his swipe kept no place: \(kept ?? -1)")
        } else {
            #expect(kept == his.locations.progression, "\(finger): the page the layout brought was saved as his place: \(kept ?? -1)")
        }
        f.model.close()
    }

    /// #759's :297 (job 142033627884): the restore put his words on screen before the new columns had landed. While
    /// they were on their way, Readium reported the page the layout brought, with no move of his, and that report
    /// started a look of the landing guard's. When the columns landed, the restore's own look was turned away by the
    /// one still running, the check judged a page mid-move, and the cover lifted while the page moved under it. The
    /// reflow stays open until the columns land, so such a report starts no look, and the restore's late look is
    /// the only one, placing his words as the restore would.
    @Test func aLayoutReportWhileTheNewColumnsAreLateStartsNoLookOfItsOwn() async throws {
        let f = try await Self.open()
        // His move: a swipe brings his page.
        f.model.noteInteraction()
        let his = try Self.nextChapter(f)
        f.page.words = Self.nextWords
        f.page.currentLocation = his
        await f.model.locationDidChange(his)
        try await Task.sleep(for: .milliseconds(300))
        let anchor = try #require(f.model.keeper.anchor)
        try #require(anchor.text == ReaderJS.normalize(Self.nextWords), "the swipe's page is his")
        // The iPad turns: a reflow whose restore finds his words on screen, in columns that aren't the new ones yet.
        f.model.keeper.reflowWillBegin(.rotation)
        f.model.reflowDidBegin()
        let placed = await f.page.visibleRange()
        var lookedWhileLate: [ReadingAnchor] = []
        let finished = await f.model.finishRestore(visible: placed) {
            // The new columns on their way: Readium lays the page out and reports its own place, the page after his.
            let after = Locator(href: his.href, mediaType: .xhtml, locations: .init(progression: 0.1, totalProgression: 0.335))
            f.page.words = "the words that start the page after his in the new columns"
            f.page.currentLocation = after
            await f.model.locationDidChange(after)
            for _ in 0..<20 where f.page.lookedForWords.isEmpty { try? await Task.sleep(for: .milliseconds(25)) }
            lookedWhileLate = f.page.lookedForWords
            return true
        }
        #expect(lookedWhileLate.isEmpty, "a report while the new columns were late started a look of its own beside the restore's")
        #expect(finished, "the restore didn't finish")
        #expect(f.page.lookedForWords == [anchor], "his words weren't looked for once in the new columns")
        #expect(f.page.placingLooks == [true], "the restore's late look couldn't place his words as the restore would")
        #expect(f.model.keeper.anchor == anchor, "his words were read again from the page the layout moved to")
        f.model.close()
    }

    /// gatefold#534: the reflow's check judges his words, never progressions. A page whose text wasn't read is
    /// unproven, not his (build 46's check fell back to Readium's report and the page's end clamped to it); a page
    /// whose text holds other words is a loss, even where the progressions overlap.
    @Test func theReflowCheckJudgesHisWordsNeverProgressions() async throws {
        let f = try await Self.open()
        let anchor = try #require(f.model.keeper.anchor)
        try #require(anchor.text != nil, "his words were read")
        func check(_ visible: VisibleRange) -> String {
            f.model.keeper.reflowWillBegin(.rotation)
            f.model.reflowDidBegin()
            f.model.keeper.restoreDidComplete()
            f.model.reflowDidFinish(visible: visible)
            return f.model.anchorCheck
        }
        let around = (start: anchor.progression - 0.01, end: anchor.progression + 0.02)
        #expect(check(VisibleRange(href: anchor.href, start: around.start, end: around.end, text: nil)).hasPrefix("anchor-unread "),
                "a page with no words read was called his by its progressions")
        #expect(check(VisibleRange(href: anchor.href, start: around.start, end: around.end, text: Self.nextWords)).hasPrefix("anchor-lost "),
                "a page of other words was called his")
        #expect(check(VisibleRange(href: anchor.href, start: 0.9, end: 0.9, text: Self.hisWords)).hasPrefix("anchor-visible "),
                "his words on screen weren't seen, because Readium's report was elsewhere")
        f.model.close()
    }

    /// gatefold#534: the late look's second verdict is for its own reflow only. A look begun for an older reflow, or a
    /// read that missed the page's text, leaves the latest verdict standing.
    @Test func theLateCheckJudgesOnlyItsOwnReflowWithItsWordsRead() async throws {
        let f = try await Self.open()
        let anchor = try #require(f.model.keeper.anchor)
        try #require(anchor.text != nil, "his words were read")
        f.model.keeper.reflowWillBegin(.rotation)
        f.model.reflowDidBegin()
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: VisibleRange(href: anchor.href, start: 0.9, end: 0.9, text: Self.hisWords))
        let own = f.model.reflowNumber
        try #require(f.model.anchorCheck == "anchor-visible \(own)")
        f.model.rejudgeReflow(VisibleRange(href: anchor.href, start: 0.9, end: 0.9, text: nil), reflow: own)
        #expect(f.model.anchorCheck == "anchor-visible \(own)", "a late read that missed the page's text overturned the verdict")
        f.model.rejudgeReflow(VisibleRange(href: anchor.href, start: 0.9, end: 0.9, text: Self.nextWords), reflow: own - 1)
        #expect(f.model.anchorCheck == "anchor-visible \(own)", "an older reflow's late look overwrote the latest verdict")
        f.model.rejudgeReflow(VisibleRange(href: anchor.href, start: 0.9, end: 0.9, text: Self.nextWords), reflow: own)
        #expect(f.model.anchorCheck == "anchor-lost \(own)", "the late look found his words gone and the check didn't say so")
        f.model.close()
    }

    /// A swipe (slide or scroll mode) is a touch Readium owns: the words change, and that is his move.
    @Test func aSwipeThatBringsNewWordsIsStillHisMove() async throws {
        let f = try await Self.open()
        f.model.noteInteraction()
        let next = try Self.nextChapter(f)
        f.page.words = Self.nextWords
        f.page.currentLocation = next
        await f.model.locationDidChange(next)
        try await Task.sleep(for: .milliseconds(300))
        let saved = f.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON
            .flatMap { try? Locator(jsonString: $0) }
        #expect(saved?.href.string == next.href.string, "the swipe's page was not kept")
        #expect(abs(f.model.totalProgression - 0.33) < 0.0001)
        f.model.close()
    }

    /// Turning into the next chapter, Readium can first name the old one with the new page's words on
    /// screen, then correct itself: the correction is his turn's, never the layout's.
    @Test func aTurnReportedFirstInTheOldChapterIsKeptInTheNewOne() async throws {
        let f = try await Self.open()
        let next = try Self.nextChapter(f)
        let old = try #require(f.page.currentLocation)
        f.page.words = Self.nextWords
        f.page.currentLocation = Locator(href: old.href, mediaType: .xhtml, locations: .init(progression: 0.99, totalProgression: 0.32))
        f.model.userTurnedPage()
        try await Task.sleep(for: .milliseconds(200))
        f.page.currentLocation = next
        try await Task.sleep(for: .milliseconds(1500))
        let saved = f.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON
            .flatMap { try? Locator(jsonString: $0) }
        #expect(saved?.href.string == next.href.string, "the turn's corrected place was taken for the layout's")
        f.model.close()
    }

    /// A turn is always his, whatever came before it.
    @Test func aTurnAfterTheControlsIsStillHisMove() async throws {
        let f = try await Self.open()
        f.model.noteInteraction()
        f.model.controlsTapped(visible: true)
        f.model.controlsTapped(visible: false)
        let next = try Self.nextChapter(f)
        f.page.words = Self.nextWords
        f.page.currentLocation = next
        f.model.userTurnedPage()
        try await Task.sleep(for: .milliseconds(1200))
        let saved = f.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON
            .flatMap { try? Locator(jsonString: $0) }
        #expect(saved?.href.string == next.href.string, "the turn's page was not kept")
        f.model.close()
    }
}
