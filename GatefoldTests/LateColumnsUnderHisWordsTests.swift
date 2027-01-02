import Foundation
import GatefoldCore
import ReadiumShared
import Testing
@testable import Gatefold

/// A page whose layout can change under it at the same scroll offset, as late columns do: the scroll view's width
/// changes, the screen stays where it was, and the words on it are the next page's.
@MainActor
final class RelaidPage: ReaderPage {
    var currentLocation: Locator?
    var words: String
    /// The scroll view's width now (`screenNow`).
    var width: Double = 50912
    /// The scroll view's offset now (`screenNow`).
    var offset: Double = 8256
    /// Each look that put his words back (`keepWordsOnPage`): whether it may place them as a restore would.
    private(set) var putBacks: [Bool] = []
    private(set) var wordsPutBack: [String?] = []
    /// Runs as a look begins to put his words back.
    var onPutBack: (() -> Void)?
    /// His finger rests on the page, and moves nothing.
    var hisHandHoldsThePage = false
    var dragMark = 0
    /// A drag of his since a look's mark left the page elsewhere.
    var hisDragMovedIt = false
    func hisHandMovedThePage(since mark: Int, stillWanted: @escaping @MainActor () -> Bool) async -> Bool {
        while hisHandHoldsThePage, stillWanted() { try? await Task.sleep(for: .milliseconds(20)) }
        return hisDragMovedIt
    }
    var lookEnd = LateLookEnd.judged
    var isLoadingChapter = false
    var showsLoadingSign = false
    var canReadItsWords = true
    var isBetweenPages = false
    /// Runs as the page is asked for its first words.
    var onRead: (() -> Void)?
    /// The late look's own read of the page, once it has put his words back.
    var lookReads: VisibleRange?
    func wordsOnScreen(_ anchor: ReadingAnchor, stillWanted: @escaping @MainActor () -> Bool) async -> VisibleRange? { lookReads }
    /// What a put-back leaves on screen, and where.
    var putBackLeaves: (words: String, at: Locator)?

    init(at location: Locator, words: String) {
        currentLocation = location
        self.words = words
    }

    @discardableResult func go(to locator: Locator) async -> Bool { currentLocation = locator; return true }
    func go(to link: ReadiumShared.Link) async {}

    /// The scroll view's new width hasn't been found to be the page's yet: `screenNow` can't be read (gatefold#1097's
    /// guard), while the scroll view as it is (`screenAsItIs`) already has it.
    var sizePending = false

    func screenNow() -> ScreenNow? { sizePending ? nil : screenAsItIs() }

    func screenAsItIs() -> ScreenNow? {
        guard let here = currentLocation else { return nil }
        return ScreenNow(path: here.href.string, scrollLeft: offset, scrollWidth: width, viewportWidth: 1376)
    }

    func visibleRange() async -> VisibleRange? {
        guard let here = currentLocation else { return nil }
        let start = here.locations.progression ?? 0
        return VisibleRange(href: here.href.string, start: start, end: min(1, start + 0.03), text: words + " and on down the page")
    }

    /// Where his words are in the page as it is laid out now, when that differs from the page shown (late columns).
    var hisWordsAt: Double?

    func progression(of quote: String) async -> Double? {
        if let hisWordsAt, ReaderJS.normalize(quote) == ReaderJS.normalize(LateColumnsUnderHisWordsTests.hisWords) { return hisWordsAt }
        return currentLocation?.locations.progression
    }


    func currentAnchor() async -> (ReadingAnchor, Locator)? {
        onRead?()
        guard let here = currentLocation else { return nil }
        let anchor = ReadingAnchor(href: here.href.string, progression: here.locations.progression ?? 0, text: ReaderJS.normalize(words))
        return (anchor, here.copy(text: { $0 = Locator.Text(highlight: self.words) }))
    }

    func keepWordsOnPage(_ anchor: ReadingAnchor, placing: Bool, stillWanted: @escaping @MainActor () -> Bool) async -> VisibleRange? {
        putBacks.append(placing)
        wordsPutBack.append(anchor.text)
        onPutBack?()
        guard let putBackLeaves else { return nil }
        words = putBackLeaves.words
        currentLocation = putBackLeaves.at
        return await visibleRange()
    }
}

/// Main's run 46820264138 at e70c37de, ipad-reviewer-controls, ReopenAfterControls :232 (job 143254641542). A catch-up
/// landed while the page was still in its old layout (50912 pt) and read his words there at 0.162162. The late columns
/// came 11 s after the tap and laid the page out again at the same offset (41280 pt), so the screen showed the next
/// page, @0.2. That report carried no move of his, and the rule for words read before the page (gatefold#143) took
/// 0.162162 as before 0.2, two progressions from two layouts, and read his anchor again from the page on screen. His
/// place became the next page's first words, and the reopen showed other words. His anchor is never read again from a
/// page laid out differently from the one his words were read on: they stay his and are put back on screen.
@MainActor @Suite(.serialized) struct LateColumnsUnderHisWordsTests {
    static let hisWords = "miss bingley however was incapable of disappointing mr darcy"
    static let nextWords = "certainly replied elizabeth there are such people but i hope"

    @Test func aPageLaidOutAgainUnderHisWordsKeepsThemAndPutsThemBack() async throws {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "relaid-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let href = try #require(AnyURL(string: publication.readingOrder[10].url().string))
        let start = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.05, totalProgression: 0.29))
        let his = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.162162, totalProgression: 0.30))
        let next = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.2, totalProgression: 0.302))
        let page = RelaidPage(at: start, words: "the words at the start of the chapter")
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        await model.load()
        await model.locationDidChange(start)
        // He moves to his page, and his words are read there in the old layout.
        page.words = Self.hisWords
        page.currentLocation = his
        model.noteInteraction()
        await model.locationDidChange(his)
        let anchor = try #require(model.keeper.anchor)
        try #require(anchor.text == ReaderJS.normalize(Self.hisWords), "his words were read on his page")
        // The late columns: the same offset in a narrower layout shows the next page, and Readium reports it.
        page.putBackLeaves = (Self.hisWords, his.copy(locations: { $0.progression = 0.166667 }))
        page.width = 41280
        page.words = Self.nextWords
        page.currentLocation = next
        await model.locationDidChange(next)
        for _ in 0..<200 where page.putBacks.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.keeper.anchor?.text == anchor.text, "his anchor was read again from the page laid out anew: \(model.keeper.anchor?.text ?? "none")")
        #expect(page.putBacks == [true], "his words were put back \(page.putBacks.count) times (placing: \(page.putBacks)), not once as a restore places them")
        model.close()
    }

    /// The late columns as the screen's guard sees them (gatefold#1097's follow-up): the scroll view's width changes, and
    /// until the page has answered that it is its length, `screenNow` reads nothing. Readium's report of the next page
    /// can come in that gap. The page was laid out again under his words all the same, at the same offset: his words
    /// stay his and are put back, as when the new width could be read.
    @Test func aPageLaidOutAgainWhoseNewWidthIsUnsizedStillKeepsHisWords() async throws {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "relaid-unsized-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let href = try #require(AnyURL(string: publication.readingOrder[10].url().string))
        let start = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.05, totalProgression: 0.29))
        let his = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.162162, totalProgression: 0.30))
        let next = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.2, totalProgression: 0.302))
        let page = RelaidPage(at: start, words: "the words at the start of the chapter")
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        await model.load()
        await model.locationDidChange(start)
        page.words = Self.hisWords
        page.currentLocation = his
        model.noteInteraction()
        await model.locationDidChange(his)
        let anchor = try #require(model.keeper.anchor)
        try #require(anchor.text == ReaderJS.normalize(Self.hisWords), "his words were read on his page")
        // The late columns, and Readium's report of the next page before the page has answered its new length.
        page.putBackLeaves = (Self.hisWords, his.copy(locations: { $0.progression = 0.166667 }))
        page.width = 41280
        page.sizePending = true
        page.words = Self.nextWords
        page.currentLocation = next
        await model.locationDidChange(next)
        for _ in 0..<200 where page.putBacks.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.keeper.anchor?.text == anchor.text, "his anchor was read again from the page laid out anew while its width was unsized: \(model.keeper.anchor?.text ?? "none")")
        #expect(page.putBacks == [true], "his words were put back \(page.putBacks.count) times (placing: \(page.putBacks)), not once as a restore places them")
        model.close()
    }

    enum Columns: CaseIterable { case onTime, lateUnderATap, lateUnderAThumb }

    /// A slow launch can leave the words held at the chapter's start while his page is on screen (gatefold#143). A restore
    /// and a late look that never read the page say nothing of whose words they are: the page's own report is where he is.
    @Test(arguments: Columns.allCases) func aPageNeverReadIsNotTakenBackToTheChaptersStart(_ columns: Columns) async throws {
        let (model, page, his) = try await Self.openAtTheStart("unread")
        page.lookEnd = .unanswered
        if columns == .lateUnderATap { page.onPutBack = { model.noteInteraction() } }
        page.hisHandHoldsThePage = columns == .lateUnderAThumb
        _ = await model.finishRestore(visible: Self.unread(page)) { columns != .onTime }
        page.lookEnd = .judged
        page.onPutBack = nil
        try await Task.sleep(for: .milliseconds(1300))
        let before = page.wordsPutBack.count
        page.words = Self.hisWords
        page.currentLocation = his
        await model.locationDidChange(his)
        page.hisHandHoldsThePage = false
        try await Task.sleep(for: .milliseconds(300))
        let after = page.wordsPutBack.dropFirst(before)
        #expect(!after.contains(ReaderJS.normalize(Self.startWords)), "the chapter's start was put back over his page")
        #expect(model.keeper.anchor?.text == ReaderJS.normalize(Self.hisWords), "his words are \(model.keeper.anchor?.text ?? "none"), not his page's")
        model.close()
    }

    /// A thumb resting on the page through a restore that never read it: once he lifts it, his words are looked for. Words
    /// read part way through a swipe before the unfold are too: the side he left them on was the old layout's (#1690).
    @Test(arguments: [false, true]) func aThumbLiftedFromAPageNeverReadHasHisWordsLookedFor(readPartWay: Bool) async throws {
        let (model, page, _) = try await Self.openAtTheStart("thumb", betweenPages: readPartWay)
        page.isBetweenPages = false
        page.hisHandHoldsThePage = true
        let before = page.wordsPutBack.count
        _ = await model.finishRestore(visible: Self.unread(page)) { true }
        try await Task.sleep(for: .milliseconds(300))
        #expect(page.wordsPutBack.count == before, "the page was moved under his thumb")
        page.hisHandHoldsThePage = false
        for _ in 0..<200 where page.wordsPutBack.count == before { try await Task.sleep(for: .milliseconds(10)) }
        #expect(page.wordsPutBack.dropFirst(before).first == ReaderJS.normalize(Self.startWords), "his words were not looked for once he let go")
        model.close()
    }

    /// Words read part way through a swipe that sprang back stay on the side of the spread he left them on when that page is
    /// reported late. A layout that lands late, with no reflow, places them as a restore does (#1690).
    @Test(arguments: zip([false, true, true], [false, false, true]))
    func wordsReadPartWayThroughASwipeStayUntilANewLayout(laidOutAgain: Bool, dragsAsThePageAnswers: Bool) async throws {
        let (model, page, his) = try await Self.openAtTheStart("part-way")
        let shown = VisibleRange(href: his.href.string, start: 0.05, end: 0.08, text: Self.startWords)
        page.lookReads = shown
        _ = await model.finishRestore(visible: shown) { true }
        // Past the time in which a report is the reflow's own.
        try await Task.sleep(for: .milliseconds(1300))
        if dragsAsThePageAnswers { page.onRead = { page.isBetweenPages = true } } else { page.isBetweenPages = true }
        let read = await model.captureAnchor()
        try #require(read != nil, "setup: his words were read")
        page.onRead = nil
        page.isBetweenPages = false
        try #require(model.landingChecks < 3, "setup: a report still has his words looked for")
        let before = page.putBacks.count
        if laidOutAgain { page.width = 41280 }
        await model.locationDidChange(try #require(page.currentLocation))
        for _ in 0..<(laidOutAgain ? 500 : 50) where page.putBacks.count == before { try await Task.sleep(for: .milliseconds(10)) }
        #expect(Array(page.putBacks.dropFirst(before)) == (laidOutAgain ? [true] : []))
        #expect(model.keeper.anchor?.text == ReaderJS.normalize(Self.startWords), "his place is still his words")
        model.close()
    }

    /// Vertical text's words can be on the screen and not be read there. After a late look that read none, a report of the
    /// page as it is, or a touch that ended the look, has them placed anew only in a page whose words can be read (#1690).
    @Test(arguments: [false, true], [false, true])
    func aPageWhoseWordsCantBeReadIsLeftAsItIs(canRead: Bool, touchedDuringTheLook: Bool) async throws {
        let (model, page, his) = try await Self.openAtTheStart("cant-read")
        page.canReadItsWords = canRead
        page.lookReads = VisibleRange(href: his.href.string, start: 0.05, end: 0.08, text: nil)
        if touchedDuringTheLook { page.onPutBack = { page.hisHandHoldsThePage = true; model.noteInteraction() } }
        // The restore read no words either, and not on his page: what it read says nothing for the late look.
        let restored = VisibleRange(href: his.href.string, start: 0.5, end: 0.53, text: nil)
        _ = await model.finishRestore(visible: restored) { true }
        page.onPutBack = nil
        /// Put-backs that place his words as a restore does; a book just opened has its landing checked by another kind.
        func placed() -> Int { page.putBacks.filter { $0 }.count }
        let before = placed()
        try #require(before > 0, "setup: the late look ran")
        if touchedDuringTheLook {
            page.hisHandHoldsThePage = false
        } else {
            // Past the time in which a report is the reflow's own.
            try await Task.sleep(for: .milliseconds(1300))
            await model.locationDidChange(try #require(page.currentLocation))
        }
        for _ in 0..<(canRead ? 500 : 100) where placed() == before { try await Task.sleep(for: .milliseconds(10)) }
        #expect((placed() > before) == canRead, "his words were placed anew \(placed() - before) times after the look")
        #expect(model.keeper.anchor?.text == ReaderJS.normalize(Self.startWords), "his place is still his words")
        model.close()
    }

    /// His thumb rests on a page of vertical text as its columns land late: nothing moves it until he lifts, and then his
    /// words are placed, as they are with no thumb there (#1690).
    @Test func aThumbLiftedFromVerticalTextHasHisWordsPlaced() async throws {
        let (model, page, his) = try await Self.openAtTheStart("vertical-thumb")
        page.canReadItsWords = false
        page.hisHandHoldsThePage = true
        let before = page.putBacks.count
        let restored = VisibleRange(href: his.href.string, start: 0.05, end: 0.08, text: Self.startWords)
        _ = await model.finishRestore(visible: restored) { true }
        try await Task.sleep(for: .milliseconds(300))
        #expect(page.putBacks.count == before, "the page was moved under his thumb")
        page.hisHandHoldsThePage = false
        for _ in 0..<500 where page.putBacks.count == before { try await Task.sleep(for: .milliseconds(10)) }
        #expect(page.putBacks.dropFirst(before).first == true, "his words were not placed once he let go")
        model.close()
    }

    enum UnderTheLoad: CaseIterable { case nothing, aTap, aPageOfHis, aSwipeNotYetNamed, aSwipeFromTheSignToTheNextChapter, aSwipeFromTheSignAtOnce }

    /// A restore can end while the chapter is still loading, when no screen can be read. Once it has loaded his words are
    /// looked for again, after a tap too, and the check says what was found. A page he went to meanwhile is left alone, also
    /// one he swiped to that no report has named yet, its touch spent by a report of the layout's (#1806).
    @Test(arguments: UnderTheLoad.allCases, [false, true])
    func aRestoreThatEndsUnderALoadLooksForHisWordsOnceLoaded(_ meanwhile: UnderTheLoad, lateColumns: Bool) async throws {
        let app = await Self.library("under-a-load")
        let (model, page, his) = try await Self.openAtTheStart("under-a-load", in: app)
        let shown = VisibleRange(href: his.href.string, start: 0.05, end: 0.08, text: Self.startWords)
        var unknown = shown
        unknown.screenUnknown = true
        page.isLoadingChapter = true
        page.lookEnd = .chapterLoading
        page.lookReads = unknown
        _ = await model.finishRestore(visible: unknown) { lateColumns }
        try #require(model.anchorCheck.hasPrefix("anchor-unread"), "setup: the check says \(model.anchorCheck)")
        let before = page.putBacks.count
        let swipesFromTheSign = meanwhile == .aSwipeFromTheSignToTheNextChapter || meanwhile == .aSwipeFromTheSignAtOnce
        // Past the time in which a report is the reflow's own.
        if meanwhile != .aSwipeFromTheSignAtOnce { try await Task.sleep(for: .milliseconds(1300)) }
        #expect(page.putBacks.count == before, "his words were looked for while the chapter loaded")
        if meanwhile == .aTap { model.noteInteraction() }
        if meanwhile == .aPageOfHis {
            model.userTurnedPage()
            page.words = Self.hisWords
            page.currentLocation = his
            await model.locationDidChange(his)
        }
        if meanwhile == .aSwipeNotYetNamed {
            page.dragMark = 1
            page.hisDragMovedIt = true
        }
        if swipesFromTheSign {
            model.setPreferences { $0.pageTurn = .slide }
            page.showsLoadingSign = true
            model.noteInteraction()
            model.noteDrag()
            page.showsLoadingSign = false
            let next = Locator(href: try #require(AnyURL(string: model.publication.readingOrder[11].url().string)), mediaType: .xhtml, locations: .init(progression: 0))
            page.words = Self.nextWords
            page.currentLocation = next
            await model.locationDidChange(next)
        }
        page.isLoadingChapter = false
        page.lookEnd = .judged
        page.lookReads = shown
        if swipesFromTheSign {
            try await Task.sleep(for: .milliseconds(500))
            let saved = app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
            #expect(saved?.href == page.currentLocation?.href, "the place saved is in \(saved?.href.string ?? "no chapter")")
            #expect(page.putBacks.count == before, "the chapter he swiped to was left")
            #expect(model.keeper.anchor?.text == ReaderJS.normalize(Self.nextWords), "his place is \(model.keeper.anchor?.text ?? "none")")
        } else if meanwhile == .aPageOfHis || meanwhile == .aSwipeNotYetNamed {
            try await Task.sleep(for: .milliseconds(500))
            #expect(page.putBacks.count == before, "the page he went to was moved")
            if meanwhile == .aPageOfHis { #expect(model.keeper.anchor?.text == ReaderJS.normalize(Self.hisWords), "his place is \(model.keeper.anchor?.text ?? "none")") }
        } else {
            for _ in 0..<500 where !model.anchorCheck.hasPrefix("anchor-visible") { try await Task.sleep(for: .milliseconds(10)) }
            #expect(model.anchorCheck.hasPrefix("anchor-visible"), "the check still says \(model.anchorCheck)")
            #expect(page.putBacks.dropFirst(before).first == true, "his words were not placed as a restore places them")
        }
        model.close()
    }

    static let startWords = "the words at the start of the chapter"

    /// The restore's read of a page that never answered.
    private static func unread(_ page: RelaidPage) -> VisibleRange {
        var unread = VisibleRange(href: page.currentLocation?.href.string ?? "", start: 0, end: 0, text: nil)
        unread.screenUnknown = true
        return unread
    }

    private static func library(_ name: String) async -> AppModel {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "\(name)-\(UUID().uuidString)"))
        await app.library.refresh()
        return app
    }

    /// A reader with the chapter's first words held as a reflow begins, its page, and a page further on.
    private static func openAtTheStart(_ name: String, in given: AppModel? = nil, betweenPages: Bool = false) async throws -> (ReaderModel, RelaidPage, Locator) {
        let app = if let given { given } else { await library(name) }
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let href = try #require(AnyURL(string: publication.readingOrder[10].url().string))
        let start = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.05, totalProgression: 0.29))
        let his = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.162162, totalProgression: 0.30))
        let page = RelaidPage(at: start, words: startWords)
        page.isBetweenPages = betweenPages
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        await model.load()
        model.noteInteraction()
        await model.locationDidChange(start)
        try #require(model.keeper.anchor?.text == ReaderJS.normalize(startWords), "the start's words were read")
        model.keeper.reflowWillBegin(.rotation)
        model.reflowDidBegin()
        return (model, page, his)
    }

    /// The scroll view as it is (`screenAsItIs`) can still have the width of the document a reused or handed-on web view
    /// held before (gatefold#1097). That width never reads as his words' page laid out again: the check compares only a
    /// screen on the document his words were read on (`laidOutSinceWordsRead`'s path check). Here Readium reports the
    /// next chapter's page at the same offset, with no move of his, and the scroll view still a one-page document's
    /// width: that is not his page laid out again, so his words are not put back over it. (A report with no move of his
    /// in another chapter keeps his words as his place, as before: `lies(_:before:)` compares places in one file only.)
    @Test func aWidthLeftFromAnotherDocumentIsNotHisPageLaidOutAgain() async throws {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "relaid-other-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let href = try #require(AnyURL(string: publication.readingOrder[10].url().string))
        let nextHref = try #require(AnyURL(string: publication.readingOrder[11].url().string))
        let start = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.05, totalProgression: 0.29))
        let his = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.162162, totalProgression: 0.30))
        let nextChapter = Locator(href: nextHref, mediaType: .xhtml, locations: .init(progression: 0.2, totalProgression: 0.33))
        let page = RelaidPage(at: start, words: "the words at the start of the chapter")
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        await model.load()
        await model.locationDidChange(start)
        page.words = Self.hisWords
        page.currentLocation = his
        model.noteInteraction()
        await model.locationDidChange(his)
        try #require(model.keeper.anchor?.text == ReaderJS.normalize(Self.hisWords), "his words were read on his page")
        // The next chapter in a web view whose scroll view still has a one-page document's width, at the same offset.
        page.putBackLeaves = (Self.hisWords, his)
        page.width = 466
        page.sizePending = true
        page.words = Self.nextWords
        page.currentLocation = nextChapter
        await model.locationDidChange(nextChapter)
        // As long as a put-back takes when the page was laid out again (`aPageLaidOutAgainUnderHisWordsKeepsThemAndPutsThemBack`).
        for _ in 0..<200 where page.putBacks.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(page.putBacks.isEmpty, "a width from another document read as his page laid out again: his words were put back \(page.putBacks.count) times")
        model.close()
    }

    /// The other way a page is laid out again: #911's head on ipad-rotate-midturn (run 46840992142, job 143329392014,
    /// `testATurnBackIntoAChapterWhoseParagraphsComeLateLandsOnItsLastSpread` at :462). A turn back into a chapter whose
    /// paragraphs came late read his words on the page the chapter's half-laid end left on screen (19264 of 36464 pt);
    /// the chapter grew, and Readium's end hold took the page on to the chapter's real end (35776 of 37152 pt). The
    /// late-layout rule put the half-laid end's words back and left him mid-chapter. A page Readium moved is not the
    /// layout moving the page under his words: there the words are read again from the page (gatefold#143).
    @Test func aPageReadiumMovesToAGrownChaptersEndTakesItsWords() async throws {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "relaid-end-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let href = try #require(AnyURL(string: publication.readingOrder[10].url().string))
        let start = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.05, totalProgression: 0.29))
        let halfEnd = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.933333, totalProgression: 0.30))
        let end = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.962963, totalProgression: 0.302))
        let page = RelaidPage(at: start, words: "the words at the start of the chapter")
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        await model.load()
        await model.locationDidChange(start)
        // His turn lands on the end the chapter has so far.
        page.width = 36464
        page.offset = 19264
        page.words = Self.hisWords
        page.currentLocation = halfEnd
        model.noteInteraction()
        await model.locationDidChange(halfEnd)
        try #require(model.keeper.anchor?.text == ReaderJS.normalize(Self.hisWords), "his words were read on the half-laid end")
        // The chapter grows, and Readium takes the page on to its real end.
        page.width = 37152
        page.offset = 35776
        page.words = Self.nextWords
        page.currentLocation = end
        page.putBackLeaves = (Self.hisWords, halfEnd)
        await model.locationDidChange(end)
        try await Task.sleep(for: .milliseconds(300))
        #expect(page.putBacks.isEmpty, "the page Readium moved to the chapter's end was put back \(page.putBacks.count) times to words from its half-laid end")
        #expect(model.keeper.anchor?.text == ReaderJS.normalize(Self.nextWords), "his words stayed those read on the half-laid end: \(model.keeper.anchor?.text ?? "none")")
        model.close()
    }

    /// The rule's limit, kept in view: nothing tells the reader that Readium moved the page (its end hold's moves and
    /// its navigation reports reach the host as plain location reports), so a page Readium moved is told from the
    /// layout by its scroll offset alone. A move of Readium's that happens to leave the offset where it was, the width
    /// having changed, reads as the layout's: his words are kept and put back, as after late columns.
    @Test func aMoveOfReadiumsThatLeavesTheOffsetWhereItWasReadsAsTheLayouts() async throws {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "relaid-same-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let href = try #require(AnyURL(string: publication.readingOrder[10].url().string))
        let start = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.05, totalProgression: 0.29))
        let his = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.5, totalProgression: 0.30))
        let moved = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.6, totalProgression: 0.302))
        let page = RelaidPage(at: start, words: "the words at the start of the chapter")
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        await model.load()
        await model.locationDidChange(start)
        page.width = 20640
        page.offset = 10320
        page.words = Self.hisWords
        page.currentLocation = his
        model.noteInteraction()
        await model.locationDidChange(his)
        try #require(model.keeper.anchor?.text == ReaderJS.normalize(Self.hisWords), "his words were read on his page")
        // The chapter grows to 17200 pt and Readium moves the page on: by chance its new place is 10320 pt in again.
        page.width = 17200
        page.offset = 10320
        page.words = Self.nextWords
        page.currentLocation = moved
        page.putBackLeaves = (Self.hisWords, his)
        await model.locationDidChange(moved)
        for _ in 0..<200 where page.putBacks.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.keeper.anchor?.text == ReaderJS.normalize(Self.hisWords), "read as the layout's, his words stay his anchor")
        #expect(page.putBacks == [true], "read as the layout's, his words are put back once (\(page.putBacks))")
        model.close()
    }

    /// Back after a late layout (#911's third comparison across layouts, `lagsBehindThePage`): a jump he makes while
    /// the late columns still show the next page, before his words are put back, remembers his words, not the page the
    /// new layout happened to leave on screen. His words are his place; that page was never his.
    @Test func aJumpAfterALateLayoutRemembersHisWordsForBack() async throws {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "relaid-back-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let href = try #require(AnyURL(string: publication.readingOrder[10].url().string))
        let start = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.05, totalProgression: 0.29))
        let his = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.162162, totalProgression: 0.30))
        let next = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.2, totalProgression: 0.302))
        let page = RelaidPage(at: start, words: "the words at the start of the chapter")
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        await model.load()
        await model.locationDidChange(start)
        page.words = Self.hisWords
        page.currentLocation = his
        model.noteInteraction()
        await model.locationDidChange(his)
        try #require(model.keeper.anchor?.text == ReaderJS.normalize(Self.hisWords), "his words were read on his page")
        // The late columns show the next page, and the put-back hasn't moved the page yet when he jumps. In the new
        // layout his words are on the spread before, at 0.166667.
        page.width = 41280
        page.hisWordsAt = 0.166667
        page.words = Self.nextWords
        page.currentLocation = next
        await model.locationDidChange(next)
        _ = await model.go(toProgression: 0.7, rememberBack: true)
        let back = try #require(model.backLocator, "the jump left no way back")
        #expect(back.href == his.href && abs((back.locations.progression ?? -1) - 0.166667) < 0.001,
                "Back goes to \(back.locations.progression ?? -1), not his words where the new layout has them (0.166667)")
        model.close()
    }
}
