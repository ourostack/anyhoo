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
        if stays { return true }
        if landsAtOnce {
            if namesLate { shown = locator } else { currentLocation = locator }
            return true
        }
        return await withCheckedContinuation { held.append($0) }
    }
    func go(his locator: Locator, path: RefusedJumpCounts.Path, limit: Duration) async -> RefusedJumps.Outcome {
        await go(to: locator) ? .taken : .refused
    }
    func go(to link: ReadiumShared.Link) async {}
    /// Later sends are taken, and the page stays where it is.
    var stays = false
    /// A send shows its page at once, and Readium names the page before it until `name`.
    var namesLate = false
    private(set) var shown: Locator?
    func name() { (currentLocation, shown) = (shown ?? currentLocation, nil) }
    /// Later sends land at once, with no `land`.
    var landsAtOnce = false
    func go(his link: ReadiumShared.Link, path: RefusedJumpCounts.Path, limit: Duration) async -> RefusedJumps.Outcome {
        await withCheckedContinuation { held.append($0) } ? .taken : .refused
    }
    /// Where a Contents entry's element is on the page as laid out now, and whether that is in the reader's columns yet.
    var element: Double?
    var inColumns = true
    private(set) var elementReads = 0
    /// The page has stopped answering: a read of the element never comes back until the test ends.
    var silent = false
    private(set) var unanswered: [CheckedContinuation<Void, Never>] = []
    func answerAll() { silent = false; unanswered.forEach { $0.resume() }; unanswered = [] }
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
    var lookedForWords: [ReadingAnchor] = []
    /// Runs once, in the middle of the next look for his words, and whether the look may still move the page after it.
    var duringALook: (() -> Void)?
    private(set) var lookGoesOn: Bool?
    func keepWordsOnPage(_ anchor: ReadingAnchor, placing: Bool, stillWanted: @escaping @MainActor () -> Bool) async -> VisibleRange? {
        lookedForWords.append(anchor)
        if let during = duringALook {
            duringALook = nil
            during()
            lookGoesOn = stillWanted()
        }
        return await visibleRange()
    }
    /// Its chapter has loaded: the jump comes back on its place.
    func land(naming here: Locator? = nil) {
        currentLocation = here ?? sent.last
        held.removeFirst().resume(returning: true)
    }
    /// The file on screen, when the page says.
    var screen: ScreenNow?
    func screenNow() -> ScreenNow? { screen }
    var isLoadingChapter = false
    /// The chapter file in view, shown or still loading, when the page says.
    var chapterInView: String?
    func show(_ file: Locator) { screen = ScreenNow(path: file.href.string, scrollLeft: 0, scrollWidth: 1000, viewportWidth: 100) }
    /// As Readium's go returns: its location still names the page he left.
    func landUnnamed() { held.removeFirst().resume(returning: true) }
    func refuse() { held.removeFirst().resume(returning: false) }

    /// The number first: words are found on a page by their opening ones, so two pages opening alike pass for one.
    private func words(_ here: Locator) -> String { "\(here.locations.progression ?? -1) is where these words are in \(here.href.string)" }
    func visibleRange() async -> VisibleRange? {
        guard let here = shown ?? currentLocation else { return nil }
        let start = here.locations.progression ?? 0
        return VisibleRange(href: here.href.string, start: start, end: min(1, start + 0.03), text: words(here))
    }
    /// The page he left still answers, though Readium names the new one.
    var leftPageAnswers = false
    func pageRange() async -> VisibleRange? { leftPageAnswers ? nil : await visibleRange() }
    func progression(of quote: String) async -> Double? { currentLocation?.locations.progression }
    /// Reads of the page's first words.
    private(set) var wordReads = 0
    /// Where words asked for are on the page as laid out now, and the words asked for, in order.
    var wordsAt: [Double] = []
    private(set) var quotes: [String] = []
    func progressions(of quote: String) async -> [Double]? { quotes.append(quote); return wordsAt }
    /// The page's first words are slow to be read, until `answerWords`.
    var holdWords = false
    private(set) var wordsHeld: [CheckedContinuation<Void, Never>] = []
    func answerWords() { holdWords = false; wordsHeld.forEach { $0.resume() }; wordsHeld = [] }
    /// The words of one held read, by the order they were asked for in.
    func answer(_ read: Int) { wordsHeld.remove(at: read).resume() }
    /// A page with no words to read, such as a picture's.
    var wordless = false
    /// A held read's words are those of the page as it was asked, not as it is answered.
    var readsAsAsked = false
    func currentAnchor() async -> (ReadingAnchor, Locator)? {
        wordReads += 1
        if wordless { return nil }
        let asked = currentLocation
        if holdWords { await withCheckedContinuation { wordsHeld.append($0) } }
        guard let named = readsAsAsked ? asked : shown ?? currentLocation else { return nil }
        let here = named.copy(locations: { $0.progression = self.firstWords ?? $0.progression })
        return (ReadingAnchor(href: here.href.string, progression: here.locations.progression ?? 0, text: words(here)),
                here.copy(text: { $0 = Locator.Text(highlight: self.words(here)) }))
    }
}

/// anyhoo#1476: he picks a chapter, and turns the iPad while it still loads. The place the layout change keeps was the
/// page before the jump, so it came back once the chapter had shown, and was saved as his. A restore never puts back the
/// page he asked to leave, whether the jump lands before it, during it or after it.
@MainActor @Suite(.serialized) struct JumpUnderReflowTests {
    private func open(jumpBeat: (() async -> Void)? = nil, at total: Double = 0.2, sync: StubSync = StubSync()) async throws -> (ReaderModel, HeldJumpPage, AppModel) {
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "jump-reflow-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let found = await ReaderSyncTests.locate(publication, total)
        let opening = try #require(found)
        let page = HeldJumpPage(at: opening)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page, jumpBeat: jumpBeat)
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

    nonisolated enum Named: String, CaseIterable { case duringTheLayout, afterIt }
    /// A refused Contents entry is sent again, so it has no case of its own.
    nonisolated enum InHisChapter: String, CaseIterable { case placeLands, placeRefused, linkLands, linkRefused, linkNamedFirst, entryLands }
    /// A jump within his chapter, still out as he turns the iPad: the layout names the page he is leaving, at its new
    /// boundary, and that is never the jump's place (anyhoo#1502). Landed, its own page is saved; refused, his words are.
    @Test(.timeLimit(.minutes(1)), arguments: Named.allCases, InHisChapter.allCases)
    func aLayoutReportOfThePageAJumpInHisChapterLeavesIsNotItsPlace(_ named: Named, _ kind: InHisChapter) async throws {
        let lands = kind != .placeRefused && kind != .linkRefused
        let (model, page, app) = try await open()
        defer { model.close() }
        let here = try #require(page.currentLocation)
        let at = try #require(here.locations.progression)
        // Off his boundary, so the opening is known to be kept with its words.
        await model.captureAnchor()
        let before = savedPlace(app)
        let to = at > 0.5 ? at - 0.4 : at + 0.4
        let target = here.copy(locations: { $0.progression = to; $0.position = nil })
        let boundary = here.copy(locations: { $0.progression = max(0, at - 0.01); $0.position = nil })
        // Reports past the time in which any report is the layout's.
        model.reflowReportWindow = 0
        page.element = to
        // The link's name isn't in the file, so only the screen tells how much of it a page holds.
        page.screen = ScreenNow(path: here.href.string, scrollLeft: boundary.locations.progression! * 10_000, scrollWidth: 10_000, viewportWidth: 300)
        let link = ReadiumShared.Link(href: "\(here.href.string)#partway", mediaType: .xhtml)
        let jump = Task {
            switch kind {
            case .placeLands, .placeRefused: await model.go(to: target, rememberBack: true)
            case .linkLands, .linkRefused, .linkNamedFirst: await model.follow(link)
            case .entryLands: await model.go(to: TOCEntry(id: 902, title: "Partway", level: 0, link: link, progression: 0.4))
            }
        }
        try await until { page.out == 1 }
        try #require(page.out == 1, "setup: the jump is out")
        page.landsAtOnce = true
        beginReflow(model)
        page.currentLocation = boundary
        if named == .duringTheLayout { await model.locationDidChange(boundary) }
        _ = startRestore(model)
        if named == .afterIt { await model.locationDidChange(boundary) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(savedPlace(app)?.locations.progression == before?.locations.progression, "the page he is leaving was saved with the jump still out")
        if lands {
            page.screen = ScreenNow(path: here.href.string, scrollLeft: to * 10_000, scrollWidth: 10_000, viewportWidth: 300)
            if kind == .linkNamedFirst {
                // The link's page is up and named, and its go may never return: nothing else would save it.
                page.currentLocation = target
                await model.locationDidChange(target)
                try await until { savedPlace(app)?.locations.progression == to }
                #expect(savedPlace(app)?.locations.progression == to, "the link's own page wasn't saved with its go still out")
            }
            page.land(naming: target)
            await model.locationDidChange(target)
        } else {
            page.refuse()
        }
        await jump.value
        if lands { try await until { savedPlace(app)?.locations.progression == to } }
        try await Task.sleep(for: .milliseconds(600))
        let saved = savedPlace(app)
        if lands {
            #expect(saved?.locations.progression == to, "the page he left was saved as the jump's: \(saved?.locations.progression ?? -1), left \(at), asked for \(to)")
        } else {
            #expect(saved?.locations.progression == before?.locations.progression && saved?.text.highlight == before?.text.highlight,
                    "a refused jump changed his place from \(before?.locations.progression ?? -1) to \(saved?.locations.progression ?? -1)")
        }
    }

    /// Readium still names a page he has left as he follows a link, and the link goes to just before that page: the link's
    /// own page is saved, not taken for the page he left (anyhoo#1502).
    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func aLinkFromAPageReadiumHasntNamedYetIsSavedOnItsOwnPage(overtakes: Bool) async throws {
        let (model, page, app) = try await open()
        defer { model.close() }
        let named = try #require(page.currentLocation)
        let at = try #require(named.locations.progression)
        try #require(at > 0.01, "setup: a page before the one Readium names")
        await model.captureAnchor()
        model.reflowReportWindow = 0
        func show(_ at: Double) { page.screen = ScreenNow(path: named.href.string, scrollLeft: at * 10_000, scrollWidth: 10_000, viewportWidth: 300) }
        var first: Task<Void, Never>?
        if overtakes {
            // A jump to another chapter from that page, while it was still on screen, hasn't come back.
            show(at)
            let other = try #require(model.publication.readingOrder.last { !ContentsIndex.sameResource($0.url().string, named.href.string) })
            first = Task { await model.follow(other) }
            try await until { page.out == 1 }
            await model.locationDidChange(named)
        }
        show(at > 0.5 ? at - 0.4 : at + 0.4)
        let jump = Task { await model.follow(ReadiumShared.Link(href: "\(named.href.string)#partway", mediaType: .xhtml)) }
        let out = overtakes ? 2 : 1
        try await until { page.out == out }
        try #require(page.out == out, "setup: the link is out")
        page.landsAtOnce = true
        beginReflow(model)
        _ = startRestore(model)
        let its = named.copy(locations: { $0.progression = at - 0.01; $0.position = nil })
        show(at - 0.01)
        page.currentLocation = its
        await model.locationDidChange(its)
        try await until { savedPlace(app)?.locations.progression == at - 0.01 }
        #expect(savedPlace(app)?.locations.progression == at - 0.01, "the link's page was taken for the page he left")
        if overtakes { page.refuse() }
        page.land(naming: its)
        await first?.value
        await jump.value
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

    /// He swipes, jumps, and turns the iPad with the jump out, and the jump never goes: the words of the page he swiped to are
    /// put back, not those of the page before it, whichever comes first, the restore or the jump's end (anyhoo#1552).
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aSwipeReportedDuringAJumpThatNeverGoesIsPutBackAfterATurn(_ restoreFirst: Bool) async throws {
        let (model, page, app) = try await open()
        defer { model.close() }
        let old = try #require(page.currentLocation)
        let swiped = old.copy(locations: { $0.progression = ($0.progression ?? 0) + 0.05 })
        model.noteInteraction()
        page.currentLocation = swiped
        let (jump, _) = try await jump(model, page)
        let readsBefore = page.wordReads
        await model.locationDidChange(swiped)
        try await until { page.wordReads > readsBefore }
        for _ in 0..<20 { await Task.yield() }
        beginReflow(model)
        if restoreFirst { #expect(startRestore(model) == nil) }
        // The new layout's page starts a little before his words.
        page.currentLocation = swiped.copy(locations: { $0.progression = ($0.progression ?? 0) - 0.01 })
        page.refuse()
        await jump.value
        if restoreFirst {
            try await until { !page.lookedForWords.isEmpty }
            #expect(page.lookedForWords.last?.progression == swiped.locations.progression, "the page before his swipe was put back")
        } else {
            #expect(startRestore(model)?.progression == swiped.locations.progression, "the restore puts back the page before his swipe")
        }
        #expect(model.keeper.anchor?.progression == swiped.locations.progression, "the next layout change would lose his swipe")
        #expect(savedPlace(app)?.locations.progression == swiped.locations.progression, "his swipe wasn't kept")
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

    nonisolated enum Return: String, CaseIterable { case pageKept, spotReported, leftTwice, movedOn }
    /// The app goes inactive as a link's page, its heading on the right-hand side, waits to be kept: the target written then
    /// has no words, and drops the heading. Back on that page, a reopen on one page still has it; on another page, it doesn't
    /// (#1561).
    @Test(.timeLimit(.minutes(1)), arguments: Return.allCases) func aLinksHeadingOutlivesAnInactiveMoment(_ how: Return) async throws {
        let (model, page, app) = try await open()
        defer { model.close() }
        let (entry, file) = try await entry(model, page)
        let start = file.copy(locations: { $0.progression = 0 }), id = ReaderSyncTests.frankenstein.fastHash
        model.linksPlaceGraceLooks = .max
        (page.element, page.firstWords, page.showsTwoPages) = (0.2, 0.15, true)
        page.picked = PickedFound(p: 0.2, words: Self.pickedWords)
        let jump = Task { await model.follow(entry.link) }
        try await until { page.out == 1 }
        if how == .leftTwice {
            await model.chosenEntryRead?.value
            await model.keepOwedPlace(try #require(model.owedPlaceOnLeaving(), "setup: leaving as it loads owed no place"))
        }
        page.land(naming: start)
        await jump.value
        await model.chosenEntryRead?.value
        await model.locationDidChange(start)
        try await until { app.library.book(id)?.picked != nil }
        try #require(app.library.book(id)?.picked != nil, "setup: the heading was never saved")

        await model.keepOwedPlace(try #require(model.owedPlaceOnLeaving(), "setup: leaving owed no place"))
        try #require(app.library.book(id)?.picked == nil, "setup: leaving kept the heading, so nothing is tested")
        if how == .spotReported || how == .movedOn {
            let at = how == .movedOn ? 0.5 : 0.15
            let spot = file.copy(locations: { $0.progression = at })
            (page.currentLocation, page.firstWords) = (spot, at)
            await model.locationDidChange(spot)
        }
        if how == .movedOn {
            try await until { savedPlace(app)?.text.highlight != nil }
            try #require(savedPlace(app)?.locations.progression == 0.5, "setup: the page he went to was never saved")
            #expect(app.library.book(id)?.picked == nil, "a reopen on one page would go back to a heading he has left")
            return
        }
        // The page shows the heading, so the link's page is kept, as it is about two seconds after the link.
        page.screen = ScreenNow(path: file.href.string, scrollLeft: 1500, scrollWidth: 10_000, viewportWidth: 500)
        model.linksPlaceGraceLooks = 2
        try await until { app.library.book(id)?.picked != nil }
        let picked = try #require(app.library.book(id)?.picked, "a reopen on one page would show the page before the heading")
        #expect(picked.isBeside(app.library.book(id)?.locatorJSON))
        #expect(try Locator(jsonString: picked.locatorJSON).locations.progression == 0.2)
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
        page.holdWords = true
        model.noteInteraction()
        page.currentLocation = left
        let report = Task { await model.locationDidChange(left) }
        try await until { !page.wordsHeld.isEmpty }
        model.close()
        let saved = app.library.book(id)
        page.answerWords()
        await report.value
        #expect(savedPlace(app)?.locations.progression == 0.15)
        #expect(saved?.picked == nil, "a reopen would show what he picked before")
    }

    nonisolated enum Arrival: String, CaseIterable { case fileStillLoading, namedAtItsStart, notLaidOutYet }
    /// A link's jump is back while its chapter still loads, or before the chapter is laid out: its heading is found once the
    /// chapter is on the page, and folding shows it.
    @Test(.timeLimit(.minutes(1)), arguments: Arrival.allCases) func aLinksHeadingInASlowChapterIsWhatOnePageShows(_ arrival: Arrival) async throws {
        let (model, page, _) = try await open()
        defer { model.close() }
        let (entry, loaded) = try await entry(model, page)
        // Else a page named only at its file's start is read after two seconds anyway.
        model.linksPlaceGraceLooks = .max
        let file = arrival == .namedAtItsStart ? loaded.copy(locations: { $0.progression = 0 }) : loaded
        page.showsTwoPages = true
        let jump = Task { await model.follow(entry.link) }
        try await until { page.out == 1 }
        if arrival == .notLaidOutYet { page.firstWords = 0.15 }
        page.land(naming: arrival == .notLaidOutYet ? file : page.currentLocation)
        await jump.value
        if arrival == .notLaidOutYet {
            try await until { page.elementReads > 0 }
        } else {
            (page.currentLocation, page.firstWords) = (file, 0.15)
        }
        page.element = 0.2
        let readsBefore = page.elementReads
        await model.locationDidChange(file)
        try await until { page.elementReads > readsBefore }
        try #require(page.elementReads > readsBefore, "the chapter's words weren't taken as it was named")
        for _ in 0..<20 { await Task.yield() }
        try #require(model.keeper.anchor?.progression == 0.15, "setup: his words are the left page's")
        page.showsTwoPages = false
        beginReflow(model)
        #expect(startRestore(model)?.progression == 0.2, "folding puts back the page before the heading")
    }

    /// He folds while the link's chapter is still taking its columns: its heading is found in the one page.
    @Test(.timeLimit(.minutes(1))) func aLinksHeadingIsFoundWhenHeFoldsBeforeItsChapterIsLaidOut() async throws {
        let (model, page, _) = try await open()
        defer { model.close() }
        let (entry, file) = try await entry(model, page)
        (page.element, page.inColumns, page.showsTwoPages) = (0.2, false, true)
        let jump = Task { await model.follow(entry.link) }
        try await until { page.out == 1 }
        page.land(naming: file)
        try await until { model.hisJumpsBack == 1 }
        try await Task.sleep(for: .milliseconds(100))
        page.showsTwoPages = false
        beginReflow(model)
        await jump.value
        try await until { page.elementReads > 0 }
        for _ in 0..<20 { await Task.yield() }
        #expect(startRestore(model)?.progression == 0.2, "folding doesn't show the heading")
    }

    nonisolated enum Found: String, CaseIterable {
        case onAnotherPage, namedLate, beforeItsWordsAreTaken, asTheLinkEnds, oldWordsReadLast, thenSwipedOff
        case swipedOffBeforeItsSave, swipedIntoALoadingChapter, swipedToTheNextTwoPages, swipedAndFoldedAtOnce, onAPageWithNoWords, whileThePageLeftAnswers
        case onThePageShown, afterHisTurn, afterATap, tooLate
        var isSwipedOffFirst: Bool { [.swipedOffBeforeItsSave, .swipedIntoALoadingChapter, .swipedToTheNextTwoPages, .swipedAndFoldedAtOnce].contains(self) }
        var isGoneTo: Bool { ![.onThePageShown, .afterHisTurn, .afterATap, .tooLate].contains(self) }
    }
    /// He folds before the link's chapter can say where its heading is, and it can only once the restore has given way: the
    /// page goes on to the heading and is saved there, but not if it shows it already, once he has turned the page or tapped
    /// it, or so late that he is reading (anyhoo#1543).
    @Test(.timeLimit(.minutes(1)), arguments: Found.allCases) func aLinksHeadingFoundOnlyAfterTheFoldIsGoneTo(_ found: Found) async throws {
        let (model, page, app) = try await open()
        defer { model.close() }
        model.lateHeadingLimit = found == .tooLate ? .zero : .seconds(30)
        if found == .thenSwipedOff || found.isSwipedOffFirst {
            model.setPreferences { $0.pageTurn = .slide }
            model.reflowReportWindow = 0
        }
        let (entry, file) = try await entry(model, page)
        page.showsTwoPages = true
        let jump = Task { await model.follow(entry.link) }
        try await until { page.out == 1 }
        page.land(naming: file)
        try await until { model.hisJumpsBack == 1 }
        page.showsTwoPages = false
        beginReflow(model)
        if found == .beforeItsWordsAreTaken || found == .swipedAndFoldedAtOnce {
            await jump.value
            page.holdWords = true
        }
        try #require(startRestore(model) == nil, "setup: the restore knew the heading's place")
        (page.landsAtOnce, page.namesLate) = (true, found == .namedLate)
        let sent = page.sent.count
        switch found {
        case .asTheLinkEnds, .oldWordsReadLast:
            // The link itself is still looking, and then its page's words are slow to be read.
            let reads = page.elementReads
            try await until { page.elementReads > reads + 1 }
            (page.holdWords, page.readsAsAsked) = (true, true)
            page.element = 0.2
            try await until { !page.wordsHeld.isEmpty }
            if found == .oldWordsReadLast { page.holdWords = false }
            try await until { page.sent.count > sent }
            #expect(page.sent.count > sent, "the page waited for its words before it went")
            if found == .oldWordsReadLast {
                try await until { savedPlace(app)?.locations.progression == 0.2 }
                try #require(!page.wordsHeld.isEmpty, "setup: no read of the page before was still out")
            }
            page.answerWords()
            await jump.value
        case .beforeItsWordsAreTaken:
            page.element = 0.2
            try await until { page.sent.count > sent }
            page.answerWords()
        case .swipedAndFoldedAtOnce:
            // No words are taken before the heading is found: the link's jump is still the one a fold would go to.
            break
        default:
            await jump.value
            await model.captureAnchor()
            try #require(model.keeper.anchor?.progression == 0.05, "setup: the words of the page the fold left him on weren't taken")
        }
        if found == .afterHisTurn {
            page.currentLocation = file.copy(locations: { $0.progression = 0.1 })
            model.userTurnedPage()
            await model.turnLook?.value
        } else if found == .afterATap {
            // The tap for the controls, up and down again, clears its touch.
            model.noteInteraction()
            model.controlsTapped(visible: true)
            model.controlsTapped(visible: false)
        }
        if found == .whileThePageLeftAnswers {
            // Readium names the link's file, and the one before still answers, with an element of the same name.
            (page.leftPageAnswers, page.element) = (true, 0.3)
            await model.captureAnchor()
            try await Task.sleep(for: .milliseconds(600))
            #expect(page.sent.count == sent, "the page went to where the heading is in another chapter")
            page.leftPageAnswers = false
        }
        page.wordless = found == .onAPageWithNoWords
        page.element = found == .onThePageShown ? 0.06 : 0.2
        guard found.isGoneTo else {
            // Words taken start the search again.
            await model.captureAnchor()
            try await Task.sleep(for: .milliseconds(800))
            #expect(page.sent.count == sent, "the page moved under him")
            return
        }
        if found == .thenSwipedOff {
            page.holdWords = true
            try await until { page.currentLocation?.locations.progression == 0.2 && !page.wordsHeld.isEmpty }
            try #require(!page.wordsHeld.isEmpty, "setup: the heading's page wasn't being read")
            var writing = false, holds = true
            model.placeWriteWait = {
                writing = true
                while holds { try? await Task.sleep(for: .milliseconds(10)) }
            }
            page.screen = ScreenNow(path: file.href.string, scrollLeft: 200, scrollWidth: 1000, viewportWidth: 100)
            model.noteInteraction()
            model.noteDrag()
            page.answerWords()
            try await until { writing }
            try #require(writing, "setup: the heading's page wasn't being saved")
            // Readium reports his swipe during that save.
            page.currentLocation = file.copy(locations: { $0.progression = 0.25 })
            let swipe = Task { await model.locationDidChange(file.copy(locations: { $0.progression = 0.25 })) }
            try await Task.sleep(for: .milliseconds(100))
            holds = false
            await swipe.value
            try await until { savedPlace(app)?.locations.progression == 0.25 }
            #expect(savedPlace(app)?.locations.progression == 0.25, "the page he swiped to wasn't saved")
            return
        }
        if found.isSwipedOffFirst {
            page.holdWords = true
            try await until { page.currentLocation?.locations.progression == 0.2 && !page.wordsHeld.isEmpty }
            try #require(!page.wordsHeld.isEmpty, "setup: the heading's page wasn't being read")
            // The words of the page the fold left him on can be the ones out so far.
            if found == .swipedAndFoldedAtOnce { try await Task.sleep(for: .milliseconds(200)) }
            // The screen is on the next page, or can't be read as a chapter loads, and Readium hasn't said so yet.
            page.screen = found == .swipedIntoALoadingChapter ? nil : ScreenNow(path: file.href.string, scrollLeft: 300, scrollWidth: 1000, viewportWidth: 100)
            model.noteInteraction()
            model.noteDrag()
            if found == .swipedToTheNextTwoPages || found == .swipedAndFoldedAtOnce {
                // Its words are the ones read.
                page.showsTwoPages = true
                page.currentLocation = file.copy(locations: { $0.progression = 0.3 })
            }
            page.answerWords()
            try await Task.sleep(for: .milliseconds(300))
            #expect(savedPlace(app)?.locations.progression != 0.2, "the page he had swiped off was saved")
            if found == .swipedAndFoldedAtOnce {
                try await until { model.keeper.anchor?.progression == 0.3 }
                try #require(model.keeper.anchor?.progression == 0.3, "setup: the words of the page he swiped to weren't taken")
                // Before Readium's report, and before the wait for a swipe that springs back is over.
                page.showsTwoPages = false
                beginReflow(model)
                #expect(startRestore(model)?.progression == 0.3, "the fold took him back to the heading he had swiped off")
                return
            }
            page.currentLocation = file.copy(locations: { $0.progression = 0.3 })
            await model.locationDidChange(file.copy(locations: { $0.progression = 0.3 }))
            try await Task.sleep(for: .milliseconds(300))
            #expect(savedPlace(app)?.locations.progression == 0.3, "the page he swiped to wasn't saved")
            // Past the wait for a swipe that springs back.
            try await Task.sleep(for: .seconds(2))
            page.showsTwoPages = false
            beginReflow(model)
            #expect(startRestore(model)?.progression == 0.3, "the fold took him back to the heading he had swiped off")
            return
        }
        if found == .namedLate {
            try await until { page.shown != nil }
            try await Task.sleep(for: .milliseconds(200))
            page.name()
        }
        try await until { savedPlace(app)?.locations.progression == 0.2 }
        #expect(page.sent.last?.locations.progression == 0.2, "the page stayed before the heading")
        #expect(savedPlace(app)?.locations.progression == 0.2, "the heading's page wasn't saved")
        #expect(model.keeper.anchor?.progression == 0.2, "the next layout change would put back the page before the heading")
        if found == .onAPageWithNoWords {
            // With words, its place in the book is the page's own, and this page's places have none.
            let kept = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
            #expect(kept.totalProgression > 0, "the book was saved as at its start")
        }
    }

    nonisolated enum NeverShown: String, CaseIterable { case sentButStayed, foundTooLateOnTwoPages, foundUnderTheNextLayout }
    /// The page never showed the heading, so no later layout change takes him there (anyhoo#1543).
    @Test(.timeLimit(.minutes(1)), arguments: NeverShown.allCases) func aHeadingThePageNeverShowedIsNotWhereTheNextFoldGoes(_ how: NeverShown) async throws {
        let (model, page, _) = try await open()
        defer { model.close() }
        let tooLate = how == .foundTooLateOnTwoPages, underTheNext = how == .foundUnderTheNextLayout
        model.lateHeadingLimit = tooLate ? .zero : .seconds(30)
        let (entry, file) = try await entry(model, page)
        page.showsTwoPages = tooLate
        let jump = Task { await model.follow(entry.link) }
        try await until { page.out == 1 }
        page.land(naming: file)
        try await until { model.hisJumpsBack == 1 }
        beginReflow(model)
        try #require(startRestore(model) == nil, "setup: the restore knew the heading's place")
        if underTheNext {
            // The words of the page it left him on are still being read as the next layout change begins.
            page.holdWords = true
            for _ in 0..<3 where page.wordsHeld.isEmpty { try await until { !page.wordsHeld.isEmpty } }
            try #require(!page.wordsHeld.isEmpty, "setup: the page's words weren't being read")
            beginReflow(model)
            let reads = page.elementReads
            page.element = 0.2
            try await until { page.elementReads > reads + 1 }
            try #require(page.elementReads > reads + 1, "setup: the heading wasn't looked for")
            model.noteInteraction()
            #expect(startRestore(model)?.progression != 0.2, "the restore took him to a heading he never saw")
            page.answerWords()
            return await jump.value
        }
        await jump.value
        await model.captureAnchor()
        try #require(model.keeper.anchor?.progression == 0.05, "setup: the words of the page the layout left him on weren't taken")
        page.stays = true
        let sent = page.sent.count, reads = page.elementReads
        page.element = 0.2
        try await until { tooLate ? page.elementReads > reads + 1 : page.sent.count > sent }
        try #require(tooLate ? page.elementReads > reads + 1 : page.sent.count > sent, "setup: the heading wasn't found")
        if !tooLate { model.noteInteraction() }
        try await Task.sleep(for: .milliseconds(600))
        page.showsTwoPages = false
        beginReflow(model)
        #expect(startRestore(model)?.progression == 0.05, "the fold took him to a heading he never saw")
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

    nonisolated enum Kind: String, CaseIterable { case back, bookmark, highlight, link, swapped }

    /// The words he jumped to, or the element, are a little further on in the layout he turned to: the restore puts back
    /// the page they are on, not the number they had before (anyhoo#1503).
    @Test(.timeLimit(.minutes(1)), arguments: Kind.allCases) func aTurnRightAfterAJumpFindsItsPlaceAgain(_ kind: Kind) async throws {
        let (model, page, _) = try await open()
        defer { model.close() }
        let first = try #require(page.currentLocation), firstWords = try #require(model.keeper.anchor?.text)
        if kind == .back {
            let (jump, target) = try await jump(model, page)
            page.land()
            await model.locationDidChange(target)
            await jump.value
        }
        // The layout change begins as the jump comes back, before its words are taken.
        model.jumpBackForTest = { place in if place != nil, model.keeper.reflowing == nil { self.beginReflow(model) } }
        page.landsAtOnce = true
        let said = "the words he marked further on in the book"
        var words: String?
        switch kind {
        case .back:
            words = firstWords
            await model.goBack()
        case .bookmark:
            words = said
            await model.go(to: try bookmark(saying: said))
        case .highlight:
            words = said
            await model.go(to: first.copy(locations: { $0.progression = 0.5; $0.position = nil }, text: { $0 = Locator.Text(highlight: said) }), rememberBack: true)
        case .link:
            let (entry, file) = try await entry(model, page)
            page.element = 0.05
            let jump = Task { await model.follow(entry.link) }
            try await until { page.out == 1 }
            page.land(naming: file)
            await jump.value
        case .swapped:
            let (jump, target) = try await heldJump(model, page)
            model.landedBySwap(at: target, fragment: "the-heading")
            page.land()
            await jump.value
        }
        let number = try #require(startRestore(model)?.progression, "setup: the restore puts back the jump's place")
        // A place a little on, within the page beside it.
        (page.element, page.wordsAt) = kind == .link || kind == .swapped ? (number + 0.02, []) : (nil, [number + 0.02])
        await model.measureJumpAgain(stillWanted: { true })
        #expect(model.keeper.anchor?.progression == number + 0.02, "the restore puts back the number from the layout before")
        if let words { #expect(page.quotes.last == ReaderJS.normalize(words)) }
        // The same words far off in the chapter are not his place, and of two near it neither is surely his.
        if words != nil {
            for others in [{ [$0 > 0.5 ? $0 - 0.4 : $0 + 0.4] }, { [$0 - 0.01, $0 + 0.01] }] as [(Double) -> [Double]] {
                beginReflow(model)
                _ = startRestore(model)
                let at = try #require(model.keeper.anchor?.progression)
                page.wordsAt = others(at)
                await model.measureJumpAgain(stillWanted: { true })
                #expect(model.keeper.anchor?.progression == at, "the restore puts back the same words elsewhere in the chapter")
            }
        }
    }

    /// A link to a note in the chapter he is in, the page's own location still on the page he left as the link lands: the
    /// restore puts back the note's place, or, with the note not found, nothing.
    @Test(.timeLimit(.minutes(1)), arguments: [0.7, nil] as [Double?])
    func aTurnRightAfterALinkNeverPutsBackThePageHeLeft(note: Double?) async throws {
        let (model, page, _) = try await open()
        defer { model.close() }
        let left = try #require(page.currentLocation)
        try #require(left.locations.progression != note)
        page.element = note
        model.jumpBackForTest = { place in
            if place?.locations.progression == note, model.keeper.reflowing == nil { self.beginReflow(model) }
        }
        let jump = Task { await model.follow(ReadiumShared.Link(href: left.href.string + "#note", mediaType: .xhtml)) }
        try await until { page.out == 1 }
        page.landUnnamed()
        await jump.value
        try #require(model.keeper.reflowing != nil, "setup: the turn began as the link came back")
        let putsBack = startRestore(model)
        #expect(putsBack?.progression == note, "the restore puts back \(putsBack?.progression ?? -1); he left \(left.locations.progression ?? -1)")
    }

    /// The link comes back before its chapter has loaded: its place is asked for until the page can say, and never of the page
    /// he left, which has an element of the same name, whichever of the two Readium names (`named`: the new one).
    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func aLinkIntoAChapterStillLoadingIsPlacedOnceItLoads(named: Bool) async throws {
        let (model, page, _) = try await open()
        defer { model.close() }
        let (entry, file) = try await entry(model, page)
        page.element = 0.3
        model.jumpBackForTest = { place in
            if place?.locations.progression != nil, model.keeper.reflowing == nil { self.beginReflow(model) }
        }
        let jump = Task { await model.follow(entry.link) }
        try await until { page.out == 1 }
        page.leftPageAnswers = named
        page.land(naming: named ? file : page.currentLocation)
        try await Task.sleep(for: .milliseconds(200))
        #expect(page.elementReads == 0, "the page he left was asked where the element is")
        page.element = nil
        page.show(file)
        try await until { page.elementReads >= 2 }
        page.element = 0.7
        await jump.value
        try #require(model.keeper.reflowing != nil, "the link's place was never found")
        #expect(startRestore(model)?.progression == 0.7)
    }

    /// The way back is up as soon as the link lands, while its place is still asked for.
    @Test(.timeLimit(.minutes(1))) func theWayBackNeverWaitsForALinksPlace() async throws {
        let (model, page, _) = try await open()
        defer { model.close() }
        let (entry, file) = try await entry(model, page)
        let jump = Task { await model.follow(entry.link) }
        try await until { page.out == 1 }
        page.show(file)
        page.landUnnamed()
        try await until { page.elementReads >= 2 }
        #expect(model.backLocator != nil, "the way back waits for the link's place")
        page.element = 0.7
        await jump.value
        #expect(model.backLocator != nil, "the way back went as the link was placed")
    }

    /// He goes Back as the words of the link's page are read: they are never his place, or the next layout change went there.
    @Test(.timeLimit(.minutes(1))) func wordsOfALinksPageReadAsHeGoesBackAreNotTaken() async throws {
        let (model, page, _) = try await open()
        defer { page.answerWords(); model.close() }
        let (entry, file) = try await entry(model, page)
        let jump = Task { await model.follow(entry.link) }
        try await until { page.out == 1 }
        page.land(naming: file)
        try await until { page.elementReads >= 2 }
        page.holdWords = true
        page.element = 0.7
        try await until { !page.wordsHeld.isEmpty }
        try #require(!page.wordsHeld.isEmpty, "setup: the words of the link's page are being read")
        let back = Task { await model.goBack() }
        try await until { page.out == 1 }
        try #require(page.out == 1, "setup: Back is on its way")
        page.answerWords()
        await jump.value
        #expect(model.keeper.anchor?.href != file.href.string, "the words of the page Back is leaving were taken")
        page.land()
        await back.value
    }

    /// Scrolled, a page never says where an element is: the restore doesn't wait for it.
    @Test(.timeLimit(.minutes(1))) func aTurnInScrollNeverWaitsForAnElement() async throws {
        let (model, page, app) = try await open()
        defer { model.close() }
        app.preferences.update(model.bookID) { $0.pageTurn = .scroll }
        try #require(model.pageTurn == .scroll)
        let (jump, target) = try await jump(model, page)
        beginReflow(model)
        model.landedBySwap(at: target, fragment: "the-heading")
        page.land()
        await jump.value
        try #require(startRestore(model)?.progression == target.locations.progression, "setup: the restore puts back the jump's place")
        let reads = page.elementReads
        await model.measureJumpAgain(stillWanted: { true })
        #expect(page.elementReads == reads, "the restore asked where the element is \(page.elementReads - reads) times")
    }

    /// The scrubber's place is a number, and stays it.
    @Test(.timeLimit(.minutes(1))) func aTurnRightAfterTheScrubberKeepsItsNumber() async throws {
        let (model, page, _) = try await open()
        defer { model.close() }
        let (jump, target) = try await jump(model, page)
        beginReflow(model)
        page.land()
        await jump.value
        page.wordsAt = [target.locations.progression.map { $0 + 0.02 } ?? 0]
        #expect(startRestore(model)?.progression == target.locations.progression)
        await model.measureJumpAgain(stillWanted: { true })
        #expect(model.keeper.anchor?.progression == target.locations.progression)
        #expect(page.quotes.isEmpty)
    }

    private func heldJump(_ model: ReaderModel, _ page: HeldJumpPage) async throws -> (Task<Void, Never>, Locator) {
        page.landsAtOnce = false
        return try await jump(model, page)
    }

    private func bookmark(saying words: String) throws -> Bookmark {
        var list = BookmarkList()
        _ = list.toggle(at: ReadingAnchor(href: "elsewhere.xhtml", progression: 0.5, text: words),
                        visible: VisibleRange(href: "elsewhere.xhtml", start: 0.5, end: 0.53), title: "", totalProgression: 0.6)
        return try #require(list.items.first)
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

    /// Back from the jump's page, sent and never come back, its reads run out: Back has said it couldn't go. `first` is the
    /// page Back goes to, `words` his on the page he is still on.
    private func aBackThatGaveUp(_ model: ReaderModel, _ page: HeldJumpPage) async throws -> (back: Task<Void, Never>, first: Locator, words: ReadingAnchor) {
        let (back, first, words) = try await aBackStillOut(model, page)
        try await untilBackGivesUp(model)
        return (back, first, words)
    }
    private func aBackStillOut(_ model: ReaderModel, _ page: HeldJumpPage) async throws -> (back: Task<Void, Never>, first: Locator, words: ReadingAnchor) {
        let first = try #require(page.currentLocation)
        let (jump, target) = try await jump(model, page)
        page.land()
        await model.locationDidChange(target)
        await jump.value
        let words = try #require(model.keeper.anchor)
        try #require(words.href == target.href.string && words.text != nil, "setup: his anchor is the jump's page")
        // Its reads don't run out before the test says (`untilBackGivesUp`).
        model.backBeat = { try? await Task.sleep(for: .milliseconds(200)) }
        let back = Task { await model.goBack() }
        try await until { page.out == 1 }
        return (back, first, words)
    }
    /// Back's reads run out.
    private func untilBackGivesUp(_ model: ReaderModel) async throws {
        model.backBeat = { await Task.yield() }
        try await until { !model.isGoingBack }
        try #require(model.backGaveUp, "setup: Back gave up")
    }

    /// Back gave up, so he is still on his page (anyhoo#1504): each layout change after it puts his words back.
    @Test(.timeLimit(.minutes(1))) func aBackThatGaveUpLeavesHisWordsWithTheRestore() async throws {
        let (model, page, app) = try await open()
        defer { model.close() }
        let (back, _, words) = try await aBackThatGaveUp(model, page)
        let savedBefore = savedPlace(app)
        for turn in 1...2 {
            beginReflow(model)
            #expect(startRestore(model) == words, "layout change \(turn) after Back gave up didn't put his words back")
            model.keeper.restoreDidComplete()
            model.reflowDidFinish(visible: await page.visibleRange())
        }
        #expect(savedPlace(app)?.href == savedBefore?.href && savedPlace(app)?.locations.progression == savedBefore?.locations.progression)
        page.refuse()
        await back.value
    }

    /// The Back that gave up comes back after all, once a layout change has put his words back: he is on Back's page, it is
    /// his place, and the next layout change puts that back.
    @Test(.timeLimit(.minutes(1))) func aBackThatLandsAfterItGaveUpStillCounts() async throws {
        let (model, page, app) = try await open()
        defer { model.close() }
        let (back, first, _) = try await aBackThatGaveUp(model, page)
        beginReflow(model)
        _ = startRestore(model)
        model.keeper.restoreDidComplete()
        model.reflowDidFinish(visible: await page.visibleRange())
        page.land()
        await back.value
        try await until { savedPlace(app)?.href == first.href }
        #expect(savedPlace(app)?.href == first.href, "the late Back's page wasn't kept")
        beginReflow(model)
        #expect(startRestore(model)?.href == first.href.string, "the next layout change would undo his late Back")
    }

    /// The Back that gave up lands under a layout change: a restore that starts after it puts back Back's page.
    @Test(.timeLimit(.minutes(1))) func aBackThatLandsUnderALayoutChangeAfterItGaveUpIsPutBack() async throws {
        let (model, page, _) = try await open()
        defer { model.close() }
        let (back, first, _) = try await aBackThatGaveUp(model, page)
        beginReflow(model)
        page.land()
        await back.value
        #expect(startRestore(model)?.href == first.href.string, "the restore puts back the page Back left")
    }

    /// The restore gave way to a Back still on its way, which gives up only then: his words are looked for again, as after a
    /// jump that is refused.
    @Test(.timeLimit(.minutes(1))) func aBackThatGivesUpOnceTheRestoreGaveWayPutsHisWordsBack() async throws {
        let (model, page, app) = try await open()
        defer { model.close() }
        let (back, _, words) = try await aBackStillOut(model, page)
        let savedBefore = savedPlace(app)
        model.reflowReportWindow = 0
        beginReflow(model)
        #expect(startRestore(model) == nil, "setup: the restore gives way to a Back on its way")
        page.lookedForWords = []
        try await untilBackGivesUp(model)
        try await until { !page.lookedForWords.isEmpty }
        #expect(page.lookedForWords.first == words, "his words weren't looked for again once Back gave up")
        // The page he is still on, laid out again, starts a little before them: the layout's, not his move.
        let here = try #require(page.currentLocation)
        let boundary = here.copy(locations: { $0.progression = max(0, ($0.progression ?? 0) - 0.01) })
        page.currentLocation = boundary
        await model.locationDidChange(boundary)
        try await Task.sleep(for: .milliseconds(300))
        #expect(savedPlace(app)?.locations.progression == savedBefore?.locations.progression, "the layout's page boundary was kept as his place")
        #expect(model.keeper.anchor == words)
        page.refuse()
        await back.value
    }

    nonisolated enum Report: String, CaseIterable { case beforeItsGoReturns, afterItsGoReturns }

    /// His jump inside his chapter, sent and past its veil, never back.
    private func aHungJumpInHisChapter(_ model: ReaderModel, _ page: HeldJumpPage, by distance: Double = 0.3) async throws -> (Task<Void, Never>, Locator) {
        let old = try #require(page.currentLocation), at = old.locations.progression ?? 0, before = model.jumpsPastTheVeil
        let target = old.copy(locations: { $0.progression = at > 0.5 ? at - distance : at + distance; $0.position = nil })
        let jump = Task { await model.go(to: target, rememberBack: true) }
        try await until { page.out == 1 && model.jumpsPastTheVeil == before + 1 }
        try #require(page.out == 1 && model.jumpsPastTheVeil == before + 1, "setup: the jump is past its veil")
        return (jump, target)
    }

    /// The same for a link to a spot at or near the start of his chapter (anyhoo#1561).
    private func aHungLinkInHisChapter(_ model: ReaderModel, _ page: HeldJumpPage, landingAt landing: Double) async throws -> (Task<Void, Never>, Locator) {
        let old = try #require(page.currentLocation), before = model.jumpsPastTheVeil
        try #require((old.locations.progression ?? 0) > landing + 0.1, "setup: he is well past the link's spot")
        let target = old.copy(locations: { $0.progression = landing; $0.position = nil })
        page.element = landing
        model.linksPlaceGraceLooks = 0
        let jump = Task { await model.follow(ReadiumShared.Link(href: "\(old.href.string)#chap04", mediaType: .xhtml)) }
        try await until { page.out == 1 && model.jumpsPastTheVeil == before + 1 }
        try #require(page.out == 1 && model.jumpsPastTheVeil == before + 1, "setup: the link's jump is past its veil")
        await model.chosenEntryRead?.value
        return (jump, target)
    }

    /// It hangs, a layout change ends and names his page by its new boundary, and then it lands, Readium's report of it
    /// coming before its go returns or after. The boundary is never his place; the jump's is, and the next layout change
    /// keeps that page.
    @Test(.timeLimit(.minutes(1)), arguments: Report.allCases, [nil, 0.05, 0] as [Double?])
    func aHungJumpThatLandsAfterALayoutChangeIsKept(_ report: Report, linkLandsAt: Double?) async throws {
        let (model, page, app) = try await open(jumpBeat: { await Task.yield() })
        defer { model.close() }
        model.reflowReportWindow = 0
        let words = try #require(model.keeper.anchor), savedBefore = savedPlace(app)?.locations.progression
        let jump: Task<Void, Never>, target: Locator
        if let linkLandsAt {
            (jump, target) = try await aHungLinkInHisChapter(model, page, landingAt: linkLandsAt)
        } else {
            (jump, target) = try await aHungJumpInHisChapter(model, page)
        }
        beginReflow(model)
        let putsBack = startRestore(model)
        #expect(putsBack == words, "the layout change didn't put his words back")
        if putsBack != nil {
            model.keeper.restoreDidComplete()
            model.reflowDidFinish(visible: await page.visibleRange())
        }
        let here = try #require(page.currentLocation)
        let boundary = here.copy(locations: { $0.progression = max(0, ($0.progression ?? 0) - 0.01) })
        page.currentLocation = boundary
        await model.locationDidChange(boundary)
        try await Task.sleep(for: .milliseconds(300))
        #expect(savedPlace(app)?.locations.progression == savedBefore, "the layout's page boundary was kept as his place")
        #expect(model.keeper.anchor == words, "the layout's page boundary took his words")
        let to = target.locations.progression
        if report == .beforeItsGoReturns {
            page.currentLocation = target
            await model.locationDidChange(target)
            #expect(model.keeper.anchor?.progression == to, "the jump's own report was taken for the layout's")
        }
        page.land(naming: target)
        await jump.value
        if report == .afterItsGoReturns { await model.locationDidChange(target) }
        try await until { savedPlace(app)?.locations.progression == to }
        #expect(savedPlace(app)?.locations.progression == to, "the late jump's place wasn't kept")
        beginReflow(model)
        #expect(startRestore(model)?.progression == to, "the next layout change would undo the late jump")
    }

    /// His jump into another chapter, sent and past its veil, never back.
    private func aHungJumpToAnotherChapter(_ model: ReaderModel, _ page: HeldJumpPage, byLink: Bool = false, toASpot: Bool = false, inView: String? = nil) async throws -> (Task<Void, Never>, Locator) {
        let old = try #require(page.currentLocation), before = model.jumpsPastTheVeil
        let found = await ReaderSyncTests.locate(model.publication, 0.6)
        let target = try #require(found)
        try #require(target.href != old.href && (target.locations.progression ?? 0) > 0, "setup: the jump goes partway into another chapter")
        page.chapterInView = inView ?? old.href.string
        let jump = Task {
            if byLink {
                await model.follow(ReadiumShared.Link(href: target.href.string + (toASpot ? "#spot" : ""), mediaType: .xhtml))
            } else {
                await model.go(to: target, rememberBack: true)
            }
        }
        try await until { page.out == 1 && model.jumpsPastTheVeil == before + 1 }
        try #require(page.out == 1 && model.jumpsPastTheVeil == before + 1, "setup: the jump is past its veil")
        return (jump, target)
    }

    /// His jump or link into another chapter never moves the page, and he turns the iPad three times: each time his words
    /// come back, and the page's new boundary is never kept as his place. The trial of build 150 lost them on the first
    /// turn (anyhoo#1504).
    /// `atOnce`: the layout names its page while a report still counts as the restore's own.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true], [false, true])
    func aHungJumpToAnotherChapterKeepsHisWordsThroughLayoutChanges(byLink: Bool, atOnce: Bool) async throws {
        let (model, page, app) = try await open(jumpBeat: { await Task.yield() })
        defer { model.close() }
        model.reflowReportWindow = atOnce ? 60 : 0
        let words = try #require(model.keeper.anchor), savedBefore = savedPlace(app)?.locations.progression
        let (jump, _) = try await aHungJumpToAnotherChapter(model, page, byLink: byLink)
        for turn in 1...3 {
            beginReflow(model)
            let putsBack = startRestore(model)
            #expect(putsBack == words, "layout change \(turn) didn't put his words back")
            guard putsBack != nil else { break }
            model.keeper.restoreDidComplete()
            model.reflowDidFinish(visible: await page.visibleRange())
            let here = try #require(page.currentLocation)
            page.currentLocation = here.copy(locations: { $0.progression = max(0, ($0.progression ?? 0) - 0.01) })
            let looks = page.lookedForWords.count
            await model.locationDidChange(try #require(page.currentLocation))
            try await until { page.lookedForWords.dropFirst(looks).contains(words) }
            #expect(page.lookedForWords.dropFirst(looks).contains(words), "the layout moved once more and his words weren't looked for")
            #expect(model.keeper.anchor == words, "layout change \(turn)'s page boundary took his words")
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(savedPlace(app)?.locations.progression == savedBefore, "a layout's page boundary was kept as his place")
        page.refuse()
        await jump.value
    }

    /// He leaves the app for a moment while the jump hangs, which writes where he was going. Back on his page, no layout change
    /// takes other words for his, and the jump landing late is his place all the same.
    @Test(.timeLimit(.minutes(1))) func leavingForAMomentAsAJumpHangsKeepsHisWords() async throws {
        let (model, page, app) = try await open(jumpBeat: { await Task.yield() })
        defer { model.close() }
        model.reflowReportWindow = 0
        let words = try #require(model.keeper.anchor)
        let (jump, target) = try await aHungJumpToAnotherChapter(model, page)
        for turn in 1...2 {
            await model.keepOwedPlace(try #require(model.owedPlaceOnLeaving(), "setup: leaving owed no place"))
            #expect(savedPlace(app)?.href == target.href, "leaving didn't write where he was going")
            beginReflow(model)
            #expect(startRestore(model) == words, "layout change \(turn) didn't put his words back")
            guard model.keeper.reflowing != nil else { break }
            let here = try #require(page.currentLocation)
            page.currentLocation = here.copy(locations: { $0.progression = max(0, ($0.progression ?? 0) - 0.01) })
            model.keeper.restoreDidComplete()
            model.reflowDidFinish(visible: await page.visibleRange())
            // Past the time a place owed is settled in.
            try await Task.sleep(for: .milliseconds(500))
            #expect(model.keeper.anchor == words, "layout change \(turn)'s page took his words")
        }
        page.chapterInView = target.href.string
        page.currentLocation = target
        page.land(naming: target)
        await jump.value
        await model.locationDidChange(target)
        try await until { model.keeper.anchor?.href == target.href.string }
        beginReflow(model)
        let next = startRestore(model)
        #expect(next?.href == target.href.string && next?.progression == target.locations.progression, "the next layout change would undo the late jump")
    }

    /// The layout changes while the veil is still up, so the restore gives way to the jump. Once the veil lets go with his own
    /// chapter in view his words are looked for, with no other layout change needed; not once the jump's chapter is there.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func hisWordsAreLookedForOnceTheVeilLetsGoOfAHungJump(hisChapterInView: Bool) async throws {
        let held = HeldBeats()
        let (model, page, _) = try await open(jumpBeat: { while held.on { try? await Task.sleep(for: .milliseconds(5)) }; await Task.yield() })
        defer { held.on = false; model.close() }
        model.reflowReportWindow = 0
        let words = try #require(model.keeper.anchor), old = try #require(page.currentLocation), before = model.jumpsPastTheVeil
        let found = await ReaderSyncTests.locate(model.publication, 0.6)
        let target = try #require(found)
        page.chapterInView = old.href.string
        let jump = Task { await model.go(to: target, rememberBack: true) }
        try await until { page.out == 1 }
        try #require(model.jumpsPastTheVeil == before, "setup: the veil is still up")
        beginReflow(model)
        try #require(startRestore(model) == nil, "setup: the restore gives way to the jump")
        if !hisChapterInView { page.chapterInView = target.href.string }
        let looks = page.lookedForWords.count
        held.on = false
        try await until { model.jumpsPastTheVeil == before + 1 }
        try #require(model.jumpsPastTheVeil == before + 1, "setup: the veil let go")
        if hisChapterInView {
            try await until { page.lookedForWords.dropFirst(looks).contains(words) }
            #expect(page.lookedForWords.dropFirst(looks).contains(words), "his words weren't looked for")
        } else {
            try await Task.sleep(for: .milliseconds(300))
            #expect(!page.lookedForWords.dropFirst(looks).contains(words), "his old words were looked for over the chapter he asked for")
        }
        page.refuse()
        await jump.value
    }
    @MainActor private final class HeldBeats { var on = true }

    nonisolated enum AskedMidChange: String, CaseIterable { case veilOutlastsTheChange, veilLetsGoFirst, afterTheRestoreLooked, itsChapterComes }
    /// He asks for the jump while the layout is changing, so the restore gives way to it. It hangs: his words are looked for,
    /// whichever of the veil and the layout change ends first, and the page the layout names next is never his place. Not once
    /// the jump's chapter is there.
    @Test(.timeLimit(.minutes(1)), arguments: AskedMidChange.allCases, [false, true])
    func hisWordsComeBackWhenAJumpAskedMidChangeHangs(_ how: AskedMidChange, inScroll: Bool) async throws {
        let held = HeldBeats()
        let (model, page, app) = try await open(jumpBeat: { while held.on { try? await Task.sleep(for: .milliseconds(5)) }; await Task.yield() })
        defer { held.on = false; model.close() }
        if inScroll {
            model.setPreferences { $0.pageTurn = .scroll }
            await model.captureAnchor()
        }
        model.reflowReportWindow = 0
        let words = try #require(model.keeper.anchor), old = try #require(page.currentLocation), before = model.jumpsPastTheVeil
        let savedBefore = savedPlace(app)?.locations.progression
        let found = await ReaderSyncTests.locate(model.publication, 0.6)
        let target = try #require(found)
        page.chapterInView = old.href.string
        beginReflow(model)
        if how == .afterTheRestoreLooked { model.takeTurnUnderReflow() }
        let jump = Task { await model.go(to: target, rememberBack: true) }
        try await until { page.out == 1 }
        try #require(page.out == 1 && model.jumpsPastTheVeil == before && model.keeper.reflowing != nil, "setup: asked for as the layout changes")
        let looks = page.lookedForWords.count
        if how == .veilLetsGoFirst {
            held.on = false
            try await until { model.jumpsPastTheVeil == before + 1 }
        }
        try #require(startRestore(model) == nil, "setup: the restore gives way to the jump")
        if how == .itsChapterComes { page.chapterInView = target.href.string }
        held.on = false
        try await until { model.jumpsPastTheVeil == before + 1 }
        try #require(model.jumpsPastTheVeil == before + 1, "setup: the veil let go")
        if how == .itsChapterComes {
            try await Task.sleep(for: .milliseconds(300))
            #expect(!page.lookedForWords.dropFirst(looks).contains(words), "his old words were looked for over the chapter he asked for")
            page.land(naming: target)
            await jump.value
            await model.locationDidChange(target)
            try await until { savedPlace(app)?.href == target.href }
            #expect(savedPlace(app)?.href == target.href, "the slow jump isn't his place")
            return
        }
        try await until { page.lookedForWords.dropFirst(looks).contains(words) }
        #expect(page.lookedForWords.dropFirst(looks).contains(words), "his words weren't looked for")
        try await Task.sleep(for: .milliseconds(100))
        let again = page.lookedForWords.count
        let moved = old.copy(locations: { $0.progression = max(0, ($0.progression ?? 0) - 0.01) })
        page.currentLocation = moved
        await model.locationDidChange(moved)
        try await until { page.lookedForWords.dropFirst(again).contains(words) }
        #expect(page.lookedForWords.dropFirst(again).contains(words), "the layout moved once more and his words weren't looked for")
        #expect(model.keeper.anchor == words, "the layout's page took his words")
        #expect(savedPlace(app)?.locations.progression == savedBefore, "the layout's page was kept as his place")
        page.refuse()
        await jump.value
    }

    /// He swiped, asked for the jump mid-change, and it is refused before the swiped page's words are read: the page before
    /// the swipe never comes back over it, though the layout has named the page he swiped to anew.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aRefusedJumpAskedMidChangeLeavesThePageHeSwipedTo(namedAnew: Bool) async throws {
        let (model, page, app) = try await open()
        defer { model.close() }
        model.setPreferences { $0.pageTurn = .slide }
        await model.captureAnchor()
        model.reflowReportWindow = 0
        let words = try #require(model.keeper.anchor), old = try #require(page.currentLocation)
        let swiped = old.copy(locations: { $0.progression = ($0.progression ?? 0) + 0.05; $0.position = nil })
        beginReflow(model)
        model.noteInteraction()
        model.noteDrag()
        let (jump, _) = try await jump(model, page)
        page.holdWords = true
        page.currentLocation = swiped
        await model.locationDidChange(swiped)
        try #require(startRestore(model) == nil, "setup: the restore gives way")
        let there = namedAnew ? swiped.copy(locations: { $0.progression = ($0.progression ?? 0) + 0.01 }) : swiped
        // Its report still to come.
        page.currentLocation = there
        let looks = page.lookedForWords.count
        page.refuse()
        await jump.value
        try await Task.sleep(for: .milliseconds(300))
        #expect(!page.lookedForWords.dropFirst(looks).contains(words), "the page before his swipe was looked for")
        page.answerWords()
        try await until { savedPlace(app)?.locations.progression == there.locations.progression }
        #expect(savedPlace(app)?.locations.progression == there.locations.progression, "the page he swiped to wasn't saved")
    }

    /// A jump lands on a page not reported yet, where he taps for the next jump, and the layout changes. That one refused, he
    /// keeps the page the first one brought him to: his tap for the second doesn't make it the layout's.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true], [false, true])
    func aPageAJumpLandedOnOutlivesTheTapForAJumpRefused(restoreFirst: Bool, wordsRead: Bool) async throws {
        let (model, page, app) = try await open()
        defer { model.close() }
        model.reflowReportWindow = 0
        await model.captureAnchor()
        let opened = try #require(model.keeper.anchor?.href)
        let (first, target) = try await jump(model, page)
        page.holdWords = !wordsRead
        page.land()
        if wordsRead { await first.value } else { try await until { !page.wordsHeld.isEmpty } }
        model.noteInteraction()
        let second = Task { _ = await model.go(toProgression: 0.3, rememberBack: true) }
        try await until { page.out == 1 }
        try #require(page.out == 1, "setup: the next jump is out")
        let reads = page.wordReads
        let report = Task { await model.locationDidChange(target) }
        try await until { page.wordReads > reads }
        if !wordsRead {
            // The first jump's own read stays out until the layout is changing.
            try #require(page.wordsHeld.count == 2, "setup: the report reads the page's words too")
            page.answer(1)
            page.holdWords = false
        }
        await report.value
        try await Task.sleep(for: .milliseconds(100))
        if !wordsRead { try #require(model.keeper.anchor?.href == opened, "setup: the words of the page he jumped to aren't taken yet") }
        beginReflow(model)
        if !wordsRead {
            page.answerWords()
            try await Task.sleep(for: .milliseconds(100))
        }
        if restoreFirst { _ = startRestore(model) }
        page.refuse()
        await second.value
        if !restoreFirst { _ = startRestore(model) }
        try await until { savedPlace(app)?.href.string == target.href.string }
        #expect(model.keeper.anchor?.href == target.href.string, "the next layout change would lose the page he jumped to")
        #expect(savedPlace(app)?.href.string == target.href.string, "the page he jumped to wasn't kept")
    }

    /// His tap for the jump, mid-change, isn't a swipe: the page the layout names next isn't his, and his words are looked for
    /// once the jump is refused.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aTapMidChangeForAJumpThenRefusedKeepsHisWords(namedAgain: Bool) async throws {
        let (model, page, app) = try await open()
        defer { model.close() }
        model.setPreferences { $0.pageTurn = .slide }
        await model.captureAnchor()
        model.reflowReportWindow = 0
        let words = try #require(model.keeper.anchor), old = try #require(page.currentLocation)
        let before = savedPlace(app)?.locations.progression
        beginReflow(model)
        model.noteInteraction()
        let (jump, _) = try await jump(model, page)
        for at in namedAgain ? [0.05, 0.06] : [0.05] {
            let named = old.copy(locations: { $0.progression = ($0.progression ?? 0) + at; $0.position = nil })
            page.currentLocation = named
            await model.locationDidChange(named)
        }
        try #require(startRestore(model) == nil, "setup: the restore gives way")
        let looks = page.lookedForWords.count
        page.refuse()
        await jump.value
        try await until { page.lookedForWords.dropFirst(looks).contains(words) }
        #expect(page.lookedForWords.dropFirst(looks).contains(words), "his words weren't looked for")
        #expect(model.keeper.anchor == words)
        #expect(savedPlace(app)?.locations.progression == before, "the layout's page was saved as his place")
    }

    /// No chapter is in view as the veil lets go of a jump the restore gave way to. Once his own is, his words are looked for,
    /// with no report or layout change needed; not while the jump's is there instead.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false], [nil, "/blank", "the jump's"] as [String?])
    func hisWordsAreLookedForOnceHisChapterIsBackInView(hisComesBack: Bool, inViewMeanwhile: String?) async throws {
        let held = HeldBeats()
        let (model, page, _) = try await open(jumpBeat: { while held.on { try? await Task.sleep(for: .milliseconds(5)) }; await Task.yield() })
        defer { held.on = false; model.close() }
        let words = try #require(model.keeper.anchor), old = try #require(page.currentLocation), before = model.jumpsPastTheVeil
        let found = await ReaderSyncTests.locate(model.publication, 0.6)
        let target = try #require(found)
        page.chapterInView = old.href.string
        let jump = Task { await model.go(to: target, rememberBack: true) }
        try await until { page.out == 1 }
        beginReflow(model)
        try #require(startRestore(model) == nil, "setup: the restore gives way to the jump")
        page.chapterInView = inViewMeanwhile == "the jump's" ? target.href.string : inViewMeanwhile
        let looks = page.lookedForWords.count
        held.on = false
        try await until { model.jumpsPastTheVeil == before + 1 }
        try await Task.sleep(for: .milliseconds(300))
        try #require(model.jumpsPastTheVeil == before + 1 && !page.lookedForWords.dropFirst(looks).contains(words), "setup: the veil let go without his chapter in view")
        page.chapterInView = hisComesBack ? old.href.string : target.href.string
        if hisComesBack {
            try await until { page.lookedForWords.dropFirst(looks).contains(words) }
        } else {
            try await Task.sleep(for: .milliseconds(400))
        }
        #expect(page.lookedForWords.dropFirst(looks).contains(words) == hisComesBack)
        if !hisComesBack {
            page.chapterInView = old.href.string
            try await until { page.lookedForWords.dropFirst(looks).contains(words) }
            #expect(page.lookedForWords.dropFirst(looks).contains(words), "the jump's chapter went, and his words weren't looked for")
        }
        page.refuse()
        await jump.value
    }

    enum WayToAnotherChapter: CaseIterable { case jump, link, entry, offer }
    /// The layout names its page `off` from his, with the veil still up or after it let go, while a report still counts as
    /// the restore's own (`atOnce`) or later.
    struct LayoutsReport: Sendable { var off: Double, veilUp = false, atOnce = false }

    /// The restore gave way under the veil, so none has put his words on screen since. Every page the layout then names
    /// is its own: his words are put back, and nothing else becomes his (anyhoo#1504).
    @Test(.timeLimit(.minutes(2)), arguments: WayToAnotherChapter.allCases, [
        LayoutsReport(off: -0.01), LayoutsReport(off: 0.01), LayoutsReport(off: -0.01, atOnce: true), LayoutsReport(off: 0.01, atOnce: true),
        LayoutsReport(off: 0.01, veilUp: true)
    ])
    func hisWordsComeBackWhenTheLayoutMovesOnceTheVeilHasLetGoOfAHungJump(_ way: WayToAnotherChapter, _ report: LayoutsReport) async throws {
        let held = HeldBeats(), sync = StubSync()
        let (model, page, _) = try await open(jumpBeat: { while held.on { try? await Task.sleep(for: .milliseconds(5)) }; await Task.yield() }, sync: sync)
        defer { held.on = false; model.close() }
        model.reflowReportWindow = report.atOnce ? 60 : 0
        let words = try #require(model.keeper.anchor), old = try #require(page.currentLocation), before = model.jumpsPastTheVeil
        page.chapterInView = old.href.string
        let jump: Task<Void, Never>
        switch way {
        case .offer:
            jump = try await takeAnOfferInAnotherChapter(model, page, sync, exact: true, pastItsVeil: false).0
        case .entry:
            let (entry, _) = try await entry(model, page)
            jump = Task { await model.go(to: entry) }
        case .jump, .link:
            let found = await ReaderSyncTests.locate(model.publication, 0.6)
            let target = try #require(found)
            jump = Task {
                if way == .link {
                    await model.follow(ReadiumShared.Link(href: target.href.string, mediaType: .xhtml))
                } else {
                    await model.go(to: target, rememberBack: true)
                }
            }
        }
        try await until { page.out == 1 }
        try #require(page.out == 1 && model.jumpsPastTheVeil == before, "setup: the jump is out, its veil still up")
        beginReflow(model)
        try #require(startRestore(model) == nil, "setup: the restore gives way to the jump")
        let moved = old.copy(locations: { $0.progression = max(0, ($0.progression ?? 0) + report.off) })
        var looks = page.lookedForWords.count
        if report.veilUp {
            page.currentLocation = moved
            await model.locationDidChange(moved)
        }
        held.on = false
        try await until { page.lookedForWords.dropFirst(looks).contains(words) }
        try #require(page.lookedForWords.dropFirst(looks).contains(words), "his words weren't looked for as the veil let go")
        try await Task.sleep(for: .milliseconds(100))
        if !report.veilUp {
            looks = page.lookedForWords.count
            page.currentLocation = moved
            await model.locationDidChange(moved)
            try await until { page.lookedForWords.dropFirst(looks).contains(words) }
            #expect(page.lookedForWords.dropFirst(looks).contains(words), "the layout moved once more and his words weren't looked for")
        }
        await model.captureAnchor()
        #expect(model.keeper.anchor == words, "the layout's page took his words")
        beginReflow(model)
        #expect(startRestore(model) == words, "the next layout change didn't put his words back")
        page.landsAtOnce = true
        page.refuse()
        await jump.value
    }

    /// He leaves the app with the veil still up, comes back and turns the iPad. What he left owed waits for the jump: the veil
    /// lets go with his page slow to answer, and the jump, hung, neither counts as landed nor costs him his words. Landing
    /// late, it is his place (anyhoo#1504).
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func leavingWithTheVeilUpNeverLandsAHungJump(slowToAnswer: Bool) async throws {
        let held = HeldBeats()
        let (model, page, app) = try await open(jumpBeat: { while held.on { try? await Task.sleep(for: .milliseconds(5)) }; await Task.yield() })
        defer { held.on = false; page.answerWords(); model.close() }
        model.reflowReportWindow = 0
        let words = try #require(model.keeper.anchor), old = try #require(page.currentLocation), before = model.jumpsPastTheVeil
        let found = await ReaderSyncTests.locate(model.publication, 0.6)
        let target = try #require(found)
        page.chapterInView = old.href.string
        let jump = Task { await model.go(to: target, rememberBack: true) }
        try await until { page.out == 1 }
        await model.keepOwedPlace(try #require(model.owedPlaceOnLeaving(), "setup: leaving owed no place"))
        #expect(savedPlace(app)?.href == target.href, "leaving didn't write where he was going")
        try #require(model.jumpsPastTheVeil == before, "setup: the veil is still up")
        page.holdWords = slowToAnswer
        beginReflow(model)
        try #require(startRestore(model) == nil, "setup: the restore gives way to the jump")
        page.currentLocation = old.copy(locations: { $0.progression = ($0.progression ?? 0) + 0.01 })
        // Time for what he left owed to be settled too soon.
        try await Task.sleep(for: .milliseconds(300))
        held.on = false
        try await until { model.jumpsPastTheVeil == before + 1 }
        page.answerWords()
        await model.locationDidChange(try #require(page.currentLocation))
        try await Task.sleep(for: .milliseconds(500))
        #expect(model.keeper.anchor == words, "the layout's page took his words")
        #expect(!model.placeOwed, "a jump that hangs still owes its place")
        beginReflow(model)
        #expect(startRestore(model) == words, "the next layout change didn't put his words back")
        if model.keeper.reflowing != nil {
            model.keeper.restoreDidComplete()
            model.reflowDidFinish(visible: await page.visibleRange())
        }
        page.chapterInView = target.href.string
        page.currentLocation = target
        await model.locationDidChange(target)
        page.land(naming: target)
        await jump.value
        try await until { model.keeper.anchor?.href == target.href.string }
        beginReflow(model)
        let next = startRestore(model)
        #expect(next?.href == target.href.string && next?.progression == target.locations.progression, "the next layout change would undo the late jump")
    }

    /// A Contents entry with a heading, or another device's place, hangs on its way to another chapter. After a layout change
    /// the layout moves the page once more: his words are looked for, as for any jump that hangs.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aHungEntryOrOfferHasHisWordsLookedForAfterALateReport(offer: Bool) async throws {
        let sync = StubSync()
        let (model, page, _) = try await open(jumpBeat: { await Task.yield() }, sync: sync)
        defer { model.close() }
        model.reflowReportWindow = 0
        let words = try #require(model.keeper.anchor), old = try #require(page.currentLocation), before = model.jumpsPastTheVeil
        page.chapterInView = old.href.string
        let jump: Task<Void, Never>
        if offer {
            jump = try await takeAnOfferInAnotherChapter(model, page, sync, exact: true).0
        } else {
            let (entry, _) = try await entry(model, page)
            jump = Task { await model.go(to: entry) }
            try await until { page.out == 1 && model.jumpsPastTheVeil == before + 1 }
        }
        beginReflow(model)
        try #require(startRestore(model) == words, "setup: the layout change puts his words back")
        model.keeper.restoreDidComplete()
        model.reflowDidFinish(visible: await page.visibleRange())
        try await Task.sleep(for: .milliseconds(200))
        let looks = page.lookedForWords.count
        page.currentLocation = old.copy(locations: { $0.progression = max(0, ($0.progression ?? 0) - 0.01) })
        await model.locationDidChange(try #require(page.currentLocation))
        try await until { page.lookedForWords.dropFirst(looks).contains(words) }
        #expect(page.lookedForWords.dropFirst(looks).contains(words), "the layout moved once more and his words weren't looked for")
        #expect(model.keeper.anchor == words)
        page.landsAtOnce = true
        page.refuse()
        await jump.value
    }

    /// Another device's place, partway into another chapter, hangs and then comes slowly: its chapter is named by its start
    /// first. That start is a step on the way, never put back by a layout change.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func aSlowOffersChapterStartIsNotItsLanding(exact: Bool) async throws {
        let sync = StubSync()
        let (model, page, _) = try await open(jumpBeat: { await Task.yield() }, sync: sync)
        defer { model.close() }
        model.reflowReportWindow = 0
        page.chapterInView = page.currentLocation?.href.string
        let (taking, target) = try await takeAnOfferInAnotherChapter(model, page, sync, exact: exact)
        beginReflow(model)
        try #require(startRestore(model) != nil, "setup: the layout change puts his words back")
        model.keeper.restoreDidComplete()
        model.reflowDidFinish(visible: await page.visibleRange())
        page.chapterInView = target.href.string
        let start = target.copy(locations: { $0.progression = 0; $0.position = nil; $0.totalProgression = nil }, text: { $0 = Locator.Text() })
        page.currentLocation = start
        await model.locationDidChange(start)
        beginReflow(model)
        let onTheWay = startRestore(model)
        #expect(onTheWay == nil, "a layout change put back \(onTheWay?.progression ?? -1), a step on the way")
        page.currentLocation = target
        await model.locationDidChange(target)
        beginReflow(model)
        let there = startRestore(model)
        #expect(there?.progression != 0, "a layout change put back the chapter's start")
        if there != nil {
            model.keeper.restoreDidComplete()
            model.reflowDidFinish(visible: await page.visibleRange())
        }
        page.landsAtOnce = true
        page.land(naming: target)
        await taking.value
        try await until { model.keeper.anchor?.progression == target.locations.progression }
        beginReflow(model)
        #expect(startRestore(model)?.progression == target.locations.progression, "the next layout change would undo the late landing")
    }

    /// Another device's place, 0.6 into the book and so in another chapter, is offered and taken, and is past its veil.
    private func takeAnOfferInAnotherChapter(_ model: ReaderModel, _ page: HeldJumpPage, _ sync: StubSync, exact: Bool, pastItsVeil: Bool = true) async throws -> (Task<Void, Never>, Locator) {
        let old = try #require(page.currentLocation), before = model.jumpsPastTheVeil
        let publication = try await ReaderSyncTests.publication()
        let mapping = await ReaderSyncTests.mapper(publication)
        let mapper = try #require(mapping)
        let place = await ReaderSyncTests.locate(publication, 0.6)
        let aim = try #require(place)
        let mapped = await mapper.position(for: BookLocation(href: aim.href.string, progression: aim.locations.progression ?? 0), at: Date())
        let made = try #require(mapped)
        await sync.setRemote(ReadingPosition(cfi: exact ? made.cfi : nil, pointer: exact ? made.cfi.map { "pbr:/external##" + $0 } : nil,
                                             totalProgression: 0.6, updated: Date(), source: .pocketBookNative))
        await model.checkRemote()
        try #require(model.suggestion != nil, "setup: the other device's place is offered")
        let taking = Task { await model.acceptSuggestion() }
        let veils = before + (pastItsVeil ? 1 : 0)
        try await until { page.out == 1 && model.jumpsPastTheVeil == veils }
        try #require(page.out == 1 && model.jumpsPastTheVeil == veils, "setup: the landing is out, its veil \(pastItsVeil ? "past" : "up")")
        let target = try #require(page.sent.last)
        try #require(target.href != old.href && (target.locations.progression ?? 0) > 0, "setup: the offer is partway into another chapter")
        return (taking, target)
    }

    /// The jump to another chapter lands after all, after a layout change put his words back: that place is his, whether
    /// Readium names it before the jump's go returns or after, and the next layout change keeps it.
    @Test(.timeLimit(.minutes(1)), arguments: Report.allCases)
    func aHungJumpToAnotherChapterThatLandsAfterALayoutChangeIsKept(_ report: Report) async throws {
        let (model, page, app) = try await open(jumpBeat: { await Task.yield() })
        defer { model.close() }
        model.reflowReportWindow = 0
        let words = try #require(model.keeper.anchor)
        let (jump, target) = try await aHungJumpToAnotherChapter(model, page)
        beginReflow(model)
        let putsBack = startRestore(model)
        #expect(putsBack == words, "the layout change didn't put his words back")
        if putsBack != nil {
            model.keeper.restoreDidComplete()
            model.reflowDidFinish(visible: await page.visibleRange())
        }
        page.chapterInView = target.href.string
        if report == .beforeItsGoReturns {
            page.currentLocation = target
            await model.locationDidChange(target)
        }
        page.land(naming: target)
        await jump.value
        if report == .afterItsGoReturns { await model.locationDidChange(target) }
        func kept() -> Bool { savedPlace(app).map { $0.href == target.href && $0.locations.progression == target.locations.progression } == true }
        try await until(kept)
        #expect(kept(), "the late jump's place wasn't kept")
        beginReflow(model)
        let next = startRestore(model)
        #expect(next?.href == target.href.string && next?.progression == target.locations.progression, "the next layout change would undo the late jump")
    }

    /// A Contents entry partway into another chapter hangs, and then its chapter comes, named by its start or by a page of
    /// its old columns, with the heading still to be found. That page is never put back or kept, and the heading's page is
    /// his once it is reached.
    @Test(.timeLimit(.minutes(1)), arguments: [0, 0.1])
    func aHungContentsEntrysPageBeforeItsHeadingIsFoundIsNotItsPlace(named: Double) async throws {
        let (model, page, app) = try await open(jumpBeat: { await Task.yield() })
        defer { model.close() }
        model.reflowReportWindow = 0
        let (entry, file) = try await entry(model, page)
        page.chapterInView = page.currentLocation?.href.string
        let before = model.jumpsPastTheVeil
        let jump = Task { await model.go(to: entry) }
        try await until { page.out == 1 && model.jumpsPastTheVeil == before + 1 }
        beginReflow(model)
        try #require(startRestore(model) != nil, "setup: the layout change puts his words back")
        model.keeper.restoreDidComplete()
        model.reflowDidFinish(visible: await page.visibleRange())
        page.chapterInView = file.href.string
        let passing = file.copy(locations: { $0.progression = named })
        page.currentLocation = passing
        await model.locationDidChange(passing)
        beginReflow(model)
        #expect(startRestore(model) == nil, "a layout change put back a page of the chapter before the heading was found")
        #expect(savedPlace(app)?.href != file.href, "a page before the heading was found was kept")
        (page.element, page.landsAtOnce) = (0.2, true)
        page.land(naming: passing)
        await jump.value
        try await until { savedPlace(app)?.locations.progression == 0.2 }
        #expect(savedPlace(app)?.locations.progression == 0.2, "the heading's page wasn't kept")
        beginReflow(model)
        #expect(startRestore(model)?.progression == 0.2, "the next layout change would undo the entry")
    }

    /// The jump or link lands and is named after a layout change put his words back, and its go never returns, or is refused: the
    /// page is his, saved, and kept by every layout change. Readium names it by the page's start, a little before the place.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true], [false, true])
    func aHungJumpToAnotherChapterNamedWithItsGoStillOutIsKept(byLink: Bool, refused: Bool) async throws {
        let (model, page, app) = try await open(jumpBeat: { await Task.yield() })
        defer { model.close() }
        model.reflowReportWindow = 0
        let (jump, target) = try await aHungJumpToAnotherChapter(model, page, byLink: byLink, toASpot: byLink)
        beginReflow(model)
        try #require(startRestore(model) != nil, "setup: the layout change puts his words back")
        model.keeper.restoreDidComplete()
        model.reflowDidFinish(visible: await page.visibleRange())
        page.chapterInView = target.href.string
        let start = target.copy(locations: { $0.progression = 0; $0.position = nil })
        page.currentLocation = start
        await model.locationDidChange(start)
        #expect(savedPlace(app)?.href != target.href, "the chapter's start, a step on the way, was kept")
        let to = try #require(target.locations.progression), pageStart = to * 0.98
        let named = target.copy(locations: { $0.progression = pageStart; $0.position = nil })
        page.currentLocation = named
        await model.locationDidChange(named)
        func isIt(_ href: String?, _ at: Double?) -> Bool { href == target.href.string && at.map { $0 >= pageStart && $0 <= to } == true }
        func kept() -> Bool { isIt(savedPlace(app)?.href.string, savedPlace(app)?.locations.progression) }
        try await until(kept)
        #expect(kept(), "the page he asked for wasn't kept")
        for turn in 1...2 {
            beginReflow(model)
            let putsBack = startRestore(model)
            #expect(isIt(putsBack?.href, putsBack?.progression), "layout change \(turn) loses the page he asked for")
            guard putsBack != nil else { break }
            model.keeper.restoreDidComplete()
            model.reflowDidFinish(visible: await page.visibleRange())
        }
        if refused { page.refuse() } else { page.land(naming: named) }
        await jump.value
        #expect(kept())
        beginReflow(model)
        let last = startRestore(model)
        #expect(isIt(last?.href, last?.progression), "its go returning loses the page he asked for")
    }

    /// The chapter he asked for comes into view while the words of the page he left are being looked for after a layout change:
    /// the look stops there, or it would bring that page back over the chapter.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aLookForHisWordsStopsOnceTheHungJumpsChapterIsInView(afterALayoutsReport: Bool) async throws {
        let (model, page, _) = try await open(jumpBeat: { await Task.yield() })
        defer { model.close() }
        model.reflowReportWindow = 0
        let (jump, target) = try await aHungJumpToAnotherChapter(model, page)
        beginReflow(model)
        try #require(startRestore(model) != nil, "setup: the layout change puts his words back")
        model.keeper.restoreDidComplete()
        model.reflowDidFinish(visible: await page.visibleRange())
        try await Task.sleep(for: .milliseconds(200))
        page.duringALook = { page.chapterInView = target.href.string }
        if afterALayoutsReport {
            let here = try #require(page.currentLocation)
            page.currentLocation = here.copy(locations: { $0.progression = max(0, ($0.progression ?? 0) - 0.01) })
            await model.locationDidChange(try #require(page.currentLocation))
        } else {
            await model.lookAgainInNewColumns()
        }
        try await until { page.lookGoesOn != nil }
        #expect(page.lookGoesOn == false, "the look may still bring back the page he left")
        page.refuse()
        await jump.value
    }

    /// He swipes and asks for a jump before that page is named; it is named while the jump is out, and a layout change comes. The
    /// page he swiped to is his: saved, and put back by that layout change and the next.
    @Test(.timeLimit(.minutes(1))) func aSwipeNamedInAHungJumpOutlivesALayoutChange() async throws {
        let (model, page, app) = try await open(jumpBeat: { await Task.yield() })
        defer { model.close() }
        model.setPreferences { $0.pageTurn = .slide }
        model.reflowReportWindow = 0
        let old = try #require(page.currentLocation), before = try #require(model.keeper.anchor)
        let next = old.copy(locations: { $0.progression = ($0.progression ?? 0) + 0.04; $0.position = nil })
        model.noteInteraction()
        model.noteDrag()
        let (jump, _) = try await aHungJumpToAnotherChapter(model, page)
        page.currentLocation = next
        await model.locationDidChange(next)
        // Its words are read before the layout changes.
        try await Task.sleep(for: .milliseconds(200))
        try #require(before.progression != next.locations.progression)
        for turn in 1...2 {
            beginReflow(model)
            #expect(startRestore(model)?.progression == next.locations.progression, "layout change \(turn) loses the page he swiped to")
            guard model.keeper.reflowing != nil else { break }
            model.keeper.restoreDidComplete()
            model.reflowDidFinish(visible: await page.visibleRange())
        }
        try await until { savedPlace(app)?.locations.progression == next.locations.progression }
        #expect(savedPlace(app)?.locations.progression == next.locations.progression, "the page he swiped to wasn't kept")
        page.refuse()
        await jump.value
    }

    nonisolated enum JudgedLater: String, CaseIterable { case stillLoading, nothingInView, seenForAMoment }
    /// Whether the jump hangs is judged by what is in view at each layout change, not once: its load never ends, no chapter was
    /// in view as its veil let go, or its chapter showed for a moment and went.
    @Test(.timeLimit(.minutes(1)), arguments: JudgedLater.allCases) func aHungJumpIsJudgedAgainAtEachLayoutChange(_ how: JudgedLater) async throws {
        let (model, page, _) = try await open(jumpBeat: { await Task.yield() })
        defer { page.isLoadingChapter = false; model.close() }
        model.reflowReportWindow = 0
        let words = try #require(model.keeper.anchor), old = try #require(page.currentLocation)
        page.isLoadingChapter = how == .stillLoading
        let (jump, target) = try await aHungJumpToAnotherChapter(model, page, inView: how == .nothingInView ? "/blank" : nil)
        try await Task.sleep(for: .milliseconds(100))
        if how == .seenForAMoment {
            page.chapterInView = target.href.string
            beginReflow(model)
            #expect(startRestore(model) == nil, "setup: a layout change gives way to the chapter in view")
        }
        page.chapterInView = old.href.string
        beginReflow(model)
        #expect(startRestore(model) == words, "the layout change didn't put his words back")
        page.refuse()
        await jump.value
    }

    /// The jump taken to hang was slow: its chapter comes into view, still loading, before a layout change or under it. The
    /// restore gives way, or the page he left would come back over the chapter he asked for (anyhoo#1476).
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aLayoutChangeGivesWayOnceASlowJumpsChapterIsInView(underTheLayoutChange: Bool) async throws {
        let (model, page, app) = try await open(jumpBeat: { await Task.yield() })
        defer { model.close() }
        model.reflowReportWindow = 0
        let (jump, target) = try await aHungJumpToAnotherChapter(model, page)
        if underTheLayoutChange {
            beginReflow(model)
            model.takeTurnUnderReflow()
            #expect(model.keeper.restoreMayMove(move: model.hisMoves), "setup: his words come back while the jump hangs")
            page.chapterInView = target.href.string
            // As the restore asks at each of its waits.
            #expect(!model.restoreMayGoOn(), "a restore under way brings back the page he left")
            model.keeper.restoreGaveWay()
            model.reflowDidFinish(visible: nil)
        } else {
            page.chapterInView = target.href.string
            beginReflow(model)
        }
        if !underTheLayoutChange { #expect(startRestore(model) == nil, "the layout change brings back the page he left") }
        page.land(naming: target)
        await jump.value
        await model.locationDidChange(target)
        try await until { savedPlace(app)?.href == target.href }
        #expect(savedPlace(app)?.locations.progression == target.locations.progression, "the jump's place wasn't kept")
    }

    /// He turns the page and asks for a jump before that page is kept; the jump hangs, and a layout change comes, with or
    /// without a report under it. The page he turned to is kept, and the jump too if it lands after all. The same when he
    /// turned just after another layout change, whose own reports are still coming.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true], [false, true])
    func aTurnNotYetKeptOutlivesAHungJumpAndALayoutChange(reportUnderIt: Bool, justAfterAnother: Bool) async throws {
        let (model, page, app) = try await open(jumpBeat: { await Task.yield() })
        defer { model.close() }
        model.reflowReportWindow = justAfterAnother ? 60 : 0
        if justAfterAnother {
            beginReflow(model)
            try #require(startRestore(model) != nil, "setup: the first layout change puts his words back")
            model.keeper.restoreDidComplete()
            model.reflowDidFinish(visible: await page.visibleRange())
        }
        let old = try #require(page.currentLocation)
        let next = old.copy(locations: { $0.progression = ($0.progression ?? 0) + 0.04; $0.position = nil })
        page.holdWords = true
        page.currentLocation = next
        model.userTurnedPage()
        try await until { !page.wordsHeld.isEmpty }
        try #require(!page.wordsHeld.isEmpty, "setup: the turn is still reading its words")
        let (jump, target) = try await aHungJumpInHisChapter(model, page)
        // Just after a layout change its place is saved before its words are read.
        if !justAfterAnother { try #require(savedPlace(app)?.locations.progression != next.locations.progression, "setup: the turn's page isn't kept yet") }
        page.answerWords()
        try await until { model.keeper.anchor?.progression == next.locations.progression }
        model.reflowReportWindow = 0
        beginReflow(model)
        if reportUnderIt { await model.locationDidChange(next) }
        #expect(startRestore(model)?.progression == next.locations.progression, "the layout change didn't put back the page he turned to")
        if model.keeper.reflowing != nil {
            model.keeper.restoreDidComplete()
            model.reflowDidFinish(visible: await page.visibleRange())
        }
        try await until { savedPlace(app)?.locations.progression == next.locations.progression }
        #expect(savedPlace(app)?.locations.progression == next.locations.progression, "the page he turned to wasn't kept")
        page.land()
        await jump.value
        try await until { savedPlace(app)?.locations.progression == target.locations.progression }
        #expect(savedPlace(app)?.locations.progression == target.locations.progression, "the late jump's place wasn't kept")
    }

    /// The same in Slide, whose swipe counts no move: only its report says he left the page his words were read on. The
    /// touch that brought it is still pending as the jump overtakes the report.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aSwipeNotYetKeptOutlivesAHungJumpAndALayoutChange(readInTime: Bool) async throws {
        let (model, page, app) = try await open(jumpBeat: { await Task.yield() })
        defer { page.answerWords(); model.close() }
        model.setPreferences { $0.pageTurn = .slide }
        model.reflowReportWindow = 0
        let old = try #require(page.currentLocation), at = old.locations.progression ?? 0
        let next = old.copy(locations: { $0.progression = at + 0.04; $0.position = nil })
        page.holdWords = true
        page.currentLocation = next
        model.noteInteraction()
        model.noteDrag()
        let report = Task { await model.locationDidChange(next) }
        try await until { !page.wordsHeld.isEmpty }
        try #require(!page.wordsHeld.isEmpty, "setup: the swipe is still reading its words")
        let (jump, _) = try await aHungJumpInHisChapter(model, page)
        if readInTime {
            page.answerWords()
            try await until { savedPlace(app)?.locations.progression == next.locations.progression }
            #expect(savedPlace(app)?.locations.progression == next.locations.progression, "the page he swiped to wasn't kept")
        }
        beginReflow(model)
        page.answerWords()
        await report.value
        let putsBack = startRestore(model)
        #expect(putsBack?.progression == (readInTime ? next.locations.progression : nil), "the restore puts back \(putsBack?.progression ?? -1), and he swiped to \(at + 0.04)")
        if putsBack != nil {
            model.keeper.restoreDidComplete()
            model.reflowDidFinish(visible: await page.visibleRange())
        }
        try await until { savedPlace(app)?.locations.progression == next.locations.progression }
        #expect(savedPlace(app)?.locations.progression == next.locations.progression, "the page he swiped to wasn't kept")
        #expect(model.keeper.anchor?.progression == next.locations.progression)
        page.refuse()
        await jump.value
    }

    /// The same with the swipe not even reported as he asks for the jump: its page is kept all the same, its late report
    /// changes nothing, and the jump is kept too if it lands after all, though it goes nearer that page than he swiped.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true], [0.03, 0.3])
    func aSwipeNotYetReportedOutlivesAHungJumpAndALayoutChange(reportedLate: Bool, distance: Double) async throws {
        let (model, page, app) = try await open(jumpBeat: { await Task.yield() })
        defer { model.close() }
        model.setPreferences { $0.pageTurn = .slide }
        model.reflowReportWindow = 0
        let old = try #require(page.currentLocation), at = old.locations.progression ?? 0
        let next = old.copy(locations: { $0.progression = at + 0.04; $0.position = nil })
        page.currentLocation = next
        model.noteInteraction()
        model.noteDrag()
        let (jump, target) = try await aHungJumpInHisChapter(model, page, by: distance)
        try await until { savedPlace(app)?.locations.progression == next.locations.progression }
        #expect(savedPlace(app)?.locations.progression == next.locations.progression, "the page he swiped to wasn't kept")
        if reportedLate { await model.locationDidChange(next) }
        #expect(model.hisJumpsBack == 0, "the late report of the page he swiped to was taken for the jump landing")
        beginReflow(model)
        let putsBack = startRestore(model)
        #expect(putsBack?.progression == next.locations.progression, "the layout change didn't put back the page he swiped to")
        if putsBack != nil {
            model.keeper.restoreDidComplete()
            model.reflowDidFinish(visible: await page.visibleRange())
        }
        page.land()
        await jump.value
        try await until { savedPlace(app)?.locations.progression == target.locations.progression }
        #expect(savedPlace(app)?.locations.progression == target.locations.progression, "the late jump's place wasn't kept")
    }

    /// His swipe settles only after he asked for the jump, on a page near where the jump goes: it is kept, its late report is
    /// no landing, and the jump that lands after all is kept in its turn.
    @Test(.timeLimit(.minutes(1))) func aSwipeThatSettlesAsAJumpHangsIsNotItsLanding() async throws {
        let beat = Save()
        let (model, page, app) = try await open(jumpBeat: { await beat.wait() })
        defer { beat.letGo = true; model.close() }
        model.setPreferences { $0.pageTurn = .slide }
        let old = try #require(page.currentLocation), at = old.locations.progression ?? 0
        let next = old.copy(locations: { $0.progression = at + 0.04; $0.position = nil })
        let target = old.copy(locations: { $0.progression = at + 0.06; $0.position = nil })
        model.noteInteraction()
        model.noteDrag()
        let jump = Task { await model.go(to: target, rememberBack: true) }
        try await until { page.out == 1 }
        page.currentLocation = next
        beat.letGo = true
        try await until { savedPlace(app)?.locations.progression == next.locations.progression }
        #expect(savedPlace(app)?.locations.progression == next.locations.progression, "the page he swiped to wasn't kept")
        await model.locationDidChange(next)
        #expect(model.hisJumpsBack == 0, "the late report of the page he swiped to was taken for the jump landing")
        page.land()
        await jump.value
        try await until { savedPlace(app)?.locations.progression == target.locations.progression }
        #expect(savedPlace(app)?.locations.progression == target.locations.progression, "the late jump's place wasn't kept")
    }

    /// The hung jump is refused after all while the page he swiped to is still being read: that page is kept.
    @Test(.timeLimit(.minutes(1))) func aSwipeNotYetReportedIsKeptWhenAHungJumpIsRefusedAsItsPageIsRead() async throws {
        let (model, page, app) = try await open(jumpBeat: { await Task.yield() })
        defer { page.answerWords(); model.close() }
        model.setPreferences { $0.pageTurn = .slide }
        model.reflowReportWindow = 0
        let old = try #require(page.currentLocation), at = old.locations.progression ?? 0
        let next = old.copy(locations: { $0.progression = at + 0.04; $0.position = nil })
        page.holdWords = true
        page.currentLocation = next
        model.noteInteraction()
        model.noteDrag()
        let (jump, _) = try await aHungJumpInHisChapter(model, page)
        try await until { !page.wordsHeld.isEmpty }
        try #require(!page.wordsHeld.isEmpty, "setup: the page he swiped to is being read")
        page.refuse()
        try await Task.sleep(for: .milliseconds(100))
        page.answerWords()
        await jump.value
        try await until { savedPlace(app)?.locations.progression == next.locations.progression }
        #expect(savedPlace(app)?.locations.progression == next.locations.progression, "the page he swiped to wasn't kept")
    }

    /// A drag that sprang back, a jump that hangs, and a layout change that moves the page's boundary, before the drag or
    /// with the jump out, not reported yet: he never left his words, so they stay his.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aDragThatMovedNothingKeepsHisWordsThroughAHungJumpAndALayoutChange(layoutFirst: Bool) async throws {
        let beat = Save()
        let (model, page, app) = try await open(jumpBeat: { await beat.wait() })
        defer { beat.letGo = true; model.close() }
        model.setPreferences { $0.pageTurn = .slide }
        model.reflowReportWindow = 0
        let words = try #require(model.keeper.anchor), savedBefore = savedPlace(app)?.locations.progression
        let old = try #require(page.currentLocation), at = old.locations.progression ?? 0
        func layOut() async {
            beginReflow(model)
            page.currentLocation = old.copy(locations: { $0.progression = max(0, at - 0.01) })
            guard startRestore(model) != nil else { return }
            model.keeper.restoreDidComplete()
            model.reflowDidFinish(visible: await page.visibleRange())
        }
        if layoutFirst { await layOut() }
        model.noteInteraction()
        model.noteDrag()
        let past = model.jumpsPastTheVeil
        let jump = Task { await model.go(to: old.copy(locations: { $0.progression = at > 0.5 ? at - 0.3 : at + 0.3; $0.position = nil }), rememberBack: true) }
        try await until { page.out == 1 }
        if !layoutFirst { await layOut() }
        try #require(model.keeper.reflowing == nil, "setup: the layout is over")
        beat.letGo = true
        try await until { model.jumpsPastTheVeil == past + 1 }
        try #require(model.jumpsPastTheVeil == past + 1, "setup: the jump is past its veil")
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.keeper.anchor == words, "the layout's page boundary took his words")
        #expect(savedPlace(app)?.locations.progression == savedBefore, "the layout's page boundary was kept as his place")
        page.refuse()
        await jump.value
    }

    /// The page is on the jump's place just before the jump is given up, its report still to come: that report is its
    /// landing, and a layout change puts that place back.
    @Test(.timeLimit(.minutes(1))) func aJumpThereAsItIsGivenUpHasLanded() async throws {
        let beat = Save()
        let (model, page, app) = try await open(jumpBeat: { await beat.wait() })
        defer { beat.letGo = true; model.close() }
        let old = try #require(page.currentLocation), at = old.locations.progression ?? 0, past = model.jumpsPastTheVeil
        let target = old.copy(locations: { $0.progression = at > 0.5 ? at - 0.3 : at + 0.3; $0.position = nil })
        let jump = Task { await model.go(to: target, rememberBack: true) }
        try await until { page.out == 1 }
        page.currentLocation = target
        beat.letGo = true
        try await until { model.jumpsPastTheVeil == past + 1 }
        try #require(model.jumpsPastTheVeil == past + 1, "setup: the jump is past its veil")
        await model.locationDidChange(target)
        #expect(model.hisJumpsBack == 1, "its report was taken for the page he asked from")
        beginReflow(model)
        #expect(startRestore(model)?.progression == target.locations.progression, "the layout change puts back the page he left")
        #expect(savedPlace(app)?.locations.progression == target.locations.progression)
        page.land()
        await jump.value
    }

    /// He taps to turn, which leaves a touch pending, and asks for a jump before the page is kept: the hung jump keeps it all
    /// the same. Then he turns again while that page is being saved: the new page's words are read, and the next layout
    /// change puts them back.
    @Test(.timeLimit(.minutes(1))) func aTurnMadeAsAHungJumpsPageIsSavedKeepsItsOwnWords() async throws {
        let (model, page, app) = try await open(jumpBeat: { await Task.yield() })
        defer { page.answerWords(); model.close() }
        model.reflowReportWindow = 0
        let old = try #require(page.currentLocation), at = old.locations.progression ?? 0
        let next = old.copy(locations: { $0.progression = at + 0.04; $0.position = nil })
        let after = old.copy(locations: { $0.progression = at + 0.08; $0.position = nil })
        page.holdWords = true
        page.currentLocation = next
        model.noteInteraction()
        model.userTurnedPage()
        try await until { !page.wordsHeld.isEmpty }
        try #require(!page.wordsHeld.isEmpty, "setup: the turn is still reading its words")
        let save = Save()
        model.mappingWait = { await save.wait() }
        let (jump, _) = try await aHungJumpInHisChapter(model, page)
        page.answerWords()
        try await until { save.began }
        #expect(save.began, "the page he turned to isn't being kept")
        page.currentLocation = after
        model.userTurnedPage()
        let report = Task { await model.locationDidChange(after) }
        try await until { model.keeper.anchor?.progression == after.locations.progression }
        #expect(model.keeper.anchor?.progression == after.locations.progression, "the words of the page before stayed his")
        save.letGo = true
        await report.value
        beginReflow(model)
        #expect(startRestore(model)?.progression == after.locations.progression, "the layout change puts back the page before his last turn")
        page.refuse()
        await jump.value
        try await until { savedPlace(app)?.locations.progression == after.locations.progression }
        #expect(savedPlace(app)?.locations.progression == after.locations.progression, "his last turn wasn't kept")
    }

    /// The page he turned to is still being saved as the hung jump lands: the jump's page is the one kept, with its own words.
    @Test(.timeLimit(.minutes(1))) func aHungJumpThatLandsAsThePageBeforeIsSavedIsKept() async throws {
        let (model, page, app) = try await open(jumpBeat: { await Task.yield() })
        defer { page.answerWords(); model.close() }
        model.reflowReportWindow = 0
        let old = try #require(page.currentLocation), at = old.locations.progression ?? 0
        let next = old.copy(locations: { $0.progression = at + 0.04; $0.position = nil })
        page.holdWords = true
        page.currentLocation = next
        model.userTurnedPage()
        try await until { !page.wordsHeld.isEmpty }
        try #require(!page.wordsHeld.isEmpty, "setup: the turn is still reading its words")
        let save = Save()
        model.mappingWait = { await save.wait() }
        let (jump, target) = try await aHungJumpInHisChapter(model, page)
        page.answerWords()
        try await until { save.began }
        try #require(save.began, "setup: the page he turned to is being saved")
        page.currentLocation = target
        let report = Task { await model.locationDidChange(target) }
        let to = target.locations.progression
        try await until { model.keeper.anchor?.progression == to }
        #expect(model.keeper.anchor?.progression == to, "the landing's words weren't read")
        save.letGo = true
        await report.value
        try await until { savedPlace(app)?.locations.progression == to }
        #expect(savedPlace(app)?.locations.progression == to, "the page before the jump was kept over its landing")
        page.land()
        await jump.value
    }

    nonisolated enum Began: String, CaseIterable { case beforeItWasGivenUp, afterItWasGivenUp }
    @MainActor private final class Veil { var isOver = false }
    @MainActor private final class Save {
        var began = false, letGo = false
        func wait() async {
            began = true
            while !letGo { try? await Task.sleep(for: .milliseconds(10)) }
        }
    }

    /// The same with the turned-to page's words not read yet as the layout change begins: those he has are the page
    /// before's, so nothing puts them back, and the page he is on is kept.
    @Test(.timeLimit(.minutes(1)), arguments: Began.allCases)
    func aLayoutChangeBeforeTheTurnsWordsAreReadNeverPutsBackThePageBefore(_ began: Began) async throws {
        let veil = Veil()
        let (model, page, app) = try await open(jumpBeat: {
            if await veil.isOver { await Task.yield() } else { try? await Task.sleep(for: .milliseconds(200)) }
        })
        defer { page.answerWords(); model.close() }
        model.reflowReportWindow = 0
        let old = try #require(page.currentLocation), at = old.locations.progression ?? 0
        let next = old.copy(locations: { $0.progression = at + 0.04; $0.position = nil })
        page.holdWords = true
        page.currentLocation = next
        model.userTurnedPage()
        try await until { !page.wordsHeld.isEmpty }
        try #require(!page.wordsHeld.isEmpty, "setup: the turn is still reading its words")
        let target = old.copy(locations: { $0.progression = at > 0.5 ? at - 0.3 : at + 0.3; $0.position = nil })
        let jump = Task { await model.go(to: target, rememberBack: true) }
        try await until { page.out == 1 }
        func giveUp() async throws {
            veil.isOver = true
            try await until { model.jumpsPastTheVeil == 1 }
            try #require(model.jumpsPastTheVeil == 1, "setup: the jump is past its veil")
        }
        if began == .afterItWasGivenUp { try await giveUp() }
        beginReflow(model)
        page.answerWords()
        try await Task.sleep(for: .milliseconds(100))
        page.lookedForWords = []
        let putsBack = startRestore(model)
        #expect(putsBack == nil, "the restore puts back \(putsBack?.progression ?? -1), the page before his turn to \(at + 0.04)")
        if began == .beforeItWasGivenUp { try await giveUp() }
        try await until { savedPlace(app)?.locations.progression == next.locations.progression }
        #expect(savedPlace(app)?.locations.progression == next.locations.progression, "the page he turned to wasn't kept")
        #expect(!page.lookedForWords.contains { $0.progression == at }, "the page before his turn was looked for again")
        #expect(model.keeper.anchor?.progression == next.locations.progression)
        page.refuse()
        await jump.value
    }

    /// Two jumps in a row hang, a layout change between them showing his page from a little before his words: he never left
    /// it, so the words he has are his place, not the page's first.
    @Test(.timeLimit(.minutes(1))) func aSecondHungJumpKeepsHisWords() async throws {
        let (model, page, app) = try await open(jumpBeat: { await Task.yield() })
        defer { model.close() }
        model.reflowReportWindow = 0
        let words = try #require(model.keeper.anchor), savedBefore = savedPlace(app)?.locations.progression
        let (first, _) = try await aHungJumpInHisChapter(model, page)
        beginReflow(model)
        try #require(startRestore(model) == words, "setup: the layout change puts his words back")
        model.keeper.restoreDidComplete()
        page.currentLocation = page.currentLocation?.copy(locations: { $0.progression = ($0.progression ?? 0) - 0.01; $0.position = nil })
        model.reflowDidFinish(visible: await page.visibleRange())
        page.refuse()
        await first.value
        let (second, _) = try await aHungJumpInHisChapter(model, page)
        try await Task.sleep(for: .milliseconds(500))
        #expect(model.keeper.anchor == words, "his words were taken again from the top of the page")
        #expect(savedPlace(app)?.locations.progression == savedBefore, "the top of the page was kept as his place")
        page.refuse()
        await second.value
    }

    /// Another device's place, further on in the chapter of `here`, is offered to him.
    private func offerAPlaceAhead(of here: Locator, exact: Bool, _ model: ReaderModel, _ sync: StubSync) async throws {
        let publication = try await ReaderSyncTests.publication()
        let mapping = await ReaderSyncTests.mapper(publication)
        let mapper = try #require(mapping)
        let aim = BookLocation(href: here.href.string, progression: (here.locations.progression ?? 0) + 0.4)
        let mapped = await mapper.position(for: aim, at: Date())
        let made = try #require(mapped)
        await sync.setRemote(ReadingPosition(cfi: exact ? made.cfi : nil, pointer: exact ? made.cfi.map { "pbr:/external##" + $0 } : nil,
                                             totalProgression: 0.92, updated: Date(), source: .pocketBookNative))
        await model.checkRemote()
        try #require(model.suggestion != nil, "setup: the other device's place is offered")
    }

    private func takeAnOfferThatHangs(_ model: ReaderModel, _ page: HeldJumpPage) async throws -> (Task<Void, Never>, Locator) {
        let old = try #require(page.currentLocation), before = model.jumpsPastTheVeil
        try #require(model.suggestion != nil, "setup: the offer still stands")
        let taking = Task { await model.acceptSuggestion() }
        try await until { page.out == 1 && model.jumpsPastTheVeil == before + 1 }
        try #require(page.out == 1 && model.jumpsPastTheVeil == before + 1, "setup: the landing is past its veil")
        let target = try #require(page.sent.last)
        try #require(target.href == old.href && target.locations.progression != old.locations.progression, "setup: the offer is in his chapter")
        return (taking, target)
    }

    /// He turns the page and takes the offer before that page is kept, and the landing hangs: the page he turned to is kept.
    @Test(.timeLimit(.minutes(1))) func aTurnNotYetKeptOutlivesAnOfferThatHangs() async throws {
        let sync = StubSync()
        let (model, page, app) = try await open(jumpBeat: { await Task.yield() }, at: 0.88, sync: sync)
        defer { page.answerWords(); model.close() }
        model.reflowReportWindow = 0
        let old = try #require(page.currentLocation)
        try await offerAPlaceAhead(of: old, exact: true, model, sync)
        let next = old.copy(locations: { $0.progression = ($0.progression ?? 0) + 0.04; $0.position = nil })
        page.holdWords = true
        page.currentLocation = next
        model.userTurnedPage()
        try await until { !page.wordsHeld.isEmpty }
        try #require(!page.wordsHeld.isEmpty, "setup: the turn is still reading its words")
        let (taking, _) = try await takeAnOfferThatHangs(model, page)
        func isKept() -> Bool { abs((savedPlace(app)?.locations.progression ?? -1) - (next.locations.progression ?? -2)) < 1e-9 }
        try #require(!isKept(), "setup: the turn's page isn't kept yet")
        page.answerWords()
        try await until { isKept() }
        #expect(isKept(), "the page he turned to wasn't kept")
        page.refuse()
        page.landsAtOnce = true
        await taking.value
    }

    /// He takes the offer of where he was on another device, in the chapter he is in, and the landing hangs. A layout change
    /// puts his words back, and the landing is his place if it comes after all. `exact`: the place has its words, or is only
    /// a percent of the book.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false]) func anOfferInHisChapterThatHangsKeepsHisWords(exact: Bool) async throws {
        let sync = StubSync()
        let (model, page, _) = try await open(jumpBeat: { await Task.yield() }, at: 0.88, sync: sync)
        defer { model.close() }
        model.reflowReportWindow = 0
        let old = try #require(page.currentLocation), words = try #require(model.keeper.anchor)
        try await offerAPlaceAhead(of: old, exact: exact, model, sync)
        let (taking, target) = try await takeAnOfferThatHangs(model, page)
        beginReflow(model)
        let putsBack = startRestore(model)
        #expect(putsBack == words, "the layout change didn't put his words back")
        if putsBack != nil {
            model.keeper.restoreDidComplete()
            model.reflowDidFinish(visible: await page.visibleRange())
        }
        page.landsAtOnce = true
        page.land()
        await taking.value
        let to = target.locations.progression
        try await until { model.keeper.anchor?.progression == to }
        #expect(model.keeper.anchor?.progression == to, "the late landing's words weren't taken")
        beginReflow(model)
        #expect(startRestore(model)?.progression == to, "the next layout change would undo the late landing")
    }

    /// The landing comes back after all, late, and is still reading its words as he turns the iPad: the layout change gives
    /// way to it, and never puts back the words he took the offer from.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false]) func aLateOfferStillSettlingIsNotUndoneByALayoutChange(exact: Bool) async throws {
        let sync = StubSync()
        let (model, page, _) = try await open(jumpBeat: { await Task.yield() }, at: 0.88, sync: sync)
        defer { page.answerWords(); model.close() }
        model.reflowReportWindow = 0
        let old = try #require(page.currentLocation)
        try await offerAPlaceAhead(of: old, exact: exact, model, sync)
        let (taking, target) = try await takeAnOfferThatHangs(model, page)
        page.holdWords = true
        page.landsAtOnce = true
        page.land()
        try await until { !page.wordsHeld.isEmpty }
        try #require(!page.wordsHeld.isEmpty, "setup: the landing is still reading its words")
        beginReflow(model)
        let putsBack = startRestore(model)
        #expect(putsBack == nil, "the layout change puts back \(putsBack?.progression ?? -1), and he went to \(target.locations.progression ?? -1)")
        page.answerWords()
        await taking.value
        try await until { model.keeper.anchor?.progression == target.locations.progression }
        #expect(model.keeper.anchor?.progression == target.locations.progression, "the late landing's words weren't taken")
    }

    /// The same offer, landing once the layout change's restore has begun with his old words: the restore gives way to it.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false]) func anOfferLandingUnderARestoreIsNotUndone(exact: Bool) async throws {
        let sync = StubSync()
        let (model, page, _) = try await open(jumpBeat: { await Task.yield() }, at: 0.88, sync: sync)
        defer { page.answerWords(); model.close() }
        model.reflowReportWindow = 0
        let old = try #require(page.currentLocation)
        try await offerAPlaceAhead(of: old, exact: exact, model, sync)
        let (taking, target) = try await takeAnOfferThatHangs(model, page)
        beginReflow(model)
        model.takeTurnUnderReflow()
        try #require(model.keeper.restoreMayMove(move: model.hisMoves), "setup: the restore is under way, for the page he is on")
        page.holdWords = true
        page.landsAtOnce = true
        page.land()
        try await until { !page.wordsHeld.isEmpty || !model.keeper.restoreMayMove(move: model.hisMoves) }
        #expect(!model.keeper.restoreMayMove(move: model.hisMoves), "the restore would still put back the page he left")
        model.keeper.restoreGaveWay()
        model.reflowDidFinish(visible: nil)
        page.answerWords()
        await taking.value
        try await until { model.keeper.anchor?.progression == target.locations.progression }
        #expect(model.keeper.anchor?.progression == target.locations.progression, "the late landing's words weren't taken")
    }

    /// He turned the page while the offer hung: a restore under way is for the page he turned to, and the offer, landing late,
    /// doesn't stop it.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false]) func anOfferHeMovedOnFromStopsNoRestore(exact: Bool) async throws {
        let sync = StubSync()
        let (model, page, _) = try await open(jumpBeat: { await Task.yield() }, at: 0.88, sync: sync)
        defer { model.close() }
        model.reflowReportWindow = 0
        let old = try #require(page.currentLocation)
        try await offerAPlaceAhead(of: old, exact: exact, model, sync)
        let (taking, _) = try await takeAnOfferThatHangs(model, page)
        let next = old.copy(locations: { $0.progression = ($0.progression ?? 0) + 0.04; $0.position = nil })
        page.currentLocation = next
        model.userTurnedPage()
        await model.locationDidChange(next)
        try await until { model.keeper.anchor?.progression == next.locations.progression }
        try #require(model.keeper.anchor?.progression == next.locations.progression, "setup: the page he turned to is his place")
        beginReflow(model)
        model.takeTurnUnderReflow()
        try #require(model.keeper.restoreMayMove(move: model.hisMoves), "setup: the restore is under way, for that page")
        page.landsAtOnce = true
        page.land()
        for _ in 0..<50 { await Task.yield() }
        #expect(model.keeper.restoreMayMove(move: model.hisMoves), "an offer he moved on from stopped the restore of his page")
        model.keeper.restoreGaveWay()
        model.reflowDidFinish(visible: nil)
        await taking.value
    }

    /// He turns the page, and jumps twice, and both jumps hang. The words of the page he turned from and of the one he is on are
    /// still being read, and come in either order: the page he is on is the one put back and kept.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func wordsReadLateNeverPutBackThePageBefore(newestFirst: Bool) async throws {
        let (model, page, app) = try await open(jumpBeat: { await Task.yield() })
        defer { model.close() }
        model.reflowReportWindow = 0
        let old = try #require(page.currentLocation)
        let next = old.copy(locations: { $0.progression = ($0.progression ?? 0) + 0.04; $0.position = nil })
        page.readsAsAsked = true
        page.holdWords = true
        let reading = Task { await model.captureAnchor() }
        try await until { page.wordsHeld.count == 1 }
        try #require(page.wordsHeld.count == 1, "setup: the first page's words are still being read")
        page.currentLocation = next
        model.userTurnedPage()
        try await until { page.wordsHeld.count == 2 }
        try #require(page.wordsHeld.count == 2, "setup: so are the next page's")
        for jumps in 1...2 {
            let before = model.jumpsPastTheVeil
            let target = next.copy(locations: { $0.progression = ($0.progression ?? 0) + 0.3 * Double(jumps); $0.position = nil })
            Task { await model.go(to: target, rememberBack: true) }
            try await until { page.out == jumps && model.jumpsPastTheVeil == before + 1 }
            try #require(page.out == jumps && model.jumpsPastTheVeil == before + 1, "setup: jump \(jumps) is past its veil")
        }
        page.holdWords = false
        if newestFirst {
            while page.wordsHeld.count > 1 { page.answer(1) }
            try await until { model.keeper.anchor?.progression == next.locations.progression }
            try #require(model.keeper.anchor?.progression == next.locations.progression, "setup: his page's words are taken first")
        }
        while !page.wordsHeld.isEmpty { page.answer(0) }
        _ = await reading.value
        // The saved place is read back from text, which can change its last digit.
        func isKept() -> Bool { abs((savedPlace(app)?.locations.progression ?? -1) - (next.locations.progression ?? -2)) < 1e-9 }
        try await until { isKept() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(isKept(), "the page he is on wasn't kept")
        beginReflow(model)
        #expect(startRestore(model)?.progression == next.locations.progression, "the layout change didn't put back the page he is on")
        while page.out > 0 { page.refuse() }
    }

    /// The same past its veil to another chapter is still on its way: a slow chapter's restore never puts back the page he left.
    @Test(.timeLimit(.minutes(1))) func aJumpToAnotherChapterPastItsVeilStillHasTheRestoreGiveWay() async throws {
        let (model, page, _) = try await open(jumpBeat: { await Task.yield() })
        defer { model.close() }
        let (jump, _) = try await jump(model, page)
        try await until { model.jumpsPastTheVeil == 1 }
        try #require(model.jumpsPastTheVeil == 1, "setup: the jump is past its veil")
        beginReflow(model)
        #expect(startRestore(model) == nil, "the restore puts back the page he left")
        page.land()
        await jump.value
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

    /// Where in the landing the page turns: once the chapter's place is measured, or once the jump has come back; or, for
    /// a link to the chapter's heading in place of the Contents entry, once it has come back (anyhoo#1503).
    nonisolated enum Moment: String { case measured, back, link }
    private nonisolated static let upright = CGSize(width: 466, height: 678)
    private nonisolated static let narrow = CGSize(width: 951, height: 607), wide = CGSize(width: 1180, height: 560)
    /// Each moment turned both ways. `back` takes every size: three of its turns have each found a fault of their own. With
    /// the fixes off, `measured` and `back` fail from `narrow` to `upright`; the rest pass, and are here for what they cover.
    private nonisolated static let turns: [(Moment, [CGSize])] = [
        (.measured, [upright, narrow]), (.measured, [narrow, upright]),
        (.back, [upright, narrow]), (.back, [upright, wide]), (.back, [narrow, upright]), (.back, [wide, upright]),
        (.link, [upright, narrow]), (.link, [narrow, upright]),
    ]

    /// The page turns with the chapter's place already measured, before or after the landing: the same number is another
    /// page in the other layout, so he ends on the chapter's heading, not on the number. One page to a spread: build 146's
    /// log had 0.77419 upright, 0.7778 on its side, and the number alone opened the spread before. A spread to one page:
    /// Readium still names the old page as the new one shows another, further on.
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: turns)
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
        switch moment {
        case .measured: model.jumpMeasuredForTest = turnOnce
        case .back, .link: model.jumpBackForTest = { turnOnce($0?.locations.progression) }
        }
        if moment == .link { await model.follow(rig.entry.link) } else { await model.go(to: rig.entry) }
        try #require(turned, "setup: the page turned during the landing")
        try await settled()
        try await expectHeadingOnPage(host)
        let saved = try #require(model.keptPlace, "his jump was kept")
        #expect(saved.href.string.hasSuffix("909196632077550380_1342-h-9.htm.html"), "the place kept is in \(saved.href.string)")
        let kept = try #require(model.keeper.anchor), range = await host.pageRange(), shown = try #require(range)
        #expect(shown.contains(ReadingAnchor(href: kept.href, progression: kept.progression, text: nil)), "his anchor, at \(kept.progression), is off the page he ends on")
    }

    /// anyhoo#1636: the old layout's offset, carried over, left the page between two spreads with the heading on it. The
    /// restore took that for his place, and Readium then moved the page to the spread before. The page is put there each
    /// time a restore judges it, so he must still end on a whole page with the heading on it. Put `ahead` of the heading's
    /// page, its first move off there is put back for 300 ms, as WebKit does with a page scrolled twice in a row: seen
    /// still between the pages, the heading was taken for his page's, and he ended on the page before (run 52515230044).
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: [[upright, narrow], [narrow, upright]], [true, false])
    func aPageBetweenTwoPagesIsNotHisPlace(sizes: [CGSize], ahead: Bool) async throws {
        struct Put: Decodable { var x: Double; var heading: Double; var v: Double }
        let rig = try await LastResortHostTests.rig("jump-between-\(Int(sizes[0].width))-\(Int(sizes[1].width))-\(ahead)")
        let model = rig.model, host = rig.host
        defer { host.beforeRestoreJudgesForTest = nil; model.close(); rig.window.isHidden = true }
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
        var turned = false, puts: [Put] = []
        host.beforeRestoreJudgesForTest = {
            let script = """
            (function () {
              const h = document.getElementById("pgepubid00295"), se = document.scrollingElement, v = se.clientWidth;
              if (!h || !v) { return null; }
              const heading = h.getBoundingClientRect().left + se.scrollLeft;
              delete se.scrollLeft;
              se.scrollLeft = Math.floor((heading + 1) / v) * v + v * \(ahead ? -0.1 : 0.04);
              if (\(ahead)) {
                const at = se.scrollLeft, own = Object.getOwnPropertyDescriptor(Element.prototype, "scrollLeft");
                let putBack = false;
                Object.defineProperty(se, "scrollLeft", {
                  configurable: true,
                  get: function () { return own.get.call(this); },
                  set: function (x) {
                    const between = own.get.call(this) === at;
                    own.set.call(this, x);
                    if (putBack || !between) { return; }
                    putBack = true;
                    own.set.call(this, at);
                    setTimeout(() => { if (own.get.call(this) === at) { own.set.call(this, x); } }, 300);
                  },
                });
              }
              return JSON.stringify({ x: se.scrollLeft, heading: heading, v: v });
            })()
            """
            guard turned, let json = try? await host.navigator.answer(script) as? String,
                  let put = try? JSONDecoder().decode(Put.self, from: Data(json.utf8)) else { return }
            print("JUMPREFLOW put between two pages, at \(put.x) of pages \(put.v) wide, the heading at \(put.heading)")
            puts.append(put)
        }
        model.jumpBackForTest = { _ in
            guard !turned else { return }
            turned = true
            turn(to: sizes[1])
        }
        await model.go(to: rig.entry)
        try #require(turned, "setup: the page turned during the landing")
        try await settled()
        let put = try #require(puts.last, "setup: a restore judged the page between two pages")
        try #require(put.heading >= put.x && put.heading < put.x + put.v, "setup: the heading was on the page between two pages")
        try #require(abs(put.x - (put.x / put.v).rounded() * put.v) > 10, "setup: the page was between two pages")
        try await expectHeadingOnPage(host)
        let now = try #require(host.screenNow())
        let offset = abs(now.scrollLeft), page = (offset / now.viewportWidth).rounded() * now.viewportWidth
        #expect(abs(offset - page) <= 2, "he ended between two pages, at \(offset) pt of pages \(now.viewportWidth) pt wide")
    }

    /// The page's script still sees the next page as his words are read, for two reads or for every one, and the page
    /// then turns: the words held are never the next page's, and he stays on the chapter's heading (anyhoo#1584). When it
    /// is the scroll view that is behind, as after a Cloud landing, the script's words are taken (gatefold#793), unless the
    /// page `moves` as the read waits for it: then they are read again on the page it moved to.
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: [(2, false, false), (1000, false, false), (1000, true, false), (1, true, true)])
    func wordsReadWhileTheScriptIsBehindTheScreenAreNotHis(lateReads: Int, screenBehind: Bool, moves: Bool) async throws {
        let rig = try await LastResortHostTests.rig("jump-late-script-\(lateReads)-\(screenBehind)-\(moves)")
        let model = rig.model, host = rig.host
        defer { model.close(); rig.window.isHidden = true }
        func settled() async throws {
            _ = await Self.waitFor(30) { model.keeper.reflowing == nil && !host.isLoadingChapter }
            try await Task.sleep(for: .seconds(3))
            _ = await Self.waitFor(30) { model.keeper.reflowing == nil && !host.isLoadingChapter }
        }
        await model.go(to: rig.entry)
        try await settled()
        try await expectHeadingOnPage(host)
        let sized = await host.screenWhenSized(within: .seconds(5))
        try #require(sized != nil, "setup: the screen can be read")
        _ = try await host.navigator.answer(ReaderJS.install)
        let set = try await host.navigator.answer("""
        (function () {
          const g = window.gatefold, se = document.scrollingElement, anchor = g.anchor, geometry = g.geometry;
          let left = \(lateReads), late = false, behind = true;
          window.lateReads = 0;
          if (\(screenBehind)) {
            Object.defineProperty(window, "scrollX", { configurable: true, get: function () { return se.scrollLeft + (behind ? window.innerWidth : 0); } });
          }
          function onTheNextPage(read) {
            const x = se.scrollLeft;
            se.scrollLeft = x + window.innerWidth;
            try { return read(); } finally { se.scrollLeft = x; }
          }
          g.anchor = function (fx, ids) {
            if (left <= 0) { return anchor.call(g, fx, ids); }
            left -= 1; late = true; window.lateReads += 1;
            return onTheNextPage(function () { return anchor.call(g, fx, ids); });
          };
          g.geometry = function () {
            if (!late) { return geometry.call(g); }
            late = false;
            if (\(moves)) { setTimeout(function () { behind = false; se.scrollLeft += 2 * window.innerWidth; }, 100); }
            return onTheNextPage(function () { return geometry.call(g); });
          };
          return true;
        })()
        """) as? Bool
        try #require(set == true, "setup: the page's script answers from the next page")
        let taken = moves ? await host.currentAnchor()?.0 : await model.captureAnchor()
        let late = try await host.navigator.answer("window.lateReads") as? Int
        try #require((late ?? 0) > 0, "setup: his words were read while the script was behind")
        if moves {
            let range = await host.pageRange(), shown = try #require(range), read = try #require(taken)
            #expect(shown.contains(ReadingAnchor(href: read.href, progression: read.progression, text: nil)),
                    "the words of a page he left as they were read were kept: \(read.progression), off the page on screen (\(shown.start)..\(shown.end))")
            return
        }
        if screenBehind {
            #expect(taken?.text != nil, "the words of a page whose scroll view is behind were refused")
            #expect((late ?? 8) < 8, "they were read \(late ?? -1) times, as often as a page that never answers")
            return
        }
        #expect((taken == nil) == (lateReads > 2), "words are taken once the script catches up, and never before")
        let range = await host.pageRange(), shown = try #require(range), kept = try #require(model.keeper.anchor)
        print("JUMPREFLOW late script \(lateReads): \(late ?? -1) late reads, anchor \(kept.progression), page \(shown.start)..\(shown.end)")
        #expect(shown.contains(ReadingAnchor(href: kept.href, progression: kept.progression, text: nil)),
                "his anchor, at \(kept.progression), is off the page on screen (\(shown.start)..\(shown.end))")
        let size = CGSize(width: 1180, height: 560)
        model.updateLayout(ReaderLayoutResolver.resolve(LayoutInput(containerSize: size)), reason: .rotation)
        rig.window.frame = CGRect(origin: .zero, size: size)
        rig.window.rootViewController?.view.frame = rig.window.bounds
        host.view.frame = rig.window.bounds
        rig.window.layoutIfNeeded()
        try await settled()
        // By its words, not its element: the restore puts a column break inside the heading to start the left page with
        // his words, and the element's own box then begins on the page before.
        let words = await host.progression(of: "CHAPTER XXXVII."), after = await host.pageRange()
        let at = try #require(words, "the heading's words were found in the file on screen"), end = try #require(after)
        print("JUMPREFLOW late script \(lateReads): after the turn the heading's words at \(at), page \(end.start)..\(end.end)")
        #expect(end.contains(ReadingAnchor(href: end.href, progression: at, text: nil)),
                "the chapter's heading, its words at \(at), is off the page on screen (\(end.start)..\(end.end))")
    }

    /// A place in the chapter's text: its words, and where they start among the chapter's letters, which no layout changes.
    private struct Marked: Decodable { var at: Int; var words: String; var after: String?; var kind: String }
    /// Where a place is as laid out now, the page on screen, and one page's (or spread's) share of the chapter.
    private struct Now: Decodable { var p: Double; var s: Double; var e: Double; var page: Double { e - s } }

    /// The chapter's letters, and where one is drawn. The test's own, so that it never asks the code under test.
    private static let letters = """
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT), nodes = []; let text = "";
    while (walker.nextNode()) { nodes.push([walker.currentNode, text.length]); text += walker.currentNode.data; }
    const se = document.scrollingElement;
    function place(i) {
      let lo = 0, hi = nodes.length - 1;
      while (lo < hi) { const mid = (lo + hi + 1) >> 1; if (nodes[mid][1] <= i) { lo = mid; } else { hi = mid - 1; } }
      const r = document.createRange(), o = i - nodes[lo][1];
      r.setStart(nodes[lo][0], o); r.setEnd(nodes[lo][0], o + 1);
      const b = r.getBoundingClientRect();
      return b.width || b.height ? (b.left + Math.abs(se.scrollLeft)) / se.scrollWidth : -1;
    }
    """

    /// Places to try: `spread` evenly through the chapter, some whose words cross onto the next page, and some whose four
    /// words are also a page to three pages away: each once with the text after them, as a highlight or a search result
    /// has it, and once bare, when nothing tells the two apart.
    private static func marks(spread: Int, crossing: Int, repeated: Int) -> String {
        """
        (function(){ \(letters)
          const page = window.innerWidth / se.scrollWidth, out = [], words = [], re = /\\S+/g; let m;
          while ((m = re.exec(text))) { words.push([m.index, m[0]]); }
          function said(k, n) { return words.slice(k, k + n).map(function (w) { return w[1]; }).join(" "); }
          function add(k, n, kind, after) { out.push({ at: words[k][0], words: said(k, n), after: after, kind: kind }); }
          function following(k) { const end = words[k][0] + words[k][1].length; return text.slice(end, end + 200); }
          const from = Math.floor(words.length * 0.1), to = Math.floor(words.length * 0.9);
          for (let i = 0; i < \(spread); i++) { add(from + Math.floor((to - from) * i / \(spread)), 10, "even"); }
          let left = \(crossing);
          for (let k = from; k < to && left > 0; k++) {
            const a = place(words[k][0]), b = place(words[k + 7][0]);
            if (a > 0 && b > 0 && Math.floor(a / page + 0.001) !== Math.floor(b / page + 0.001)) {
              add(k, 10, "crossing"); left -= 1; k += Math.floor((to - from) / \(max(1, crossing + 1)));
            }
          }
          const seen = new Map(); left = \(repeated);
          for (let k = from; k < to && left > 0; k++) {
            const four = said(k, 4), before = seen.get(four); seen.set(four, k);
            if (before === undefined) { continue; }
            const a = place(words[before][0]), b = place(words[k][0]);
            if (a > 0 && b > 0 && b - a > page && b - a < 3 * page) { add(k, 4, "repeated", following(k + 3)); add(k, 4, "bare"); left -= 1; k += 300; }
          }
          return JSON.stringify(out);
        })()
        """
    }

    /// He lands on a place and turns the iPad before the page's words are taken, at places all through a real chapter, from
    /// one page to a spread and back. The page he ends on holds the words he jumped to, and is never further from them than
    /// the place's old number would have taken him (anyhoo#1503). Bare words that are also near by keep that number.
    @Test(.timeLimit(.minutes(12)), .noPageCount) func aTurnRightAfterAJumpEndsOnItsWords() async throws {
        let rig = try await LastResortHostTests.rig("jump-words")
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
            try await Task.sleep(for: .milliseconds(1500))
            _ = await Self.waitFor(30) { model.keeper.reflowing == nil && !host.isLoadingChapter }
        }
        func ask<T: Decodable>(_ script: String, _ type: T.Type) async throws -> T {
            let web = try #require(host.webOnScreenForTest)
            let json = try await web.evaluateJavaScript(script) as? String
            return try JSONDecoder().decode(type, from: Data(try #require(json, "the page answered").utf8))
        }
        // `s` and `e` from the scroll view, what the screen shows.
        func now(_ mark: Marked) async throws -> Now {
            var now = try await ask("(function(){ \(Self.letters) return JSON.stringify({ p: place(\(mark.at)), s: 0, e: 0 }); })()", Now.self)
            let scroll = try #require(host.webOnScreenForTest).scrollView
            now.s = Double(scroll.contentOffset.x / scroll.contentSize.width)
            now.e = now.s + Double(scroll.bounds.width / scroll.contentSize.width)
            return now
        }
        await model.go(to: rig.entry)
        try await settled()
        let sizes = [Self.upright, CGSize(width: 951, height: 607)]
        let marks = try await ask(Self.marks(spread: 8, crossing: 4, repeated: 4), [Marked].self)
        try #require(marks.filter { $0.kind == "even" }.count == 8 && marks.contains { $0.kind == "crossing" } && marks.contains { $0.kind == "repeated" } && marks.contains { $0.kind == "bare" },
                     "setup: the chapter gave \(marks.map(\.kind))")
        // How many pages lie between a page and the place, 0 when it is on it.
        func off(_ start: Double, _ now: Now) -> Double {
            if now.p >= start - 0.0005, now.p < start + now.page - 0.0005 { return 0 }
            return max(1, (abs(now.p - start) / now.page).rounded(.down))
        }
        var missed = 0, undecided = 0, byNumber = 0, worse = 0, tried = 0, side = 0
        for mark in marks {
            for _ in 0..<2 {
                let before = try await now(mark)
                try #require(before.p > 0, "the place is drawn")
                let file = try #require(host.navigator.currentLocation)
                let place = Locator(href: file.href, mediaType: file.mediaType, locations: .init(progression: before.p), text: .init(after: mark.after, highlight: mark.words))
                var turned = false
                model.jumpBackForTest = { _ in
                    guard !turned else { return }
                    turned = true
                    side = 1 - side
                    turn(to: sizes[side])
                }
                await model.go(to: place, rememberBack: true)
                try #require(turned, "setup: the page turned as the jump came back")
                try await settled()
                let after = try await now(mark)
                let ended = off(after.s, after), number = off((before.p / after.page + 0.0005).rounded(.down) * after.page, after)
                tried += 1
                if ended > 0, mark.kind == "bare" { undecided += 1 } else if ended > 0 { missed += 1 }
                if number > 0 { byNumber += 1 }
                if ended > number { worse += 1 }
                print("JUMPWORDS \(mark.kind) to \(Int(sizes[side].width)): was \(before.p), now \(after.p), page \(after.s)..\(after.e): \(ended) pages off, its number alone \(number)")
            }
        }
        print("JUMPWORDS total: \(missed) of \(tried) ended off his words' page, and \(undecided) with bare words also near by; by its number alone \(byNumber); further than that number \(worse)")
        #expect(missed == 0, "\(missed) of \(tried) turns ended off the page with the words he jumped to")
        #expect(worse == 0, "\(worse) of \(tried) ended further from his words than the number would have")
    }

    /// anyhoo#1601: the turn to two pages starts the left page at the chapter's title, by a column break inside its heading,
    /// and the chapter picked again, in Contents or by a link, opened the pages before its title.
    @Test(.timeLimit(.minutes(4)), .noPageCount)
    func aChapterPickedAgainAfterATurnShowsItsTitle() async throws {
        let rig = try await LastResortHostTests.rig("jump-again-after-turn")
        let model = rig.model, host = rig.host
        defer { model.close(); rig.window.isHidden = true }
        func settled() async throws {
            _ = await Self.waitFor(30) { model.keeper.reflowing == nil && !host.isLoadingChapter }
            try await Task.sleep(for: .seconds(3))
            _ = await Self.waitFor(30) { model.keeper.reflowing == nil && !host.isLoadingChapter }
        }
        func expectTitleOnPage(_ when: String) async throws {
            let words = await host.progression(of: "CHAPTER XXXVII."), range = await host.pageRange()
            let at = try #require(words), shown = try #require(range)
            print("JUMPREFLOW again: \(when), the title at \(at), page \(shown.start)..\(shown.end)")
            #expect(shown.contains(ReadingAnchor(href: shown.href, progression: at, text: nil)),
                    "\(when), the title, at \(at), is off the page on screen (\(shown.start)..\(shown.end))")
        }
        await model.go(to: rig.entry)
        try await settled()
        // How far down its column the title falls differs from device to device, and it gets a break only when it is more
        // than two lines down. On two pages it follows six lines here, so every device gives it one.
        let lines = """
        (function(){
          const heading = document.getElementById("pgepubid00295"), style = document.createElement("style"), above = document.createElement("p");
          style.textContent = "#lines-above{display:none} @media (min-width:1000px){#lines-above{display:block;break-before:column}"
            + " #pgepubid00295{break-before:auto!important;page-break-before:auto!important}}";
          above.id = "lines-above";
          above.innerHTML = Array(6).fill("The chapter before.").join("<br/>");
          document.head.append(style);
          heading.before(above);
          return true;
        })()
        """
        let added = try await host.navigator.answer(lines) as? Bool
        try #require(added == true, "setup: six lines go above the title")
        _ = await model.captureAnchor()
        let spread = CGSize(width: 1180, height: 560)
        model.updateLayout(ReaderLayoutResolver.resolve(LayoutInput(containerSize: spread)), reason: .rotation)
        rig.window.frame = CGRect(origin: .zero, size: spread)
        rig.window.rootViewController?.view.frame = rig.window.bounds
        host.view.frame = rig.window.bounds
        rig.window.layoutIfNeeded()
        try await settled()
        let broken = try await host.navigator.answer("!!document.getElementById('gatefold-pin')") as? Bool
        try #require(broken == true, "setup: a column break starts the left page at the title")
        try await expectTitleOnPage("after the turn")
        await model.go(to: rig.entry)
        try await settled()
        try await expectTitleOnPage("picked again in Contents")
        await model.follow(rig.entry.link)
        try await settled()
        try await expectTitleOnPage("picked again by a link")
    }

    nonisolated enum Way: String { case contents, link, search, highlight }
    /// anyhoo#1535, anyhoo#1565: he picks the chapter on a spread, in Contents, by a link in the book or by its words, its heading on the right-hand page, and then goes to one page: that page
    /// has the heading, and it is his place. So does the one page the book opens on if he closes it on the spread.
    /// Each way once and both spreads: with the fixes off, each of these fails.
    @Test(.timeLimit(.minutes(4)), .noPageCount, arguments: [
        (narrow, Way.search), (narrow, .highlight), (wide, .contents), (wide, .link),
    ])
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
