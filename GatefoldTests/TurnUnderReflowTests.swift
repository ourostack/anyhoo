import Foundation
import GatefoldCore
import ReadiumShared
import Testing
@testable import Gatefold

/// gatefold#534: a tap's turn, and the iPad turned on its side before the turn lands. The reflow begins with
/// Readium already on the page beneath and the turn not yet counted. The page he turned to is his: the restore
/// puts it back, and its words are the place kept, whenever the turn lands. Build 46 put back the page before
/// the turn, or gave way and kept whatever page the unfinished layout showed. Judged in reports, never seconds.
@MainActor @Suite(.serialized) struct TurnUnderReflowTests {
    private func open() async throws -> (ReaderModel, TwoStepJumpPage, Publication, AppModel) {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "turn-reflow-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let opening = try #require(await ReaderSyncTests.locate(publication, 0.2))
        let page = TwoStepJumpPage(at: opening, readsToLand: 1)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        page.model = model
        await model.load()
        await model.locationDidChange(opening)
        return (model, page, publication, app)
    }

    private func savedPlace(_ app: AppModel) -> Locator? {
        app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
    }

    /// The tap's turn moves Readium onto the page beneath, and its words are read there.
    private func tapTurn(to place: Double, _ model: ReaderModel, _ page: TwoStepJumpPage, _ publication: Publication,
                         read: Bool = true) async throws -> Locator {
        let next = try #require(await ReaderSyncTests.locate(publication, place))
        page.currentLocation = next
        model.turnMovedBeneath()
        if read { await model.beneathRead?.value }
        return next
    }

    private func beginReflow(_ model: ReaderModel) {
        model.keeper.reflowWillBegin(.rotation, move: model.reflowMove())
        model.reflowDidBegin()
    }

    /// The restore puts his words back on a page that starts a little before them, as a spread can, and ends.
    private func restore(_ model: ReaderModel, _ page: TwoStepJumpPage, _ publication: Publication, onto place: Double) async throws {
        let restored = try #require(await ReaderSyncTests.locate(publication, place))
        page.currentLocation = restored
        let words = try #require(model.keeper.anchor?.text)
        model.keeper.restoreDidComplete()
        model.reflowDidFinish(visible: VisibleRange(href: restored.href.string, start: place, end: place + 0.01,
                                                    text: "a line before them. " + words))
    }

    private func waitForSave(_ app: AppModel, at next: Locator) async throws {
        for _ in 0..<200 where savedPlace(app)?.locations.progression != next.locations.progression {
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    /// A tap at the page's edge while a reflow already hides the page (one the reader's own view catches, since the
    /// hidden page takes no touch) turns, as a key does then. Begun under the reflow, that turn is his move: the restore
    /// gives way to it and never puts the page back from under it.
    @Test func aTapsTurnBegunUnderAReflowIsAMoveTheRestoreGivesWayTo() async throws {
        let (model, page, publication, _) = try await open()
        beginReflow(model)
        #expect(model.keeper.restoreMayMove(move: model.hisMoves), "the restore gave way before any move of his")
        _ = try await tapTurn(to: 0.21, model, page, publication)
        model.userTurnedPage()
        #expect(!model.keeper.restoreMayMove(move: model.hisMoves), "the restore would put the page back from under his turn")
        model.close()
    }

    @Test func aTurnThatLandsBeforeTheRestoreLooksIsPutBackAndKept() async throws {
        let (model, page, publication, app) = try await open()
        let next = try await tapTurn(to: 0.205, model, page, publication)
        beginReflow(model)
        #expect(model.keeper.restoreMayMove(move: model.hisMoves), "the restore gave way before the turn landed")
        model.userTurnedPage()
        #expect(model.keeper.restoreMayMove(move: model.hisMoves), "the restore gave way to the turn it puts back")
        model.takeTurnUnderReflow()
        #expect(model.keeper.anchor?.progression == next.locations.progression, "the restore puts back the page before the turn")
        try await restore(model, page, publication, onto: 0.204)
        try await waitForSave(app, at: next)
        #expect(savedPlace(app)?.locations.progression == next.locations.progression, "the place kept isn't the page he turned to")
        #expect(savedPlace(app)?.text.highlight != nil, "the place kept has no words")
        model.close()
    }

    @Test func aTurnThatLandsAfterTheRestoreLooksIsPutBackAndKept() async throws {
        let (model, page, publication, app) = try await open()
        let next = try await tapTurn(to: 0.205, model, page, publication)
        beginReflow(model)
        model.takeTurnUnderReflow()
        #expect(model.keeper.restoreMayMove(move: model.hisMoves), "the restore gave way before the turn landed")
        model.userTurnedPage()
        #expect(model.keeper.restoreMayMove(move: model.hisMoves), "the restore gave way to the turn it puts back")
        try await restore(model, page, publication, onto: 0.204)
        try await waitForSave(app, at: next)
        #expect(savedPlace(app)?.locations.progression == next.locations.progression, "the place kept isn't the page he turned to")
        model.close()
    }

    @Test func aTurnThatLandsOnceTheReflowHasEndedKeepsItsOwnWords() async throws {
        let (model, page, publication, app) = try await open()
        let next = try await tapTurn(to: 0.205, model, page, publication)
        beginReflow(model)
        model.takeTurnUnderReflow()
        try await restore(model, page, publication, onto: 0.204)
        model.userTurnedPage()
        await model.turnLook?.value
        try await waitForSave(app, at: next)
        #expect(savedPlace(app)?.locations.progression == next.locations.progression, "the restored page's first words were kept, not his turn's")
        #expect(model.keeper.anchor?.progression == next.locations.progression)
        model.close()
    }

    /// An iPad's rotation begins two reflows in a row; the turn lands between them.
    @Test func aTurnThatLandsBetweenTwoReflowsIsPutBackByTheSecond() async throws {
        let (model, page, publication, app) = try await open()
        let next = try await tapTurn(to: 0.205, model, page, publication)
        beginReflow(model)
        model.userTurnedPage()
        beginReflow(model)
        model.takeTurnUnderReflow()
        #expect(model.keeper.anchor?.progression == next.locations.progression, "the second reflow puts back the page before the turn")
        #expect(model.keeper.restoreMayMove(move: model.hisMoves))
        try await restore(model, page, publication, onto: 0.204)
        try await waitForSave(app, at: next)
        #expect(savedPlace(app)?.locations.progression == next.locations.progression, "the place kept isn't the page he turned to")
        model.close()
    }

    /// Two reflows, the turn landing between them, with no words read: the second gives way to its landing, never
    /// putting back the page before the turn.
    @Test func aTurnWithNoWordsThatLandsBetweenTwoReflowsIsGivenWayTo() async throws {
        let (model, page, publication, _) = try await open()
        let before = model.keeper.anchor
        _ = try await tapTurn(to: 0.205, model, page, publication, read: false)
        beginReflow(model)
        await model.beneathRead?.value
        model.userTurnedPage()
        beginReflow(model)
        model.takeTurnUnderReflow()
        #expect(model.keeper.anchor == before)
        #expect(!model.keeper.restoreMayMove(move: model.hisMoves), "the second reflow would put the page before the turn back")
        model.close()
    }

    /// A jump of his after the restore put the turn's page back, before the turn landed: the jump is his place.
    @Test func aJumpBeforeTheTurnLandsIsNeverWrittenOverByItsWords() async throws {
        let (model, page, publication, app) = try await open()
        let next = try await tapTurn(to: 0.205, model, page, publication)
        beginReflow(model)
        model.takeTurnUnderReflow()
        try await restore(model, page, publication, onto: 0.204)
        let movesBefore = model.hisMoves
        _ = await model.go(toProgression: 0.5, rememberBack: false)
        try #require(model.hisMoves > movesBefore, "the jump counted as his move")
        model.userTurnedPage()
        await model.turnLook?.value
        #expect(savedPlace(app)?.locations.progression != next.locations.progression, "the turn's words were written over his jump")
        model.close()
    }

    /// A read the reflow began during may mix the two layouts: no words, so the restore gives way to the landing.
    @Test func aReadTheReflowOvertookIsNoWordsAndTheRestoreGivesWay() async throws {
        let (model, page, publication, _) = try await open()
        let before = model.keeper.anchor
        _ = try await tapTurn(to: 0.205, model, page, publication, read: false)
        beginReflow(model)
        await model.beneathRead?.value
        #expect(model.beneathWords == nil, "words read across the reflow's start were kept")
        model.takeTurnUnderReflow()
        #expect(model.keeper.anchor == before)
        model.userTurnedPage()
        #expect(!model.keeper.restoreMayMove(move: model.hisMoves), "the restore would put the page before the turn back under it")
        model.close()
    }

    /// The start of the chapter after the one on screen: where a tap forward from its last screen lands.
    private func nextChapterStart(_ model: ReaderModel, _ page: TwoStepJumpPage) throws -> Locator {
        let here = try #require(page.currentLocation)
        let order = model.readingOrderHrefs
        let i = try #require(order.firstIndex(of: here.href.string))
        let next = try #require(AnyURL(string: order[i + 1]))
        return Locator(href: next, mediaType: here.mediaType, locations: .init(progression: 0))
    }

    /// A tap into the next chapter, its page still loading, so no words are read before the reflow overtakes the read
    /// (build 47's review at 0.73): the restore puts back the chapter's start, and the turn's landing is the turn it
    /// puts back, never a move it gives way to. Build 47 gave way, and Readium's report of the chapter he left was kept.
    @Test func aTurnIntoTheNextChapterWithNoWordsReadPutsBackItsStart() async throws {
        let (model, page, _, _) = try await open()
        let start = try nextChapterStart(model, page)
        page.currentLocation = start
        model.turnMovedBeneath(reaching: start)
        beginReflow(model)
        await model.beneathRead?.value
        model.takeTurnUnderReflow()
        #expect(model.keeper.anchor?.href == start.href.string, "the restore puts back another chapter")
        #expect(model.keeper.anchor?.progression == 0, "the restore puts back a page past the chapter's start")
        model.userTurnedPage()
        #expect(model.keeper.restoreMayMove(move: model.hisMoves), "the restore gave way to the turn it puts back")
        model.close()
    }

    /// The same tap with the iPad turned before the turn has moved (build 47's review at 0.47): the reflow began with no
    /// turn under way, and the turn moves under it. Its chapter's start is still the page put back. Build 47's restore
    /// put back the page he tapped from, then gave way to the turn landing on it.
    @Test func aTurnIntoTheNextChapterMovedUnderAReflowPutsBackItsStart() async throws {
        let (model, page, _, _) = try await open()
        let start = try nextChapterStart(model, page)
        beginReflow(model)
        page.currentLocation = start
        model.turnMovedBeneath(reaching: start)
        model.takeTurnUnderReflow()
        #expect(model.keeper.anchor?.href == start.href.string, "the restore puts back the chapter he turned from")
        #expect(model.keeper.anchor?.progression == 0)
        model.userTurnedPage()
        #expect(model.keeper.restoreMayMove(move: model.hisMoves), "the restore gave way to the turn it puts back")
        model.close()
    }

    /// The same tap read while the chapter he left is still on screen, the next one loading: those words are not the
    /// page he turned to, and its chapter's start stays the page the restore puts back.
    @Test func aTurnIntoTheNextChapterNeverTakesTheWordsOfTheChapterHeLeft() async throws {
        let (model, page, _, _) = try await open()
        let start = try nextChapterStart(model, page)
        model.turnMovedBeneath(reaching: start)
        await model.beneathRead?.value
        beginReflow(model)
        model.takeTurnUnderReflow()
        #expect(model.keeper.anchor?.href == start.href.string, "the restore puts back the page he turned from")
        #expect(model.keeper.anchor?.progression == 0)
        model.close()
    }

    /// A tap's turn within the chapter, the iPad turned before the page beneath answered (main's run for #565, on a
    /// hosted runner: the reflow began 170 ms after the turn moved): its words, read before it moved in the layout he
    /// turned in, are the page put back. Main gave way to the landing, back on the page he turned from.
    @Test func aTurnWhosePageAnsweredLateIsPutBackByItsWordsReadBeforeItMoved() async throws {
        let (model, page, publication, _) = try await open()
        let next = try #require(await ReaderSyncTests.locate(publication, 0.205))
        let words = next.copy(text: { $0 = .init(highlight: "the first words of the page he turned to") })
        page.currentLocation = next
        model.turnMovedBeneath(reaching: words)
        beginReflow(model)
        await model.beneathRead?.value
        model.takeTurnUnderReflow()
        #expect(model.keeper.anchor?.text == "the first words of the page he turned to", "the restore gave way, or put back other words")
        model.userTurnedPage()
        #expect(model.keeper.restoreMayMove(move: model.hisMoves), "the restore gave way to the turn it puts back")
        model.close()
    }

    /// A turn that landed just before the iPad turned, its landing's own read not yet back (a busy main thread): the
    /// reflow's restore puts back the page he turned to, by the words read as the turn moved, never the page he
    /// turned from. Build 47's driver lost such a turn at 0.73.
    @Test func aTurnThatLandedJustBeforeTheReflowIsThePagePutBack() async throws {
        let (model, page, publication, _) = try await open()
        let next = try await tapTurn(to: 0.205, model, page, publication)
        model.userTurnedPage()
        beginReflow(model)
        model.takeTurnUnderReflow()
        #expect(model.keeper.anchor?.progression == next.locations.progression, "the restore puts back the page he turned from")
        #expect(model.keeper.anchor?.text != nil)
        model.close()
    }

    /// He turns a page by hand, whose landing brings its touch with it, and its drag when `dragged`. The layout changes as
    /// that page's words are read.
    private func turnByHand(to next: Locator, _ model: ReaderModel, _ page: TwoStepJumpPage, dragged: Bool = true) {
        page.currentLocation = next
        page.asWordsAreRead = { [weak model, weak page] here in
            guard let model, here.locations.progression == next.locations.progression else { return }
            page?.asWordsAreRead = nil
            beginReflow(model)
        }
        model.noteInteraction()
        if dragged { model.noteDrag() }
        model.userTurnedPage()
    }

    private func reflowBegins(_ page: TwoStepJumpPage) async throws {
        for _ in 0..<200 where page.asWordsAreRead != nil { try await Task.sleep(for: .milliseconds(25)) }
        let began = page.asWordsAreRead == nil
        try #require(began, "no reflow began as the turned page's words were read")
    }

    /// The iPad turned as the words of a page he turned to by hand are first read: the restore puts back that page, never
    /// the one he turned from (anyhoo#1794). On its side it is the right one of two, and upright again it is still his.
    @Test func aTurnWhoseFirstReadAReflowOvertakesIsThePagePutBack() async throws {
        let (model, page, publication, app) = try await open()
        model.setPreferences { $0.pageTurn = .curl }
        let nextFound = await ReaderSyncTests.locate(publication, 0.205)
        let next = try #require(nextFound)
        let at = try #require(next.locations.progression)
        turnByHand(to: next, model, page)
        try await reflowBegins(page)
        model.takeTurnUnderReflow()
        #expect(model.keeper.restoreMayMove(move: model.hisMoves), "the restore gave way to a turn made before the reflow")
        #expect(model.keeper.anchor?.progression == at, "the restore puts back the page he turned from")
        page.showsTwoPages = true
        page.currentLocation = next.copy(locations: { $0.progression = at - 0.01 })
        model.keeper.restoreDidComplete()
        model.reflowDidFinish(visible: await page.visibleRange())
        for _ in 0..<200 where model.keeper.anchor?.text == nil { try await Task.sleep(for: .milliseconds(25)) }
        #expect(model.keeper.anchor?.text != nil, "the words of the page put back were never taken")
        await model.turnLook?.value
        try await waitForSave(app, at: next)
        #expect(savedPlace(app)?.locations.progression == at, "the place kept isn't the page he turned to")
        page.showsTwoPages = false
        beginReflow(model)
        model.takeTurnUnderReflow()
        #expect(model.keeper.anchor?.progression == at, "upright again, the restore puts back the page before his")
        model.close()
    }

    /// That page is on the right of two, and he swipes on. Upright again before the swipe is saved, its page is his.
    @Test func aSwipeOnFromAPagePutBackOnASpreadIsHisPlace() async throws {
        let (model, page, publication, app) = try await open()
        model.setPreferences { $0.pageTurn = .slide }
        model.reflowReportWindow = 0
        if !model.pageReady { model.forceReady() }
        let nextFound = await ReaderSyncTests.locate(publication, 0.205)
        let next = try #require(nextFound)
        let at = try #require(next.locations.progression)
        let swipedFound = await ReaderSyncTests.locate(publication, 0.23)
        let swiped = try #require(swipedFound)
        turnByHand(to: next, model, page, dragged: false)
        try await reflowBegins(page)
        model.takeTurnUnderReflow()
        page.showsTwoPages = true
        page.currentLocation = next.copy(locations: { $0.progression = at - 0.01 })
        model.keeper.restoreDidComplete()
        model.reflowDidFinish(visible: await page.visibleRange())
        for _ in 0..<200 where model.keeper.anchor?.text == nil { try await Task.sleep(for: .milliseconds(25)) }
        await model.turnLook?.value
        try await waitForSave(app, at: next)
        page.isUnderHisHand = true
        model.noteInteraction()
        model.noteDrag()
        page.currentLocation = swiped
        await model.locationDidChange(swiped)
        try #require(model.namedMidDrag != nil, "setup: his swipe's page was not held until he let go")
        page.isUnderHisHand = false
        page.showsTwoPages = false
        beginReflow(model)
        model.takeTurnUnderReflow()
        #expect(model.keeper.anchor?.href == swiped.href.string)
        #expect(model.keeper.anchor?.progression == swiped.locations.progression, "the restore puts back the page he swiped on from")
        model.close()
    }

    /// The iPad turned twice, and he turned a page by hand between the two: the second change comes as that page's words are read.
    @Test func aTurnJustAfterAReflowIsThePageTheNextOnePutsBack() async throws {
        let (model, page, publication, _) = try await open()
        model.setPreferences { $0.pageTurn = .curl }
        model.reflowReportWindow = 60
        beginReflow(model)
        model.keeper.restoreDidComplete()
        model.reflowDidFinish(visible: await page.visibleRange())
        // The change's own reads of the page end before he turns it.
        try await Task.sleep(for: .milliseconds(200))
        let nextFound = await ReaderSyncTests.locate(publication, 0.205)
        let next = try #require(nextFound)
        turnByHand(to: next, model, page)
        try await reflowBegins(page)
        model.takeTurnUnderReflow()
        #expect(model.keeper.anchor?.progression == next.locations.progression, "the restore puts back the page he turned from")
        model.close()
    }

    /// A page turned by hand under one change, and a second begins before its words are read, as an iPad's turn can.
    @Test func aTurnOwedByAReflowIsThePageTheNextOnePutsBack() async throws {
        let (model, page, publication, app) = try await open()
        model.setPreferences { $0.pageTurn = .curl }
        let nextFound = await ReaderSyncTests.locate(publication, 0.205)
        let next = try #require(nextFound)
        beginReflow(model)
        page.currentLocation = next
        model.noteInteraction()
        model.noteDrag()
        model.userTurnedPage()
        await model.turnLook?.value
        #expect(model.placeOwed, "setup: the reflow owes no place")
        let shown = await page.visibleRange()
        model.keeper.restoreDidComplete()
        model.reflowDidFinish(visible: shown)
        beginReflow(model)
        model.takeTurnUnderReflow()
        #expect(model.keeper.anchor?.progression == next.locations.progression, "the restore puts back the page he turned from")
        model.keeper.restoreDidComplete()
        model.reflowDidFinish(visible: await page.visibleRange())
        try await waitForSave(app, at: next)
        #expect(savedPlace(app)?.locations.progression == next.locations.progression, "the place kept isn't the page he turned to")
        model.close()
    }

    /// The words read before a turn moved stand in only for a reflow under way: landed with none, the page's own read
    /// decides his anchor. Made his anchor at the landing, such words were lost turning upright (build 47's driver).
    @Test func wordsReadBeforeATurnMovedAreNeverHisAnchorOnceItLands() async throws {
        let (model, page, publication, _) = try await open()
        let before = model.keeper.anchor
        let next = try #require(await ReaderSyncTests.locate(publication, 0.205))
        page.currentLocation = next
        model.turnMovedBeneath(reaching: next.copy(text: { $0 = .init(highlight: "words read before the turn moved") }))
        model.beneathRead?.cancel()
        model.userTurnedPage()
        #expect(model.keeper.anchor?.text != "words read before the turn moved")
        #expect(model.keeper.anchor?.text == before?.text)
        model.close()
    }
}
