import Foundation
import GatefoldCore
import ReadiumShared
import Testing
import UIKit
@testable import Gatefold

/// A page whose jump stays out until the test brings it back, on its place or refused.
@MainActor
private final class HeldJumpPage: ReaderPage {
    var currentLocation: Locator?
    private(set) var sent: [Locator] = []
    private var held: [CheckedContinuation<Bool, Never>] = []
    var out: Int { held.count }
    init(at location: Locator) { currentLocation = location }

    @discardableResult func go(to locator: Locator) async -> Bool {
        sent.append(locator)
        if landsAtOnce { currentLocation = locator; return true }
        return await withCheckedContinuation { held.append($0) }
    }
    func go(his locator: Locator, path: RefusedJumpCounts.Path, limit: Duration) async -> RefusedJumps.Outcome {
        await go(to: locator) ? .taken : .refused
    }
    func go(to link: ReadiumShared.Link) async {}
    /// Later sends land at once, with no `land`.
    var landsAtOnce = false
    func go(his link: ReadiumShared.Link, path: RefusedJumpCounts.Path, limit: Duration) async -> RefusedJumps.Outcome {
        await withCheckedContinuation { held.append($0) } ? .taken : .refused
    }
    /// Where a Contents entry's element is on the page as laid out now, and whether that is in the reader's columns yet.
    var element: Double?
    var inColumns = true
    /// The page has stopped answering: a read of the element never comes back until the test ends.
    var silent = false
    private(set) var unanswered: [CheckedContinuation<Void, Never>] = []
    func answerAll() { silent = false; unanswered.forEach { $0.resume() }; unanswered = [] }
    private(set) var elementReads = 0
    func progression(ofFragment id: String) async -> Double? {
        elementReads += 1
        if silent { await withCheckedContinuation { unanswered.append($0) } }
        return element
    }
    /// Where the place he picked is, with its first words.
    var picked: PickedFound?
    func place(of what: PickedWhat, near: Double) async -> PickedFound? { picked }
    func inItsColumns() async -> Bool? { inColumns }
    var showsTwoPages = false
    /// Where the page's first words are, when the place Readium names is further on: the left page of a spread.
    var firstWords: Double?
    /// The words the model asked the page to look for again.
    private(set) var lookedForWords: [ReadingAnchor] = []
    func keepWordsOnPage(_ anchor: ReadingAnchor, placing: Bool, stillWanted: @escaping @MainActor () -> Bool) async -> VisibleRange? {
        lookedForWords.append(anchor)
        return nil
    }
    /// Its chapter has loaded: the jump comes back on its place.
    func land(naming here: Locator? = nil) {
        currentLocation = here ?? sent.last
        held.removeFirst().resume(returning: true)
    }
    func refuse() { held.removeFirst().resume(returning: false) }

    private func words(_ here: Locator) -> String { "the words at \(here.href.string) \(here.locations.progression ?? -1)" }
    func visibleRange() async -> VisibleRange? {
        guard let here = currentLocation else { return nil }
        let start = here.locations.progression ?? 0
        return VisibleRange(href: here.href.string, start: start, end: min(1, start + 0.03), text: words(here))
    }
    func pageRange() async -> VisibleRange? { await visibleRange() }
    func progression(of quote: String) async -> Double? { currentLocation?.locations.progression }
    /// Reads of the first words wait until released.
    var holdsWords = false
    private(set) var reads: [CheckedContinuation<Void, Never>] = []
    func releaseWords() { holdsWords = false; reads.forEach { $0.resume() }; reads = [] }
    func currentAnchor() async -> (ReadingAnchor, Locator)? {
        if holdsWords { await withCheckedContinuation { reads.append($0) } }
        guard let named = currentLocation else { return nil }
        let here = named.copy(locations: { $0.progression = self.firstWords ?? $0.progression })
        return (ReadingAnchor(href: here.href.string, progression: here.locations.progression ?? 0, text: words(here)),
                here.copy(text: { $0 = Locator.Text(highlight: self.words(here)) }))
    }
}

/// anyhoo#1476: he picks a chapter, and turns the iPad while it still loads. The place the layout change keeps was the
/// page before the jump, so it came back once the chapter had shown, and was saved as his. A restore never puts back the
/// page he asked to leave, whether the jump lands before it, during it or after it.
@MainActor @Suite(.serialized) struct JumpUnderReflowTests {
    private func open() async throws -> (ReaderModel, HeldJumpPage, AppModel) {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "jump-reflow-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let found = await ReaderSyncTests.locate(publication, 0.2)
        let opening = try #require(found)
        let page = HeldJumpPage(at: opening)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        await model.load()
        await model.locationDidChange(opening)
        try #require(model.keeper.anchor?.href == opening.href.string, "setup: his anchor is the page he opened on")
        return (model, page, app)
    }

    private func savedPlace(_ app: AppModel) -> Locator? {
        app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
    }

    private func until(_ done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(20)) }
    }

    /// His jump to 0.6 of the book, another chapter, sent and still out.
    private func jump(_ model: ReaderModel, _ page: HeldJumpPage) async throws -> (Task<Void, Never>, Locator) {
        let before = try #require(page.currentLocation)
        let jump = Task { _ = await model.go(toProgression: 0.6, rememberBack: true) }
        try await until { page.out == 1 }
        let target = try #require(page.sent.last, "the jump went out")
        try #require(target.href != before.href, "setup: the jump goes to another chapter")
        try #require((target.locations.progression ?? 0) > 0, "setup: the jump goes partway into its chapter")
        return (jump, target)
    }

    private func beginReflow(_ model: ReaderModel) {
        model.keeper.reflowWillBegin(.rotation, move: model.reflowMove())
        model.reflowDidBegin()
    }

    /// What the host's restore does first, each time it starts (`ReaderHostController.restoreAnchor`): the place it would
    /// put back, or nil when it gives way.
    private func startRestore(_ model: ReaderModel) -> ReadingAnchor? {
        model.takeTurnUnderReflow()
        guard model.keeper.restoreMayMove(move: model.hisMoves) else {
            // As `giveWayIfHeMoved` ends it.
            model.keeper.restoreGaveWay()
            model.reflowDidFinish(visible: nil)
            return nil
        }
        return model.keeper.anchor
    }

    /// The jump is still out as the restore starts: the restore gives way, and the jump lands on the page as laid out now.
    @Test(.timeLimit(.minutes(1))) func aRestoreThatStartsWithHisJumpStillOutPutsNothingBack() async throws {
        let (model, page, app) = try await open()
        defer { model.close() }
        let (jump, target) = try await jump(model, page)
        beginReflow(model)
        let putsBack = startRestore(model)
        #expect(putsBack == nil, "the restore puts back \(putsBack?.href ?? "") as his jump to \(target.href.string) is on its way")
        page.land()
        await model.locationDidChange(target)
        await jump.value
        try await until { savedPlace(app)?.href == target.href }
        #expect(savedPlace(app)?.href == target.href, "the place kept isn't in the chapter he chose")
        #expect(savedPlace(app)?.locations.progression == target.locations.progression)
        #expect(model.keeper.anchor?.href == target.href.string, "the next layout change would put back the page he left")
    }

    /// The jump lands with the layout still open, and the restore starts again after it (the 12 s watchdog's restart, as in
    /// anyhoo#1476's log): it puts back the jump's place.
    @Test(.timeLimit(.minutes(1))) func aRestoreStartedAgainAfterHisJumpLandedPutsBackItsPlace() async throws {
        let (model, page, app) = try await open()
        defer { model.close() }
        let (jump, target) = try await jump(model, page)
        beginReflow(model)
        page.land()
        await model.locationDidChange(target)
        await jump.value
        let putsBack = startRestore(model)
        #expect(putsBack?.href == target.href.string, "the restore puts back \(putsBack?.href ?? "nothing"), not the chapter he chose")
        #expect(putsBack?.progression == target.locations.progression, "the restore puts back another place in his chapter")
        // It ends on that page.
        model.keeper.restoreDidComplete()
        model.reflowDidFinish(visible: await page.visibleRange())
        try await until { savedPlace(app)?.href == target.href && model.keeper.anchor?.text != nil }
        #expect(savedPlace(app)?.href == target.href, "the place kept isn't in the chapter he chose")
        #expect(model.keeper.anchor?.href == target.href.string)
        #expect(model.keeper.anchor?.text != nil, "his words on the page he jumped to weren't taken once it was laid out")
    }

    /// Readium names only the chapter file's start when the jump comes back under the layout change: the place put back is
    /// the one he chose, further in (gatefold#281).
    @Test(.timeLimit(.minutes(1))) func aJumpBackOnItsFilesStartIsPutBackAtThePlaceHeChose() async throws {
        let (model, page, app) = try await open()
        defer { model.close() }
        let (_, target) = try await jump(model, page)
        beginReflow(model)
        page.land(naming: target.copy(locations: { $0.progression = 0; $0.position = nil }))
        for _ in 0..<10 { try await Task.sleep(for: .milliseconds(20)) }
        let putsBack = startRestore(model)
        #expect(putsBack?.href == target.href.string)
        #expect(putsBack?.progression == target.locations.progression, "the restore puts back the file's start")
        #expect(savedPlace(app).map { $0.href == target.href && $0.locations.progression == 0 } != true, "the file's start was kept as his place")
    }

    /// An iPad's rotation begins several layout changes in a row, and the jump lands between two of them.
    @Test(.timeLimit(.minutes(1))) func aJumpThatLandsBetweenTwoReflowsIsPutBackByTheSecond() async throws {
        let (model, page, _) = try await open()
        defer { model.close() }
        let (jump, target) = try await jump(model, page)
        beginReflow(model)
        page.land()
        await jump.value
        beginReflow(model)
        let putsBack = startRestore(model)
        #expect(putsBack?.href == target.href.string, "the second layout change puts back \(putsBack?.href ?? "nothing")")
        #expect(putsBack?.progression == target.locations.progression)
    }

    /// The layout's own report of the page he is leaving, after the restore gave way and with the jump still out: it is
    /// neither his anchor nor the jump's place.
    @Test(.timeLimit(.minutes(1))) func aLayoutReportOfThePageHeIsLeavingIsNeverKeptAsTheJumps() async throws {
        let (model, page, app) = try await open()
        defer { model.close() }
        let old = try #require(page.currentLocation), savedBefore = savedPlace(app)
        let (jump, target) = try await jump(model, page)
        // Reports past the time in which any report is the layout's.
        model.reflowReportWindow = 0
        beginReflow(model)
        _ = startRestore(model)
        let relaid = old.copy(locations: { $0.progression = ($0.progression ?? 0) + 0.001 })
        page.currentLocation = relaid
        await model.locationDidChange(relaid)
        try await Task.sleep(for: .milliseconds(200))
        #expect(savedPlace(app)?.locations.progression == savedBefore?.locations.progression, "the page he is leaving was kept as the jump's place")
        page.land()
        await model.locationDidChange(target)
        await jump.value
        try await until { savedPlace(app)?.href == target.href }
        #expect(savedPlace(app)?.href == target.href, "the jump's own place was never kept")
    }

    /// A jump that never goes leaves his place as it was: the page he is on is put back, by this layout change or the next.
    @Test(.timeLimit(.minutes(1))) func aJumpThatNeverGoesLeavesHisPlaceWithTheRestore() async throws {
        let (model, page, app) = try await open()
        defer { model.close() }
        let anchor = try #require(model.keeper.anchor), savedBefore = savedPlace(app)
        let (jump, _) = try await jump(model, page)
        beginReflow(model)
        page.refuse()
        await jump.value
        #expect(startRestore(model) == anchor, "the restore no longer puts back the page he never left")
        beginReflow(model)
        #expect(startRestore(model) == anchor, "the next layout change lost the page he never left")
        #expect(savedPlace(app)?.href == savedBefore?.href)
    }

    /// The restore gave way to the jump, and only then does it turn out never to go: his place is still the page he is on,
    /// and the next layout change puts its words back.
    @Test(.timeLimit(.minutes(1))) func aJumpThatNeverGoesOnceTheRestoreGaveWayLeavesHisPlace() async throws {
        let (model, page, app) = try await open()
        defer { model.close() }
        let anchor = try #require(model.keeper.anchor), savedBefore = savedPlace(app)
        let (jump, target) = try await jump(model, page)
        beginReflow(model)
        #expect(startRestore(model) == nil)
        page.refuse()
        await jump.value
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.keeper.anchor == anchor, "his words on the page he never left were lost")
        beginReflow(model)
        #expect(startRestore(model) == anchor, "the next layout change lost the page he never left")
        #expect(savedPlace(app)?.href != target.href || savedBefore?.href == target.href, "a place he never reached was kept")
    }

    /// The jump the restore gave way to is refused, and the layout then reports its own page boundary: that is no move of
    /// his, so his exact place stays.
    @Test(.timeLimit(.minutes(1))) func aLayoutReportAfterARefusedJumpNeverTakesHisPlace() async throws {
        let (model, page, app) = try await open()
        defer { model.close() }
        let old = try #require(page.currentLocation), anchor = try #require(model.keeper.anchor), savedBefore = savedPlace(app)
        // Reports past the time in which any report is the layout's.
        model.reflowReportWindow = 0
        let (jump, _) = try await jump(model, page)
        beginReflow(model)
        #expect(startRestore(model) == nil)
        page.refuse()
        await jump.value
        // The page his words are on, laid out again, starts a little before them.
        let boundary = old.copy(locations: { $0.progression = ($0.progression ?? 0) - 0.01 })
        page.currentLocation = boundary
        await model.locationDidChange(boundary)
        try await Task.sleep(for: .milliseconds(300))
        #expect(savedPlace(app)?.locations.progression == savedBefore?.locations.progression, "the layout's page boundary was kept as his place")
        #expect(model.keeper.anchor == anchor, "his words were given up for the layout's page")
    }

    /// The jump is refused under the layout change, whose restore puts his words back; the layout then moves the page off
    /// them. He never left that file, so its report is still answered: his words are looked for again.
    @Test(.timeLimit(.minutes(1))) func aLayoutReportAfterARefusedJumpAndARestoreLooksForHisWordsAgain() async throws {
        let (model, page, _) = try await open()
        defer { model.close() }
        let old = try #require(page.currentLocation), anchor = try #require(model.keeper.anchor)
        model.reflowReportWindow = 0
        let (jump, _) = try await jump(model, page)
        beginReflow(model)
        page.refuse()
        await jump.value
        #expect(startRestore(model) == anchor)
        model.keeper.restoreDidComplete()
        model.reflowDidFinish(visible: await page.visibleRange())
        try await Task.sleep(for: .milliseconds(100))
        let before = page.lookedForWords.count
        let boundary = old.copy(locations: { $0.progression = ($0.progression ?? 0) + 0.05 })
        page.currentLocation = boundary
        await model.locationDidChange(boundary)
        try await until { page.lookedForWords.count > before }
        #expect(page.lookedForWords.dropFirst(before).first == anchor, "his words weren't put back on the page he never left")
    }

    /// He jumps, scrolls on, and turns the iPad before the scroll is reported: the scroll is his newer place.
    @Test(.timeLimit(.minutes(1))) func aScrollNotYetReportedAfterHisJumpIsWhatTheRestorePutsBack() async throws {
        let (model, page, _) = try await open()
        defer { model.close() }
        let (jump, target) = try await jump(model, page)
        var scrolled: Locator?
        model.jumpBackForTest = { _ in
            guard scrolled == nil else { return }
            let words = target.copy(locations: { $0.progression = ($0.progression ?? 0) + 0.1 },
                                    text: { $0 = Locator.Text(highlight: "the words he scrolled to before he turned it") })
            scrolled = words
            self.beginReflow(model)
            model.takeScrollUnderTurn(words, jumpsBack: model.hisJumpsBack)
        }
        page.land()
        await jump.value
        let words = try #require(scrolled)
        #expect(startRestore(model)?.progression == words.locations.progression, "the restore puts back the jump's place, not his scroll")
    }

    /// The scroll's words were read on the page he was leaving, and the jump landed before the answer came: they are not his place.
    @Test(.timeLimit(.minutes(1))) func aScrollReadBeforeHisJumpLandedIsNotPutBack() async throws {
        let (model, page, _) = try await open()
        defer { model.close() }
        let old = try #require(page.currentLocation)
        let (jump, target) = try await jump(model, page)
        let read = model.hisJumpsBack
        beginReflow(model)
        page.land()
        await jump.value
        model.takeScrollUnderTurn(old.copy(text: { $0 = Locator.Text(highlight: "the words on the page he was leaving") }), jumpsBack: read)
        #expect(startRestore(model)?.href == target.href.string, "the restore puts back the page he left")
    }

    /// A Contents entry in another file, with the file it is in.
    private func entry(_ model: ReaderModel, _ page: HeldJumpPage) async throws -> (TOCEntry, Locator) {
        let here = try #require(page.currentLocation).href.string
        let entry = try #require(model.toc.first {
            $0.link.url().fragment != nil && !ContentsIndex.sameResource($0.link.url().removingFragment().string, here)
        }, "setup: a Contents entry inside another file")
        let file = try #require(AnyURL(string: entry.link.url().removingFragment().string))
        return (entry, Locator(href: file, mediaType: .xhtml, locations: .init(progression: 0.05)))
    }

    /// He turns the iPad while the chapter's first send is still out: its place is measured only once the page is in its
    /// new columns, never in the old ones the chapter can come up in.
    @Test(.timeLimit(.minutes(1))) func aTurnDuringTheFirstSendWaitsForTheNewColumns() async throws {
        let (model, page, _) = try await open()
        defer { model.close() }
        let (entry, file) = try await entry(model, page)
        let jump = Task { await model.go(to: entry) }
        try await until { page.out == 1 }
        beginReflow(model)
        #expect(startRestore(model) == nil)
        (page.element, page.inColumns, page.landsAtOnce) = (0.2, false, true)
        page.land(naming: file)
        try await Task.sleep(for: .milliseconds(1200))
        (page.element, page.inColumns) = (0.4, true)
        await jump.value
        #expect(!page.sent.contains { $0.locations.progression == 0.2 }, "the page was sent to the chapter's place in the old columns")
        #expect(page.sent.last?.locations.progression == 0.4)
    }

    /// The page stops answering as the restore measures his jump's place again: the restore goes on with the place it had,
    /// and an answer that comes later changes nothing.
    @Test(.timeLimit(.minutes(1))) func aPageThatStopsAnsweringDoesNotHoldTheRestore() async throws {
        let (model, page, _) = try await open()
        defer { page.answerAll(); model.close() }
        let (entry, file) = try await entry(model, page)
        (page.element, page.landsAtOnce) = (0.2, true)
        model.measureLimit = .milliseconds(300)
        model.jumpBackForTest = { _ in if model.keeper.reflowing == nil { self.beginReflow(model) } }
        let jump = Task { await model.go(to: entry) }
        try await until { page.out == 1 }
        page.land(naming: file)
        await jump.value
        try #require(startRestore(model)?.progression == 0.2, "setup: the restore puts back the jump's place")
        page.silent = true
        page.element = 0.4
        var over = false
        let measured = Task { await model.measureJumpAgain(stillWanted: { true }); over = true }
        try await until { over }
        #expect(over, "the restore waits on a page that doesn't answer")
        page.answerAll()
        await measured.value
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.keeper.anchor?.progression == 0.2, "an answer after the limit moved the place put back")
    }

    /// He picks a heading that lands on the right-hand page of a spread. His words are the left page's.
    private func landOnTheRightHandPage(_ model: ReaderModel, _ page: HeldJumpPage) async throws {
        let (entry, file) = try await entry(model, page)
        (page.element, page.landsAtOnce, page.showsTwoPages, page.firstWords) = (0.2, true, true, 0.15)
        let jump = Task { await model.go(to: entry) }
        try await until { page.out == 1 }
        page.land(naming: file)
        await jump.value
        try await until { model.keeper.anchor?.progression == 0.15 }
        try #require(model.keeper.anchor?.progression == 0.15, "setup: his words are the left page's")
    }

    /// anyhoo#1535: two pages become one, and the page put back is the one with the heading he picked, measured in the new
    /// layout, not the page before it. That page is his place from then on.
    @Test(.timeLimit(.minutes(1))) func aHeadingOnTheRightHandPageIsWhatOnePageShows() async throws {
        let (model, page, app) = try await open()
        defer { model.close() }
        try await landOnTheRightHandPage(model, page)
        page.showsTwoPages = false
        beginReflow(model)
        #expect(startRestore(model)?.progression == 0.2, "folding puts back the page before the heading")
        page.element = 0.22
        await model.measureJumpAgain(stillWanted: { true })
        #expect(model.keeper.anchor?.progression == 0.22)
        page.firstWords = 0.21
        model.keeper.restoreDidComplete()
        model.reflowDidFinish(visible: await page.visibleRange())
        try await until { savedPlace(app)?.locations.progression == 0.21 }
        #expect(savedPlace(app)?.locations.progression == 0.21, "a reopen would show the page before the heading")
        #expect(model.keeper.anchor?.progression == 0.21)
        #expect(model.keeper.anchor?.text != nil)
    }

    private static let pickedWords = "the words he picked in the chapter"

    /// He goes to words on the right-hand page of a spread, from a search or his highlights.
    private func goToWordsOnTheRightHandPage(_ model: ReaderModel, _ page: HeldJumpPage, fromSearch: Bool) async throws {
        let file = try await entry(model, page).1
        (page.landsAtOnce, page.showsTwoPages, page.firstWords) = (true, true, 0.15)
        page.picked = PickedFound(p: 0.2, words: Self.pickedWords)
        let words = file.copy(locations: { $0.progression = 0.18 }, text: { $0 = Locator.Text(highlight: "words he picked") })
        await model.go(to: words, rememberBack: true, markingTheMatch: fromSearch)
        try #require(model.keeper.anchor?.progression == 0.15, "setup: his words are the left page's")
        try await Task.sleep(for: .milliseconds(300))
    }

    /// anyhoo#1565: a search result or a highlight on the right-hand page is what one page shows, as a heading is.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false]) func wordsOnTheRightHandPageAreWhatOnePageShows(fromSearch: Bool) async throws {
        let (model, page, _) = try await open()
        defer { model.close() }
        try await goToWordsOnTheRightHandPage(model, page, fromSearch: fromSearch)
        page.showsTwoPages = false
        beginReflow(model)
        #expect(startRestore(model)?.progression == 0.2, "folding puts back the page before the words")
        page.picked = PickedFound(p: 0.22, words: Self.pickedWords)
        await model.measureJumpAgain(stillWanted: { true })
        #expect(model.keeper.anchor?.progression == 0.22)
    }

    /// The same words elsewhere in the chapter are not the ones he went to.
    @Test(.timeLimit(.minutes(1))) func theSameWordsOffTheSpreadAreNotWhatOnePageShows() async throws {
        let (model, page, _) = try await open()
        defer { model.close() }
        try await goToWordsOnTheRightHandPage(model, page, fromSearch: false)
        page.picked = PickedFound(p: 0.5, words: nil)
        let here = try #require(page.currentLocation).copy(locations: { $0.progression = 0.17 }, text: { $0 = Locator.Text(highlight: "words he picked") })
        await model.go(to: here, rememberBack: true)
        try await Task.sleep(for: .milliseconds(300))
        page.showsTwoPages = false
        beginReflow(model)
        #expect(startRestore(model)?.progression == 0.15)
    }

    /// anyhoo#1565: he closes the book on that spread. Opened again on one page it shows what he picked, and on two the
    /// same spread, whichever way it is turned until he moves on.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false]) func aReopenShowsWhatHePicked(onOnePage: Bool) async throws {
        let (first, page, app) = try await open()
        try await goToWordsOnTheRightHandPage(first, page, fromSearch: false)
        await first.locationDidChange(try #require(page.currentLocation).copy(locations: { $0.progression = 0.15 }))
        try await until { savedPlace(app)?.locations.progression == 0.15 }
        try #require(savedPlace(app)?.locations.progression == 0.15, "setup: the place kept is the left page's")
        try await until { app.library.book(ReaderSyncTests.frankenstein.fastHash)?.picked != nil }
        first.close()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let again = HeldJumpPage(at: try #require(savedPlace(app)))
        (again.landsAtOnce, again.showsTwoPages) = (true, !onOnePage)
        let model = ReaderModel(book: book, publication: try await ReaderSyncTests.publication(), app: app, page: again)
        defer { model.close() }
        await model.load()
        for onePage in [onOnePage, !onOnePage, onOnePage] {
            again.showsTwoPages = !onePage
            beginReflow(model)
            let shown = startRestore(model)
            #expect(shown?.progression == (onePage ? 0.2 : 0.15), "\(onePage ? "one page" : "two pages")")
            if onePage { #expect(shown?.text == Self.pickedWords) }
            model.keeper.restoreDidComplete()
            model.reflowDidFinish(visible: await again.visibleRange())
        }
        #expect(savedPlace(app)?.locations.progression == 0.15, "opening it moved his place")
        // His next place leaves it behind.
        let next = try #require(savedPlace(app)).copy(locations: { $0.progression = 0.3 }, text: { $0 = Locator.Text(highlight: "further on") })
        app.library.recordPlace(bookID: book.id, locatorJSON: try next.jsonString(), totalProgression: 0.3, progression: 0.3, at: Date())
        #expect(app.library.book(book.id)?.picked == nil)
    }

    nonisolated enum Next: String, CaseIterable { case turn, jump }
    /// His next move leaves what he picked behind, even to a place that begins with the same words, as a file's first page
    /// and its first spread do: a reopen shows the page he went to.
    @Test(.timeLimit(.minutes(1)), arguments: Next.allCases) func hisNextMoveLeavesWhatHePickedBehind(_ next: Next) async throws {
        let (model, page, app) = try await open()
        defer { model.close() }
        try await goToWordsOnTheRightHandPage(model, page, fromSearch: false)
        let id = ReaderSyncTests.frankenstein.fastHash
        try await until { app.library.book(id)?.picked != nil }
        let picked = try #require(app.library.book(id)?.picked)
        let left = try #require(page.currentLocation).copy(locations: { $0.progression = 0.15 }, text: { $0 = Locator.Text() })
        switch next {
        case .turn: model.userTurnedPage()
        case .jump: await model.go(to: left, rememberBack: true)
        }
        await model.locationDidChange(left)
        for _ in 0..<20 { await Task.yield() }
        try #require(picked.isBeside(app.library.book(id)?.locatorJSON), "setup: his place begins with the same words")
        #expect(app.library.book(id)?.picked == nil, "a reopen would show what he picked before")
    }

    /// He swipes to the page beside what he picked and closes the book while that page's words are read: a reopen shows
    /// that page.
    @Test(.timeLimit(.minutes(1))) func aSwipeJustBeforeClosingLeavesWhatHePickedBehind() async throws {
        let (model, page, app) = try await open()
        try await goToWordsOnTheRightHandPage(model, page, fromSearch: false)
        let id = ReaderSyncTests.frankenstein.fastHash
        try await until { app.library.book(id)?.picked != nil }
        try #require(app.library.book(id)?.picked != nil, "setup: what he picked was never saved")
        let left = try #require(page.currentLocation).copy(locations: { $0.progression = 0.15 }, text: { $0 = Locator.Text() })
        page.holdsWords = true
        model.noteInteraction()
        page.currentLocation = left
        let report = Task { await model.locationDidChange(left) }
        try await until { !page.reads.isEmpty }
        model.close()
        let saved = app.library.book(id)
        page.releaseWords()
        await report.value
        #expect(savedPlace(app)?.locations.progression == 0.15)
        #expect(saved?.picked == nil, "a reopen would show what he picked before")
    }

    nonisolated enum Arrival: String, CaseIterable { case fileStillLoading, notLaidOutYet }
    /// A link's jump is back while its chapter still loads, or before the chapter is laid out: its heading is found once the
    /// chapter is on the page, and folding shows it.
    @Test(.timeLimit(.minutes(1)), arguments: Arrival.allCases) func aLinksHeadingInASlowChapterIsWhatOnePageShows(_ arrival: Arrival) async throws {
        let (model, page, _) = try await open()
        defer { model.close() }
        let (entry, file) = try await entry(model, page)
        page.showsTwoPages = true
        let jump = Task { await model.follow(entry.link) }
        try await until { page.out == 1 }
        if arrival == .notLaidOutYet { page.firstWords = 0.15 }
        page.land(naming: arrival == .notLaidOutYet ? file : page.currentLocation)
        await jump.value
        if arrival == .notLaidOutYet {
            try await until { page.elementReads > 0 }
        } else {
            for _ in 0..<20 { await Task.yield() }
            try #require(page.elementReads == 0, "setup: the chapter hadn't loaded")
            (page.currentLocation, page.firstWords) = (file, 0.15)
        }
        page.element = 0.2
        let readsBefore = page.elementReads
        await model.locationDidChange(file)
        try await until { page.elementReads > readsBefore }
        for _ in 0..<20 { await Task.yield() }
        try #require(model.keeper.anchor?.progression == 0.15, "setup: his words are the left page's")
        page.showsTwoPages = false
        beginReflow(model)
        #expect(startRestore(model)?.progression == 0.2, "folding puts back the page before the heading")
    }

    nonisolated enum Since: String, CaseIterable { case stillTwoPages, turned }
    /// The spread laid out again as two pages keeps its left page's words, and once he turns on, the heading is behind him.
    @Test(.timeLimit(.minutes(1)), arguments: Since.allCases) func hisWordsStandWhenTheHeadingIsNotWhatHeWouldLose(_ since: Since) async throws {
        let (model, page, _) = try await open()
        defer { model.close() }
        try await landOnTheRightHandPage(model, page)
        if since == .turned {
            let here = try #require(page.currentLocation)
            page.currentLocation = here.copy(locations: { $0.progression = 0.3 })
            page.firstWords = 0.3
            model.userTurnedPage()
            await model.turnLook?.value
            page.showsTwoPages = false
        }
        beginReflow(model)
        #expect(startRestore(model)?.progression == (since == .turned ? 0.3 : 0.15))
    }

    /// A page swapped in for the jump lands it before its place in the file is known: the place found later is the one put back.
    @Test(.timeLimit(.minutes(1))) func aPlaceFoundAfterASwapLandedHisJumpIsPutBack() async throws {
        let (model, page, _) = try await open()
        defer { model.close() }
        let (jump, target) = try await jump(model, page)
        beginReflow(model)
        model.landedBySwap(at: target.copy(locations: { $0.progression = nil }))
        page.land()
        await jump.value
        #expect(startRestore(model)?.progression == target.locations.progression, "the place found after the swap was ignored")
    }

    /// The jump never lands (its chapter never loads) and he leaves: the chapter he chose is kept, as with no layout change.
    @Test(.timeLimit(.minutes(1))) func leavingAJumpThatNeverLandsAfterTheRestoreGaveWayKeepsItsTarget() async throws {
        let (model, page, app) = try await open()
        defer { model.close(); page.refuse() }
        let (_, target) = try await jump(model, page)
        beginReflow(model)
        #expect(startRestore(model) == nil)
        #expect(model.owedPlaceOnLeaving()?.href == target.href)
        try await until { savedPlace(app)?.href == target.href }
        #expect(savedPlace(app)?.href == target.href, "leaving kept \(savedPlace(app)?.href.string ?? "nothing")")
    }

    /// Back is a jump too: turning the iPad as Back's chapter loads never brings back the page he tapped it on.
    @Test(.timeLimit(.minutes(1))) func aBackStillOnItsWayIsNotUndoneByTheRestore() async throws {
        let (model, page, _) = try await open()
        defer { model.close() }
        let first = try #require(page.currentLocation)
        let (jump, target) = try await jump(model, page)
        page.land()
        await model.locationDidChange(target)
        await jump.value
        try #require(model.keeper.anchor?.href == target.href.string, "setup: his anchor is the jump's page")
        let back = Task { await model.goBack() }
        try await until { page.out == 1 }
        beginReflow(model)
        let putsBack = startRestore(model)
        #expect(putsBack == nil, "the restore puts back \(putsBack?.href ?? "") as Back is on its way")
        page.land()
        await back.value
        #expect(model.keeper.anchor?.href == first.href.string, "the next layout change would undo his Back")
    }
}

/// anyhoo#1476 on a real page: Chapter XXXVII's stylesheets are held, so its load stands still, and the page is turned to
/// a spread meanwhile. Whatever the layout change does as it starts again, he ends on the chapter he chose.
@MainActor @Suite(.serialized, .oneHostAtATime) struct JumpUnderReflowHostTests {
    private static func waitFor(_ seconds: Int, _ done: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            if await done() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return await done()
    }

    @Test(.timeLimit(.minutes(4)), .noPageCount) func aChapterStillLoadingAsThePageTurnsOnItsSideIsWhereHeEnds() async throws {
        let rig = try await LastResortHostTests.rig("jump-under-reflow")
        let model = rig.model, host = rig.host
        defer { BookOpener.releaseStylesheets(); model.close(); rig.window.isHidden = true }
        let file = "909196632077550380_1342-h-9.htm.html"
        // The start of a chapter the reader opened on: his page, with its words.
        _ = await model.captureAnchor()
        let before = try #require(model.keeper.anchor, "his page has an anchor before the jump")
        try #require(!before.href.hasSuffix(file))

        BookOpener.holdStylesheets()
        let jump = Task { await model.go(to: rig.entry) }
        let asked = await Self.waitFor(20) { BookOpener.stylesheetsHeld > 0 }
        try #require(asked, "the chapter's stylesheets were asked for while held")
        let spread = CGSize(width: 951, height: 607)
        model.updateLayout(ReaderLayoutResolver.resolve(LayoutInput(containerSize: spread)), reason: .rotation)
        rig.window.frame = CGRect(origin: .zero, size: spread)
        rig.window.rootViewController?.view.frame = rig.window.bounds
        host.view.frame = rig.window.bounds
        rig.window.layoutIfNeeded()
        try #require(model.keeper.reflowing != nil, "setup: the turn began a layout change")
        // Until that layout change is over, or has been started again by its 12 s watchdog.
        let turned = ContinuousClock.now
        _ = await Self.waitFor(14) { model.keeper.reflowing == nil }
        print("JUMPREFLOW the layout change was \(model.keeper.reflowing == nil ? "over" : "still open") \(ContinuousClock.now - turned) after the turn, the jump still out")
        BookOpener.releaseStylesheets()
        await jump.value
        _ = await Self.waitFor(30) { model.keeper.reflowing == nil && !host.isLoadingChapter }
        // Long enough for a restore to have sent the page elsewhere, and for that chapter to load.
        try await Task.sleep(for: .seconds(4))
        _ = await Self.waitFor(30) { model.keeper.reflowing == nil && !host.isLoadingChapter }

        #expect(host.screenNow()?.path.hasSuffix(file) == true, "he ended on \(host.screenNow()?.path ?? "nothing"), not the chapter he chose")
        #expect(host.navigator.currentLocation?.href.string.hasSuffix(file) == true)
        #expect(model.keeper.anchor?.href.hasSuffix(file) == true, "the place the next turn puts back is \(model.keeper.anchor?.href ?? "none")")
        let saved = try #require(model.keptPlace, "his jump was kept")
        #expect(saved.href.string.hasSuffix(file), "the place kept is in \(saved.href.string)")
        #expect((saved.locations.progression ?? 0) > 0, "the place kept is the file's start, not the chapter he chose")
        try await expectHeadingOnPage(host)
    }

    private func expectHeadingOnPage(_ host: ReaderHostController) async throws {
        let range = await host.pageRange(), heading = await host.progression(ofFragment: "pgepubid00295")
        let shown = try #require(range, "the page on screen was measured")
        let at = try #require(heading, "the chapter's heading was found in the file on screen")
        print("JUMPREFLOW heading at \(at), page \(shown.start)..\(shown.end)")
        try #require(at > 0, "the heading is inside its file")
        #expect(shown.contains(ReadingAnchor(href: shown.href, progression: at, text: nil)),
                "the chapter's heading, at \(at), is off the page on screen (\(shown.start)..\(shown.end))")
    }

    /// Where in the landing the page turns: once the chapter's place is measured, or once the jump has come back.
    nonisolated enum Moment: String, CaseIterable { case measured, back }
    private nonisolated static let upright = CGSize(width: 466, height: 678)
    private nonisolated static let turns = [
        [upright, CGSize(width: 951, height: 607)], [upright, CGSize(width: 1180, height: 560)],
        [CGSize(width: 951, height: 607), upright], [CGSize(width: 1180, height: 560), upright],
    ]

    /// The page turns with the chapter's place already measured, before or after the landing: the same number is another
    /// page in the other layout, so he ends on the chapter's heading, not on the number. One page to a spread: build 146's
    /// log had 0.77419 upright, 0.7778 on its side, and the number alone opened the spread before. A spread to one page:
    /// Readium still names the old page as the new one shows another, further on.
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: Moment.allCases, turns)
    func aPlaceMeasuredBeforeTheTurnIsMeasuredAgain(moment: Moment, sizes: [CGSize]) async throws {
        let rig = try await LastResortHostTests.rig("jump-measured-\(moment)-\(Int(sizes[0].width))-\(Int(sizes[1].width))")
        let model = rig.model, host = rig.host
        defer { model.close(); rig.window.isHidden = true }
        func turn(to size: CGSize) {
            model.updateLayout(ReaderLayoutResolver.resolve(LayoutInput(containerSize: size)), reason: .rotation)
            rig.window.frame = CGRect(origin: .zero, size: size)
            rig.window.rootViewController?.view.frame = rig.window.bounds
            host.view.frame = rig.window.bounds
            rig.window.layoutIfNeeded()
        }
        func settled() async throws {
            _ = await Self.waitFor(30) { model.keeper.reflowing == nil && !host.isLoadingChapter }
            try await Task.sleep(for: .seconds(3))
            _ = await Self.waitFor(30) { model.keeper.reflowing == nil && !host.isLoadingChapter }
        }
        if sizes[0] != Self.upright { turn(to: sizes[0]); try await settled() }
        _ = await model.captureAnchor()
        var turned = false
        let turnOnce: @MainActor (Double?) -> Void = { at in
            guard !turned else { return }
            turned = true
            print("JUMPREFLOW \(moment) \(Int(sizes[0].width)) to \(Int(sizes[1].width)): turned with the place at \(at ?? -1)")
            turn(to: sizes[1])
        }
        if moment == .measured { model.jumpMeasuredForTest = turnOnce } else { model.jumpBackForTest = { turnOnce($0?.locations.progression) } }
        await model.go(to: rig.entry)
        try #require(turned, "setup: the page turned during the landing")
        try await settled()
        try await expectHeadingOnPage(host)
        let saved = try #require(model.keptPlace, "his jump was kept")
        #expect(saved.href.string.hasSuffix("909196632077550380_1342-h-9.htm.html"), "the place kept is in \(saved.href.string)")
        let kept = try #require(model.keeper.anchor), range = await host.pageRange(), shown = try #require(range)
        #expect(shown.contains(ReadingAnchor(href: kept.href, progression: kept.progression, text: nil)), "his anchor, at \(kept.progression), is off the page he ends on")
    }

    nonisolated enum Way: String, CaseIterable { case contents, link, search, highlight }
    /// anyhoo#1535, anyhoo#1565: he picks the chapter on a spread, in Contents, by a link in the book or by its words, its heading on the right-hand page, and then goes to one page: that page
    /// has the heading, and it is his place. So does the one page the book opens on if he closes it on the spread.
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: [CGSize(width: 951, height: 607), CGSize(width: 1180, height: 560)], Way.allCases)
    func aHeadingPickedOnASpreadIsOnTheOnePageAfterIt(spread: CGSize, way: Way) async throws {
        let name = "jump-spread-\(Int(spread.width))-\(way)"
        let first = try await LastResortHostTests.rig(name)
        try await pick(first, on: spread, way)
        try await turn(first, to: Self.upright)
        try #require(!first.host.showsTwoPages, "setup: one page")
        try await expectHeadingOnPage(first.host)
        let saved = try #require(first.model.keptPlace, "his place was kept"), range = await first.host.pageRange(), shown = try #require(range)
        #expect(shown.contains(ReadingAnchor(href: shown.href, progression: saved.locations.progression ?? -1, text: nil)),
                "the place kept, at \(saved.locations.progression ?? -1), is off the page he is on (\(shown.start)..\(shown.end))")
        #expect(saved.text.highlight != nil)
        first.model.close()
        first.window.isHidden = true
    }

    /// anyhoo#1565: closed on that spread, the book opens on one page at the heading, and on two at the same spread.
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: [Way.contents, .highlight])
    func aHeadingPickedOnASpreadIsOnTheOnePageTheBookOpensOn(way: Way) async throws {
        let name = "reopen-spread-\(way)", spread = CGSize(width: 951, height: 607)
        let first = try await LastResortHostTests.rig(name)
        try await pick(first, on: spread, way)
        let saved = try #require(first.app.library.book(name)?.locatorJSON)
        first.model.close()
        first.window.isHidden = true

        let second = try await LastResortHostTests.rig(name, reopening: first.app)
        defer { second.model.close(); second.window.isHidden = true }
        try await Task.sleep(for: .seconds(3))
        try #require(!second.host.showsTwoPages, "setup: one page")
        try await expectHeadingOnPage(second.host)
        try await turn(second, to: spread)
        try await expectHeadingOnPage(second.host)
        let left = await second.host.currentAnchor()?.0.text, place = try Locator(jsonString: saved)
        #expect(left == place.text.highlight.map(ReaderJS.normalize), "the spread begins with other words")
        #expect(second.app.library.book(name)?.locatorJSON == saved, "opening it moved his place")
    }

    private func turn(_ rig: LastResortHostTests.Rig, to size: CGSize) async throws {
        let model = rig.model, host = rig.host
        model.updateLayout(ReaderLayoutResolver.resolve(LayoutInput(containerSize: size)), reason: .rotation)
        rig.window.frame = CGRect(origin: .zero, size: size)
        rig.window.rootViewController?.view.frame = rig.window.bounds
        host.view.frame = rig.window.bounds
        rig.window.layoutIfNeeded()
        _ = await Self.waitFor(30) { model.keeper.reflowing == nil && !host.isLoadingChapter }
        try await Task.sleep(for: .seconds(3))
        _ = await Self.waitFor(30) { model.keeper.reflowing == nil && !host.isLoadingChapter }
    }

    /// He picks the chapter on a spread, its heading on the right-hand page.
    private func pick(_ rig: LastResortHostTests.Rig, on spread: CGSize, _ way: Way) async throws {
        let model = rig.model, host = rig.host
        try await turn(rig, to: spread)
        try #require(host.showsTwoPages, "setup: two pages")
        _ = await model.captureAnchor()
        switch way {
        case .contents: await model.go(to: rig.entry)
        case .link: await model.follow(rig.entry.link)
        case .search, .highlight:
            // Its words as the book has them, read on a first visit.
            await model.go(to: rig.entry)
            try await Task.sleep(for: .seconds(2))
            let read = await host.place(of: .element("pgepubid00295"), near: 0), heading = try #require(read)
            let words = try #require(heading.words, "setup: the heading's words are only there")
            let file = try #require(host.navigator.currentLocation)
            _ = await model.go(toProgression: 0.05, rememberBack: true)
            try await Task.sleep(for: .seconds(2))
            await model.go(to: Locator(href: file.href, mediaType: file.mediaType, locations: .init(progression: heading.p),
                                       text: .init(highlight: words)), rememberBack: true, markingTheMatch: way == .search)
        }
        try await Task.sleep(for: .seconds(3))
        try await expectHeadingOnPage(host)
        let found = await host.progression(ofFragment: "pgepubid00295"), heading = try #require(found)
        let screen = try #require(host.screenNow())
        try #require(heading >= (screen.scrollLeft + screen.viewportWidth / 2) / screen.scrollWidth, "setup: the heading is on the right-hand page")
    }
}
