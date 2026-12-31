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

    /// His finger is on the page, or its slide is still coasting.
    var underHisHand = false
    var isUnderHisHand: Bool { underHisHand }
    /// The same finger drags the page, and doesn't only rest on it.
    var isMovingUnderHisHand = false
    /// What the reader does with a drag that has come to rest as a page is about to be named.
    var judgesADrag: (() -> Void)?
    func judgeADragAtRest() { judgesADrag?() }
    /// What the page does as his finger leaves with the app.
    var onRest: (() -> Void)?
    func comeToRestNow() { onRest?() }
    /// Runs before the page's own range is answered, as a slow page's would be.
    var beforeRange: (() async -> Void)?
    /// The page really on screen, when it isn't the one Readium names.
    var rangeOnScreen: VisibleRange?
    func pageRange() async -> VisibleRange? {
        await beforeRange?()
        if let rangeOnScreen { return rangeOnScreen }
        return await visibleRange()
    }

    /// Whether Readium's loading sign is up.
    var loadingChapter = false
    var showsLoadingSign: Bool { loadingChapter }
    /// The page's file while it says it didn't load.
    var fileThatDidntLoad: String?
    /// The screen as the web view's scroll view has it, when a test needs it read.
    var screen: ScreenNow?
    func screenNow() -> ScreenNow? { isSized ? screen : nil }
    func screenAsItIs() -> ScreenNow? { screen }
    /// False while the chapter has grown and its new length isn't agreed yet.
    var isSized = true
    /// Whether the page's script has heard of its last move.
    var hasCaughtUp = true
    func seesItselfOnScreen(within limit: Duration) async -> Bool { hasCaughtUp }

    /// Readium takes no jump.
    var refusesJumps = false
    @discardableResult func go(to locator: Locator) async -> Bool {
        guard !refusesJumps else { return false }
        currentLocation = locator
        return true
    }
    func go(to link: ReadiumShared.Link) async {}

    func visibleRange() async -> VisibleRange? {
        guard let here = currentLocation else { return nil }
        let start = here.locations.progression ?? 0
        return VisibleRange(href: here.href.string, start: start, end: min(1, start + 0.03), text: words + " and on down the page")
    }

    func progression(of quote: String) async -> Double? { currentLocation?.locations.progression }

    /// Runs once the first words are read and before they are answered, as a slow page's answer would come.
    var beforeAnchor: (() async -> Void)?
    func currentAnchor() async -> (ReadingAnchor, Locator)? {
        guard let here = currentLocation else { return nil }
        let words = self.words
        await beforeAnchor?()
        let anchor = ReadingAnchor(href: here.href.string, progression: here.locations.progression ?? 0, text: ReaderJS.normalize(words))
        return (anchor, here.copy(text: { $0 = Locator.Text(highlight: words) }))
    }

    /// The words the model asked the page to look for again after a late layout (`keepWordsOnPage`).
    var lookedForWords: [ReadingAnchor] = []
    /// Whether each of those looks may place his words as a restore does.
    var placingLooks: [Bool] = []
    /// Runs during such a look, with what the page asks before each move of its own.
    var duringLook: ((@escaping @MainActor () -> Bool) -> Void)?
    func keepWordsOnPage(_ anchor: ReadingAnchor, placing: Bool, stillWanted: @escaping @MainActor () -> Bool) async -> VisibleRange? {
        lookedForWords.append(anchor)
        placingLooks.append(placing)
        duringLook?(stillWanted)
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
        var sync: StubSync?
    }

    static let hisWords = "these are the words at the top of the page he is reading now"
    static let nextWords = "a different page of words that a swipe brought onto the screen"

    /// Frankenstein opened fresh in the middle of one chapter, with no place of the Cloud's.
    static func open(words: String = hisWords) async throws -> Fixture {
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
        let page = DriftingPage(at: start, words: words)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        await model.load()
        // Readium's first report: the page the book opened on.
        await model.locationDidChange(start)
        try await Task.sleep(for: .milliseconds(300))
        return Fixture(model: model, page: page, app: app, publication: publication, sync: sync)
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
        // It is saved too: an app ended here reopens on it (anyhoo#1498).
        func savedHere() -> Bool {
            let saved = f.model.keptPlace
            return saved?.href.string == here.href.string && saved?.locations.progression == here.locations.progression
        }
        for _ in 0..<40 where !savedHere() { try await Task.sleep(for: .milliseconds(25)) }
        #expect(savedHere(), "\(move): the place saved isn't the page he moved to")
        // The layout names another boundary, his new words still on screen: nothing of his changes. (A turn looks again at
        // the page after 700 ms, and would take this one.)
        if move != .turns {
            f.page.words = "a line or two from before them, then " + Self.nextWords
            f.page.currentLocation = here.copy(locations: { $0.progression = max(0, ($0.progression ?? 0) + 0.01) })
            await f.model.locationDidChange(f.page.currentLocation!)
            try await Task.sleep(for: .milliseconds(200))
            #expect(savedHere(), "\(move): the layout's page was saved over his")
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
        let saved = try await Self.saves(f, here)
        #expect(saved, "the place saved isn't the page he swiped to")
        f.model.close()
    }

    /// A fold settles, then he drags in Slide; its report hasn't come yet.
    private static func dragsJustAfterAReflow(movedBefore: Bool, words: String = hisWords) async throws -> Fixture {
        let f = try await open(words: words)
        f.model.setPreferences { $0.pageTurn = .slide }
        if movedBefore {
            f.page.currentLocation = f.page.currentLocation?.copy(locations: { $0.progression = 0.5; $0.totalProgression = 0.31 })
            f.model.noteInteraction()
            f.model.noteDrag()
            await f.model.locationDidChange(f.page.currentLocation!)
            try #require(f.model.keptPlace?.locations.progression == 0.5, "his swipe before the fold wasn't saved")
        }
        f.model.reflowReportWindow = 60
        f.model.keeper.reflowWillBegin(.posture)
        f.model.reflowDidBegin()
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())
        f.model.noteInteraction()
        f.model.noteDrag()
        return f
    }

    /// The layout's late report of the page he is leaving comes first and spends his touch: the page he swiped to is still
    /// saved, in a book he had already moved in, and leaving the usual way keeps it (anyhoo#1498).
    @Test(arguments: [false, true]) func aSwipeAfterALateReportIsSaved(movedBefore: Bool) async throws {
        let f = try await Self.dragsJustAfterAReflow(movedBefore: movedBefore)
        await f.model.locationDidChange(f.page.currentLocation!)
        let next = try Self.nextChapter(f)
        f.page.words = Self.nextWords
        f.page.currentLocation = next
        await f.model.locationDidChange(next)
        // As the app does when he leaves it a moment later.
        try await Task.sleep(for: .milliseconds(300))
        if let owed = f.model.owedPlaceOnLeaving() { await f.model.keepOwedPlace(owed) } else { f.model.keepTurnNow() }
        let saved = try await Self.saves(f, next)
        #expect(saved, "he swiped, left, and the place saved is the page before")
        f.model.close()
    }

    /// He drags and the page springs back: the page named again is no move, and a book he hasn't moved in keeps no place.
    @Test func aSwipeThatSpringsBackSavesNothing() async throws {
        let f = try await Self.dragsJustAfterAReflow(movedBefore: false)
        let saved = f.model.keptPlace?.locations.progression
        await f.model.locationDidChange(f.page.currentLocation!)
        try await Task.sleep(for: .milliseconds(200))
        #expect(f.model.keptPlace?.locations.progression == saved, "a page he never left was saved as a move of his")
        f.model.close()
    }

    /// What a layout may do between his drag and its page: name another boundary with his words still on screen, as Readium
    /// does when the new columns land.
    private static func namesAnotherBoundary(_ f: Fixture) async throws {
        let here = try #require(f.page.currentLocation)
        f.page.words = "a line or two from before them, then " + hisWords
        f.page.currentLocation = here.copy(locations: { $0.progression = ($0.progression ?? 0) - 0.01 })
        await f.model.locationDidChange(f.page.currentLocation!)
        try await Task.sleep(for: .milliseconds(200))
    }

    /// The boundary the layout names before his swipe's page comes doesn't take the swipe's save, in a book he had already
    /// moved in too, where it spends the drag's touch.
    @Test(arguments: [false, true]) func aBoundaryNamedBeforeASwipesPageIsNotSavedForIt(movedBefore: Bool) async throws {
        let f = try await Self.dragsJustAfterAReflow(movedBefore: movedBefore)
        let saved = f.model.keptPlace?.locations.progression
        try await Self.namesAnotherBoundary(f)
        if !movedBefore { #expect(f.model.keptPlace?.locations.progression == saved, "the layout's boundary was saved as his swipe") }
        let next = try Self.nextChapter(f)
        f.page.words = Self.nextWords
        f.page.currentLocation = next
        await f.model.locationDidChange(next)
        let swiped = try await Self.saves(f, next)
        #expect(swiped, "the page he swiped to was never saved")
        f.model.close()
    }

    /// His drag springs back and he taps for the controls: whatever the layout names after that is no swipe of his, even
    /// off his words.
    @Test(arguments: [false, true]) func aTapForTheControlsEndsADragsClaim(movedBefore: Bool) async throws {
        let f = try await Self.dragsJustAfterAReflow(movedBefore: movedBefore)
        let saved = f.model.keptPlace?.locations.progression
        f.model.noteInteraction()
        f.model.controlsTapped(visible: true)
        f.page.words = "words the layout put on the page in the new columns"
        f.page.currentLocation = f.page.currentLocation?.copy(locations: { $0.progression = ($0.progression ?? 0) + 0.1 })
        await f.model.locationDidChange(f.page.currentLocation!)
        try await Task.sleep(for: .milliseconds(200))
        #expect(f.model.keptPlace?.locations.progression == saved, "the layout's page was saved after a tap for the controls")
        f.model.close()
    }

    /// The page the layout moved to: another boundary, his words off it.
    private static func theLayoutMovesThePage(_ f: Fixture) async throws {
        f.page.words = "words the layout put on the page in the new columns"
        f.page.currentLocation = f.page.currentLocation?.copy(locations: { $0.progression = ($0.progression ?? 0) + 0.1 })
        await f.model.locationDidChange(f.page.currentLocation!)
        try await Task.sleep(for: .milliseconds(200))
    }

    /// Waits for the place saved to be `place`; whether it was.
    private static func saves(_ f: Fixture, _ place: Locator) async throws -> Bool {
        func saved() -> Bool { f.model.keptPlace?.href.string == place.href.string && f.model.keptPlace?.locations.progression == place.locations.progression }
        for _ in 0..<40 where !saved() { try await Task.sleep(for: .milliseconds(25)) }
        return saved()
    }

    /// The layout's late report spends the drag's touch, and he jumps before the drag's page comes: the page the layout
    /// names after the jump's isn't taken for the drag's.
    @Test func aJumpEndsADragsClaim() async throws {
        let f = try await Self.dragsJustAfterAReflow(movedBefore: true)
        await f.model.locationDidChange(f.page.currentLocation!)
        await f.model.go(toProgression: 0.7, rememberBack: true)
        let landing = try #require(f.page.currentLocation)
        f.page.words = Self.nextWords
        await f.model.locationDidChange(landing)
        let landed = try await Self.saves(f, landing)
        try #require(landed, "the jump's page was never saved")
        try await Self.theLayoutMovesThePage(f)
        #expect(f.model.keptPlace?.locations.progression == landing.locations.progression, "the layout's page was saved over his jump's")
        f.model.close()
    }

    /// A cover has no words to look for: a swipe off it, into the next file, is saved, and a boundary the layout names in the
    /// cover's own file is not.
    @Test func aSwipeOffAPageWithNoWordsIsSaved() async throws {
        let f = try await Self.dragsJustAfterAReflow(movedBefore: false, words: "")
        let before = f.model.keptPlace?.locations.progression
        f.page.currentLocation = f.page.currentLocation?.copy(locations: { $0.progression = ($0.progression ?? 0) + 0.01 })
        await f.model.locationDidChange(f.page.currentLocation!)
        try await Task.sleep(for: .milliseconds(200))
        #expect(f.model.keptPlace?.locations.progression == before, "a boundary in the cover's own file was saved as a swipe")
        let next = try Self.nextChapter(f)
        f.page.words = Self.nextWords
        f.page.currentLocation = next
        await f.model.locationDidChange(next)
        let saved = try await Self.saves(f, next)
        #expect(saved, "the page he swiped to from the cover was never saved")
        f.model.close()
    }

    /// Readium names one page while another is on the screen: the one named is not saved.
    @Test func aPageNamedButNotOnTheScreenIsNotSaved() async throws {
        let f = try await Self.dragsJustAfterAReflow(movedBefore: false)
        let saved = f.model.keptPlace?.locations.progression
        let here = try #require(f.page.currentLocation)
        f.page.rangeOnScreen = VisibleRange(href: here.href.string, start: 0.8, end: 0.83, text: Self.nextWords)
        try await Self.theLayoutMovesThePage(f)
        #expect(f.model.keptPlace?.locations.progression == saved, "a page that isn't on the screen was saved")
        f.model.close()
    }

    /// Readium names the page once, while it still coasts: it isn't saved on its way, and is once it rests.
    @Test func aPageNamedAsItCoastsIsSavedOnceItRests() async throws {
        let f = try await Self.dragsJustAfterAReflow(movedBefore: false)
        let saved = f.model.keptPlace?.locations.progression
        let next = try Self.nextChapter(f)
        f.page.underHisHand = true
        f.page.words = Self.nextWords
        f.page.currentLocation = next
        await f.model.locationDidChange(next)
        try await Task.sleep(for: .milliseconds(200))
        #expect(f.model.keptPlace?.locations.progression == saved, "a page still on its way was saved")
        f.page.underHisHand = false
        let rested = try await Self.saves(f, next)
        #expect(rested, "the page came to rest and was never saved")
        f.model.close()
    }

    /// The layout names a boundary off the screen while his swipe's page, named before it, still coasts: the swipe's page is
    /// saved once it rests.
    @Test func aBoundaryNamedAsASwipeCoastsDoesNotLoseIt() async throws {
        let f = try await Self.dragsJustAfterAReflow(movedBefore: false)
        let left = try #require(f.page.currentLocation)
        let next = try Self.nextChapter(f)
        f.page.underHisHand = true
        f.page.words = Self.nextWords
        f.page.currentLocation = next
        await f.model.locationDidChange(next)
        await f.model.locationDidChange(left.copy(locations: { $0.progression = ($0.progression ?? 0) + 0.1 }))
        f.page.underHisHand = false
        let rested = try await Self.saves(f, next)
        #expect(rested, "the page he swiped to was lost to a boundary the layout named")
        f.model.close()
    }

    /// The layout has the page off his words as its text is read, and back on them as it is measured: no swipe.
    @Test func aPageThatMovesBetweenItsTwoReadsIsNoSwipe() async throws {
        let f = try await Self.dragsJustAfterAReflow(movedBefore: false)
        let saved = f.model.keptPlace?.locations.progression
        let here = try #require(f.page.currentLocation)
        f.page.words = "words the layout put on the page in the new columns"
        f.page.beforeRange = { [page = f.page] in page.words = "a line or two from before them, then " + Self.hisWords }
        f.page.currentLocation = here.copy(locations: { $0.progression = ($0.progression ?? 0) - 0.01 })
        await f.model.locationDidChange(f.page.currentLocation!)
        try await Task.sleep(for: .milliseconds(300))
        #expect(f.model.keptPlace?.locations.progression == saved, "the layout's boundary was saved as his swipe")
        f.model.close()
    }

    /// He closes the book as his swipe's page is saved, its words not read yet: the page is kept.
    @Test(arguments: [false, true]) func closingAsASwipeIsSavedKeepsItsPage(movedBefore: Bool) async throws {
        let f = try await Self.dragsJustAfterAReflow(movedBefore: movedBefore)
        await f.model.locationDidChange(f.page.currentLocation!)
        let (answers, answer) = AsyncStream.makeStream(of: Void.self)
        f.page.beforeAnchor = { for await _ in answers {} }
        let next = try Self.nextChapter(f)
        f.page.words = Self.nextWords
        f.page.currentLocation = next
        await f.model.locationDidChange(next)
        try await Task.sleep(for: .milliseconds(300))
        try #require(f.model.keptPlace?.href.string != next.href.string, "the page was saved before its words were read")
        f.model.close()
        answer.finish()
        let saved = try await Self.saves(f, next)
        #expect(saved, "he swiped, closed, and the place saved is the page before")
    }

    /// A read of the layout's words that ends after his swipe is saved, begun before the swipe's page came or as it was being
    /// saved: the words the next fold puts back are his swipe's.
    @Test(arguments: [false, true]) func aLateReadOfTheLayoutsWordsNeverReplacesASwipes(begunAsItIsSaved: Bool) async throws {
        let f = try await Self.dragsJustAfterAReflow(movedBefore: false)
        let here = try #require(f.page.currentLocation)
        let next = try Self.nextChapter(f)
        let (layoutAnswers, layoutAnswer) = AsyncStream.makeStream(of: Void.self)
        let (swipeAnswers, swipeAnswer) = AsyncStream.makeStream(of: Void.self)
        func theLayoutNamesAPage() async throws {
            f.page.beforeAnchor = { for await _ in layoutAnswers {} }
            f.page.rangeOnScreen = VisibleRange(href: here.href.string, start: 0.8, end: 0.83, text: nil)
            try await Self.theLayoutMovesThePage(f)
            f.page.rangeOnScreen = nil
        }
        if !begunAsItIsSaved { try await theLayoutNamesAPage() }
        f.page.beforeAnchor = begunAsItIsSaved ? { for await _ in swipeAnswers {} } : nil
        f.page.words = Self.nextWords
        f.page.currentLocation = next
        await f.model.locationDidChange(next)
        if begunAsItIsSaved {
            try await Task.sleep(for: .milliseconds(300))
            try await theLayoutNamesAPage()
            swipeAnswer.finish()
        }
        let saved = try await Self.saves(f, next)
        #expect(saved, "the page he swiped to was never saved")
        layoutAnswer.finish()
        try await Task.sleep(for: .milliseconds(200))
        #expect(f.model.keeper.anchor?.text == ReaderJS.normalize(Self.nextWords), "the layout's words took the place of his swipe's")
        f.model.close()
    }

    /// The layout's late report spends the drag's touch, and the swipe's page is named only once the fold is no longer recent:
    /// it is saved, and the words from before it are not put back over it. `boundaryAfter`: the layout's report is late too,
    /// and names another boundary.
    @Test(arguments: [false, true], [false, true])
    func aSwipeThatOutlastsTheReflowIsSaved(movedBefore: Bool, boundaryAfter: Bool) async throws {
        let f = try await Self.dragsJustAfterAReflow(movedBefore: movedBefore)
        if !boundaryAfter { await f.model.locationDidChange(f.page.currentLocation!) }
        // The fold ended 70 s ago and he dragged 55 s into its 60 s window.
        f.model.reflowSettledAt = Date().addingTimeInterval(-70)
        f.model.draggedAt = Date().addingTimeInterval(-15)
        if boundaryAfter {
            let here = try #require(f.page.currentLocation)
            let boundary = here.copy(locations: { $0.progression = (here.locations.progression ?? 0) - 0.01 })
            f.page.words = "a line or two from before them, then " + Self.hisWords
            f.page.currentLocation = boundary
            await f.model.locationDidChange(boundary)
        }
        let looked = f.page.lookedForWords.count
        let next = try Self.nextChapter(f)
        f.page.words = Self.nextWords
        f.page.currentLocation = next
        await f.model.locationDidChange(next)
        let saved = try await Self.saves(f, next)
        #expect(saved, "the page he swiped to was never saved")
        #expect(f.page.lookedForWords.count == looked, "the words he swiped away from were put back over his page")
        f.model.close()
    }

    /// His swipe's page is reported as usual once the fold is no longer recent, and then the layout names another boundary: the
    /// swipe's page stays his place.
    @Test(arguments: [false, true]) func aBoundaryAfterALateSwipeIsNotSavedOverIt(movedBefore: Bool) async throws {
        let f = try await Self.dragsJustAfterAReflow(movedBefore: movedBefore)
        f.model.reflowSettledAt = Date().addingTimeInterval(-70)
        f.model.draggedAt = Date().addingTimeInterval(-15)
        let next = try Self.nextChapter(f).copy(locations: { $0.progression = 0.4 })
        f.page.words = Self.nextWords
        f.page.currentLocation = next
        await f.model.locationDidChange(next)
        let saved = try await Self.saves(f, next)
        try #require(saved, "setup: his swipe wasn't saved")
        try await Task.sleep(for: .milliseconds(300))
        let boundary = next.copy(locations: { $0.progression = 0.39 })
        f.page.words = "a line or two from before them, then " + Self.nextWords
        f.page.currentLocation = boundary
        await f.model.locationDidChange(boundary)
        try await Task.sleep(for: .milliseconds(1500))
        #expect(f.model.keptPlace?.locations.progression == 0.4, "the layout's boundary was saved over the page he swiped to")
        f.model.close()
    }

    /// The layout's boundary is still being written when his swipe's page is seen and he closes the book: the older write
    /// never lands over the swipe's page.
    @Test func anOlderWriteNeverLandsOverASwipeKeptOnClosing() async throws {
        let f = try await Self.dragsJustAfterAReflow(movedBefore: true)
        let (writes, write) = AsyncStream.makeStream(of: Void.self)
        f.model.unmappedPlaceWait = .seconds(600)
        f.model.mappingWait = { for await _ in writes {} }
        let boundary = try #require(f.page.currentLocation).copy(locations: { $0.progression = 0.49 })
        f.page.words = "a line or two from before them, then " + Self.hisWords
        f.page.currentLocation = boundary
        let older = Task { await f.model.locationDidChange(boundary) }
        try await Task.sleep(for: .milliseconds(300))
        let (answers, answer) = AsyncStream.makeStream(of: Void.self)
        f.page.beforeAnchor = { for await _ in answers {} }
        let next = try Self.nextChapter(f)
        f.page.words = Self.nextWords
        f.page.currentLocation = next
        await f.model.locationDidChange(next)
        try await Task.sleep(for: .milliseconds(300))
        f.model.close()
        write.finish()
        answer.finish()
        await older.value
        try await Task.sleep(for: .milliseconds(200))
        #expect(f.model.keptPlace?.href.string == next.href.string, "the layout's boundary was written over his swipe's page")
    }

    /// He closes the book while the swipe's own write is mapped: that write still lands, with the page's words.
    @Test func closingAsASwipesOwnWriteIsMappedKeepsItsWords() async throws {
        let f = try await Self.dragsJustAfterAReflow(movedBefore: true)
        await f.model.locationDidChange(f.page.currentLocation!)
        let (writes, write) = AsyncStream.makeStream(of: Void.self)
        let (reached, reach) = AsyncStream.makeStream(of: Void.self)
        f.model.unmappedPlaceWait = .seconds(600)
        f.model.mappingWait = { reach.yield(); for await _ in writes {} }
        let next = try Self.nextChapter(f)
        f.page.words = Self.nextWords
        f.page.currentLocation = next
        await f.model.locationDidChange(next)
        for await _ in reached { break }
        f.model.close()
        write.finish()
        for _ in 0..<40 where f.model.keptPlace?.text.highlight == nil { try await Task.sleep(for: .milliseconds(25)) }
        #expect(f.model.keptPlace?.href.string == next.href.string)
        #expect(f.model.keptPlace?.text.highlight == Self.nextWords, "the words of the page he left on were dropped")
    }

    /// He swipes on while the first swipe's words are still being read: the words kept are the second page's.
    @Test func aSlowReadOfOneSwipesWordsNeverReplacesTheNexts() async throws {
        let f = try await Self.dragsJustAfterAReflow(movedBefore: false)
        let (answers, answer) = AsyncStream.makeStream(of: Void.self)
        f.page.beforeAnchor = { for await _ in answers {} }
        let first = try #require(f.page.currentLocation).copy(locations: { $0.progression = 0.45 })
        f.page.words = "the page between, on its way past"
        f.page.currentLocation = first
        await f.model.locationDidChange(first)
        try await Task.sleep(for: .milliseconds(300))
        f.page.beforeAnchor = nil
        f.model.noteInteraction()
        f.model.noteDrag()
        let next = first.copy(locations: { $0.progression = 0.5 })
        f.page.words = Self.nextWords
        f.page.currentLocation = next
        await f.model.locationDidChange(next)
        let saved = try await Self.saves(f, next)
        #expect(saved, "the page he swiped on to was never saved")
        answer.finish()
        try await Task.sleep(for: .milliseconds(200))
        #expect(f.model.keeper.anchor?.text == ReaderJS.normalize(Self.nextWords), "the first page's words took the place of the second's")
        f.model.close()
    }

    /// The page's text still answers with the words he left as Readium names the next page: looked at again, it is saved.
    @Test func aSwipeWhoseTextAnswersLateIsSaved() async throws {
        let f = try await Self.dragsJustAfterAReflow(movedBefore: false)
        let next = try Self.nextChapter(f)
        f.page.currentLocation = next
        await f.model.locationDidChange(next)
        try await Task.sleep(for: .milliseconds(150))
        f.page.words = Self.nextWords
        let saved = try await Self.saves(f, next)
        #expect(saved, "the page he swiped to was never saved")
        f.model.close()
    }

    /// Once his swipe is saved the drag is spent: the page the layout names next takes neither the place nor the words the
    /// next fold puts back, however late the page answered.
    @Test func aSavedSwipeKeepsItsWordsFromTheLayoutsNextPage() async throws {
        let f = try await Self.dragsJustAfterAReflow(movedBefore: true)
        await f.model.locationDidChange(f.page.currentLocation!)
        f.page.beforeRange = { try? await Task.sleep(for: .milliseconds(150)) }
        let next = try Self.nextChapter(f)
        f.page.words = Self.nextWords
        f.page.currentLocation = next
        await f.model.locationDidChange(next)
        let saved = try await Self.saves(f, next)
        try #require(saved, "the page he swiped to was never saved")
        try await Self.theLayoutMovesThePage(f)
        #expect(f.model.keptPlace?.locations.progression == next.locations.progression, "the layout's page was saved over his swipe's")
        #expect(f.model.keeper.anchor?.text == ReaderJS.normalize(Self.nextWords), "the layout's page took the place of his words")
        f.model.close()
    }

    /// He takes the Cloud's place just after a fold and drags as it lands: the landing is his place, and the page the layout
    /// names next isn't saved over it.
    @Test func aCloudLandingEndsADragsClaim() async throws {
        let f = try await ReaderSyncTests.make(remote: { pub, mapper in
            try await ReaderSyncTests.inkPadPlace(pub, mapper, index: 12, percent: 40)
        }, book: { $0.totalProgression = 0.05; $0.lastOpened = Date().addingTimeInterval(-600) }, startAt: 0.05)
        await f.model.load()
        f.model.setPreferences { $0.pageTurn = .slide }
        try #require(f.model.suggestion != nil, "the Cloud's place is offered")
        f.model.reflowReportWindow = 60
        f.model.keeper.reflowWillBegin(.posture)
        f.model.reflowDidBegin()
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())
        var dragged = false
        f.model.landingWriteWait = { [model = f.model, page = f.page] in
            guard !dragged else { return }
            dragged = true
            page.anchorText = Self.nextWords
            page.setWords(Self.nextWords)
            await model.captureAnchor()
            model.noteInteraction()
            model.noteDrag()
        }
        await f.model.acceptSuggestion()
        try #require(dragged, "the landing was never recorded")
        let landed = try #require(f.page.currentLocation)
        try await Task.sleep(for: .milliseconds(300))
        let kept = try #require(f.model.keptPlace?.locations.progression)
        // Readium names the landing's page again, which spends the drag's touch.
        await f.model.locationDidChange(landed)
        try await Task.sleep(for: .milliseconds(300))
        f.page.anchorText = "words the layout put on the page in the new columns"
        f.page.setWords("words the layout put on the page in the new columns")
        f.page.currentLocation = landed.copy(locations: { $0.progression = ($0.progression ?? 0) + 0.1 })
        await f.model.locationDidChange(f.page.currentLocation!)
        try await Task.sleep(for: .milliseconds(300))
        #expect(f.model.keptPlace?.locations.progression == kept, "the layout's page was saved over the Cloud's place")
        f.model.close()
    }

    /// The page is slow to answer, and he has swiped on by the time it does: the page named first is not saved, the one he
    /// swiped on to is.
    @Test func aSlowAnswerNeverSavesAPageHeHasSwipedPast() async throws {
        let f = try await Self.dragsJustAfterAReflow(movedBefore: false)
        let first = try #require(f.page.currentLocation).copy(locations: { $0.progression = 0.45 })
        let next = try Self.nextChapter(f)
        let (answers, answer) = AsyncStream.makeStream(of: Void.self)
        f.page.beforeRange = { for await _ in answers { break } }
        f.page.words = "the page between, on its way past"
        f.page.currentLocation = first
        await f.model.locationDidChange(first)
        try await Task.sleep(for: .milliseconds(100))
        f.page.beforeRange = nil
        f.model.noteInteraction()
        f.model.noteDrag()
        answer.yield()
        try await Task.sleep(for: .milliseconds(200))
        #expect(f.model.keptPlace?.locations.progression != first.locations.progression, "a page he had swiped past was saved")
        f.page.words = Self.nextWords
        f.page.currentLocation = next
        await f.model.locationDidChange(next)
        let saved = try await Self.saves(f, next)
        #expect(saved, "the page he swiped on to was never saved")
        f.model.close()
    }

    /// He drags as a fold is still laying the page out, and nothing has moved when it ends: the restore's own page, named
    /// next, is no move of his.
    @Test func aDragDuringAReflowDoesntSaveTheRestoresPage() async throws {
        let f = try await Self.open()
        f.model.setPreferences { $0.pageTurn = .slide }
        let saved = f.model.keptPlace?.locations.progression
        f.model.reflowReportWindow = 60
        f.model.keeper.reflowWillBegin(.posture)
        f.model.reflowDidBegin()
        f.model.noteInteraction()
        f.model.noteDrag()
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())
        f.page.words = "words the restore put on the page in the new columns"
        f.page.currentLocation = f.page.currentLocation?.copy(locations: { $0.progression = ($0.progression ?? 0) - 0.01 })
        await f.model.locationDidChange(f.page.currentLocation!)
        try await Task.sleep(for: .milliseconds(200))
        #expect(f.model.keptPlace?.locations.progression == saved, "the restore's page was saved as a move of his")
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

    /// The iPad turns before the page rests: a drag on its way back to where it began is told from a swipe on its way to
    /// the next page (anyhoo#1609).
    @Test func aDragOnItsWayBackAsTheIPadTurnsIsToldFromASwipe() {
        let web = NSObject(), next = NSObject()
        func at(_ x: CGFloat, _ page: NSObject? = nil) -> ReaderHostController.PageStand {
            .init(web: ObjectIdentifier(page ?? web), numbers: [0, 0, 800, 1000, x, 0, 8000, 1000])
        }
        let rest = at(1600)
        #expect(at(1600).isGoingBack(to: rest, last: nil), "back already, before any look")
        #expect(at(1620).isGoingBack(to: rest, last: at(1640)), "on its way back from a drag on")
        #expect(at(1580).isGoingBack(to: rest, last: at(1560)), "on its way back from a drag back")
        #expect(!at(1700).isGoingBack(to: rest, last: at(1640)), "on its way to the next page")
        #expect(!at(1500).isGoingBack(to: rest, last: at(1560)), "on its way to the page before")
        #expect(!at(1640).isGoingBack(to: rest, last: nil), "which way isn't known yet")
        #expect(!at(1600, next).isGoingBack(to: rest, last: at(1640)), "another chapter's page")
    }

    enum Slides: String, CaseIterable {
        case springsBack, springsBackTwice, springsBackDuringIt, springsBackAfterIt
        /// Moves of his: a swipe not yet reported, alone or with a drag after it that springs back; a swipe on, reported, and
        /// back again to where the first began, not yet reported.
        case swipes, swipesThenSpringsBack, swipesOnAndBack
        var moves: Bool { [.swipes, .swipesThenSpringsBack, .swipesOnAndBack].contains(self) }
    }

    /// In slide, a drag that springs back turns no page: the page the iPad's next turn lays out isn't his move, and his
    /// saved place stays on his words (anyhoo#1609). A swipe round it still is.
    @Test(arguments: Slides.allCases) func aSlideThatSpringsBackIsNotAMove(_ slides: Slides) async throws {
        let f = try await Self.open()
        f.model.setPreferences { $0.pageTurn = .slide }
        func saved() -> Double? {
            f.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON
                .flatMap { try? Locator(jsonString: $0) }?.locations.progression
        }
        func saves(_ place: Locator) async throws -> Bool {
            for _ in 0..<200 where saved() != place.locations.progression { try await Task.sleep(for: .milliseconds(25)) }
            return saved() == place.locations.progression
        }
        func swipe() { f.model.noteInteraction(); f.model.noteDrag() }
        func springBack(_ drags: Int = 1) {
            let mark = f.model.markBeforeADrag()
            for _ in 0..<drags { swipe() }
            f.model.dragsSprangBack(since: mark)
        }
        let chapter = try Self.nextChapter(f)
        func at(_ progression: Double) -> Locator {
            Locator(href: chapter.href, mediaType: .xhtml, locations: .init(progression: progression, totalProgression: 0.33 + progression / 100))
        }
        let his = at(0.5)
        swipe()
        f.page.words = Self.nextWords
        f.page.currentLocation = his
        await f.model.locationDidChange(his)
        let kept = try await saves(his)
        try #require(kept, "setup: his swipe kept no place")

        switch slides {
        case .springsBack: springBack()
        case .springsBackTwice: springBack(2)
        case .springsBackDuringIt, .springsBackAfterIt: break
        case .swipes: swipe()
        case .swipesThenSpringsBack:
            swipe()
            springBack()
        case .swipesOnAndBack:
            let mark = f.model.markBeforeADrag()
            swipe()
            f.page.currentLocation = at(0.6)
            await f.model.locationDidChange(at(0.6))
            let on = try await saves(at(0.6))
            try #require(on, "setup: his swipe on kept no place")
            swipe()
            f.model.dragsSprangBack(since: mark)
        }
        f.model.reflowReportWindow = 60
        f.model.keeper.reflowWillBegin(.rotation)
        f.model.reflowDidBegin()
        if slides == .springsBackDuringIt { springBack() }
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())
        if slides == .springsBackAfterIt { springBack() }
        let after = at(0.48)
        f.page.currentLocation = after
        await f.model.locationDidChange(after)
        if slides.moves {
            let moved = try await saves(after)
            #expect(moved, "\(slides): the page he swiped to was never saved: \(saved() ?? -1)")
        } else {
            for _ in 0..<40 where saved() == his.locations.progression { try await Task.sleep(for: .milliseconds(25)) }
            #expect(saved() == his.locations.progression, "\(slides): the page the layout brought was saved as his: \(saved() ?? -1)")
        }
        f.model.close()
    }

    /// In Curl he lifts a leaf a little and lets it go, on a page whose words of his start partway down, as they do once the
    /// Duo has shut on them. Readium names the page beneath, then the page put back, whose own first words come before his
    /// (anyhoo#1698, builds 150 and 151). His place and his words stay; the turn he makes next is his.
    /// `touchesAgain`: he takes hold of the page again before Readium names the page put back.
    @Test(arguments: [false, true]) func aCurlDragThatTurnsNothingKeepsHisPlace(touchesAgain: Bool) async throws {
        let f = try await Self.open()
        f.model.setPreferences { $0.pageTurn = .curl }
        func saved() -> Locator? {
            f.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
        }
        let chapter = try Self.nextChapter(f)
        func at(_ progression: Double) -> Locator {
            Locator(href: chapter.href, mediaType: .xhtml, locations: .init(progression: progression, totalProgression: 0.33 + progression / 100))
        }
        func turns(to place: Locator, words: String) async throws {
            f.model.noteInteraction()
            f.page.words = words
            f.page.currentLocation = place
            f.model.userTurnedPage()
            await f.model.locationDidChange(place)
            for _ in 0..<200 where saved()?.locations.progression != place.locations.progression { try await Task.sleep(for: .milliseconds(25)) }
        }
        try await turns(to: at(0.5), words: Self.nextWords)
        // A turn looks again at the page after 700 ms, and would take the page put back.
        await f.model.turnLook?.value
        let his = try #require(saved()), words = try #require(f.model.keeper.anchor)
        try #require(his.locations.progression == 0.5, "setup: his turn kept no place")

        f.model.noteInteraction()
        f.model.noteDrag()
        await f.model.locationDidChange(at(0.6), duringTurn: true)
        f.model.dragDidNotTurn()
        if touchesAgain { f.model.noteInteraction() }
        f.page.words = "a line or two from before them, then " + Self.nextWords
        f.page.currentLocation = at(0.48)
        await f.model.locationDidChange(at(0.48))
        await f.model.takeWordsLaidBackOn()
        for _ in 0..<40 where saved() == his { try await Task.sleep(for: .milliseconds(25)) }
        #expect(saved() == his, "a drag that turned nothing moved his place to \(saved()?.locations.progression ?? -1)")
        #expect(f.model.keeper.anchor == words, "a drag that turned nothing took the page's first words for his")

        try await turns(to: at(0.7), words: Self.hisWords)
        #expect(saved()?.locations.progression == 0.7, "the turn after it kept no place")
        f.model.close()
    }

    /// A leaf laid back while his words were lost, the page beneath's read as his: the page's own are taken.
    @Test func aCurlDragThatTurnsNothingTakesThePagesWordsWhenHisAreOffIt() async throws {
        let f = try await Self.open()
        f.model.setPreferences { $0.pageTurn = .curl }
        f.model.noteInteraction()
        f.model.dragDidNotTurn()
        f.page.words = Self.nextWords
        await f.model.takeWordsLaidBackOn()
        #expect(f.model.keeper.anchor?.text == ReaderJS.normalize(Self.nextWords))
        f.model.close()
    }

    enum MovedLayout: String, CaseIterable { case anotherPage, onlyTheLength }
    enum DragEnds: String, CaseIterable {
        case springsBack, turns, springsBackThenTurns
        /// The layout's page is named before the drag has been seen to rest.
        case springsBackAsAPageIsNamed
        var turnsAPage: Bool { self == .turns || self == .springsBackThenTurns }
    }

    /// The layout moves the page, or only makes its chapter longer, under his finger. A drag that then springs back is no move
    /// of his, so the page the layout brings next isn't saved. One that turns the page is, and so is a second swipe begun
    /// before the first has settled (anyhoo#1688).
    @Test(arguments: MovedLayout.allCases, DragEnds.allCases)
    func aDragThatSpringsBackInAMovedLayoutIsNotAMove(_ moved: MovedLayout, ends: DragEnds) async throws {
        final class Web {}
        let web = Web()
        func stand(_ x: CGFloat, length: CGFloat) -> ReaderHostController.PageStand {
            .init(web: ObjectIdentifier(web), numbers: [0, 0, 900, 900, x, 0, length, 900])
        }
        let f = try await Self.open()
        defer { f.model.close() }
        f.model.setPreferences { $0.pageTurn = .slide }
        func saved() -> Double? {
            f.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON
                .flatMap { try? Locator(jsonString: $0) }?.locations.progression
        }
        let chapter = try Self.nextChapter(f)
        func reports(_ x: CGFloat, length: CGFloat, _ words: String) async {
            let progression = Double(x / length)
            let place = Locator(href: chapter.href, mediaType: .xhtml, locations: .init(progression: progression, totalProgression: 0.33 + progression / 100))
            f.page.words = words
            f.page.currentLocation = place
            f.page.screen = ScreenNow(path: "/" + chapter.href.string, scrollLeft: Double(x), scrollWidth: Double(length), viewportWidth: 900)
            await f.model.locationDidChange(place)
        }
        f.model.noteInteraction()
        f.model.noteDrag()
        await reports(4500, length: 9000, Self.nextWords)
        for _ in 0..<200 where saved() != 0.5 { try await Task.sleep(for: .milliseconds(25)) }
        try #require(saved() == 0.5, "setup: his swipe kept no place")

        f.model.reflowReportWindow = 60
        f.model.keeper.reflowWillBegin(.rotation)
        f.model.reflowDidBegin()
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())

        let rest = stand(4500, length: 9000), mark = f.model.markBeforeADrag()
        var judge = ReaderHostController.DragJudge(rest: rest)
        judge.look(at: rest, hand: .resting, drags: f.model.drags)
        f.model.noteInteraction()
        f.page.underHisHand = true
        let (x, length): (CGFloat, CGFloat) = moved == .anotherPage ? (3600, 9000) : (4500, 9900)
        judge.look(at: stand(x, length: length), hand: .resting, drags: f.model.drags)
        await reports(x, length: length, "words the turned layout brought")

        f.model.noteDrag()
        judge.look(at: stand(x + 200, length: length), hand: .moving, drags: f.model.drags)
        if ends == .springsBackThenTurns {
            judge.look(at: stand(x + 100, length: length), hand: .moving, drags: f.model.drags)
            f.model.noteInteraction()
            f.model.noteDrag()
        }
        let end = ends.turnsAPage ? x + 900 : x
        if ends.turnsAPage { judge.look(at: stand(x + 500, length: length), hand: .moving, drags: f.model.drags) }
        for _ in 0..<2 { judge.look(at: stand(end, length: length), hand: .off, drags: f.model.drags) }
        f.page.underHisHand = false
        let takesBack = { ReaderHostController.takeBackADragThatSprangBack(judge, at: stand(end, length: length), rest: rest, since: mark, in: f.model) }
        if ends == .springsBackAsAPageIsNamed { f.page.judgesADrag = takesBack } else { takesBack() }

        if !ends.turnsAPage {
            await reports(2700, length: length, "words the late layout brought")
            try await Task.sleep(for: .milliseconds(1500))
            #expect(saved() == 0.5, "the page the layout brought was saved as his: \(saved() ?? -1)")
        } else {
            let his = Double(end / length)
            await reports(end, length: length, "words on the page he swiped to")
            for _ in 0..<200 where saved() != his { try await Task.sleep(for: .milliseconds(25)) }
            #expect(saved() == his, "the page he swiped to was never saved: \(saved() ?? -1)")
        }
    }

    struct LayoutUnderADrag: CustomTestStringConvertible {
        /// The layout moves the page as his finger rests on it, or names one midway through the drag.
        let movesThePage: Bool, turns: Bool
        /// The reflow's own reports are over.
        let settled: Bool
        /// Readium names the page he turned to before the drag is seen to rest.
        let namedFirst: Bool
        var testDescription: String {
            "\(movesThePage ? "moves the page" : "names one midway"), \(turns ? "he turns" : "springs back"), \(settled ? "settled" : "just turned")\(namedFirst ? ", named first" : "")"
        }
        static let all = [true, false].flatMap { moves in
            [true, false].flatMap { settled in
                [(false, false), (true, false), (true, true)].map { LayoutUnderADrag(movesThePage: moves, turns: $0.0, settled: settled, namedFirst: $0.1) }
            }
        }
    }

    /// A page the layout brings up under his drag is his only while the drag may turn to it: one that turns nothing leaves his
    /// place and its words as they were, and one that turns a page leaves him on that page (anyhoo#1702).
    @Test(arguments: LayoutUnderADrag.all)
    func aPageTheLayoutNamesUnderADragIsNotKept(_ layout: LayoutUnderADrag) async throws {
        final class Web {}
        let web = Web()
        func stand(_ x: CGFloat) -> ReaderHostController.PageStand {
            .init(web: ObjectIdentifier(web), numbers: [0, 0, 900, 900, x, 0, 9000, 900])
        }
        let f = try await Self.open()
        defer { f.model.close() }
        f.model.setPreferences { $0.pageTurn = .slide }
        func saved() -> Locator? {
            f.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
        }
        let chapter = try Self.nextChapter(f)
        func shows(_ x: CGFloat, _ words: String) -> Locator {
            let progression = Double(x / 9000)
            let place = Locator(href: chapter.href, mediaType: .xhtml, locations: .init(progression: progression, totalProgression: 0.33 + progression / 100))
            f.page.words = words
            f.page.currentLocation = place
            f.page.screen = ScreenNow(path: "/" + chapter.href.string, scrollLeft: Double(x), scrollWidth: 9000, viewportWidth: 900)
            return place
        }
        f.model.noteInteraction()
        f.model.noteDrag()
        await f.model.locationDidChange(shows(4500, Self.nextWords))
        for _ in 0..<200 where saved()?.locations.progression != 0.5 { try await Task.sleep(for: .milliseconds(25)) }
        let his = try #require(saved()), anchor = try #require(f.model.keeper.anchor)
        try #require(his.locations.progression == 0.5 && his.text.highlight == Self.nextWords, "setup: his swipe kept no place")

        f.model.reflowReportWindow = layout.settled ? 0 : 60
        f.model.keeper.reflowWillBegin(.rotation)
        f.model.reflowDidBegin()
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())
        // The turned page starts a little before his words.
        _ = shows(4500, "a line or two from before them, then " + Self.nextWords)

        let rest = stand(4500), mark = f.model.markBeforeADrag()
        var judge = ReaderHostController.DragJudge(rest: rest)
        judge.look(at: rest, hand: .resting, drags: f.model.drags)
        f.model.noteInteraction()
        f.page.underHisHand = true
        let from: CGFloat = layout.movesThePage ? 3600 : 4500
        if layout.movesThePage {
            judge.look(at: stand(from), hand: .resting, drags: f.model.drags)
            await f.model.locationDidChange(shows(from, "words the turned layout brought"))
        }
        f.model.noteDrag()
        f.page.isMovingUnderHisHand = true
        judge.look(at: stand(from + 200), hand: .moving, drags: f.model.drags)
        if !layout.movesThePage { await f.model.locationDidChange(shows(from + 200, "words between two pages")) }
        try await Task.sleep(for: .milliseconds(600))
        if layout.turns { judge.look(at: stand(from + 500), hand: .moving, drags: f.model.drags) }

        let end = layout.turns ? from + 900 : from
        for _ in 0..<2 { judge.look(at: stand(end), hand: .off, drags: f.model.drags) }
        f.page.underHisHand = false
        f.page.isMovingUnderHisHand = false
        f.page.lookedForWords = []
        let turnedTo = "words on the page he swiped to"
        let place = shows(end, layout.turns ? turnedTo : layout.movesThePage ? "words the turned layout brought" : "a line or two from before them, then " + Self.nextWords)
        if layout.namedFirst { await f.model.locationDidChange(place) }
        ReaderHostController.dragCameToRest(judge, at: stand(end), rest: rest, since: mark, in: f.model)
        if layout.turns, !layout.namedFirst { await f.model.locationDidChange(place) }
        try await Task.sleep(for: .milliseconds(1500))
        if layout.turns {
            #expect(saved()?.locations.progression == Double(end / 9000), "the page he swiped to was never saved: \(saved()?.locations.progression ?? -1)")
            #expect(f.model.keeper.anchor?.text == ReaderJS.normalize(turnedTo), "the words aren't those of the page he swiped to")
            #expect(f.page.lookedForWords.isEmpty, "the page he swiped to was taken back to older words")
        } else {
            #expect(saved()?.locations.progression == 0.5, "a drag that turned nothing moved his place: \(saved()?.locations.progression ?? -1)")
            #expect(saved()?.text.highlight == Self.nextWords, "a drag that turned nothing changed the words of his place")
            #expect(f.model.keeper.anchor == anchor, "a drag that turned nothing took other words as his")
            // The layout's next page isn't his either.
            await f.model.locationDidChange(shows(2700, "words the late layout brought"))
            try await Task.sleep(for: .milliseconds(1000))
            #expect(saved()?.locations.progression == 0.5, "the layout's next page was saved as his: \(saved()?.locations.progression ?? -1)")
        }
    }

    /// The same down a chapter, where nothing watches the drag come to rest (anyhoo#1702).
    @Test(arguments: [false, true])
    func aPageTheLayoutNamesUnderAScrollIsNotKept(scrollsOn: Bool) async throws {
        let f = try await Self.open()
        defer { f.model.close() }
        f.model.setPreferences { $0.pageTurn = .scroll }
        func saved() -> Locator? {
            f.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
        }
        let chapter = try Self.nextChapter(f)
        func shows(_ progression: Double, _ words: String) -> Locator {
            let place = Locator(href: chapter.href, mediaType: .xhtml, locations: .init(progression: progression, totalProgression: 0.33 + progression / 100))
            f.page.words = words
            f.page.currentLocation = place
            f.page.screen = ScreenNow(path: "/" + chapter.href.string, scrollLeft: 0, scrollWidth: 900, viewportWidth: 900,
                                      down: .init(length: 9000, top: progression * 9000, viewport: 900))
            return place
        }
        f.model.noteInteraction()
        f.model.noteDrag()
        await f.model.locationDidChange(shows(0.5, Self.nextWords))
        for _ in 0..<200 where saved()?.locations.progression != 0.5 { try await Task.sleep(for: .milliseconds(25)) }
        let anchor = try #require(f.model.keeper.anchor)
        try #require(saved()?.text.highlight == Self.nextWords, "setup: his scroll kept no place")
        f.model.reflowReportWindow = 0
        f.model.keeper.reflowWillBegin(.rotation)
        f.model.reflowDidBegin()
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())

        f.model.noteInteraction()
        f.page.underHisHand = true
        f.model.noteDrag()
        f.page.isMovingUnderHisHand = true
        await f.model.locationDidChange(shows(0.53, "words on the way down"))
        try await Task.sleep(for: .milliseconds(600))

        f.page.lookedForWords = []
        let end = scrollsOn ? 0.6 : 0.5
        let place = shows(end, scrollsOn ? "words where he let go" : Self.nextWords)
        f.page.underHisHand = false
        f.page.isMovingUnderHisHand = false
        if scrollsOn { await f.model.locationDidChange(place) }
        try await Task.sleep(for: .milliseconds(1500))
        #expect(saved()?.locations.progression == end, "his place is \(saved()?.locations.progression ?? -1)")
        if scrollsOn {
            #expect(f.model.keeper.anchor?.text == "words where he let go", "the words aren't those where he let go")
            #expect(f.page.lookedForWords.isEmpty, "his scroll was taken back to older words")
        } else {
            #expect(saved()?.text.highlight == Self.nextWords, "a scroll that went nowhere changed the words of his place")
            #expect(f.model.keeper.anchor == anchor, "a scroll that went nowhere took other words as his")
            await f.model.locationDidChange(shows(0.3, "words the late layout brought"))
            try await Task.sleep(for: .milliseconds(1000))
            #expect(saved()?.locations.progression == 0.5, "the layout's next page was saved as his: \(saved()?.locations.progression ?? -1)")
        }
    }

    /// A book whose place is a page his swipe reached, and his next drags on it, judged as the reader judges them (anyhoo#1702).
    @MainActor final class DragPages {
        final class Web {}
        var web = Web(), chapter: Locator
        let f: Fixture
        var down = false
        private var drag: (mark: ReaderModel.DragMark, judge: ReaderHostController.DragJudge, rest: ReaderHostController.PageStand)?
        private var draggedTo = 0.0
        /// A finger counts as one drag, however far it goes (`TouchNoticer`).
        private var isDragNoted = false

        init(_ pageTurn: PageTurnStyle = .slide, placed: Bool = true) async throws {
            f = try await LayoutReportTests.open()
            chapter = try LayoutReportTests.nextChapter(f)
            f.model.setPreferences { $0.pageTurn = pageTurn }
            down = pageTurn == .scroll
            guard placed else { return }
            f.model.noteInteraction()
            f.model.noteDrag()
            await f.model.locationDidChange(shows(0.5, LayoutReportTests.nextWords))
            for _ in 0..<200 where saved != 0.5 { try await Task.sleep(for: .milliseconds(25)) }
            try #require(saved == 0.5 && f.model.keeper.anchor?.text == ReaderJS.normalize(LayoutReportTests.nextWords), "setup: his swipe kept no place")
        }
        var kept: Locator? { f.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) } }
        var saved: Double? { kept?.locations.progression }

        func stand(_ progression: Double) -> ReaderHostController.PageStand {
            .init(web: ObjectIdentifier(web), numbers: [0, 0, 900, 900, CGFloat(progression * 9000), 0, 9000, 900])
        }
        @discardableResult func shows(_ progression: Double, _ words: String, length: Double = 9000, top: Double? = nil) -> Locator {
            let place = Locator(href: chapter.href, mediaType: .xhtml, locations: .init(progression: progression, totalProgression: 0.33 + progression / 100))
            f.page.words = words
            f.page.currentLocation = place
            f.page.screen = ScreenNow(path: "/" + chapter.href.string, scrollLeft: down ? 0 : progression * 9000, scrollWidth: down ? 900 : 9000,
                                      viewportWidth: 900, down: down ? .init(length: length, top: top ?? progression * 9000, viewport: 900) : nil)
            return place
        }
        func rest(at progression: Double) {
            var judge = ReaderHostController.DragJudge(rest: stand(progression))
            judge.look(at: stand(progression), hand: .resting, drags: f.model.drags)
            drag = (f.model.markBeforeADrag(), judge, stand(progression))
            f.model.noteInteraction()
            isDragNoted = false
            f.page.underHisHand = true
        }
        func move(to progression: Double) {
            if !isDragNoted { f.model.noteDrag() }
            isDragNoted = true
            f.page.isMovingUnderHisHand = true
            draggedTo = progression
            drag?.judge.look(at: stand(progression), hand: .moving, drags: f.model.drags)
        }
        func layoutMovesIt(to progression: Double) {
            drag?.judge.look(at: stand(progression), hand: .resting, drags: f.model.drags)
        }
        /// `goingTo`: the page a swipe still sliding is put on, as the reader does before the new layout, and its words.
        func turnsTheIPad(goingTo end: (Double, String)? = nil, readLate: Bool = false, _ during: () -> Void = {}) async {
            f.model.reflowReportWindow = 0
            var words: Locator?
            if let end {
                let named = f.page.currentLocation
                shows(end.0, end.1)
                f.page.currentLocation = named
                words = f.model.swipeEndsNowAsHeTurns()?.copy(text: { $0 = Locator.Text(highlight: end.1) })
            }
            if let words, !readLate { f.model.takeSwipeWordsAsHeTurns(words) }
            f.model.keeper.reflowWillBegin(.rotation)
            f.model.reflowDidBegin()
            if let words, readLate { f.model.takeSwipeWordsAsHeTurns(words) }
            during()
            f.model.keeper.restoreDidComplete()
            f.model.reflowDidFinish(visible: await f.page.visibleRange())
        }
        /// As the reader does when the app leaves or the iPad turns with the page still sliding. `back`: to where the drag began.
        func stopsSliding(at progression: Double, _ words: String, back: Bool = false) {
            guard !down, let (mark, _, _) = drag else { return }
            drag = nil
            if back, !f.model.dragSprangBackAsHeTurns(since: mark, afterALayout: false) { return }
            let named = f.page.currentLocation
            shows(progression, words)
            f.page.currentLocation = named
            f.model.swipeEndsNowAsHeTurns()
        }
        /// The iPad turns with his next drag past half a page, or flicked back out of the next chapter, where only the page named is known.
        func turnsBeforeTheNextDragEnds(back: Bool) {
            guard let (mark, _, rest) = drag else { return }
            drag = nil
            guard back ? f.model.dragSprangBackAsHeTurns(since: mark, afterALayout: false) : f.model.namedTheSwipeBefore(mark) else { return }
            f.model.swipeEndsNowAsHeTurns(asNamed: true, dragged: back ? nil : stand(draggedTo).numbers[4] - rest.numbers[4])
        }
        func letGo() {
            f.page.underHisHand = false
            f.page.isMovingUnderHisHand = false
        }
        func comesToRest(at progression: Double) {
            letGo()
            // Only a slide's drag is watched to its rest.
            guard !down, let (mark, begun, rest) = drag else { return }
            drag = nil
            var judge = begun
            for _ in 0..<2 { judge.look(at: stand(progression), hand: .off, drags: f.model.drags) }
            ReaderHostController.dragCameToRest(judge, at: stand(progression), rest: rest, since: mark, in: f.model)
        }
    }

    /// A book with no place has none after a drag that turns nothing, and no other device hears of one.
    @Test(arguments: [PageTurnStyle.slide, .scroll], [0.4, 0.42])
    func aDragThatTurnsNothingGivesABookNoPlace(_ pageTurn: PageTurnStyle, named: Double) async throws {
        let d = try await DragPages(pageTurn, placed: false), f = d.f
        defer { f.model.close() }
        d.chapter = try #require(f.page.currentLocation)
        d.shows(0.4, Self.hisWords)
        try #require(d.kept == nil, "setup: the book has a place already")
        var told = 0
        f.app.library.onPlaceRecorded = { _ in told += 1 }
        d.rest(at: 0.4)
        d.move(to: 0.42)
        await f.model.locationDidChange(d.shows(named, "words under his finger"))
        try await Task.sleep(for: .milliseconds(1200))
        #expect(told == 0, "a page under his finger was sent on")
        d.shows(0.4, Self.hisWords)
        d.comesToRest(at: 0.4)
        try await Task.sleep(for: .milliseconds(1500))
        #expect(d.kept == nil, "a drag that turned nothing gave the book a place: \(d.saved ?? -1)")
        #expect(told == 0, "a page he never turned to was sent on")
    }

    /// A page named under his finger is sent on once he lets go there.
    @Test(arguments: [PageTurnStyle.slide, .scroll]) func aPageHeldUnderHisFingerIsSentOnceHeLetsGo(_ pageTurn: PageTurnStyle) async throws {
        let d = try await DragPages(pageTurn), f = d.f
        defer { f.model.close() }
        var told: [Double?] = []
        f.app.library.onPlaceRecorded = { _ in told.append(d.saved) }
        d.rest(at: 0.5)
        d.move(to: 0.55)
        d.move(to: 0.6)
        await f.model.locationDidChange(d.shows(0.6, "words on the page he swiped to"))
        try await Task.sleep(for: .milliseconds(1000))
        #expect(told.isEmpty, "a page under his finger was sent on")
        d.comesToRest(at: 0.6)
        try await Task.sleep(for: .milliseconds(1500))
        #expect(d.saved == 0.6 && told.last == 0.6, "his page wasn't sent: \(told)")
    }

    /// His last swipe's words come only after a second drag has turned nothing: they are saved with its page.
    @Test func wordsReadLateAreSavedWithTheSwipesPage() async throws {
        let d = try await DragPages(), f = d.f
        defer { f.model.close() }
        let swipedTo = "words on the page he swiped to"
        var held = true
        f.page.beforeAnchor = { while held { try? await Task.sleep(for: .milliseconds(5)) } }
        d.rest(at: 0.5)
        d.move(to: 0.55)
        let place = d.shows(0.6, swipedTo)
        d.comesToRest(at: 0.6)
        let first = Task { await f.model.locationDidChange(place) }
        try await Task.sleep(for: .milliseconds(50))
        d.rest(at: 0.6)
        d.move(to: 0.62)
        let midway = d.shows(0.62, "words between two pages")
        let second = Task { await f.model.locationDidChange(midway) }
        try await Task.sleep(for: .milliseconds(100))
        d.shows(0.6, swipedTo)
        d.comesToRest(at: 0.6)
        held = false
        await first.value
        await second.value
        try await Task.sleep(for: .milliseconds(1500))
        #expect(d.saved == 0.6, "his place is \(d.saved ?? -1)")
        #expect(d.kept?.text.highlight == swipedTo, "his page was saved without its words")
    }

    /// Back into the chapter before, then two drags that turn nothing with the iPad turned between them.
    @Test func dragsAfterASwipeBackIntoAChapterLeaveHisWords() async throws {
        let d = try await DragPages(), f = d.f
        defer { f.model.close() }
        let swipedTo = "words on the last page of the chapter before"
        d.rest(at: 0.5)
        d.move(to: 0.45)
        await f.model.locationDidChange(d.shows(0.45, "words between two pages"))
        let before = try #require(AnyURL(string: f.publication.readingOrder[10].url().string))
        d.chapter = Locator(href: before, mediaType: .xhtml, locations: .init(progression: 0.9, totalProgression: 0.32))
        d.web = DragPages.Web()
        d.shows(0.9, swipedTo)
        d.comesToRest(at: 0.9)
        for drag in 0..<2 {
            d.rest(at: 0.9)
            d.move(to: 0.88)
            await f.model.locationDidChange(d.shows(0.88, "words between two pages"))
            try await Task.sleep(for: .milliseconds(400))
            let first = f.model.reflowNumber == 0
            d.shows(0.9, first ? swipedTo : "a line or two from before them, then " + swipedTo)
            d.comesToRest(at: 0.9)
            // A page swiped back to is saved once its chapter has had its time to be laid out.
            for _ in 0..<280 where drag == 0 && d.saved != 0.9 { try await Task.sleep(for: .milliseconds(25)) }
            try await Task.sleep(for: .milliseconds(1000))
            #expect(d.kept?.text.highlight == swipedTo && d.saved == 0.9, "his place is \(d.saved ?? -1) with other words")
            #expect(f.model.keeper.anchor?.text == ReaderJS.normalize(swipedTo), "other words were taken as his")
            f.model.reflowReportWindow = 0
            f.model.keeper.reflowWillBegin(.rotation)
            f.model.reflowDidBegin()
            f.model.keeper.restoreDidComplete()
            f.model.reflowDidFinish(visible: await f.page.visibleRange())
            d.shows(0.9, "a line or two from before them, then " + swipedTo)
        }
    }

    /// The iPad turns under a finger that rests, or as it goes down, and then scrolls nowhere.
    @Test(arguments: [false, true]) func aScrollAfterTheLayoutTurnedUnderHisFingerIsNotKept(downDuringIt: Bool) async throws {
        let d = try await DragPages(.scroll), f = d.f
        defer { f.model.close() }
        let anchor = f.model.keeper.anchor
        f.model.reflowReportWindow = 0
        if !downDuringIt { d.rest(at: 0.5) }
        f.model.keeper.reflowWillBegin(.rotation)
        f.model.reflowDidBegin()
        if downDuringIt { d.rest(at: 0.5) }
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())
        let moved = "a line or two from before them, then " + Self.nextWords
        d.shows(0.48, moved)
        d.move(to: 0.53)
        await f.model.locationDidChange(d.shows(0.53, "words on the way down"))
        try await Task.sleep(for: .milliseconds(600))
        let end = d.shows(0.48, moved)
        d.letGo()
        await f.model.locationDidChange(end)
        try await Task.sleep(for: .milliseconds(1500))
        #expect(d.kept?.text.highlight == Self.nextWords, "a scroll that went nowhere changed the words of his place")
        #expect(f.model.keeper.anchor == anchor, "a scroll that went nowhere took other words as his")
    }

    /// The page Back leads to is named under a drag: only turning to it takes Back away.
    /// `namedLate`: Readium still names a point midway through the drag as the page comes to rest.
    @Test(arguments: [(false, false), (true, false), (true, true)])
    func backGoesOnlyWhenHeTurnsToItsPage(turns: Bool, namedLate: Bool) async throws {
        let d = try await DragPages(), f = d.f
        defer { f.model.close() }
        let far = d.chapter.copy(locations: { $0.progression = 0.6; $0.totalProgression = 0.336 })
        await f.model.go(to: far, rememberBack: true)
        await f.model.locationDidChange(d.shows(0.6, "words where he jumped to"))
        for _ in 0..<200 where d.saved != 0.6 { try await Task.sleep(for: .milliseconds(25)) }
        let back = try #require(f.model.backLocator, "setup: the jump left no way back")
        try #require(back.locations.progression == 0.5, "setup: Back leads to \(back.locations.progression ?? -1)")
        d.rest(at: 0.6)
        d.move(to: 0.55)
        await f.model.locationDidChange(d.shows(0.5, Self.nextWords))
        try await Task.sleep(for: .milliseconds(1000))
        let end = turns ? 0.5 : 0.6
        d.move(to: turns ? 0.52 : 0.58)
        let place = d.shows(end, turns ? Self.nextWords : "words where he jumped to")
        if namedLate { f.page.currentLocation = place.copy(locations: { $0.progression = 0.52; $0.totalProgression = 0.3352 }) }
        d.comesToRest(at: end)
        try await Task.sleep(for: .milliseconds(1500))
        if namedLate {
            f.page.currentLocation = place
            await f.model.locationDidChange(place)
        }
        #expect(d.saved == end, "his place is \(d.saved ?? -1)")
        #expect((f.model.backLocator == nil) == turns, turns ? "Back leads to the page he is on" : "a drag that turned nothing took Back away")
        if !turns { #expect(f.model.showJumpBack, "a drag that turned nothing hid the way back") }
    }

    /// His page's exact position still reaches the Cloud when a drag that turns nothing comes before it is known.
    @Test func aPlaceKeepsItsExactPositionThroughADragThatTurnsNothing() async throws {
        let d = try await DragPages(), f = d.f
        defer { f.model.close() }
        let sync = try #require(f.sync)
        var held = true
        defer { held = false }
        f.model.unmappedPlaceWait = .milliseconds(20)
        f.model.mappingWait = { while held { try? await Task.sleep(for: .milliseconds(5)) } }
        d.rest(at: 0.5)
        d.move(to: 0.55)
        let place = d.shows(0.6, "words on the page he swiped to")
        d.comesToRest(at: 0.6)
        let first = Task { await f.model.locationDidChange(place) }
        for _ in 0..<200 where d.saved != 0.6 { try await Task.sleep(for: .milliseconds(25)) }
        try #require(d.saved == 0.6, "setup: his page was never kept without its position")
        d.rest(at: 0.6)
        d.move(to: 0.62)
        let midway = d.shows(0.62, "words between two pages")
        let second = Task { await f.model.locationDidChange(midway) }
        try await Task.sleep(for: .milliseconds(300))
        d.shows(0.6, "words on the page he swiped to")
        d.comesToRest(at: 0.6)
        held = false
        await first.value
        await second.value
        try await Task.sleep(for: .milliseconds(2000))
        #expect(d.saved == 0.6, "his place is \(d.saved ?? -1)")
        let pushed = await sync.pushed
        let last = try #require(pushed.last?.0)
        #expect(last.cfi != nil && abs(last.totalProgression - 0.336) < 0.000_1, "the Cloud never got his page's exact position: \(last)")
    }

    /// A drag that turns nothing reads no words, sends nothing and leaves the book where it was on the shelf.
    @Test(arguments: [PageTurnStyle.slide, .scroll]) func aDragThatTurnsNothingLeavesTheBookUntouched(_ pageTurn: PageTurnStyle) async throws {
        let d = try await DragPages(pageTurn), f = d.f
        defer { f.model.close() }
        try await Task.sleep(for: .milliseconds(1000))
        let sync = try #require(f.sync)
        let sent = await sync.pushed.count, kept = d.kept, location = f.model.location
        let opened = f.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.lastOpened
        var reads = 0
        f.page.beforeAnchor = { reads += 1 }
        for _ in 0..<2 {
            d.rest(at: 0.5)
            d.move(to: 0.52)
            await f.model.locationDidChange(d.shows(0.52, "words between two pages"))
            f.app.library.flushPushes()
            d.shows(0.5, Self.nextWords)
            d.comesToRest(at: 0.5)
            try await Task.sleep(for: .milliseconds(200))
        }
        try await Task.sleep(for: .milliseconds(1000))
        let sentSince = await sync.pushed.count
        #expect(sentSince == sent, "a page he never turned to was sent on")
        #expect(d.kept == kept && f.model.location == location, "his place is \(d.saved ?? -1)")
        #expect(f.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.lastOpened == opened, "the book counts as read again")
        #expect(reads == 0, "words were read under his finger")
    }

    /// He closes the book with his finger still on the page: only a page his drag has reached is his.
    @Test(arguments: [PageTurnStyle.slide, .scroll], [false, true])
    func closingMidDragKeepsThePageHeReached(_ pageTurn: PageTurnStyle, reachesAnother: Bool) async throws {
        let d = try await DragPages(pageTurn), f = d.f
        d.rest(at: 0.5)
        d.move(to: 0.52)
        await f.model.locationDidChange(d.shows(0.52, "words between two pages"))
        let end = reachesAnother ? 0.6 : 0.5
        d.shows(end, "words as he closes the book")
        f.model.close()
        try await Task.sleep(for: .milliseconds(1000))
        #expect(d.saved == end, "his place is \(d.saved ?? -1)")
    }

    /// The iPad turns midway through a scroll, and he lets go with his words still on the screen; or he turns a page as it does.
    @Test(arguments: [PageTurnStyle.slide, .scroll]) func aLayoutMidDragKeepsHisPlace(_ pageTurn: PageTurnStyle) async throws {
        let d = try await DragPages(pageTurn), f = d.f
        defer { f.model.close() }
        let turns = pageTurn == .slide, swipedTo = "words on the page he swiped to"
        f.model.reflowReportWindow = 0
        d.rest(at: 0.5)
        d.move(to: 0.52)
        await f.model.locationDidChange(d.shows(0.52, "words between two pages"))
        f.model.keeper.reflowWillBegin(.rotation)
        f.model.reflowDidBegin()
        try await Task.sleep(for: .milliseconds(200))
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())
        d.move(to: turns ? 0.55 : 0.51)
        let end = d.shows(turns ? 0.6 : 0.48, turns ? swipedTo : "a line or two from before them, then " + Self.nextWords)
        await f.model.locationDidChange(end)
        d.comesToRest(at: turns ? 0.6 : 0.48)
        try await Task.sleep(for: .milliseconds(2000))
        #expect(d.saved == (turns ? 0.6 : 0.5), "his place is \(d.saved ?? -1)")
        if !turns { #expect(d.kept?.text.highlight == Self.nextWords, "the words of his place changed") }
    }

    /// A finger that only rests brings no page: the next one the layout names isn't his.
    @Test func theLayoutsNextPageUnderASecondRestingFingerIsNotKept() async throws {
        let d = try await DragPages(), f = d.f
        defer { f.model.close() }
        d.rest(at: 0.5)
        d.move(to: 0.52)
        d.letGo()
        f.model.noteInteraction()
        f.page.underHisHand = true
        await f.model.locationDidChange(d.shows(0.6, "words on the page he swiped to"))
        try await Task.sleep(for: .milliseconds(600))
        await f.model.locationDidChange(d.shows(0.3, "words the layout brought"))
        d.letGo()
        try await Task.sleep(for: .milliseconds(1000))
        #expect(d.saved == 0.6, "his place is \(d.saved ?? -1)")
    }

    /// A drag that turns nothing, begun before his last swipe's page is saved, leaves him on that page.
    @Test func aDragBegunWhileHisLastSwipeIsSavedKeepsThatSwipesPage() async throws {
        let d = try await DragPages(), f = d.f
        defer { f.model.close() }
        let swipedTo = "words on the page he swiped to"
        d.rest(at: 0.5)
        d.move(to: 0.55)
        d.shows(0.6, swipedTo)
        d.comesToRest(at: 0.6)
        d.rest(at: 0.6)
        try await Task.sleep(for: .milliseconds(50))
        d.move(to: 0.62)
        await f.model.locationDidChange(d.shows(0.62, "words between two pages"))
        try await Task.sleep(for: .milliseconds(300))
        d.shows(0.6, swipedTo)
        d.comesToRest(at: 0.6)
        try await Task.sleep(for: .milliseconds(1500))
        #expect(d.saved == 0.6, "his place is \(d.saved ?? -1)")
        #expect(f.model.keeper.anchor?.text == ReaderJS.normalize(swipedTo), "the words aren't those of the page he swiped to")
    }

    /// Drags that turn nothing aren't reading on: the way back from his jump stays.
    @Test func dragsThatTurnNothingLeaveTheWayBack() async throws {
        let d = try await DragPages(), f = d.f
        defer { f.model.close() }
        let far = d.chapter.copy(locations: { $0.progression = 0.7; $0.totalProgression = 0.337 })
        await f.model.go(to: far, rememberBack: true)
        await f.model.locationDidChange(d.shows(0.7, "words where he jumped to"))
        for _ in 0..<200 where d.saved != 0.7 { try await Task.sleep(for: .milliseconds(25)) }
        try #require(f.model.showJumpBack && d.saved == 0.7, "setup: the jump left no way back")
        for turn in 1...JumpBack.turnsToKeep {
            d.rest(at: 0.7)
            d.move(to: 0.72)
            await f.model.locationDidChange(d.shows(0.72, "words between two pages"))
            try await Task.sleep(for: .milliseconds(400))
            d.shows(0.7, "words where he jumped to")
            d.comesToRest(at: 0.7)
            try await Task.sleep(for: .milliseconds(400))
            #expect(f.model.showJumpBack, "drag \(turn) that turned nothing took the way back")
        }
        #expect(d.saved == 0.7, "his place is \(d.saved ?? -1)")
    }

    /// What he picked beside the place stays picked.
    @Test func aDragThatTurnsNothingLeavesWhatHePicked() async throws {
        let d = try await DragPages(), f = d.f
        defer { f.model.close() }
        let picked = PickedOnSpread(href: d.chapter.href.string, words: ReaderJS.normalize(Self.nextWords), progression: 0.5, locatorJSON: try d.chapter.jsonString() ?? "")
        f.app.library.keepPicked(picked, bookID: ReaderSyncTests.frankenstein.fastHash)
        d.rest(at: 0.5)
        d.move(to: 0.52)
        await f.model.locationDidChange(d.shows(0.52, "words between two pages"))
        try await Task.sleep(for: .milliseconds(600))
        d.shows(0.5, Self.nextWords)
        d.comesToRest(at: 0.5)
        try await Task.sleep(for: .milliseconds(1000))
        #expect(d.saved == 0.5, "his place is \(d.saved ?? -1)")
        #expect(f.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.picked == picked, "what he picked was dropped")
    }

    /// Down a chapter that grows above or below his words during a scroll that goes nowhere; or after a layout change that names a page before it starts.
    @Test(arguments: ["grows above", "grows below", "named first"])
    func aScrollThatGoesNowhereInAChapterThatChangesIsNotKept(_ way: String) async throws {
        let d = try await DragPages(.scroll), f = d.f
        defer { f.model.close() }
        let anchor = f.model.keeper.anchor
        if way == "named first" {
            f.model.reflowReportWindow = 0
            f.model.keeper.reflowWillBegin(.rotation)
            f.model.reflowDidBegin()
            f.model.keeper.restoreDidComplete()
            f.model.reflowDidFinish(visible: await f.page.visibleRange())
        }
        d.rest(at: 0.5)
        if way != "named first" { d.move(to: 0.53) }
        await f.model.locationDidChange(d.shows(0.53, "words on the way down"))
        try await Task.sleep(for: .milliseconds(600))
        if way == "named first" { d.move(to: 0.53) }
        switch way {
        case "grows above": d.shows(0.55, Self.nextWords, length: 10000, top: 5500)
        case "grows below": d.shows(0.45, Self.nextWords, length: 10000, top: 4500)
        default: d.shows(0.5, Self.nextWords)
        }
        d.letGo()
        try await Task.sleep(for: .milliseconds(1500))
        #expect(d.saved == 0.5, "his place is \(d.saved ?? -1)")
        #expect(f.model.keeper.anchor == anchor, "a scroll that went nowhere took other words as his")
    }

    /// Text that runs down the page: its screen is never read, and a finished swipe's touch must not wait for good.
    @Test func aFinishedSwipesTouchIsSpentWhenTheScreenCantBeRead() async throws {
        let d = try await DragPages(), f = d.f
        defer { f.model.close() }
        func names(_ progression: Double, _ words: String) async {
            let place = d.shows(progression, words)
            f.page.screen = nil
            await f.model.locationDidChange(place)
        }
        f.page.screen = nil
        f.model.noteInteraction()
        f.page.underHisHand = true
        f.model.noteDrag()
        f.page.isMovingUnderHisHand = true
        await names(0.6, "words on the page he swiped to")
        d.letGo()
        try await Task.sleep(for: .milliseconds(2500))
        try #require(d.saved == 0.6, "setup: his swipe was never saved")
        await names(0.3, "words the layout brought")
        try await Task.sleep(for: .milliseconds(1000))
        #expect(d.saved == 0.6, "the layout's page was saved as his: \(d.saved ?? -1)")
    }

    /// A drag that turns nothing before any words were read keeps the place, and takes no other page's words.
    @Test func aDragBeforeAnyWordsWereReadTakesNoOtherPagesWords() async throws {
        let d = try await DragPages(), f = d.f
        defer { f.model.close() }
        f.model.keeper = AnchorKeeper()
        d.rest(at: 0.5)
        d.move(to: 0.52)
        await f.model.locationDidChange(d.shows(0.52, "words between two pages"))
        try await Task.sleep(for: .milliseconds(600))
        d.shows(0.5, Self.nextWords)
        d.comesToRest(at: 0.5)
        try await Task.sleep(for: .milliseconds(1000))
        #expect(d.saved == 0.5, "his place is \(d.saved ?? -1)")
        #expect(f.model.keeper.anchor?.text != ReaderJS.normalize("words between two pages"), "the words are another page's")
    }

    /// The app goes inactive with his finger on the page, as a look at the notifications has it, and he comes back to it.
    @Test(arguments: [PageTurnStyle.slide, .scroll], [0.5, 0.6])
    func goingInactiveMidDragKeepsHisPlace(_ pageTurn: PageTurnStyle, end: Double) async throws {
        let d = try await DragPages(pageTurn), f = d.f
        defer { f.model.close() }
        try await Task.sleep(for: .milliseconds(1000))
        let sync = try #require(f.sync)
        let sent = await sync.pushed.count
        d.rest(at: 0.5)
        d.move(to: 0.55)
        d.move(to: 0.58)
        await f.model.locationDidChange(d.shows(0.58, "words under his finger"))
        _ = f.model.owedPlaceOnLeaving()
        f.app.library.flushPushes()
        try await Task.sleep(for: .milliseconds(600))
        let sentSince = await sync.pushed.count
        #expect(d.saved == 0.5 && d.kept?.text.highlight == Self.nextWords, "the page under his finger was saved: \(d.saved ?? -1)")
        #expect(sentSince == sent, "the page under his finger was sent on")
        let words = end == 0.5 ? Self.nextWords : "words on the page he swiped to"
        d.shows(end, words)
        d.comesToRest(at: end)
        try await Task.sleep(for: .milliseconds(1500))
        #expect(d.saved == end && d.kept?.text.highlight == words, "his place is \(d.saved ?? -1)")
    }

    /// He leaves the app midway through a swipe: its page is kept, for iOS may end Gatefold, and its words once he is back.
    @Test(arguments: [PageTurnStyle.slide, .scroll])
    func leavingTheAppMidDragKeepsThePageHeReached(_ pageTurn: PageTurnStyle) async throws {
        let d = try await DragPages(pageTurn), f = d.f
        defer { f.model.close() }
        let swipedTo = "words on the page he swiped to"
        d.rest(at: 0.5)
        d.move(to: 0.58)
        await f.model.locationDidChange(d.shows(0.6, swipedTo))
        _ = f.model.owedPlaceOnLeaving()
        d.letGo()
        f.page.onRest = { d.stopsSliding(at: 0.6, swipedTo) }
        f.model.hisHandLeavesWithTheApp()
        #expect(d.saved == 0.6, "the page he reached wasn't kept: \(d.saved ?? -1)")
        try await Task.sleep(for: .milliseconds(1500))
        #expect(d.saved == 0.6 && d.kept?.text.highlight == swipedTo, "his page was kept without its words")
    }

    /// The app goes inactive with his finger on the page, which comes to rest before the app is in the background.
    @Test func aSwipeThatComesToRestAsTheAppLeavesIsKept() async throws {
        let d = try await DragPages(), f = d.f
        defer { f.model.close() }
        let swipedTo = "words on the page he swiped to"
        d.rest(at: 0.5)
        d.move(to: 0.58)
        await f.model.locationDidChange(d.shows(0.6, swipedTo))
        _ = f.model.owedPlaceOnLeaving()
        d.comesToRest(at: 0.6)
        try #require(d.saved == 0.5, "setup: his page is saved already")
        f.model.hisHandLeavesWithTheApp()
        #expect(d.saved == 0.6, "his place is \(d.saved ?? -1)")
    }

    /// He swipes, and drags again before Readium names the page. That drag isn't over as he leaves or the iPad turns.
    @Test(arguments: ["leaves", "turns", "turns, held", "turns, held past half a page", "turns, flicked back from the next chapter"])
    func aSwipeNamedInTheNextDragIsKept(_ way: String) async throws {
        let d = try await DragPages(), f = d.f
        defer { f.model.close() }
        let swipedTo = "words on the page he swiped to"
        d.rest(at: 0.5)
        d.move(to: 0.58)
        d.shows(0.6, swipedTo)
        d.comesToRest(at: 0.6)
        d.rest(at: 0.6)
        d.move(to: way.contains("past half") ? 0.67 : 0.62)
        await f.model.locationDidChange(d.shows(0.6, swipedTo))
        if way.contains("past half") { await f.model.locationDidChange(d.shows(0.67, "words between two pages")) }
        try #require(d.saved == 0.5, "setup: his page is saved already")
        if !way.contains("held") { d.letGo() }
        if way.contains("past half") || way.contains("next chapter") {
            d.turnsBeforeTheNextDragEnds(back: way.contains("next chapter"))
            await d.turnsTheIPad {
                #expect(d.saved == 0.6, "his place is \(d.saved ?? -1) as the iPad turns")
                d.shows(0.6, swipedTo)
            }
        } else if way == "leaves" {
            f.page.onRest = { d.stopsSliding(at: 0.6, swipedTo, back: true) }
            f.model.hisHandLeavesWithTheApp()
            #expect(d.saved == 0.6, "his place is \(d.saved ?? -1) as he leaves")
        } else {
            d.stopsSliding(at: 0.6, swipedTo, back: true)
            await d.turnsTheIPad()
        }
        d.letGo()
        try await Task.sleep(for: .milliseconds(1500))
        #expect(d.saved == 0.6 && d.kept?.text.highlight == swipedTo, "his place is \(d.saved ?? -1)")
    }

    /// He leaves, or closes the book, as the next chapter slides in: the one before it can still be on the screen.
    @Test(arguments: [false, true]) func aSwipeIntoTheNextChapterIsKeptAsHeLeaves(closes: Bool) async throws {
        let d = try await DragPages(), f = d.f
        defer { f.model.close() }
        let next = try LayoutReportTests.nextChapter(f)
        d.rest(at: 0.5)
        d.move(to: 0.55)
        f.page.currentLocation = next
        await f.model.locationDidChange(next)
        d.letGo()
        f.page.onRest = { f.model.swipeEndsNowAsHeTurns(inAnotherChapter: true) }
        if closes { f.model.close() } else { f.model.hisHandLeavesWithTheApp() }
        #expect(d.kept?.href.string == next.href.string, "his place is in \(d.kept?.href.string ?? "no chapter")")
    }

    /// He leaves as the chapter before slides in, and the one he swiped from stays on the screen a moment longer.
    /// `forLong`: iOS suspends the app meanwhile. The page isn't written again when he is back, and the reader is on it all the same.
    @Test(arguments: [false, true]) func aSwipeBackAChapterIsKeptAsHeLeaves(forLong: Bool) async throws {
        let d = try await DragPages(), f = d.f
        defer { f.model.close() }
        let swipedTo = "words on the chapter's last page"
        d.rest(at: 0.5)
        d.move(to: 0.45)
        let before = try #require(AnyURL(string: f.publication.readingOrder[10].url().string))
        d.chapter = Locator(href: before, mediaType: .xhtml, locations: .init(progression: 0.9, totalProgression: 0.32))
        let stillShown = f.page.screen
        let named = d.shows(0.9, swipedTo)
        f.page.screen = stillShown
        await f.model.locationDidChange(named)
        d.letGo()
        f.page.onRest = { f.model.swipeEndsNowAsHeTurns(inAnotherChapter: true) }
        f.model.hisHandLeavesWithTheApp()
        #expect(d.kept?.href.string == before.string, "his place is in \(d.kept?.href.string ?? "no chapter") as he leaves")
        var written = 0
        f.app.library.onPlaceRecorded = { _ in written += 1 }
        if forLong { f.model.awayTime = 0 }
        try await Task.sleep(for: .milliseconds(800))
        d.shows(0.9, swipedTo)
        try await Task.sleep(for: .milliseconds(5500))
        if forLong {
            #expect(written == 0, "his page was written again when he came back, over what he read elsewhere")
            #expect(f.model.location?.href.string == before.string, "the reader is still in the chapter he swiped from")
            #expect(f.model.keeper.anchor?.text == ReaderJS.normalize(swipedTo), "the words a turn of the iPad puts back aren't his page's")
            await d.turnsTheIPad()
            await f.model.locationDidChange(d.shows(0.9, swipedTo))
            try await Task.sleep(for: .milliseconds(1000))
            #expect(d.kept?.href.string == before.string && d.saved == 0.9, "turning the iPad lost his page")
            return
        }
        #expect(d.kept?.href.string == before.string && d.saved == 0.9 && d.kept?.text.highlight == swipedTo,
                "his place is \(d.saved ?? -1) in \(d.kept?.href.string ?? "no chapter")")
    }

    /// He swipes back a chapter with Readium naming its page under his finger, and the page rests before he leaves for long.
    @Test func aSwipeBackNamedUnderHisFingerIsTheReadersAfterALongAbsence() async throws {
        let d = try await DragPages(), f = d.f
        defer { f.model.close() }
        let swipedTo = "words on the chapter's last page"
        let mark = f.model.markBeforeADrag()
        f.model.noteInteraction()
        f.page.underHisHand = true
        f.model.noteDrag()
        f.page.isMovingUnderHisHand = true
        let before = try #require(AnyURL(string: f.publication.readingOrder[10].url().string))
        d.chapter = Locator(href: before, mediaType: .xhtml, locations: .init(progression: 0.9, totalProgression: 0.32))
        await f.model.locationDidChange(d.shows(0.9, swipedTo))
        d.letGo()
        f.model.dragCameToRest(turned: true, end: .turned, since: mark, length: 9000)
        _ = f.model.owedPlaceOnLeaving()
        try #require(d.kept?.href.string == before.string && d.saved == 0.9, "setup: his page wasn't kept as he left")
        var written = 0
        f.app.library.onPlaceRecorded = { _ in written += 1 }
        f.model.awayTime = 0
        try await Task.sleep(for: .milliseconds(6000))
        #expect(written == 0, "his page was written again when he came back, over what he read elsewhere")
        #expect(f.model.location?.href.string == before.string, "the reader is still in the chapter he swiped from")
        #expect(f.model.keeper.anchor?.text == ReaderJS.normalize(swipedTo), "the words a turn of the iPad puts back aren't his page's")
        // The layout's next page isn't his.
        await f.model.locationDidChange(d.shows(0.4, "words the layout brought"))
        try await Task.sleep(for: .milliseconds(1000))
        #expect(d.saved == 0.9, "the layout's page was saved as his: \(d.saved ?? -1)")
    }

    /// The first swipe since the book opened is no less his after a long absence.
    @Test func aFirstSwipeBackIsHisAfterALongAbsence() async throws {
        let d = try await DragPages(placed: false), f = d.f
        defer { f.model.close() }
        let swipedTo = "words on the chapter's last page"
        await f.model.locationDidChange(d.shows(0.5, Self.nextWords))
        try #require(d.kept == nil, "setup: the book has a place already")
        let mark = f.model.markBeforeADrag()
        f.model.noteInteraction()
        f.page.underHisHand = true
        f.model.noteDrag()
        f.page.isMovingUnderHisHand = true
        let before = try #require(AnyURL(string: f.publication.readingOrder[10].url().string))
        d.chapter = Locator(href: before, mediaType: .xhtml, locations: .init(progression: 0.9, totalProgression: 0.32))
        await f.model.locationDidChange(d.shows(0.9, swipedTo))
        d.letGo()
        f.model.dragCameToRest(turned: true, end: .turned, since: mark, length: 9000)
        _ = f.model.owedPlaceOnLeaving()
        try #require(d.kept?.href.string == before.string && d.saved == 0.9, "setup: his page wasn't kept as he left")
        var written = 0
        f.app.library.onPlaceRecorded = { _ in written += 1 }
        f.model.awayTime = 0
        try await Task.sleep(for: .milliseconds(1500))
        try #require(f.model.location?.href.string == before.string, "setup: the reader is still in the chapter he swiped from")
        d.rest(at: 0.9)
        d.move(to: 0.87)
        await f.model.locationDidChange(d.shows(0.87, "words between two pages"))
        try await Task.sleep(for: .milliseconds(1000))
        #expect(written == 0 && d.saved == 0.9, "the page under his finger was saved: \(d.saved ?? -1)")
        d.shows(0.9, swipedTo)
        d.comesToRest(at: 0.9)
        try await Task.sleep(for: .milliseconds(1000))
        f.model.reflowReportWindow = 0
        f.model.keeper.reflowWillBegin(.rotation)
        f.model.reflowDidBegin()
        await f.model.locationDidChange(d.shows(0.88, "words the new layout brought"))
        d.shows(0.9, swipedTo)
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())
        try await Task.sleep(for: .milliseconds(1500))
        #expect(written == 0 && d.saved == 0.9, "turning the iPad wrote his place again: \(d.saved ?? -1)")
    }

    /// The iPad turns as his scroll coasts, and he leaves before the new layout is done. `goesBack`: to where he began it.
    /// One turn can change the layout twice.
    @Test(arguments: [false, true]) func aScrollIsKeptAsHeLeavesBeforeTheTurnIsLaidOut(goesBack: Bool) async throws {
        let d = try await DragPages(.scroll), f = d.f
        defer { f.model.close() }
        d.rest(at: 0.5)
        d.move(to: 0.58)
        await f.model.locationDidChange(d.shows(0.6, "words he scrolled to"))
        try #require(d.saved == 0.5, "setup: his page is saved already")
        if goesBack { d.shows(0.5, Self.nextWords) }
        let end = goesBack ? 0.5 : 0.6
        var asHeLeft: Double?
        await d.turnsTheIPad {
            f.model.keeper.reflowWillBegin(.rotation)
            f.model.reflowDidBegin()
            f.model.hisHandLeavesWithTheApp()
            asHeLeft = d.saved
        }
        #expect(asHeLeft == end, "his place is \(asHeLeft ?? -1) as he leaves")
        d.letGo()
        try await Task.sleep(for: .milliseconds(1500))
        #expect(d.saved == end, "his place is \(d.saved ?? -1) once the page is laid out")
    }

    /// He leaves as he swipes back into a chapter that goes on being laid out: he is taken to its last page, and so is his place.
    @Test func leavingAsAChapterBeforeGrowsKeepsItsLastPage() async throws {
        let d = try await DragPages(), f = d.f
        defer { f.model.close() }
        let swipedTo = "words on the chapter's last page"
        d.rest(at: 0.5)
        d.move(to: 0.45)
        let before = try #require(AnyURL(string: f.publication.readingOrder[10].url().string))
        d.chapter = Locator(href: before, mediaType: .xhtml, locations: .init(progression: 0.6, totalProgression: 0.32))
        await f.model.locationDidChange(d.shows(0.6, "its last page so far"))
        d.letGo()
        f.page.onRest = { d.stopsSliding(at: 0.6, "its last page so far") }
        f.model.hisHandLeavesWithTheApp()
        #expect(d.kept?.href.string == before.string && d.saved == 0.6, "his place is \(d.saved ?? -1)")
        try await Task.sleep(for: .milliseconds(300))
        await f.model.locationDidChange(d.shows(0.8, "its last page once more was laid out"))
        try await Task.sleep(for: .milliseconds(1500))
        await f.model.locationDidChange(d.shows(0.9, swipedTo))
        try await Task.sleep(for: .milliseconds(6000))
        #expect(d.saved == 0.9 && d.kept?.text.highlight == swipedTo, "his place is \(d.saved ?? -1)")
    }

    /// He swipes to a page of a chapter still being laid out, whose screen can't be read as the page comes to rest.
    @Test(arguments: ["read late", "never read", "closed first", "then a drag that turns nothing"])
    func aSwipeIntoAChapterStillBeingLaidOutIsKept(_ way: String) async throws {
        let d = try await DragPages(), f = d.f
        defer { f.model.close() }
        let swipedTo = "words on the page he swiped to"
        d.rest(at: 0.5)
        d.move(to: 0.58)
        let place = d.shows(0.6, swipedTo)
        f.page.screen = nil
        f.page.loadingChapter = way == "read late" || way == "closed first"
        await f.model.locationDidChange(place)
        d.comesToRest(at: 0.6)
        try await Task.sleep(for: .milliseconds(300))
        switch way {
        case "read late":
            f.page.loadingChapter = false
            f.page.screen = ScreenNow(path: "/" + d.chapter.href.string, scrollLeft: 10800, scrollWidth: 18000, viewportWidth: 900, down: nil)
        case "closed first":
            f.model.close()
        case "then a drag that turns nothing":
            d.rest(at: 0.6)
            d.move(to: 0.62)
            await f.model.locationDidChange(d.shows(0.62, "words between two pages"))
            d.shows(0.6, swipedTo)
            d.comesToRest(at: 0.6)
        default: break
        }
        try await Task.sleep(for: .milliseconds(2500))
        #expect(d.saved == 0.6, "his place is \(d.saved ?? -1)")
        if way != "closed first" { #expect(d.kept?.text.highlight == swipedTo, "his page was saved without its words") }
    }

    /// The iPad turns midway through a scroll and its words are read then: they are his only if he doesn't scroll back.
    @Test(arguments: ["back", "stays", "on"]) func aScrollTheIPadTurnsUnderEndsWhereHeLetsGo(_ goes: String) async throws {
        let d = try await DragPages(.scroll), f = d.f
        defer { f.model.close() }
        let anchor = f.model.keeper.anchor, asItTurned = "words at the top as the iPad turned", stoppedAt = "words where he stopped"
        d.rest(at: 0.5)
        d.move(to: 0.55)
        let midway = d.shows(0.55, asItTurned)
        await f.model.locationDidChange(midway)
        await d.turnsTheIPad { f.model.takeScrollUnderTurn(midway.copy(text: { $0 = Locator.Text(highlight: asItTurned) }), jumpsBack: f.model.hisJumpsBack) }
        try await Task.sleep(for: .milliseconds(300))
        if goes == "back" { d.shows(0.48, "a line or two from before them, then " + Self.nextWords) }
        if goes == "on" { await f.model.locationDidChange(d.shows(0.6, stoppedAt)) }
        d.letGo()
        try await Task.sleep(for: .milliseconds(2000))
        let (end, words) = goes == "back" ? (0.5, Self.nextWords) : goes == "on" ? (0.6, stoppedAt) : (0.55, asItTurned)
        #expect(d.saved == end && d.kept?.text.highlight == words, "his place is \(d.saved ?? -1)")
        if goes == "back" { #expect(f.model.keeper.anchor == anchor, "a scroll that went nowhere took other words as his") }
    }

    /// The iPad turns before the page he swiped back to in an earlier chapter is saved.
    @Test(arguments: ["as it comes to rest", "just after", "once its words are read"])
    func aSwipeTheIPadTurnsRightAfterIsKept(_ turns: String) async throws {
        let d = try await DragPages(), f = d.f
        defer { f.model.close() }
        let swipedTo = "words on the last page of the chapter before"
        d.rest(at: 0.5)
        d.move(to: 0.45)
        await f.model.locationDidChange(d.shows(0.45, "words between two pages"))
        let before = try #require(AnyURL(string: f.publication.readingOrder[10].url().string))
        d.chapter = Locator(href: before, mediaType: .xhtml, locations: .init(progression: 0.9, totalProgression: 0.32))
        d.web = DragPages.Web()
        let place = d.shows(0.9, swipedTo)
        if turns == "as it comes to rest" {
            await f.model.locationDidChange(place)
            d.letGo()
        } else {
            d.comesToRest(at: 0.9)
            if turns != "just after" { try await Task.sleep(for: .milliseconds(400)) }
        }
        try #require(d.saved == 0.5, "setup: his page is saved already")
        await d.turnsTheIPad()
        #expect(d.saved == 0.9, "his page wasn't kept as the iPad turned: \(d.saved ?? -1)")
        try await Task.sleep(for: .milliseconds(1500))
        #expect(d.saved == 0.9 && d.kept?.text.highlight == swipedTo, "his place is \(d.saved ?? -1), without its words")
        d.rest(at: 0.9)
        d.move(to: 0.88)
        await f.model.locationDidChange(d.shows(0.88, "words between two pages"))
        try await Task.sleep(for: .milliseconds(300))
        d.shows(0.9, swipedTo)
        d.comesToRest(at: 0.9)
        try await Task.sleep(for: .milliseconds(1000))
        #expect(d.saved == 0.9 && d.kept?.text.highlight == swipedTo, "a drag that turned nothing left him at \(d.saved ?? -1)")
    }

    /// He drags the page a jump brought him to before it is saved.
    @Test(arguments: [PageTurnStyle.slide, .scroll], [0.6, 0.7])
    func aDragBeforeAJumpsPageIsSavedIsHeld(_ pageTurn: PageTurnStyle, end: Double) async throws {
        let d = try await DragPages(pageTurn), f = d.f
        defer { f.model.close() }
        var told: [Double?] = []
        f.app.library.onPlaceRecorded = { _ in told.append(d.saved) }
        let far = d.chapter.copy(locations: { $0.progression = 0.6; $0.totalProgression = 0.336 })
        await f.model.go(to: far, rememberBack: true)
        var held = true
        defer { held = false }
        f.page.beforeAnchor = { while held { try? await Task.sleep(for: .milliseconds(5)) } }
        let place = d.shows(0.6, "words where he jumped to")
        let first = Task { await f.model.locationDidChange(place) }
        try await Task.sleep(for: .milliseconds(100))
        d.rest(at: 0.6)
        d.move(to: 0.62)
        let midway = d.shows(0.62, "words between two pages")
        let second = Task { await f.model.locationDidChange(midway) }
        try await Task.sleep(for: .milliseconds(300))
        held = false
        await first.value
        await second.value
        try await Task.sleep(for: .milliseconds(300))
        let words = end == 0.6 ? "words where he jumped to" : "words on the page he went on to"
        d.move(to: end == 0.6 ? 0.61 : 0.68)
        d.shows(end, words)
        d.comesToRest(at: end)
        try await Task.sleep(for: .milliseconds(1500))
        #expect(d.saved == end && d.kept?.text.highlight == words, "his place is \(d.saved ?? -1)")
        #expect(!told.contains(0.62), "a page under his finger was sent on")
    }

    /// Just opened, the book has a page of the layout's brought up under his resting finger.
    @Test(arguments: [PageTurnStyle.slide, .scroll], [false, true])
    func aPageNamedUnderARestingFingerGivesABookNoPlace(_ pageTurn: PageTurnStyle, thenDrags: Bool) async throws {
        let d = try await DragPages(pageTurn, placed: false), f = d.f
        defer { f.model.close() }
        d.chapter = try #require(f.page.currentLocation)
        d.shows(0.4, Self.hisWords)
        try #require(d.kept == nil, "setup: the book has a place already")
        d.rest(at: 0.4)
        d.layoutMovesIt(to: 0.5)
        await f.model.locationDidChange(d.shows(0.5, "words the layout brought"))
        try await Task.sleep(for: .milliseconds(300))
        if thenDrags {
            d.move(to: 0.53)
            await f.model.locationDidChange(d.shows(0.53, "words between two pages"))
            try await Task.sleep(for: .milliseconds(300))
            d.shows(0.5, "words the layout brought")
            d.comesToRest(at: 0.5)
        } else {
            d.letGo()
        }
        try await Task.sleep(for: .milliseconds(1500))
        #expect(d.kept == nil, "a page the layout brought gave the book a place: \(d.saved ?? -1)")
    }

    /// He asks for a jump just after a scroll, before its page is saved: he is back on that page if the jump never goes.
    @Test(arguments: [false, true]) func aScrollHeldAsHeJumpsIsKept(refused: Bool) async throws {
        let d = try await DragPages(.scroll), f = d.f
        defer { f.model.close() }
        let stoppedAt = "words where he stopped"
        d.rest(at: 0.5)
        d.move(to: 0.58)
        await f.model.locationDidChange(d.shows(0.6, stoppedAt))
        d.letGo()
        f.page.refusesJumps = refused
        await f.model.go(to: d.chapter.copy(locations: { $0.progression = 0.8; $0.totalProgression = 0.338 }), rememberBack: true)
        if !refused { await f.model.locationDidChange(d.shows(0.8, "words where he jumped to")) }
        try await Task.sleep(for: .milliseconds(2000))
        if refused {
            #expect(d.saved == 0.6 && d.kept?.text.highlight == stoppedAt, "his place is \(d.saved ?? -1)")
        } else {
            #expect(d.saved == 0.8, "his place is \(d.saved ?? -1)")
            #expect(f.model.backLocator?.locations.progression == 0.6, "Back leads to \(f.model.backLocator?.locations.progression ?? -1)")
        }
    }

    enum JumpMade { case search, scrubber, bookmark }
    /// The jump goes to the very page he is holding, which gets no report of its own.
    @Test(arguments: [(PageTurnStyle.slide, JumpMade.search), (.scroll, .search), (.scroll, .scrubber), (.scroll, .bookmark)])
    func aJumpToThePageHeHoldsIsKept(_ pageTurn: PageTurnStyle, by jump: JumpMade) async throws {
        let d = try await DragPages(pageTurn), f = d.f
        defer { f.model.close() }
        var total = 0.336, target = d.chapter.copy(locations: { $0.progression = 0.6; $0.totalProgression = 0.336 })
        if jump != .search {
            // The scrubber and a bookmark find their own page from how far through the book they are.
            nonisolated(unsafe) let publication = f.publication
            var found: Locator?
            for step in 0..<1000 where found == nil {
                total = Double(step) / 1000
                guard let page = await publication.locate(progression: total), page.href.string == d.chapter.href.string,
                      let along = page.locations.progression, (0.6..<0.9).contains(along) else { continue }
                found = page
            }
            target = try #require(found, "setup: the scrubber reaches no page there")
        }
        let held = try #require(target.locations.progression), stoppedAt = "words where he stopped"
        d.rest(at: 0.5)
        d.move(to: 0.58)
        await f.model.locationDidChange(d.shows(held, stoppedAt))
        d.letGo()
        switch jump {
        case .search: await f.model.go(to: target, rememberBack: true)
        case .scrubber: await f.model.go(toProgression: total, rememberBack: true)
        case .bookmark:
            let anchor = ReadingAnchor(href: d.chapter.href.string, progression: held, text: ReaderJS.normalize(stoppedAt))
            var marks = BookmarkList()
            _ = marks.toggle(at: anchor, visible: VisibleRange(href: anchor.href, start: held, end: held), title: "", totalProgression: total)
            let mark = try #require(marks.items.first)
            await f.model.go(to: mark)
        }
        try await Task.sleep(for: .milliseconds(2000))
        #expect(d.saved == held && d.kept?.text.highlight == stoppedAt, "his place is \(d.saved ?? -1), not \(held)")
    }

    /// The app goes to the background with the page on its way back to where his drag began.
    @Test(arguments: [PageTurnStyle.slide, .scroll])
    func aDragThatSpringsBackInTheBackgroundLeavesHisPlace(_ pageTurn: PageTurnStyle) async throws {
        let d = try await DragPages(pageTurn), f = d.f
        defer { f.model.close() }
        let picked = PickedOnSpread(href: d.chapter.href.string, words: ReaderJS.normalize(Self.nextWords), progression: 0.5, locatorJSON: try d.chapter.jsonString() ?? "")
        f.app.library.keepPicked(picked, bookID: ReaderSyncTests.frankenstein.fastHash)
        let opened = f.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.lastOpened
        var told = 0
        f.app.library.onPlaceRecorded = { _ in told += 1 }
        d.rest(at: 0.5)
        d.move(to: 0.52)
        await f.model.locationDidChange(d.shows(0.6, "words on the way"))
        d.letGo()
        f.page.onRest = {
            d.shows(0.5, Self.nextWords)
            d.stopsSliding(at: 0.5, Self.nextWords, back: true)
        }
        f.model.hisHandLeavesWithTheApp()
        try await Task.sleep(for: .milliseconds(1500))
        #expect(d.saved == 0.5 && d.kept?.text.highlight == Self.nextWords, "his place is \(d.saved ?? -1)")
        #expect(!f.model.touchedSinceLocation, "his drag is still counted: the layout's next page would be his")
        let book = f.app.library.book(ReaderSyncTests.frankenstein.fastHash)
        #expect(book?.picked == picked, "what he picked is gone")
        #expect(book?.lastOpened == opened, "a drag that turned nothing would win over what he read elsewhere")
        #expect(told == 0, "a page he never turned to was sent on")
    }

    /// The iPad turns with a swipe still sliding: the page it was going to is told from its last frames, in books read either way.
    @Test(arguments: [CGFloat(1), -1]) func aSwipesEndIsToldFromItsLastFrames(way: CGFloat) {
        final class Web {}
        let web = Web(), next = Web()
        typealias Host = ReaderHostController
        /// `off`: how far the chapter's own view has slid, between two chapters.
        func at(_ x: CGFloat, off: CGFloat = 0, in page: Web? = nil) -> Host.PageStand {
            .init(web: ObjectIdentifier(page ?? web), numbers: [off * way, 0, 900, 900, x * way, 0, 9000, 900])
        }
        /// The last frames 16 ms apart, the newest the page now. `finger`: it was still down until now.
        func end(_ frames: [Host.PageStand], finger: Bool = false) -> Host.SwipeEnd {
            let looks = frames.enumerated().map { Host.SlideLook(stand: $1, at: Double($0) * 0.016, finger: finger) }
            return Host.swipeEnd(at: frames[frames.count - 1], Array(looks.dropLast()), time: Double(frames.count - 1) * 0.016, restX: 0)
        }
        #expect(end([at(1100), at(1200)]) == .page(1800 * way), "sliding on, short of half way")
        #expect(end([at(1600), at(1500)]) == .page(900 * way), "sliding back, past half way")
        #expect(end([at(1790), at(1800), at(1800)]) == .page(1800 * way), "come to rest there")
        #expect(end([at(1200), at(1202)], finger: true) == .page(900 * way), "let go of slowly, short of half way")
        #expect(end([at(1500), at(1502)], finger: true) == .page(1800 * way), "let go of slowly, past half way")
        #expect(end([at(1000), at(1020)], finger: true) == .page(1800 * way), "flicked on")
        #expect(end([at(1700), at(1680)], finger: true) == .page(900 * way), "flicked back")
        #expect(end([at(8150), at(8200)]) == .page(8100 * way), "past the chapter's end, where it bounces")
        #expect(end([at(8100, off: -100), at(8100, off: -200)]) == .otherChapter, "leaving the chapter")
        #expect(end([at(8100, off: -200), at(8100, off: -100)]) == .page(8100 * way), "back into the chapter")
        #expect(Host.isStart(at(900), whereItEnds: .page(900 * way), at: at(1500), startIsShown: true), "back where he began")
        #expect(!Host.isStart(at(900), whereItEnds: .page(1800 * way), at: at(1500), startIsShown: true), "on the next page")
        #expect(!Host.isStart(at(8100), whereItEnds: .otherChapter, at: at(8100, off: -200), startIsShown: true), "in the next chapter")
        #expect(Host.isStart(at(8100), whereItEnds: .otherChapter, at: at(0, off: 700, in: next), startIsShown: true), "back in the chapter he began in")
        #expect(!Host.isStart(at(8100), whereItEnds: .otherChapter, at: at(0, off: -200, in: next), startIsShown: false), "a chapter further on")
    }

    /// The iPad turns before Readium names the page his swipe ends on, with that page still sliding or just at rest.
    @Test(arguments: [false, true], [false, true])
    func aSwipeStillOnItsWayAsTheIPadTurnsIsKept(sliding: Bool, readLate: Bool) async throws {
        let d = try await DragPages(), f = d.f
        defer { f.model.close() }
        let swipedTo = "words on the page he swiped to"
        d.rest(at: 0.5)
        d.move(to: 0.58)
        await f.model.locationDidChange(d.shows(0.58, "words between two pages"))
        d.letGo()
        f.page.underHisHand = sliding
        await d.turnsTheIPad(goingTo: (0.6, swipedTo), readLate: readLate)
        f.page.underHisHand = false
        #expect(f.model.keeper.anchor?.text == ReaderJS.normalize(swipedTo), "the restore puts back \(f.model.keeper.anchor?.text ?? "nothing")")
        d.shows(0.6, swipedTo)
        try await Task.sleep(for: .milliseconds(1500))
        #expect(d.saved == 0.6 && d.kept?.text.highlight == swipedTo, "his place is \(d.saved ?? -1)")
    }

    /// He swipes to a page whose chapter is still being laid out, and asks for a jump that never goes before it is saved.
    @Test(arguments: [false, true]) func aSwipeNotSavedAsAJumpIsRefusedIsKept(earlier: Bool) async throws {
        let d = try await DragPages(), f = d.f
        defer { f.model.close() }
        let swipedTo = "words on the page he swiped to", end = earlier ? 0.9 : 0.6
        d.rest(at: 0.5)
        d.move(to: earlier ? 0.45 : 0.58)
        if earlier {
            let before = try #require(AnyURL(string: f.publication.readingOrder[10].url().string))
            d.chapter = Locator(href: before, mediaType: .xhtml, locations: .init(progression: 0.9, totalProgression: 0.32))
            d.web = DragPages.Web()
        }
        let place = d.shows(end, swipedTo)
        if !earlier {
            f.page.screen = nil
            f.page.loadingChapter = true
        }
        await f.model.locationDidChange(place)
        d.comesToRest(at: end)
        try await Task.sleep(for: .milliseconds(200))
        try #require(d.saved == 0.5, "setup: his page is saved already")
        f.page.refusesJumps = true
        await f.model.go(to: d.chapter.copy(locations: { $0.progression = 0.2; $0.totalProgression = 0.3 }), rememberBack: true)
        f.page.loadingChapter = false
        d.shows(end, swipedTo)
        try await Task.sleep(for: .milliseconds(1500))
        #expect(d.saved == end && d.kept?.text.highlight == swipedTo, "his place is \(d.saved ?? -1)")
        #expect(f.model.keeper.anchor?.text == ReaderJS.normalize(swipedTo), "a turn of the iPad would take him back")
    }

    /// Whether a drag turned a page, when the layout moves pages too (anyhoo#1688). When it can't be told, it did.
    @Test func aDragTurnedAPageOnlyIfHisHandDid() {
        final class Web {}
        let web = Web(), next = Web()
        typealias Judge = ReaderHostController.DragJudge
        func at(_ x: CGFloat, in page: Web? = nil, length: CGFloat = 9000) -> ReaderHostController.PageStand {
            .init(web: ObjectIdentifier(page ?? web), numbers: [0, 0, 900, 900, x, 0, length, 900])
        }
        func turned(_ looks: [(CGFloat, Judge.Hand, Int)]) -> Bool {
            var judge = Judge(rest: at(900))
            for look in [(900, .resting, 0)] + looks { judge.look(at: at(look.0), hand: look.1, drags: look.2) }
            return judge.turned(endingAt: at(looks.last?.0 ?? 900))
        }
        #expect(!turned([(1700, .moving, 1), (900, .off, 1), (900, .off, 1)]), "nearly a whole page, and back")
        #expect(!turned([(1800, .resting, 0), (2000, .moving, 1), (1800, .off, 1), (1800, .off, 1)]), "the layout moved it before his drag")
        #expect(!turned([(1000, .moving, 1), (900, .off, 1), (1800, .off, 1), (1800, .off, 1)]), "and after it had sprung back")
        #expect(!turned([(1000, .moving, 1), (910, .off, 1), (910, .off, 1)]), "and by a little as it sprang back")
        #expect(turned([(1300, .moving, 1), (1800, .off, 1), (1800, .off, 1)]), "he turned it")
        #expect(turned([(1300, .moving, 1), (1800, .off, 1), (1000, .off, 1), (1000, .off, 1)]), "he turned it, then the layout moved it back")
        #expect(turned([(1300, .moving, 1), (1800, .off, 1), (1700, .moving, 2), (900, .off, 2), (900, .off, 2)]), "he turned on and back")
        #expect(turned([(1400, .resting, 0), (1600, .moving, 1), (1800, .off, 1), (1800, .off, 1)]), "he turned from between two pages, where the layout had left him")
        #expect(!turned([(910, .resting, 0), (1100, .moving, 1), (900, .off, 1), (900, .off, 1)]), "nudged by the layout, and back")
        #expect(!turned([(910, .resting, 0), (1300, .moving, 1), (1010, .off, 1), (1010, .off, 1)]), "nudged twice, and back")
        var crossed = Judge(rest: at(900))
        crossed.look(at: at(900), hand: .resting, drags: 0)
        #expect(crossed.turned(endingAt: at(900, in: next)), "into the next chapter")
    }

    /// A page at rest with his hand off it has sprung back only if he turned none; one still moving may yet turn (anyhoo#1688).
    @Test func aPageAtRestIsToldFromOneOnItsWay() {
        final class Web {}
        let web = Web()
        func at(_ x: CGFloat) -> ReaderHostController.PageStand { .init(web: ObjectIdentifier(web), numbers: [0, 0, 900, 900, x, 0, 9000, 900]) }
        var judge = ReaderHostController.DragJudge(rest: at(900))
        judge.look(at: at(900), hand: .resting, drags: 0)
        judge.look(at: at(1100), hand: .moving, drags: 1)
        #expect(judge.restsUnturned(at: at(900), lastOff: nil), "back where it was")
        #expect(judge.restsUnturned(at: at(910), lastOff: at(910)), "at rest, nudged by the layout as it sprang back")
        #expect(!judge.restsUnturned(at: at(1100), lastOff: nil), "just let go of")
        #expect(!judge.restsUnturned(at: at(1200), lastOff: at(1100)), "still on its way")
        #expect(!judge.restsUnturned(at: at(1800), lastOff: at(1800)), "on the next page")
        let rest = ReaderHostController.PageStand(web: ObjectIdentifier(web), numbers: [0, 0, 900, 900, 900, 0, 10800, 900])
        let landed = ReaderHostController.PageStand(web: ObjectIdentifier(web), numbers: [0, 0, 900, 900, 1800, 0, 10800, 900])
        #expect(!landed.isGoingBack(to: rest, last: at(1800)), "its chapter grew, and the page he turned to stayed")
        #expect(landed.shift(from: at(900)) == at(1800).shift(from: at(900)), "a longer chapter is no nearer and no further")
    }

    /// The layout moves his page away and he swipes back to it: a page turned, though it is where the first look found it (anyhoo#1688).
    @Test func aSwipeBackToWhereTheLayoutTookHisPageFromCounts() async throws {
        final class Web {}
        let web = Web()
        func at(_ x: CGFloat) -> ReaderHostController.PageStand { .init(web: ObjectIdentifier(web), numbers: [0, 0, 900, 900, x, 0, 9000, 900]) }
        for layoutMovedIt in [true, false] {
            let f = try await Self.open()
            defer { f.model.close() }
            f.model.setPreferences { $0.pageTurn = .slide }
            let mark = f.model.markBeforeADrag(), before = f.model.touchedSinceLocation
            try #require(!before, "setup: a touch was already pending")
            var judge = ReaderHostController.DragJudge(rest: at(4500))
            judge.look(at: at(4500), hand: .resting, drags: f.model.drags)
            if layoutMovedIt { judge.look(at: at(3600), hand: .resting, drags: f.model.drags) }
            f.model.noteInteraction()
            f.model.noteDrag()
            judge.look(at: at(4300), hand: .moving, drags: f.model.drags)
            for _ in 0..<2 { judge.look(at: at(4500), hand: .off, drags: f.model.drags) }
            ReaderHostController.takeBackADragThatSprangBack(judge, at: at(4500), rest: at(4500), since: mark, in: f.model)
            #expect(f.model.touchedSinceLocation == layoutMovedIt, "the layout \(layoutMovedIt ? "moved" : "left") his page")
        }
    }

    /// Putting his words back after a layout never moves the page under his moving finger. Readium can name two pages in one
    /// swipe, and the second, with his touch spent on the first, looked like the layout's (anyhoo#1689).
    @Test func hisWordsAreNotPutBackUnderHisMovingFinger() async throws {
        let f = try await Self.open()
        defer { f.model.close() }
        f.model.setPreferences { $0.pageTurn = .slide }
        func saved() -> Double? {
            f.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON
                .flatMap { try? Locator(jsonString: $0) }?.locations.progression
        }
        let chapter = try Self.nextChapter(f)
        func shows(_ progression: Double, _ words: String) -> Locator {
            let place = Locator(href: chapter.href, mediaType: .xhtml, locations: .init(progression: progression, totalProgression: 0.33 + progression / 100))
            f.page.words = words
            f.page.currentLocation = place
            f.page.screen = ScreenNow(path: "/" + chapter.href.string, scrollLeft: progression * 9000, scrollWidth: 9000, viewportWidth: 900)
            return place
        }
        f.model.noteInteraction()
        f.model.noteDrag()
        await f.model.locationDidChange(shows(0.5, Self.nextWords))
        for _ in 0..<200 where saved() != 0.5 { try await Task.sleep(for: .milliseconds(25)) }
        try #require(saved() == 0.5, "setup: his swipe kept no place")
        f.model.reflowReportWindow = 60
        f.model.keeper.reflowWillBegin(.rotation)
        f.model.reflowDidBegin()
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())
        f.page.lookedForWords = []

        let mark = f.model.markBeforeADrag()
        f.model.noteInteraction()
        f.model.noteDrag()
        f.page.underHisHand = true
        f.page.isMovingUnderHisHand = true
        await f.model.locationDidChange(shows(0.53, "words read between two pages"))
        await f.model.locationDidChange(shows(0.57, "words read a little further on"))
        try await Task.sleep(for: .milliseconds(500))
        #expect(f.page.lookedForWords.isEmpty, "the page was moved under his finger")

        _ = shows(0.6, "words on the page he swiped to")
        f.page.underHisHand = false
        f.page.isMovingUnderHisHand = false
        f.model.dragRested(.turned, since: mark, length: 9000)
        for _ in 0..<200 where saved() != 0.6 { try await Task.sleep(for: .milliseconds(25)) }
        #expect(saved() == 0.6, "the page he swiped to was never saved: \(saved() ?? -1)")
        #expect(f.page.lookedForWords.isEmpty, "his words from before the swipe were put back over it")
    }

    /// A look for his words already under way stops as his finger moves the page, and is made again only once the drag has
    /// sprung back (anyhoo#1689), even if it was the last one a layout is allowed.
    /// Not over a page he swiped to first, whose words are still being read.
    @Test(arguments: [(0, false), (2, false), (0, true)])
    func aLookForHisWordsStopsAsHisFingerMovesThePage(looksBefore: Int, swipesFirst: Bool) async throws {
        let f = try await Self.open()
        defer { f.model.close() }
        f.model.setPreferences { $0.pageTurn = .slide }
        let anchor = try #require(f.model.keeper.anchor)
        f.model.reflowReportWindow = 60
        f.model.keeper.reflowWillBegin(.rotation)
        f.model.reflowDidBegin()
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())
        f.page.lookedForWords = []
        f.page.words = "words the turned layout brought"
        let chapter = try Self.nextChapter(f)
        func layoutNames(_ progression: Double) async {
            let place = Locator(href: chapter.href, mediaType: .xhtml, locations: .init(progression: progression, totalProgression: 0.33 + progression / 100))
            f.page.currentLocation = place
            await f.model.locationDidChange(place)
        }
        for look in 0..<looksBefore {
            await layoutNames(0.1 * Double(look + 1))
            for _ in 0..<80 where f.page.lookedForWords.count <= look { try await Task.sleep(for: .milliseconds(25)) }
        }
        try #require(f.page.lookedForWords.count == looksBefore, "setup: the looks before weren't made")

        var mark = f.model.markBeforeADrag()
        var asked: [Bool] = []
        var look: (@MainActor () -> Bool)?
        f.page.duringLook = { stillWanted in
            look = stillWanted
            asked.append(stillWanted())
            // His finger is down before it moves anything.
            f.model.noteInteraction()
            asked.append(stillWanted())
            f.model.noteDrag()
            f.page.isMovingUnderHisHand = true
            asked.append(stillWanted())
            f.page.isMovingUnderHisHand = false
        }
        await layoutNames(0.5)
        for _ in 0..<80 where asked.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
        #expect(asked == [true, false, false], "the look went on under his finger")
        f.page.duringLook = nil

        if swipesFirst {
            var wordsRead = false
            f.page.beforeAnchor = { for _ in 0..<200 where !wordsRead { try? await Task.sleep(for: .milliseconds(25)) } }
            await layoutNames(0.6)
            try #require(f.model.keeper.anchor == anchor && !f.model.touchedSinceLocation, "setup: his swipe isn't waiting for its words")
            #expect(look?() == false, "the look for his words from before his swipe goes on over its page")
            mark = f.model.markBeforeADrag()
            f.model.noteInteraction()
            f.model.noteDrag()
            f.model.dragsSprangBack(since: mark, afterALayout: true)
            try await Task.sleep(for: .milliseconds(500))
            #expect(f.page.lookedForWords == [anchor], "his words from before his swipe were put back over its page")
            wordsRead = true
            return
        }
        f.model.dragsSprangBack(since: mark, afterALayout: true)
        for _ in 0..<80 where f.page.lookedForWords.count < looksBefore + 2 { try await Task.sleep(for: .milliseconds(25)) }
        #expect(f.page.lookedForWords == Array(repeating: anchor, count: looksBefore + 2), "his words weren't put back once his drag had sprung back")
    }

    enum NamedMidSwipe: String, CaseIterable {
        case betweenPages, thePageHeIsOn
        /// The page his swipe before landed on, named only once his next finger is down: in this chapter, or the next.
        case thePageOfHisSwipeBefore, theNextChapterBetweenPages
    }
    enum SwipeEnds: String, CaseIterable { case landsNamed, landsUnnamed, landsUnreadable, springsBack }

    /// Readium can name the page while a slide is under his finger, as a chapter beside it loads. The page his hand leaves
    /// is saved all the same, whether Readium names it or not, and the page the iPad's next turn lays out is not
    /// (anyhoo#1677).
    @Test(arguments: NamedMidSwipe.allCases, SwipeEnds.allCases)
    func aPageNamedUnderHisFingerDoesNotUseUpHisSwipe(_ named: NamedMidSwipe, ends: SwipeEnds) async throws {
        let f = try await Self.open()
        defer { f.model.close() }
        f.model.setPreferences { $0.pageTurn = .slide }
        func isSaved(_ place: Locator) -> Bool {
            let saved = f.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
            guard let saved, saved.href == place.href, let at = saved.locations.progression else { return false }
            return abs(at - (place.locations.progression ?? 0)) < 0.000_1
        }
        func saves(_ place: Locator) async throws -> Bool {
            for _ in 0..<200 where !isSaved(place) { try await Task.sleep(for: .milliseconds(25)) }
            return isSaved(place)
        }
        let chapter = try Self.nextChapter(f)
        let after = try #require(AnyURL(string: f.publication.readingOrder[12].url().string))
        func at(_ progression: Double, inTheNext: Bool = false) -> Locator {
            Locator(href: inTheNext ? after : chapter.href, mediaType: .xhtml,
                    locations: .init(progression: progression, totalProgression: (inTheNext ? 0.36 : 0.33) + progression / 100))
        }
        func shows(_ place: Locator, _ words: String) {
            f.page.words = words
            f.page.currentLocation = place
            f.page.screen = ScreenNow(path: "/" + place.href.string, scrollLeft: (place.locations.progression ?? 0) * 9000,
                                      scrollWidth: 9000, viewportWidth: 900)
        }
        func swipeBegins() {
            f.model.noteInteraction()
            f.model.noteDrag()
            f.page.underHisHand = true
        }

        swipeBegins()
        f.page.underHisHand = false
        shows(at(0.4), Self.nextWords)
        await f.model.locationDidChange(at(0.4))
        let first = try await saves(at(0.4))
        try #require(first, "setup: his first swipe kept no place")
        let mark = f.model.markBeforeADrag()
        let crosses = named == .theNextChapterBetweenPages
        var his = at(0.4)
        if crosses || named == .thePageOfHisSwipeBefore {
            swipeBegins()
            his = crosses ? at(0, inTheNext: true) : at(0.5)
            shows(his, "words on the page his second swipe brought")
        }

        swipeBegins()
        var midway = his
        if crosses || named == .betweenPages {
            midway = at((his.locations.progression ?? 0) + 0.008, inTheNext: crosses)
            shows(midway, "words read between two pages")
        }
        await f.model.locationDidChange(midway)

        if ends != .springsBack { his = at(0.6, inTheNext: crosses) }
        shows(his, "words on the page his hand left")
        f.page.underHisHand = false
        let screen = f.page.screen
        if ends == .landsUnreadable { f.page.screen = nil }
        if ends == .landsNamed { await f.model.locationDidChange(his) }
        f.model.dragRested(ends == .springsBack && named == .betweenPages ? .sprangBack : .turned, since: mark, length: 9000)
        if ends == .landsUnreadable {
            try await Task.sleep(for: .milliseconds(200))
            f.page.screen = screen
        }
        let kept = try await saves(his)
        #expect(kept, "the page his hand left was never saved")
        // A slower save of the page named midway has had its time.
        try await Task.sleep(for: .milliseconds(400))
        #expect(isSaved(his), "the page named under his finger was saved over the one his hand left")

        f.model.reflowReportWindow = 60
        f.model.keeper.reflowWillBegin(.rotation)
        f.model.reflowDidBegin()
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())
        shows(at(0.2, inTheNext: crosses), "words the turned layout brought")
        await f.model.locationDidChange(at(0.2, inTheNext: crosses))
        for _ in 0..<40 where isSaved(his) { try await Task.sleep(for: .milliseconds(25)) }
        #expect(isSaved(his), "the page the layout brought was saved as his")
    }

    static let restingWords = "the words of the page he rests on"

    /// A slide whose page was named midway through his drag, his finger still down.
    @MainActor struct NamedMidway {
        let f: Fixture
        let chapter: Locator
        let mark: ReaderModel.DragMark
        /// Where the page comes to rest.
        let rests: Double

        func at(_ progression: Double) -> Locator {
            Locator(href: chapter.href, mediaType: .xhtml, locations: .init(progression: progression, totalProgression: 0.33 + progression / 100))
        }
        func shows(_ progression: Double, _ words: String) {
            f.page.words = words
            f.page.screen = ScreenNow(path: "/" + chapter.href.string, scrollLeft: progression * 9000, scrollWidth: 9000, viewportWidth: 900)
        }
        func names(_ progression: Double) async {
            f.page.currentLocation = at(progression)
            await f.model.locationDidChange(at(progression))
        }
        /// The place saved, once it is `progression`.
        func saved(_ progression: Double) async throws -> Locator? {
            for _ in 0..<200 {
                let saved = f.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
                if let saved, let place = saved.locations.progression, abs(place - progression) < 0.000_1 { return saved }
                try await Task.sleep(for: .milliseconds(25))
            }
            return nil
        }
        func letsGo(_ end: ReaderModel.DragEnd) {
            f.page.underHisHand = false
            f.model.dragRested(end, since: mark, length: 9000)
        }
    }

    static func namedMidway(rests: Double) async throws -> NamedMidway {
        let f = try await open()
        f.model.setPreferences { $0.pageTurn = .slide }
        let chapter = try nextChapter(f)
        let before = NamedMidway(f: f, chapter: chapter, mark: f.model.markBeforeADrag(), rests: rests)
        f.model.noteInteraction()
        f.model.noteDrag()
        before.shows(0.4, nextWords)
        await before.names(0.4)
        let first = try await before.saved(0.4)
        try #require(first != nil, "setup: his first swipe kept no place")
        let drag = NamedMidway(f: f, chapter: chapter, mark: f.model.markBeforeADrag(), rests: rests)
        f.model.noteInteraction()
        f.model.noteDrag()
        f.page.underHisHand = true
        drag.shows(rests + 0.002, restingWords)
        await drag.names(rests + 0.002)
        let midway = try await drag.saved(rests + 0.002)
        try #require(midway != nil, "setup: the page named midway wasn't saved")
        drag.shows(rests, restingWords)
        return drag
    }

    /// Readium still names the page from midway through the drag once it rests, a few points off it. The page is saved with its
    /// words all the same (anyhoo#1677).
    @Test(arguments: [SwipeEnds.springsBack, .landsUnnamed])
    func thePageHisHandLeftIsSavedWithItsWords(_ ends: SwipeEnds) async throws {
        let drag = try await Self.namedMidway(rests: ends == .springsBack ? 0.4 : 0.5)
        defer { drag.f.model.close() }
        drag.letsGo(ends == .springsBack ? .sprangBack : .turned)
        let left = try await drag.saved(drag.rests)
        let kept = try #require(left, "the page his hand left was never saved")
        #expect(kept.text.highlight == Self.restingWords, "the page his hand left was saved without its words")
    }

    /// The page his hand left is saved while a slow web page still answers from between two pages, so without its words.
    /// `behind`: how far the web page's script is behind the screen, in points of a 900 pt page.
    static func savedBeforeItsWords(behind: Double = 642) async throws -> NamedMidway {
        let drag = try await namedMidway(rests: 0.5)
        drag.f.page.hasCaughtUp = false
        drag.f.page.words = "words read between two pages"
        drag.f.page.currentLocation = drag.at(0.5 - behind / 9000)
        drag.letsGo(.turned)
        let kept = try await drag.saved(0.5)
        try #require(kept != nil, "the page his hand left was never saved")
        try #require(kept?.text.highlight == nil, "setup: words were saved with it at once")
        return drag
    }

    /// Its words are saved once the web page has caught up, and never the words it reads on the way there (anyhoo#1677).
    /// Less than half a page behind, those words pass for the page's own (anyhoo#1760).
    @Test(arguments: [642.0, 240.0])
    func thePageHisHandLeftGetsItsWordsOnceTheWebPageCatchesUp(behind: Double) async throws {
        let drag = try await Self.savedBeforeItsWords(behind: behind)
        let f = drag.f
        defer { f.model.close() }
        // Readium names the page now; the script is still a little behind it.
        f.page.currentLocation = drag.at(0.5)
        try await Task.sleep(for: .milliseconds(700))
        let behind = try await drag.saved(0.5)
        #expect(behind?.text.highlight == nil, "the words of the page before were saved with the page his hand left")

        f.page.words = Self.restingWords
        f.page.hasCaughtUp = true
        var kept = behind
        for _ in 0..<120 where kept?.text.highlight != Self.restingWords {
            try await Task.sleep(for: .milliseconds(25))
            kept = try await drag.saved(0.5)
        }
        #expect(kept?.text.highlight == Self.restingWords, "the page his hand left never got its words")
    }

    enum ChapterGrows: CaseIterable { case beforeItsWordsAreRead, asTheyAreRead }

    /// The chapter grew before its words were in: the words on screen may not be his, and aren't taken as his.
    @Test(arguments: ChapterGrows.allCases)
    func thePageHisHandLeftTakesNoWordsOnceItsChapterGrows(_ grows: ChapterGrows) async throws {
        let drag = try await Self.savedBeforeItsWords()
        let f = drag.f
        defer { f.model.close() }
        let anchor = f.model.keeper.anchor
        func grow() {
            f.page.screen = ScreenNow(path: "/" + drag.chapter.href.string, scrollLeft: 4500, scrollWidth: 18000, viewportWidth: 900)
        }
        if grows == .beforeItsWordsAreRead {
            grow()
        } else {
            f.page.beforeAnchor = {
                grow()
                f.page.isSized = false
            }
        }
        f.page.words = "words the longer chapter brought"
        f.page.currentLocation = drag.at(0.25)
        f.page.hasCaughtUp = true
        try await Task.sleep(for: .milliseconds(700))
        #expect(f.model.keeper.anchor == anchor, "the longer chapter's words were taken as his")
    }

    enum OthersWords: String, CaseIterable { case readAsHeTouchesAgain, readOnThePageBefore }

    /// Words that may be another page's never go with the page his hand left (anyhoo#1677).
    @Test(arguments: OthersWords.allCases)
    func thePageHisHandLeftIsNeverSavedWithAnotherPagesWords(_ words: OthersWords) async throws {
        let others = "the words of another page"
        let drag = try await Self.namedMidway(rests: words == .readAsHeTouchesAgain ? 0.4 : 0.5)
        let f = drag.f
        defer { f.model.close() }
        f.page.words = others
        switch words {
        case .readAsHeTouchesAgain:
            f.page.beforeAnchor = {
                f.page.beforeAnchor = nil
                f.page.underHisHand = true
                f.model.noteInteraction()
                f.model.noteDrag()
                drag.shows(drag.rests - 300.0 / 9000, others)
            }
            drag.letsGo(.sprangBack)
        case .readOnThePageBefore:
            f.page.currentLocation = drag.at(0.4)
            drag.letsGo(.turned)
        }
        let left = try await drag.saved(drag.rests)
        let kept = try #require(left, "the page his hand left was never saved")
        #expect(kept.text.highlight != others, "the page his hand left was saved with another page's words")
    }

    enum SwipesAgain: String, CaseIterable { case asThePageIsLookedFor, asItsWordsAreRead }

    /// His next swipe can begin before the page his hand left is saved. Both pages are his (anyhoo#1677).
    @Test(arguments: SwipesAgain.allCases)
    func aSwipeBegunBeforeThePageHisHandLeftIsSavedCounts(_ begins: SwipesAgain) async throws {
        let drag = try await Self.namedMidway(rests: 0.5)
        let f = drag.f
        defer { f.model.close() }
        switch begins {
        case .asThePageIsLookedFor:
            let screen = f.page.screen
            f.page.screen = nil
            drag.letsGo(.turned)
            f.model.noteInteraction()
            f.page.screen = screen
        case .asItsWordsAreRead:
            f.page.beforeAnchor = {
                f.page.beforeAnchor = nil
                f.model.noteInteraction()
                f.model.noteDrag()
            }
            drag.letsGo(.turned)
        }
        let left = try await drag.saved(drag.rests)
        #expect(left != nil, "the page his hand left was never saved")
        if begins == .asThePageIsLookedFor { f.model.noteDrag() }
        drag.shows(0.7, "words on the page his next swipe brought")
        await drag.names(0.7)
        let next = try await drag.saved(0.7)
        #expect(next != nil, "the page of his next swipe was never saved")
    }

    enum AsItWaits: String, CaseIterable { case heLeaves, aDragSpringsBack }

    /// A swipe back into the chapter before is saved once Readium is done laying it out. Leaving first, or a small drag that
    /// springs back, doesn't lose it (anyhoo#1677).
    @Test(arguments: AsItWaits.allCases)
    func aSwipeBackIntoAChapterIsKeptAsItWaits(_ then: AsItWaits) async throws {
        let drag = try await Self.namedMidway(rests: 0.5)
        let f = drag.f
        defer { f.model.close() }
        let before = f.publication.readingOrder[10].url().string
        func isSaved() -> Bool {
            let saved = f.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
            return saved?.href.string == before && abs((saved?.locations.progression ?? 0) - 0.9) < 0.000_1
        }
        f.page.words = "words at the end of the chapter before"
        f.page.screen = ScreenNow(path: "/" + before, scrollLeft: 8100, scrollWidth: 9000, viewportWidth: 900)
        drag.letsGo(.turned)
        try await Task.sleep(for: .milliseconds(300))
        try #require(!isSaved(), "setup: it was saved without a wait")
        switch then {
        case .heLeaves:
            f.model.close()
        case .aDragSpringsBack:
            let mark = f.model.markBeforeADrag()
            f.model.noteInteraction()
            f.model.noteDrag()
            try await Task.sleep(for: .milliseconds(300))
            f.model.dragsSprangBack(since: mark)
            f.model.dragRested(.sprangBack, since: mark, length: 9000)
        }
        for _ in 0..<400 where !isSaved() { try await Task.sleep(for: .milliseconds(25)) }
        #expect(isSaved(), "the page he swiped back to was never saved")
    }

    /// The chapter can grow before the page his hand left is read, and a small drag spring back in the longer one: other words
    /// are there now, and the place he had stands (anyhoo#1677).
    @Test func aDragThatSpringsBackInAGrownChapterDoesNotSaveItsPage() async throws {
        let drag = try await Self.namedMidway(rests: 0.5)
        let f = drag.f
        defer { f.model.close() }
        f.page.screen = nil
        drag.letsGo(.turned)
        let mark = f.model.markBeforeADrag()
        f.model.noteInteraction()
        f.model.noteDrag()
        try await Task.sleep(for: .milliseconds(200))
        f.model.dragsSprangBack(since: mark)
        f.model.dragRested(.sprangBack, since: mark, length: 11700)
        f.page.words = "other words, laid out where his page was"
        f.page.screen = ScreenNow(path: "/" + drag.chapter.href.string, scrollLeft: 4500, scrollWidth: 11700, viewportWidth: 900)
        try await Task.sleep(for: .milliseconds(800))
        let stands = try await drag.saved(0.502)
        #expect(stands != nil, "the page the longer chapter brought was saved as his")
    }

    /// A jump from the page his hand left offers the way back with that page's words, which find it in another layout.
    @Test func theWayBackToThePageHisHandLeftHasItsWords() async throws {
        let drag = try await Self.namedMidway(rests: 0.4)
        let f = drag.f
        defer { f.model.close() }
        drag.letsGo(.sprangBack)
        let saved = try await drag.saved(0.4)
        try #require(saved != nil, "the page his hand left was never saved")
        f.page.screen = nil
        await f.model.go(toProgression: 0.7, rememberBack: true)
        let back = try #require(f.model.backLocator, "the jump left no way back")
        #expect(abs((back.locations.progression ?? -1) - 0.4) < 0.01, "Back goes to another page")
        #expect(back.text.highlight == Self.restingWords, "Back lost the words of the page he jumped from")
    }

    enum RestingFinger: String, CaseIterable { case anotherPageIsNamed, aDragSpringsBack, thenHeSwipes }

    /// A finger that only rests on the page as the iPad's turn settles moves nothing: the pages the layout brings under it are
    /// not his. One that then swipes is.
    @Test(arguments: RestingFinger.allCases)
    func pagesTheLayoutBringsUnderARestingFingerAreNotHis(_ then: RestingFinger) async throws {
        let f = try await Self.open()
        defer { f.model.close() }
        f.model.setPreferences { $0.pageTurn = .slide }
        func saved() -> Double? {
            f.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON
                .flatMap { try? Locator(jsonString: $0) }?.locations.progression
        }
        let chapter = try Self.nextChapter(f)
        func at(_ progression: Double) -> Locator {
            Locator(href: chapter.href, mediaType: .xhtml, locations: .init(progression: progression, totalProgression: 0.33 + progression / 100))
        }
        func shows(_ progression: Double, _ words: String) {
            f.page.words = words
            f.page.currentLocation = at(progression)
            f.page.screen = ScreenNow(path: "/" + chapter.href.string, scrollLeft: progression * 9000, scrollWidth: 9000, viewportWidth: 900)
        }
        f.model.noteInteraction()
        f.model.noteDrag()
        shows(0.5, Self.nextWords)
        await f.model.locationDidChange(at(0.5))
        for _ in 0..<200 where saved() != 0.5 { try await Task.sleep(for: .milliseconds(25)) }
        try #require(saved() == 0.5, "setup: his swipe kept no place")

        f.model.reflowReportWindow = 60
        f.model.keeper.reflowWillBegin(.rotation)
        f.model.reflowDidBegin()
        f.model.keeper.restoreDidComplete()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())
        let mark = f.model.markBeforeADrag()
        f.model.noteInteraction()
        f.page.underHisHand = true
        shows(0.4, "words the turned layout brought")
        await f.model.locationDidChange(at(0.4))

        let expected = then == .thenHeSwipes ? 0.7 : 0.5
        switch then {
        case .anotherPageIsNamed:
            shows(0.3, "words the late layout brought")
            await f.model.locationDidChange(at(0.3))
            f.page.underHisHand = false
        case .aDragSpringsBack:
            f.model.noteDrag()
            f.page.underHisHand = false
            f.model.dragRested(.sprangBack, since: mark, length: 9000)
        case .thenHeSwipes:
            f.model.noteDrag()
            shows(0.7, "words on the page he swiped to")
            f.page.underHisHand = false
            await f.model.locationDidChange(at(0.7))
            f.model.dragRested(.turned, since: mark, length: 9000)
        }
        try await Task.sleep(for: .milliseconds(1500))
        #expect(saved() == expected, "\(then): saved at \(saved() ?? -1)")
    }

    /// A chapter can grow once his page has come to rest, before the screen can be read: the same screen then has other words,
    /// and the place already saved stands. A page he turned to in the longer chapter is saved (anyhoo#1677).
    @Test(arguments: [3672.0, 4300], [false, true])
    func aChapterThatGrowsAsHisPageRestsKeepsHisPlace(namedAt left: Double, beforeItRests: Bool) async throws {
        let f = try await Self.open()
        defer { f.model.close() }
        f.model.setPreferences { $0.pageTurn = .slide }
        func saved() -> Double? {
            f.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON
                .flatMap { try? Locator(jsonString: $0) }?.locations.progression
        }
        let chapter = try Self.nextChapter(f)
        func shows(_ left: Double, of length: Double, _ words: String) -> Locator {
            let place = Locator(href: chapter.href, mediaType: .xhtml,
                                locations: .init(progression: left / length, totalProgression: 0.33 + left / length / 100))
            f.page.words = words
            f.page.currentLocation = place
            f.page.screen = ScreenNow(path: "/" + chapter.href.string, scrollLeft: left, scrollWidth: length, viewportWidth: 900)
            return place
        }
        let mark = f.model.markBeforeADrag()
        f.model.noteInteraction()
        f.model.noteDrag()
        f.page.underHisHand = true
        await f.model.locationDidChange(shows(left, of: 9000, Self.nextWords))
        for _ in 0..<40 { try await Task.sleep(for: .milliseconds(25)) }
        let kept = try #require(saved(), "setup: his swipe kept no place")
        try #require(abs(kept - left / 9000) < 0.06, "setup: saved at \(kept)")

        _ = shows(4500, of: beforeItRests ? 9900 : 9000, "words on the page he swiped to")
        f.page.underHisHand = false
        let screen = f.page.screen
        f.page.screen = nil
        f.model.dragRested(.turned, since: mark, length: beforeItRests ? 9900 : 9000)
        try await Task.sleep(for: .milliseconds(200))
        f.page.screen = screen
        if !beforeItRests { _ = shows(4500, of: 9900, "words the longer chapter brought") }
        try await Task.sleep(for: .milliseconds(1500))
        let expected = beforeItRests ? 4500.0 / 9900 : kept
        #expect(abs((saved() ?? -1) - expected) < 0.000_1, "saved at \(saved() ?? -1)")
    }

    enum GrowsUnread: String, CaseIterable {
        case hisChapter, notAtAll, theNextChapter, notAtAllTheNextChapter, theChapterBefore, notAtAllTheChapterBefore
        /// Swiped back into with one page of it laid out, or three: it grows once that is on screen, or that is all there is.
        case onePageOfTheChapterBefore, notAtAllOnePageOfTheChapterBefore, threePagesOfTheChapterBefore, notAtAllThreePagesOfTheChapterBefore
        /// Its one page is all there is, and he closes the book straight after.
        case notAtAllAOnePageNextChapterThenHeCloses
    }

    /// As above, with the page named under his finger before he dragged it, so that no place was taken on the way.
    @Test(arguments: GrowsUnread.allCases)
    func aPageNamedBeforeHisDragIsSavedUnlessItsChapterGrows(_ grows: GrowsUnread) async throws {
        let f = try await Self.open()
        defer { f.model.close() }
        f.model.setPreferences { $0.pageTurn = .slide }
        func saved() -> Locator? {
            f.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
        }
        let chapter = try Self.nextChapter(f)
        func shows(_ left: Double, of length: Double, in file: Int = 11, _ words: String) throws -> Locator {
            let href = try #require(AnyURL(string: f.publication.readingOrder[file].url().string))
            let place = Locator(href: href, mediaType: .xhtml,
                                locations: .init(progression: left / length, totalProgression: 0.33 + Double(file - 11) * 0.03 + left / length / 100))
            f.page.words = words
            f.page.currentLocation = place
            f.page.screen = ScreenNow(path: "/" + place.href.string, scrollLeft: left, scrollWidth: length, viewportWidth: 900)
            return place
        }
        f.model.noteInteraction()
        f.model.noteDrag()
        let his = try shows(3600, of: 9000, Self.nextWords)
        await f.model.locationDidChange(his)
        for _ in 0..<200 where saved()?.locations.progression != 0.4 { try await Task.sleep(for: .milliseconds(25)) }
        try #require(saved()?.locations.progression == 0.4, "setup: his swipe kept no place")

        let mark = f.model.markBeforeADrag()
        f.model.noteInteraction()
        f.page.underHisHand = true
        await f.model.locationDidChange(his)
        f.model.noteDrag()
        f.page.underHisHand = false
        f.page.screen = nil
        let laidOut: Double? = switch grows {
        case .onePageOfTheChapterBefore, .notAtAllOnePageOfTheChapterBefore: 900
        case .threePagesOfTheChapterBefore, .notAtAllThreePagesOfTheChapterBefore: 2700
        default: nil
        }
        let closes = grows == .notAtAllAOnePageNextChapterThenHeCloses
        f.model.dragRested(.turned, since: mark, length: laidOut ?? (closes ? 900 : 9000))
        try await Task.sleep(for: .milliseconds(200))
        if let laidOut {
            _ = try shows(laidOut - 900, of: laidOut, in: 10, "words on the last page laid out")
            try await Task.sleep(for: .milliseconds(500))
        }
        let (left, length, file) = switch grows {
        case .hisChapter: (4500.0, 11700.0, 11)
        case .notAtAll: (4500.0, 9000.0, 11)
        case .theNextChapter: (0.0, 11700.0, 12)
        case .notAtAllTheNextChapter: (0.0, 9000.0, 12)
        case .theChapterBefore: (8100.0, 11700.0, 10)
        case .onePageOfTheChapterBefore, .threePagesOfTheChapterBefore: (8100.0, 9000.0, 10)
        case .notAtAllOnePageOfTheChapterBefore: (0.0, 900.0, 10)
        case .notAtAllThreePagesOfTheChapterBefore: (1800.0, 2700.0, 10)
        case .notAtAllAOnePageNextChapterThenHeCloses: (0.0, 900.0, 12)
        case .notAtAllTheChapterBefore: (8100.0, 9000.0, 10)
        }
        let page = try shows(left, of: length, in: file, "words on the screen once it could be read")
        // Swiped back into, it ends on its last page, however long it grows.
        let held = grows.rawValue.hasPrefix("notAtAll") || [.onePageOfTheChapterBefore, .threePagesOfTheChapterBefore].contains(grows)
        if closes {
            try await Task.sleep(for: .milliseconds(500))
            f.model.close()
        }
        let expected = held ? page : his
        if held {
            for _ in 0..<400 where saved()?.href != page.href || saved()?.locations.progression != page.locations.progression {
                try await Task.sleep(for: .milliseconds(25))
            }
        } else {
            try await Task.sleep(for: .milliseconds(1500))
        }
        #expect(saved()?.href == expected.href)
        #expect(abs((saved()?.locations.progression ?? -1) - (expected.locations.progression ?? 0)) < 0.000_1,
                "saved at \(saved()?.locations.progression ?? -1)")
    }

    enum AfterASwipeBack: String, CaseIterable {
        case readsOn, namedUnderHisHand, neverNamed, laidOutInParts, closes, swipesOnAgain, tapsMeanwhile, springsBackOnceItGrew, springsBackAsItGrows, springsBackOnceSaved, leavesTheAppAndReturns, leavesTheAppForLong, readsOnFromAJump
    }

    /// Readium names a chapter slow to load at its start, then takes the page to its end, where a swipe back always lands. His
    /// touch was spent on the start, so the start stayed his place (gatefold#128).
    @Test(arguments: AfterASwipeBack.allCases)
    func aSwipeBackIntoASlowChapterKeepsItsLastPage(_ then: AfterASwipeBack) async throws {
        let f = try await Self.open()
        defer { f.model.close() }
        f.model.setPreferences { $0.pageTurn = .slide }
        func saved() -> Locator? {
            f.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
        }
        func isSaved(_ place: Locator) -> Bool {
            guard let now = saved(), now.href == place.href else { return false }
            return abs((now.locations.progression ?? -1) - (place.locations.progression ?? -1)) < 0.000_1
        }
        func shows(_ left: Double, of length: Double = 9000, in file: Int, _ words: String) throws -> Locator {
            let href = try #require(AnyURL(string: f.publication.readingOrder[file].url().string))
            let place = Locator(href: href, mediaType: .xhtml,
                                locations: .init(progression: left / length, totalProgression: 0.30 + Double(file - 10) * 0.03 + left / length / 100))
            f.page.words = words
            f.page.currentLocation = place
            f.page.screen = ScreenNow(path: "/" + place.href.string, scrollLeft: left, scrollWidth: length, viewportWidth: 900)
            return place
        }
        func swipes() -> ReaderModel.DragMark {
            let mark = f.model.markBeforeADrag()
            f.model.noteInteraction()
            f.model.noteDrag()
            return mark
        }
        _ = swipes()
        let first = try shows(0, in: 11, Self.nextWords)
        await f.model.locationDidChange(first)
        for _ in 0..<200 where !isSaved(first) { try await Task.sleep(for: .milliseconds(25)) }
        try #require(isSaved(first), "setup: his swipe to a chapter's start kept no place")

        if then == .readsOnFromAJump {
            let target = try shows(4500, in: 11, "words where he jumped to")
            await f.model.go(to: target, rememberBack: true)
            await f.model.locationDidChange(target)
            for _ in 0..<200 where !isSaved(target) { try await Task.sleep(for: .milliseconds(25)) }
            try #require(isSaved(target) && f.model.showJumpBack && f.model.turnsSinceJump == 0, "setup: the jump left no way back")
        }
        let mark = swipes()
        let length = [.laidOutInParts, .springsBackOnceItGrew, .springsBackAsItGrows].contains(then) ? 2700.0 : 9000
        f.page.underHisHand = then == .namedUnderHisHand
        f.page.isMovingUnderHisHand = then == .namedUnderHisHand
        await f.model.locationDidChange(try shows(0, of: length, in: 10, "words at the start of the chapter before"))
        f.page.underHisHand = false
        f.page.isMovingUnderHisHand = false
        if then == .namedUnderHisHand {
            f.model.dragCameToRest(turned: true, end: .turned, since: mark, length: length)
        } else {
            f.model.dragRested(.turned, since: mark, length: length)
        }
        try await Task.sleep(for: .milliseconds(300))
        var last = then == .springsBackAsItGrows ? try shows(1800, of: 2700, in: 10, "words on the last page laid out")
            : try shows(8100, in: 10, "words on the last page of the chapter before")
        if then != .neverNamed, then != .readsOnFromAJump { await f.model.locationDidChange(last) }
        if then == .tapsMeanwhile { f.model.noteInteraction() }
        if then == .springsBackOnceSaved {
            f.app.library.recordPlace(bookID: ReaderSyncTests.frankenstein.fastHash, locatorJSON: try last.jsonString(),
                                      totalProgression: 0.3, progression: 0.9, at: Date())
        }
        try await Task.sleep(for: .milliseconds(500))
        if then == .closes { f.model.close() }
        var written = 0
        if then == .leavesTheAppAndReturns || then == .leavesTheAppForLong {
            _ = f.model.owedPlaceOnLeaving()
            #expect(isSaved(last), "saved at \(saved()?.locations.progression ?? -1) as he left the app")
            if then == .leavesTheAppForLong { f.model.awayTime = 0 }
            f.app.library.onPlaceRecorded = { _ in written += 1 }
        }
        if then == .springsBackOnceItGrew {
            let again = swipes()
            f.model.dragsSprangBack(since: again)
            f.model.dragRested(.sprangBack, since: again, length: 9000)
        }
        if then == .springsBackOnceSaved {
            // Pictures above the page load as he drags, and bring other words to it.
            let again = swipes()
            _ = try shows(8100, of: 18000, in: 10, "words from before his page")
            f.model.dragRested(.sprangBack, since: again, length: 18000, grewMeanwhile: true)
            try await Task.sleep(for: .seconds(5.5))
        }
        if then == .springsBackAsItGrows {
            final class Web {}
            let web = Web()
            func stand(_ x: CGFloat, of length: CGFloat) -> ReaderHostController.PageStand {
                .init(web: ObjectIdentifier(web), numbers: [0, 0, 900, 900, x, 0, length, 900])
            }
            let again = swipes()
            var judge = ReaderHostController.DragJudge(rest: stand(1800, of: 2700))
            judge.look(at: stand(1750, of: 2700), hand: .moving, drags: 1)
            for _ in 0..<2 { judge.look(at: stand(1800, of: 9000), hand: .off, drags: 1) }
            // Readium stops taking the page to the chapter's end once he touches it.
            last = try shows(1800, in: 10, "words on the last page laid out")
            ReaderHostController.dragCameToRest(judge, at: stand(1800, of: 9000), rest: stand(1800, of: 2700), since: again, in: f.model)
        }
        if then == .swipesOnAgain {
            _ = swipes()
            await f.model.locationDidChange(try shows(0, in: 11, Self.nextWords))
        }
        let expected = then == .swipesOnAgain ? first : last
        for _ in 0..<400 where !isSaved(expected) { try await Task.sleep(for: .milliseconds(25)) }
        #expect(isSaved(expected), "saved at \(saved()?.locations.progression ?? -1) of \(saved()?.href.string ?? "nothing")")
        if then == .leavesTheAppAndReturns {
            for _ in 0..<240 where written == 0 { try await Task.sleep(for: .milliseconds(25)) }
            #expect(saved()?.text.highlight == "words on the last page of the chapter before", "his page was saved without its words")
            #expect(written > 0, "the page written as he left was never saved again with its exact position")
        }
        if then == .leavesTheAppForLong {
            try await Task.sleep(for: .seconds(6))
            #expect(written == 0, "his page was written again when he came back, over what he read elsewhere")
        }
        if then == .readsOnFromAJump {
            #expect(f.model.turnsSinceJump == 1, "one swipe counted as \(f.model.turnsSinceJump) towards hiding Back")
        }
        guard then == .swipesOnAgain else { return }
        try await Task.sleep(for: .seconds(5))
        #expect(isSaved(first), "the page he had swiped on from was saved over the one he swiped to")
    }

    /// Whose page a drag in slide ended on: his only when his hand moved it there (anyhoo#1677).
    @Test func aDragIsJudgedByWhatMovedThePage() {
        final class Web {}
        let web = Web(), next = Web()
        typealias Judge = ReaderHostController.DragJudge
        func at(_ x: CGFloat, in page: Web? = nil, length: CGFloat = 9000) -> ReaderHostController.PageStand {
            .init(web: ObjectIdentifier(page ?? web), numbers: [0, 0, 900, 900, x, 0, length, 900])
        }
        func end(_ looks: [(CGFloat, Judge.Hand, Int)]) -> ReaderModel.DragEnd? {
            var judge = Judge(rest: at(900))
            for look in looks { judge.look(at: at(look.0), hand: look.1, drags: look.2) }
            return judge.end(at: at(looks.last?.0 ?? 900))
        }
        #expect(end([(1300, .moving, 1), (1700, .moving, 1), (1800, .off, 1), (1800, .off, 1)]) == .turned)
        #expect(end([(1000, .moving, 1), (900, .off, 1), (900, .off, 1)]) == .sprangBack)
        #expect(end([(1800, .off, 1), (1800, .off, 1)]) == .turned, "a swipe seen only once it had landed")
        #expect(end([(1700, .moving, 1), (1800, .resting, 1), (1800, .off, 1)]) == .turned, "a finger put down as it lands")
        #expect(end([(1700, .moving, 1), (1800, .resting, 1), (1750, .resting, 1), (1750, .off, 1), (1750, .off, 1)]) == nil,
                "the layout moved it under a resting finger")
        #expect(end([(1800, .resting, 1), (1750, .resting, 1), (1900, .moving, 2), (1750, .off, 2), (1750, .off, 2)]) == nil,
                "and his next drag sprang back to there")
        #expect(end([(1800, .resting, 1), (1750, .resting, 1), (2000, .moving, 2), (2700, .off, 2), (2700, .off, 2)]) == .turned,
                "and his next drag turned the page")
        #expect(end([(1000, .moving, 1), (900, .off, 1), (0, .off, 1), (0, .off, 1)]) == nil, "the layout moved it once it had sprung back")
        #expect(end([(1000, .moving, 1), (900, .off, 1), (1800, .off, 2), (1800, .off, 2)]) == .turned, "a second swipe between two looks")
        #expect(end([(900, .resting, 1), (1800, .resting, 2), (1800, .off, 2)]) == .turned, "a swipe between two resting looks")
        #expect(end([(900, .resting, 0), (850, .resting, 0), (900, .moving, 1), (850, .off, 1), (850, .off, 1)]) == nil,
                "the layout moved it before his drag, which sprang back")
        func grown(from rest: CGFloat = 900, _ looks: [(CGFloat, CGFloat, Judge.Hand, Int)]) -> ReaderModel.DragEnd? {
            var judge = Judge(rest: at(rest))
            for look in looks { judge.look(at: at(look.0, length: look.1), hand: look.2, drags: look.3) }
            return looks.last.flatMap { judge.end(at: at($0.0, length: $0.1)) }
        }
        #expect(grown([(1000, 9900, .moving, 1), (900, 9900, .off, 1)]) == nil, "it grew, and his drag sprang back to other words")
        #expect(grown([(900, 9450, .resting, 0), (900, 9900, .resting, 0), (950, 9900, .moving, 1), (900, 9900, .off, 1)]) == nil,
                "it grew twice under his finger before that")
        #expect(grown([(800, 9000, .moving, 1), (820, 9900, .moving, 1), (850, 9900, .resting, 1), (900, 9900, .off, 1), (900, 9900, .off, 1)]) == nil,
                "it grew, and he caught the page as it sprang back")
        #expect(grown([(800, 9000, .moving, 1), (820, 9900, .moving, 1), (850, 9900, .resting, 1), (1800, 9900, .off, 1)]) == .turned,
                "he caught it, then turned")
        #expect(grown([(1300, 9900, .moving, 1), (1800, 9900, .off, 1), (1800, 9900, .off, 1)]) == .turned, "it grew as he turned")
        #expect(grown([(1300, 9000, .moving, 1), (1300, 9900, .moving, 1), (1800, 9900, .off, 1)]) == .turned, "it grew as he held it midway")
        #expect(grown([(1300, 9000, .moving, 1), (1800, 9000, .resting, 1), (1800, 11700, .resting, 1), (1800, 11700, .off, 1)]) == nil,
                "it grew once he had turned, under his next finger")
        #expect(grown([(1800, 9000, .resting, 1), (1750, 9000, .moving, 2), (1750, 9900, .moving, 2), (1800, 9900, .off, 2)]) == nil,
                "and as his next drag began, which sprang back")
        #expect(grown([(1800, 9000, .resting, 1), (1800, 9900, .resting, 1), (2300, 9900, .moving, 2), (2700, 9900, .off, 2)]) == .turned,
                "and then he turned again")
        for (length, last, expected) in [(9900.0, 1800.0, nil), (9000, 1800, .turned), (9900, 2700, .turned)] as [(CGFloat, CGFloat, ReaderModel.DragEnd?)] {
            #expect(grown([(1300, 9000, .moving, 1), (1500, 9000, .resting, 1), (1800, 9000, .off, 1), (1750, 9000, .moving, 2),
                           (1760, length, .moving, 2), (last, length, .off, 2), (last, length, .off, 2)]) == expected,
                    "he caught the page on its way on, then dragged again: \(length), \(last)")
        }
        var opened = Judge(rest: at(900))
        for length in [900.0, 9000, 9000] { opened.look(at: at(0, in: next, length: length), hand: .off, drags: 1) }
        #expect(opened.end(at: at(0, in: next, length: 9000)) == nil, "the chapter he swiped back into had one page laid out, then grew")
        var crossed = Judge(rest: at(900))
        crossed.look(at: at(1300), hand: .moving, drags: 1)
        crossed.look(at: at(0, in: next), hand: .off, drags: 1)
        #expect(crossed.end(at: at(0, in: next)) == .turned)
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
