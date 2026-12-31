import Foundation
import GatefoldCore
import ReadiumShared
import Testing
@testable import Gatefold

/// A page whose jumps of his end as the test says (`RefusedJumps.Outcome`): taken, or never went.
@MainActor
final class RefusingPage: ReaderPage {
    var currentLocation: Locator?
    /// The screen as the web view's scroll view has it, when a test needs it read.
    var screen: ScreenNow?
    func screenNow() -> ScreenNow? { screen }
    /// How each jump of his ends, in turn; taken once they run out.
    var outcomes: [RefusedJumps.Outcome] = []
    private(set) var paths: [RefusedJumpCounts.Path] = []
    private(set) var drops: [RefusedJumps.Drop] = []
    /// The places his jumps were sent to.
    private(set) var sent: [Locator] = []
    /// Reads of a match's words: a search's settle on its match.
    private(set) var wordReads = 0

    /// Holds the read of the page's first words, as a busy web view does.
    var wordsWait: (@MainActor () async -> Void)?
    /// Holds a jump of his: its go hasn't come back.
    var jumpWait: (@MainActor () async -> Void)?
    /// Whether that jump waits because Readium has refused it so far, as a busy one does.
    var refusesWhileHeld = false
    private(set) var holdsHisJump = false
    /// Holds Back: its chapter is slow to load.
    var backWait: (@MainActor () async -> Void)?
    /// The page Readium names for a place it is sent to: the start of the page that holds it.
    var names: (Locator) -> Locator = { $0 }
    /// Whether Readium takes Back.
    var takesBack = true

    init(at location: Locator) { currentLocation = location }

    @discardableResult func go(to locator: Locator) async -> Bool {
        await backWait?()
        guard takesBack else { return false }
        currentLocation = names(locator)
        return true
    }
    func go(to link: ReadiumShared.Link) async {}
    func go(his locator: Locator, path: RefusedJumpCounts.Path, limit: Duration) async -> RefusedJumps.Outcome {
        sent.append(locator)
        let outcome = next(path)
        await waitHeld()
        if outcome.went { currentLocation = locator }
        return outcome
    }
    func go(his link: ReadiumShared.Link, path: RefusedJumpCounts.Path, limit: Duration) async -> RefusedJumps.Outcome {
        let outcome = next(path)
        await waitHeld()
        if outcome.went { currentLocation = Locator(href: link.url(), mediaType: .xhtml, locations: .init(progression: 0)) }
        return outcome
    }
    private func waitHeld() async {
        holdsHisJump = refusesWhileHeld
        await jumpWait?()
        holdsHisJump = false
    }
    func dropHeldJump(_ why: RefusedJumps.Drop) { drops.append(why) }
    /// The page shows words with nothing over it and nothing on its way; while false, `whenSettled` waits for `settle()`.
    var settled = true
    private var settleWaiters: [@MainActor () -> Void] = []
    func whenSettled(_ then: @escaping @MainActor () -> Void) {
        if settled { then() } else { settleWaiters.append(then) }
    }
    /// The earlier jump's chapter has come: the page shows its words.
    func settle() {
        settled = true
        let waiting = settleWaiters
        settleWaiters = []
        waiting.forEach { $0() }
    }
    private func next(_ path: RefusedJumpCounts.Path) -> RefusedJumps.Outcome {
        paths.append(path)
        return outcomes.isEmpty ? .taken : outcomes.removeFirst()
    }

    func visibleRange() async -> VisibleRange? {
        guard let here = currentLocation else { return nil }
        let start = here.locations.progression ?? 0
        return VisibleRange(href: here.href.string, start: start, end: min(1, start + 0.03), text: "words on the page")
    }
    func progression(of quote: String) async -> Double? {
        wordReads += 1
        return currentLocation?.locations.progression
    }
    func currentAnchor() async -> (ReadingAnchor, Locator)? {
        await wordsWait?()
        guard let here = currentLocation else { return nil }
        return (ReadingAnchor(href: here.href.string, progression: here.locations.progression ?? 0, text: "words on the page"), here)
    }
}

/// `book`, whose lookup of a place in the whole book, the scrubber's, waits at `gate`.
private func heldPublication(_ book: Publication, findingPlacesAfter gate: LeaveGate) -> Publication {
    struct Files: Container {
        let book: Publication
        var sourceURL: AbsoluteURL? { nil }
        var entries: Set<AnyURL> { [] }
        subscript(url: any URLConvertible) -> Resource? { book.get(url) }
    }
    final class HeldLocator: LocatorService {
        let book: Publication, gate: LeaveGate
        init(book: Publication, gate: LeaveGate) { (self.book, self.gate) = (book, gate) }
        func locate(progression: Double) async -> Locator? {
            await gate.wait()
            return await book.locate(progression: progression)
        }
    }
    return Publication(manifest: book.manifest, container: Files(book: book),
                       servicesBuilder: .init(locator: { _ in HeldLocator(book: book, gate: gate) },
                                              positions: { _ in book.findService(PositionsService.self) }))
}

/// His jump that Readium never took is never a silent flash: the pill says so, as Back's does, and one more tap sends it
/// again. A jump that didn't go puts up no way back (he never left), and a search that didn't go never settles on a match.
@MainActor @Suite(.serialized) struct RefusedJumpModelTests {
    private struct Open {
        let model: ReaderModel
        let page: RefusingPage
        let publication: Publication
        let start: Locator
        let app: AppModel

        @MainActor var saved: Locator? {
            app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
        }
    }

    /// `finding` holds the scrubber as it finds its place in the book.
    private func open(finding: LeaveGate? = nil) async throws -> Open {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "refused-jump-\(UUID().uuidString)"))
        await app.library.refresh()
        var publication = try await ReaderSyncTests.publication()
        if let finding { publication = heldPublication(publication, findingPlacesAfter: finding) }
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let start = Locator(href: try #require(AnyURL(string: publication.readingOrder[10].url().string)), mediaType: .xhtml,
                            locations: .init(progression: 0.4, totalProgression: 0.30))
        let page = RefusingPage(at: start)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        await model.load()
        await model.locationDidChange(start)
        return Open(model: model, page: page, publication: publication, start: start, app: app)
    }

    /// Each of his jumps, as he makes it, and the path its count goes under.
    enum Jump: String, CaseIterable, Sendable { case scrubber, contents, link, highlight, search, bookmark }

    private func make(_ jump: Jump, _ o: Open) async throws {
        let target = o.publication.readingOrder[14]
        let place = Locator(href: try #require(AnyURL(string: target.url().string)), mediaType: .xhtml,
                            locations: .init(progression: 0.5, totalProgression: 0.6),
                            text: .init(highlight: "the words he wants"))
        switch jump {
        case .scrubber: await o.model.go(toProgression: 0.6, rememberBack: true)
        case .contents: await o.model.go(to: TOCEntry(id: 0, title: "Letter", level: 0, link: target, progression: 0.6))
        case .link: await o.model.follow(target)
        case .highlight: await o.model.go(to: place, rememberBack: true)
        case .search: await o.model.go(to: place, rememberBack: true, markingTheMatch: true)
        case .bookmark:
            let json = #"{"id":"\#(UUID().uuidString)","anchor":{"href":"\#(target.url().string)","progression":0.5},"title":"Letter","totalProgression":0.6,"created":0}"#
            await o.model.go(to: try JSONDecoder().decode(Bookmark.self, from: Data(json.utf8)))
        }
    }

    private func path(_ jump: Jump) -> RefusedJumpCounts.Path {
        switch jump {
        case .scrubber: .scrubber
        case .contents: .contents
        case .link: .link
        case .highlight: .highlight
        case .search: .search
        case .bookmark: .bookmark
        }
    }

    @Test(arguments: Jump.allCases)
    func aJumpOfHisGoesThroughTheHeldPathUnderItsOwnName(_ jump: Jump) async throws {
        let o = try await open()
        try await make(jump, o)
        #expect(o.page.paths == [path(jump)], "his \(jump) jump didn't go through the held path under its own name")
        #expect(!o.model.jumpGaveUp)
        o.model.close()
    }

    @Test(arguments: Jump.allCases)
    func aJumpStillRefusedAtItsLimitSaysSoAndOneMoreTapSendsItAgain(_ jump: Jump) async throws {
        let o = try await open()
        o.page.outcomes = [.gaveUp]
        try await make(jump, o)
        #expect(o.model.jumpGaveUp, "his \(jump) jump that never went was a silent flash")
        #expect(o.model.pillUp, "the pill isn't up to say so")
        #expect(o.model.backLabel == "Couldn't get there. Try again")
        #expect(o.model.backLocator == nil, "a jump that never went put up a way back to the page he never left")
        await o.model.pillTapped()
        #expect(o.page.paths == [path(jump), path(jump)], "the pill's tap didn't send his \(jump) jump again")
        #expect(!o.model.jumpGaveUp, "the pill still says the jump didn't go after it went")
        o.model.close()
    }

    /// Given up on while an earlier jump's chapter still loads (a bare page, a spinner): the pill waits for a page of
    /// words, so it never says it gave up over a page still saying it is trying (after7, run 47337595533).
    @Test func aJumpThatGaveUpSaysSoOnlyOverAPageOfWords() async throws {
        let o = try await open()
        o.page.outcomes = [.gaveUp]
        o.page.settled = false
        try await make(.scrubber, o)
        #expect(!o.model.jumpGaveUp, "the pill said the jump didn't go over a page still loading")
        #expect(!o.model.pillUp)
        o.page.settle()
        #expect(o.model.jumpGaveUp, "the pill never said so once the page showed its words")
        #expect(o.model.backLabel == "Couldn't get there. Try again")
        await o.model.pillTapped()
        #expect(o.page.paths == [.scrubber, .scrubber], "the pill's tap didn't send the jump again")
        o.model.close()
    }

    /// A move of his before the page settles: the jump that gave up is no longer the one he wants, so no pill comes.
    @Test func aMoveOfHisBeforeThePageSettlesTakesTheGaveUpPillAway() async throws {
        let o = try await open()
        o.page.outcomes = [.gaveUp]
        o.page.settled = false
        try await make(.scrubber, o)
        o.model.userTurnedPage()
        o.page.settle()
        #expect(!o.model.jumpGaveUp, "the pill offered his old jump after he turned on")
        o.model.close()
    }

    /// The book closes before the page settles: nothing comes up after.
    @Test func theCloseBeforeThePageSettlesPutsUpNoPill() async throws {
        let o = try await open()
        o.page.outcomes = [.gaveUp]
        o.page.settled = false
        try await make(.scrubber, o)
        o.model.close()
        o.page.settle()
        #expect(!o.model.jumpGaveUp, "the pill came up on a closed book")
    }

    @Test func aJumpRefusedWithReadiumIdleSaysSoToo() async throws {
        let o = try await open()
        o.page.outcomes = [.refused]
        try await make(.scrubber, o)
        #expect(o.model.jumpGaveUp, "a jump Readium refused while idle was a silent flash")
        o.model.close()
    }

    @Test(arguments: [RefusedJumps.Outcome.replaced, .dropped(.hisMove), .dropped(.closed)])
    func aJumpReplacedOrDroppedSaysNothingAndPutsUpNoWayBack(_ outcome: RefusedJumps.Outcome) async throws {
        let o = try await open()
        o.page.outcomes = [outcome]
        try await make(.scrubber, o)
        #expect(!o.model.jumpGaveUp, "a jump his own newer move ended said it didn't go")
        #expect(o.model.backLocator == nil, "a jump that never went put up a way back")
        o.model.close()
    }

    @Test func aSearchThatNeverWentNeverSettlesOnItsMatch() async throws {
        let o = try await open()
        o.page.outcomes = [.gaveUp]
        try await make(.search, o)
        #expect(o.page.wordReads == 0, "a search that never went looked for its match on the page he never left")
        o.model.close()
    }

    @Test func aTurnOfHisAfterAJumpThatGaveUpTakesTheTryAgainAway() async throws {
        let o = try await open()
        o.page.outcomes = [.gaveUp]
        try await make(.scrubber, o)
        try #require(o.model.jumpGaveUp)
        o.model.userTurnedPage()
        #expect(!o.model.jumpGaveUp, "the pill still offers his old jump after he turned on")
        await o.model.pillTapped()
        #expect(o.page.paths == [.scrubber], "the old jump was sent after he turned on")
        o.model.close()
    }

    @Test func backDropsAJumpOfHisStillHeld() async throws {
        let o = try await open()
        try await make(.scrubber, o)
        try #require(o.model.backLocator != nil)
        await o.model.goBack()
        #expect(o.page.drops == [.hisMove], "Back left a held jump of his to land after it")
        o.model.close()
    }

    private func place(_ o: Open, _ progression: Double, total: Double) -> Locator {
        o.start.copy(locations: { $0.progression = progression; $0.totalProgression = total })
    }

    /// He never got there, so closing the book never saves it (anyhoo#1533).
    @Test(arguments: Jump.allCases)
    func aJumpThatNeverWentIsNotHisPlaceWhenHeClosesTheBook(_ jump: Jump) async throws {
        let o = try await open()
        let read = place(o, 0.5, total: 0.32)
        o.page.currentLocation = read
        o.model.userTurnedPage()
        await o.model.locationDidChange(read)
        await o.model.turnLook?.value
        try #require(o.saved?.locations.progression == 0.5, "his turn wasn't kept")
        o.page.outcomes = [.gaveUp]
        try await make(jump, o)
        o.model.close()
        #expect(o.saved?.href.string == read.href.string, "closing saved where his refused \(jump) jump was bound")
        #expect(o.saved?.locations.progression == 0.5)
    }

    /// The app goes inactive with his jump held, which keeps where it's bound, and then the jump never goes: his place is
    /// the page he never left again, whether or not he then closes the book (anyhoo#1533).
    @Test(arguments: Jump.allCases)
    func aJumpHeldAsTheAppWentInactiveThatNeverWentLeavesHisPlace(_ jump: Jump) async throws {
        let o = try await open()
        let read = place(o, 0.5, total: 0.32)
        o.page.currentLocation = read
        o.model.userTurnedPage()
        await o.model.locationDidChange(read)
        await o.model.turnLook?.value
        try #require(o.saved?.locations.progression == 0.5, "his turn wasn't kept")
        let held = LeaveGate()
        o.page.jumpWait = { await held.wait() }
        o.page.outcomes = [.gaveUp]
        let going = Task { try await make(jump, o) }
        await held.arrival()
        // As the app going inactive does (`GatefoldApp`).
        let owed = try #require(o.model.owedPlaceOnLeaving())
        try #require(o.saved?.href.string != read.href.string, "leaving didn't keep the jump's target")
        await o.model.keepOwedPlace(owed)
        await held.open()
        try await going.value
        #expect(o.saved?.href.string == read.href.string, "the place is still where his refused \(jump) jump was bound")
        #expect(o.saved?.locations.progression == 0.5)
        o.model.close()
        for _ in 0..<50 { await Task.yield() }
        #expect(o.saved?.href.string == read.href.string, "closing saved where his refused \(jump) jump was bound")
        #expect(o.saved?.locations.progression == 0.5)
    }

    /// The same, with the leave still reading the page as the jump gives up: its write of where the jump was bound never lands.
    @Test(.timeLimit(.minutes(1)), arguments: [Jump.scrubber, .highlight])
    func aLeaveStillReadingThePageNeverWritesARefusedJumpsTarget(_ jump: Jump) async throws {
        let o = try await open()
        let read = place(o, 0.5, total: 0.32)
        o.page.currentLocation = read
        o.model.userTurnedPage()
        await o.model.locationDidChange(read)
        await o.model.turnLook?.value
        let held = LeaveGate(), words = LeaveGate()
        o.page.jumpWait = { await held.wait() }
        o.page.outcomes = [.gaveUp]
        let going = Task { try await make(jump, o) }
        await held.arrival()
        o.page.wordsWait = { [page = o.page] in
            page.wordsWait = nil
            await words.wait()
        }
        let owed = try #require(o.model.owedPlaceOnLeaving())
        let leave = Task { await o.model.keepOwedPlace(owed) }
        await words.arrival()
        await held.open()
        try await going.value
        await words.open()
        await leave.value
        #expect(o.saved?.href.string == read.href.string, "the leave wrote where his refused \(jump) jump was bound")
        #expect(o.saved?.locations.progression == 0.5)
        o.model.close()
        #expect(o.saved?.href.string == read.href.string)
    }

    /// He turns, and a jump that never goes ends the turn's write before its words are read: the page he turned to is kept.
    @Test(.timeLimit(.minutes(1))) func aTurnBeforeAJumpThatNeverWentIsKeptWhenHeClosesTheBook() async throws {
        let o = try await open()
        let words = LeaveGate()
        o.page.wordsWait = { [page = o.page] in
            page.wordsWait = nil
            await words.wait()
        }
        o.page.outcomes = [.gaveUp]
        let turned = place(o, 0.5, total: 0.32)
        o.page.currentLocation = turned
        o.model.userTurnedPage()
        await words.arrival()
        try await make(.scrubber, o)
        o.model.close()
        #expect(o.saved?.locations.progression == 0.5, "closing the book lost his turn")
        await words.open()
        await o.model.turnLook?.value
        #expect(o.saved?.locations.progression == 0.5)
    }

    /// A jump to a heading inside a chapter that never goes, then a swipe: the page he swiped to is his place.
    @Test func aSwipeAfterAHeadingsJumpThatNeverWentIsKept() async throws {
        let o = try await open()
        o.page.outcomes = [.gaveUp]
        let heading = ReadiumShared.Link(href: o.publication.readingOrder[14].url().string + "#a-heading")
        await o.model.go(to: TOCEntry(id: 0, title: "Letter", level: 0, link: heading, progression: 0.6))
        try #require(o.page.paths == [.contents])
        let swiped = place(o, 0.5, total: 0.32)
        o.model.noteInteraction()
        o.page.currentLocation = swiped
        await o.model.locationDidChange(swiped)
        #expect(o.saved?.href.string == swiped.href.string)
        #expect(o.saved?.locations.progression == 0.5, "his swipe after a refused jump to a heading was never kept")
        o.model.close()
    }

    /// In Scroll, a chapter the open hadn't placed yet, picked and refused while its file was still being read for its place:
    /// that read must not make it his place after all (#1604).
    @Test func aContentsJumpThatNeverWentIsNotPlacedByItsFileReadLater() async throws {
        let o = try await open()
        o.model.setPreferences { $0.pageTurn = .scroll }
        let here = place(o, 0.5, total: 0.32)
        o.model.userTurnedPage()
        o.page.currentLocation = here
        await o.model.locationDidChange(here)
        await o.model.turnLook?.value
        try #require(o.saved?.locations.progression == 0.5, "his turn wasn't kept")
        o.page.outcomes = [.gaveUp]
        let file = try #require(o.publication.readingOrder.first { $0.href.contains("-h-11.htm") })
        let link = ReadiumShared.Link(href: file.url().string + "#chap06", mediaType: .xhtml)
        await o.model.go(to: TOCEntry(id: 0, title: "Chapter 6", level: 0, link: link, progression: 0.4))
        try #require(o.page.paths == [.contents])
        await o.model.chosenEntryRead?.value
        o.model.close()
        #expect(o.saved?.href.string == here.href.string, "a chapter he never reached was kept as his place")
        #expect(o.saved?.locations.progression == 0.5)
    }

    enum AfterTheSwipe: String, CaseIterable, Sendable { case nothing, aJumpThatHangs, aJumpRefused }

    /// He swipes, and before the new page's words are read he closes the book, with or without a jump in between that
    /// never lands: the page he swiped to is his place (anyhoo#1534).
    @Test(arguments: AfterTheSwipe.allCases)
    func aSwipeWhoseWordsAreStillBeingReadIsKeptWhenHeClosesTheBook(_ next: AfterTheSwipe) async throws {
        let o = try await open()
        let words = LeaveGate(), hung = LeaveGate()
        o.page.wordsWait = { await words.wait() }
        let swiped = place(o, 0.5, total: 0.32)
        o.model.noteInteraction()
        o.page.currentLocation = swiped
        let report = Task { await o.model.locationDidChange(swiped) }
        await words.arrival()
        // A link to a place inside a file: nothing says where it goes, so leaving has no target to keep.
        let href = o.publication.readingOrder[14].url().string
        let link = ReadiumShared.Link(href: href + "#a-place-in-it", mediaType: .xhtml)
        var jump: Task<Void, Never>?
        switch next {
        case .nothing: break
        case .aJumpThatHangs:
            o.page.jumpWait = { await hung.wait() }
            jump = Task { await o.model.follow(link) }
            await hung.arrival()
        case .aJumpRefused:
            o.page.outcomes = [.gaveUp]
            await o.model.follow(link)
        }
        try #require(o.saved?.locations.progression != 0.5, "the swipe was kept before he closed the book")
        o.model.close()
        #expect(o.saved?.href.string == swiped.href.string)
        #expect(o.saved?.locations.progression == 0.5, "closing the book lost his swipe")
        await words.open()
        await hung.open()
        await report.value
        await jump?.value
        #expect(o.saved?.locations.progression == 0.5, "something from before the close took his swipe's place")
    }

    /// He swipes and at once jumps to a slow chapter, then closes the book: it reopens where he asked to go, whether the
    /// swipe's page was still being read as he jumped or was only reported afterwards (anyhoo#1546).
    @Test(.timeLimit(.minutes(1)), arguments: Jump.allCases, [false, true])
    func aSlowJumpJustAfterASwipeIsWhereTheBookReopens(_ jump: Jump, reportedAfterTheJump: Bool) async throws {
        let o = try await open()
        let words = LeaveGate(), held = LeaveGate()
        o.page.wordsWait = { await words.wait() }
        o.page.jumpWait = { await held.wait() }
        let swiped = place(o, 0.5, total: 0.32)
        o.model.noteInteraction()
        o.page.currentLocation = swiped
        var report: Task<Void, Never>?
        if !reportedAfterTheJump {
            report = Task { await o.model.locationDidChange(swiped) }
            await words.arrival()
        }
        let going = Task { try await make(jump, o) }
        await held.arrival()
        if reportedAfterTheJump { report = Task { await o.model.locationDidChange(swiped) } }
        for _ in 0..<50 { await Task.yield() }
        o.model.close()
        let target = o.publication.readingOrder[14].url().string
        let kept = o.saved
        if jump == .scrubber || jump == .bookmark {
            // Both go by the place in the whole book.
            #expect((kept?.locations.totalProgression ?? 0) > 0.5, "the book reopens at his swipe, not where his \(jump) jump goes")
        } else {
            #expect(kept?.href.string == target, "the book reopens at his swipe, not where his \(jump) jump goes")
        }
        await words.open()
        await held.open()
        await report?.value
        try await going.value
        for _ in 0..<50 { await Task.yield() }
        #expect(o.saved?.href.string == kept?.href.string, "something from before the close took the jump's place")
    }

    /// He turns the page and, its leaf still falling, jumps to a slow chapter, then closes the book: it reopens where he
    /// asked to go. The turn is the older move, though its leaf lands after the jump began (anyhoo#1546).
    @Test(.timeLimit(.minutes(1)), arguments: Jump.allCases)
    func aSlowJumpAsATurnsLeafFallsIsWhereTheBookReopens(_ jump: Jump) async throws {
        let o = try await open()
        let held = LeaveGate()
        o.page.jumpWait = { await held.wait() }
        o.page.currentLocation = place(o, 0.5, total: 0.32)
        o.model.turnCommitted()
        let going = Task { try await make(jump, o) }
        await held.arrival()
        o.model.userTurnedPage()
        await o.model.turnLook?.value
        o.model.close()
        let kept = o.saved
        if jump == .scrubber || jump == .bookmark {
            // Both go by the place in the whole book.
            #expect((kept?.locations.totalProgression ?? 0) > 0.5, "the book reopens at the page he turned to, not where his \(jump) jump goes")
        } else {
            #expect(kept?.href.string == o.publication.readingOrder[14].url().string,
                    "the book reopens at the page he turned to, not where his \(jump) jump goes")
        }
        await held.open()
        try await going.value
        for _ in 0..<50 { await Task.yield() }
        #expect(o.saved?.href.string == kept?.href.string, "something from before the close took the jump's place")
    }

    /// The same turn, and the jump never goes: the page he turned to is his place.
    @Test(.timeLimit(.minutes(1))) func aTurnWhoseLeafFallsAsAJumpNeverGoesIsKeptWhenHeClosesTheBook() async throws {
        let o = try await open()
        o.page.outcomes = [.gaveUp]
        o.page.currentLocation = place(o, 0.5, total: 0.32)
        o.model.turnCommitted()
        try await make(.scrubber, o)
        o.model.userTurnedPage()
        o.model.close()
        #expect(o.saved?.href.string == o.start.href.string)
        #expect(o.saved?.locations.progression == 0.5, "closing the book lost his turn")
    }

    /// He goes Back as a turn's leaf falls: the leaf's landing, later than Back's start, doesn't end it.
    @Test(.timeLimit(.minutes(1))) func aBackAsATurnsLeafFallsStillGoes() async throws {
        let o = try await open()
        try await make(.highlight, o)
        await o.model.locationDidChange(try #require(o.page.currentLocation))
        let there = try #require(o.page.currentLocation)
        let held = LeaveGate()
        o.page.backWait = { await held.wait() }
        o.page.currentLocation = there.copy(locations: { $0.progression = 0.55; $0.totalProgression = 0.61 })
        o.model.turnCommitted()
        let going = Task { await o.model.goBack() }
        await held.arrival()
        o.model.userTurnedPage()
        await held.open()
        await going.value
        await o.model.turnLook?.value
        o.model.close()
        #expect(o.saved?.href.string == o.start.href.string, "the turn before Back was kept over it")
        #expect(o.saved?.locations.progression == 0.4)
    }

    /// The same for a chapter that starts partway into its file, whose target is kept on its own path.
    @Test(.timeLimit(.minutes(1))) func aSlowContentsJumpPartwayIntoAFileJustAfterASwipeIsWhereTheBookReopens() async throws {
        let o = try await open()
        let words = LeaveGate(), held = LeaveGate()
        o.page.wordsWait = { await words.wait() }
        o.page.jumpWait = { await held.wait() }
        let swiped = place(o, 0.5, total: 0.32)
        o.model.noteInteraction()
        o.page.currentLocation = swiped
        let report = Task { await o.model.locationDidChange(swiped) }
        await words.arrival()
        let file = o.publication.readingOrder[14]
        let link = ReadiumShared.Link(href: file.url().string + "#partway", mediaType: .xhtml)
        nonisolated(unsafe) let publication = o.publication
        let positions = try await publication.positionsByReadingOrder().get()
        let start = try #require(positions[14].first?.locations.totalProgression)
        let going = Task { await o.model.go(to: TOCEntry(id: 1, title: "Partway", level: 0, link: link, progression: start + 0.002, placedInFile: true)) }
        await held.arrival()
        o.model.close()
        let kept = o.saved
        #expect(kept?.href.string == file.url().string, "the book reopens at his swipe, not at the chapter he chose")
        await words.open()
        await held.open()
        await report.value
        await going.value
        #expect(o.saved?.href.string == kept?.href.string)
    }

    /// The other side of it: a swipe made after the jump began is newer, and leaving never puts the jump's target over it.
    @Test(.timeLimit(.minutes(1))) func aSwipeAfterASlowJumpBeganIsNewerThanTheJump() async throws {
        let o = try await open()
        let held = LeaveGate()
        o.page.jumpWait = { await held.wait() }
        o.model.noteInteraction()
        let going = Task { try await make(.highlight, o) }
        await held.arrival()
        o.model.noteInteraction()
        let swiped = place(o, 0.5, total: 0.32)
        o.page.currentLocation = swiped
        await o.model.locationDidChange(swiped)
        o.model.close()
        for _ in 0..<50 { await Task.yield() }
        #expect(o.saved?.href.string == swiped.href.string)
        #expect(o.saved?.locations.progression == 0.5, "closing the book lost the swipe he made after the jump")
        await held.open()
        try await going.value
    }

    /// The swipe's report comes only after the jump began, and the jump never goes: the page he swiped to is his place.
    @Test(.timeLimit(.minutes(1))) func aSwipeReportedDuringAJumpThatNeverWentIsKeptWhenHeClosesTheBook() async throws {
        let o = try await open()
        let held = LeaveGate()
        o.page.jumpWait = { await held.wait() }
        o.page.outcomes = [.gaveUp]
        let swiped = place(o, 0.5, total: 0.32)
        o.model.noteInteraction()
        o.page.currentLocation = swiped
        let going = Task { try await make(.highlight, o) }
        await held.arrival()
        await o.model.locationDidChange(swiped)
        await held.open()
        try await going.value
        o.model.close()
        for _ in 0..<50 { await Task.yield() }
        #expect(o.saved?.href.string == swiped.href.string)
        #expect(o.saved?.locations.progression == 0.5, "closing the book lost his swipe")
    }

    /// His swipe's words are read and its write only waits for the exact position: closing the book, or a jump that takes
    /// over as the app goes inactive and then never goes, keeps the swipe without waiting for it.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aSwipeWhoseExactPositionIsStillBeingFoundIsKept(jumpsAfter: Bool) async throws {
        let o = try await open()
        let mapping = LeaveGate(), held = LeaveGate()
        o.model.mappingWait = { await mapping.wait() }
        // Not the save made without the exact position after a moment: only leaving keeps it here.
        o.model.unmappedPlaceWait = .seconds(600)
        let swiped = place(o, 0.5, total: 0.32)
        o.model.noteInteraction()
        o.page.currentLocation = swiped
        let report = Task { await o.model.locationDidChange(swiped) }
        await mapping.arrival()
        try #require(o.saved?.locations.progression != 0.5, "setup: the swipe was kept before he left")
        if jumpsAfter {
            o.page.jumpWait = { await held.wait() }
            o.page.outcomes = [.gaveUp]
            let going = Task { try await make(.highlight, o) }
            await held.arrival()
            // As the app going inactive does (`GatefoldApp`).
            _ = o.model.owedPlaceOnLeaving()
            await held.open()
            try await going.value
        } else {
            o.model.close()
        }
        #expect(o.saved?.locations.progression == 0.5, "his swipe waited for its exact position")
        await mapping.open()
        await report.value
        #expect(o.saved?.locations.progression == 0.5)
        o.model.close()
    }

    /// The same with the book left open: the page he swiped to is where he is, so a fold keeps it.
    @Test(.timeLimit(.minutes(1))) func aSwipeReportedDuringAJumpThatNeverWentIsWhereHeIs() async throws {
        let o = try await open()
        let held = LeaveGate()
        o.page.jumpWait = { await held.wait() }
        o.page.outcomes = [.gaveUp]
        let swiped = place(o, 0.5, total: 0.32)
        o.model.noteInteraction()
        o.page.currentLocation = swiped
        let going = Task { try await make(.highlight, o) }
        await held.arrival()
        await o.model.locationDidChange(swiped)
        await held.open()
        try await going.value
        for _ in 0..<200 where o.saved?.locations.progression != 0.5 { try await Task.sleep(for: .milliseconds(25)) }
        #expect(o.saved?.locations.progression == 0.5, "his swipe wasn't kept once the jump gave up")
        #expect(o.model.keeper.anchor?.progression == 0.5, "a fold would put back the page before his swipe")
        o.model.close()
    }

    enum Reported: String, CaseIterable, Sendable { case duringTheFirst, duringTheSecond, afterBoth }

    /// A swipe, then a jump, then another before the first is done, and neither goes: his swipe is still where he is,
    /// whenever its report comes.
    @Test(.timeLimit(.minutes(1)), arguments: Reported.allCases)
    func aSwipeBeforeTwoJumpsThatNeverWentIsWhereHeIs(_ reported: Reported) async throws {
        let o = try await open()
        let first = LeaveGate(), second = LeaveGate()
        o.page.outcomes = [.replaced, .gaveUp]
        let swiped = place(o, 0.5, total: 0.32)
        o.model.noteInteraction()
        o.page.currentLocation = swiped
        o.page.jumpWait = { await first.wait() }
        let one = Task { try await make(.highlight, o) }
        await first.arrival()
        if reported == .duringTheFirst { await o.model.locationDidChange(swiped) }
        o.page.jumpWait = { await second.wait() }
        let two = Task { try await make(.bookmark, o) }
        await second.arrival()
        await first.open()
        try await one.value
        if reported == .duringTheSecond { await o.model.locationDidChange(swiped) }
        await second.open()
        try await two.value
        if reported == .afterBoth { await o.model.locationDidChange(swiped) }
        for _ in 0..<200 where o.saved?.locations.progression != 0.5 { try await Task.sleep(for: .milliseconds(25)) }
        #expect(o.saved?.href.string == swiped.href.string)
        #expect(o.saved?.locations.progression == 0.5, "his swipe was lost to the jumps after it")
        #expect(o.model.keeper.anchor?.progression == 0.5, "a fold would put back the page before his swipe")
        o.model.close()
    }

    /// A tap that moved nothing, then a jump that never goes, with the iPad turned meanwhile: the new layout's own report
    /// is no swipe of his, whether it comes before the jump gives up or after.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func aTapBeforeAJumpThatNeverWentIsNoSwipeOnceTheIPadHasTurned(reportedDuringTheJump: Bool) async throws {
        let o = try await open()
        let held = LeaveGate()
        o.page.jumpWait = { await held.wait() }
        o.page.outcomes = [.gaveUp]
        o.model.noteInteraction()
        let going = Task { try await make(.highlight, o) }
        await held.arrival()
        o.model.keeper.reflowWillBegin(.rotation)
        o.model.reflowDidBegin()
        o.model.keeper.restoreDidComplete()
        o.model.reflowDidFinish(visible: await o.page.visibleRange())
        let laidOut = place(o, 0.35, total: 0.29)
        o.page.currentLocation = laidOut
        if reportedDuringTheJump { await o.model.locationDidChange(laidOut) }
        await held.open()
        try await going.value
        if !reportedDuringTheJump { await o.model.locationDidChange(laidOut) }
        for _ in 0..<40 where o.saved?.locations.progression != 0.35 { try await Task.sleep(for: .milliseconds(25)) }
        #expect(o.saved?.locations.progression != 0.35, "the new layout's page was saved over his place")
        #expect(o.model.keeper.anchor?.progression != 0.35, "the new layout's page was taken for a swipe of his")
        o.model.close()
    }

    /// The swipe's page can be read at once, but its report comes only after the jump began: it is never the jump's place.
    @Test(.timeLimit(.minutes(1))) func aSwipeReportedDuringASlowJumpIsNeverTheJumpsPlace() async throws {
        let o = try await open()
        let held = LeaveGate()
        o.page.jumpWait = { await held.wait() }
        o.model.noteInteraction()
        let swiped = place(o, 0.5, total: 0.32)
        o.page.currentLocation = swiped
        let going = Task { try await make(.highlight, o) }
        await held.arrival()
        await o.model.locationDidChange(swiped)
        o.model.close()
        #expect(o.saved?.href.string == o.publication.readingOrder[14].url().string, "the book reopens at his swipe")
        await held.open()
        try await going.value
    }

    /// A jump into a chapter not loaded yet names the file's start on its way: with a swipe just before it, closing there
    /// still keeps where he asked to go.
    @Test(.timeLimit(.minutes(1)), arguments: [Jump.highlight, .bookmark, .scrubber])
    func aFilesStartOnTheWayOfAJumpAfterASwipeIsNeverHisPlace(_ jump: Jump) async throws {
        let o = try await open()
        let words = LeaveGate(), held = LeaveGate()
        o.page.wordsWait = { [page = o.page] in
            page.wordsWait = nil
            await words.wait()
        }
        o.page.jumpWait = { await held.wait() }
        let swiped = place(o, 0.5, total: 0.32)
        o.model.noteInteraction()
        o.page.currentLocation = swiped
        let report = Task { await o.model.locationDidChange(swiped) }
        await words.arrival()
        let going = Task { try await make(jump, o) }
        await held.arrival()
        await words.open()
        await report.value
        let target = try #require(o.page.sent.last)
        try #require((target.locations.progression ?? 0) > 0, "setup: the jump goes partway into its file")
        let start = target.copy(locations: { $0.progression = 0 }, text: { $0 = Locator.Text() })
        o.page.currentLocation = start
        await o.model.locationDidChange(start)
        o.model.close()
        #expect(o.saved?.href.string == target.href.string)
        #expect(o.saved?.locations.progression == target.locations.progression, "the book reopens at the chapter's start")
        await held.open()
        try await going.value
    }

    /// Two quick swipes: the first one's page being kept never drops the second's, whose words are still being read.
    @Test func theSecondOfTwoQuickSwipesIsKeptWhenHeClosesTheBook() async throws {
        let o = try await open()
        let firstWords = LeaveGate(), laterWords = LeaveGate()
        var reads = 0
        o.page.wordsWait = {
            reads += 1
            if reads == 1 { await firstWords.wait() } else { await laterWords.wait() }
        }
        let one = place(o, 0.5, total: 0.32), two = place(o, 0.6, total: 0.33)
        o.model.noteInteraction()
        o.page.currentLocation = one
        let first = Task { await o.model.locationDidChange(one) }
        await firstWords.arrival()
        o.model.noteInteraction()
        o.page.currentLocation = two
        let second = Task { await o.model.locationDidChange(two) }
        await laterWords.arrival()
        await firstWords.open()
        await first.value
        try #require(o.saved?.locations.progression != 0.6, "the second swipe was kept before he closed the book")
        o.model.close()
        #expect(o.saved?.locations.progression == 0.6, "closing the book lost his second swipe")
        await laterWords.open()
        await second.value
        #expect(o.saved?.locations.progression == 0.6)
    }

    /// He swipes, then turns: the turn is the newer, and leaving never puts the swipe's page over it.
    @Test func aSwipeIsNotKeptOverALaterTurn() async throws {
        let o = try await open()
        let words = LeaveGate()
        o.page.wordsWait = { await words.wait() }
        let swiped = place(o, 0.5, total: 0.32), turned = place(o, 0.6, total: 0.33)
        o.model.noteInteraction()
        o.page.currentLocation = swiped
        let report = Task { await o.model.locationDidChange(swiped) }
        await words.arrival()
        o.page.currentLocation = turned
        o.model.userTurnedPage()
        _ = o.model.owedPlaceOnLeaving()
        #expect(o.saved?.locations.progression != 0.5, "leaving kept the page he had turned on from")
        await words.open()
        await report.value
        await o.model.turnLook?.value
        #expect(o.saved?.locations.progression == 0.6)
        o.model.close()
    }

    /// He swipes, turns and closes the book, with neither page's words read yet: the page he turned to is his place.
    @Test func aTurnAfterASwipeIsKeptWhenHeClosesTheBookAtOnce() async throws {
        let o = try await open()
        let words = LeaveGate()
        o.page.wordsWait = { await words.wait() }
        let swiped = place(o, 0.5, total: 0.32), turned = place(o, 0.6, total: 0.33)
        o.model.noteInteraction()
        o.page.currentLocation = swiped
        let report = Task { await o.model.locationDidChange(swiped) }
        await words.arrival()
        o.page.currentLocation = turned
        o.model.userTurnedPage()
        o.model.close()
        #expect(o.saved?.locations.progression == 0.6, "closing the book lost his turn")
        await words.open()
        await report.value
        await o.model.turnLook?.value
        #expect(o.saved?.locations.progression == 0.6)
    }

    /// He turns, then swipes, and the app goes inactive with neither written: the swipe is the newer, and stands.
    @Test func aSwipeAfterATurnIsKeptAsTheAppGoesInactive() async throws {
        let o = try await open()
        let words = LeaveGate()
        o.page.wordsWait = { await words.wait() }
        let turned = place(o, 0.5, total: 0.32), swiped = place(o, 0.6, total: 0.33)
        o.page.currentLocation = turned
        o.model.userTurnedPage()
        await words.arrival()
        o.model.noteInteraction()
        o.page.currentLocation = swiped
        let report = Task { await o.model.locationDidChange(swiped) }
        await PlaceInvariantTests.yieldWhile { o.model.location?.locations.progression != 0.6 }
        // As the app going inactive does (`GatefoldApp`).
        if o.model.owedPlaceOnLeaving() == nil { o.model.keepTurnNow() }
        #expect(o.saved?.locations.progression == 0.6, "the turn before his swipe was kept over it")
        await words.open()
        await report.value
        await o.model.turnLook?.value
        #expect(o.saved?.locations.progression == 0.6)
        o.model.close()
    }

    enum TheHeldJump: String, CaseIterable, Sendable { case stillHeldAsHeCloses, lands, neverGoes }

    /// He swipes, then jumps within the same chapter, and the swipe is reported while Readium holds the jump: it is never
    /// the jump's place, which is kept where the jump goes, and is his place only if the jump never does (anyhoo#1552).
    @Test(.timeLimit(.minutes(1)), arguments: TheHeldJump.allCases)
    func aSwipeReportedDuringAHeldJumpInItsChapterIsNotTheJumpsPlace(_ jump: TheHeldJump) async throws {
        let o = try await open()
        let held = LeaveGate()
        o.page.jumpWait = { await held.wait() }
        o.page.refusesWhileHeld = true
        if jump == .neverGoes { o.page.outcomes = [.gaveUp] }
        let swiped = place(o, 0.5, total: 0.32), target = place(o, 0.8, total: 0.35)
        o.model.noteInteraction()
        o.page.currentLocation = swiped
        let going = Task { await o.model.go(to: target, rememberBack: true) }
        await held.arrival()
        await o.model.locationDidChange(swiped)
        if jump == .stillHeldAsHeCloses { o.model.close() }
        await held.open()
        await going.value
        if jump == .lands { await o.model.locationDidChange(target) }
        o.model.close()
        for _ in 0..<50 { await Task.yield() }
        #expect(o.saved?.href.string == target.href.string)
        #expect(o.saved?.locations.progression == (jump == .neverGoes ? 0.5 : 0.8))
    }

    enum TheScrub: String, CaseIterable, Sendable { case stillFindingAsHeCloses, lands, neverGoes }

    /// The scrubber finds its place in the book before it sends anything: a swipe reported meanwhile isn't the jump's place,
    /// and is his if the jump never goes.
    @Test(.timeLimit(.minutes(1)), arguments: TheScrub.allCases)
    func aSwipeReportedAsTheScrubberFindsItsPlaceIsNotTheJumpsPlace(_ scrub: TheScrub) async throws {
        let finding = LeaveGate()
        let o = try await open(finding: finding)
        if scrub == .neverGoes { o.page.outcomes = [.gaveUp] }
        let swiped = place(o, 0.5, total: 0.32)
        o.model.noteInteraction()
        o.page.currentLocation = swiped
        let going = Task { try await make(.scrubber, o) }
        await finding.arrival()
        try #require(o.page.sent.isEmpty, "setup: the jump was sent before the swipe's report")
        await o.model.locationDidChange(swiped)
        if scrub == .stillFindingAsHeCloses { o.model.close() }
        await finding.open()
        try await going.value
        var his = swiped
        if scrub == .lands {
            his = try #require(o.page.sent.last)
            await o.model.locationDidChange(his)
        }
        o.model.close()
        for _ in 0..<50 { await Task.yield() }
        #expect(o.saved?.href.string == his.href.string)
        #expect(o.saved?.locations.progression == his.locations.progression)
    }

    /// He jumps to another chapter, whose place is kept, and goes Back, whose page is slow to come.
    private func goBackSlowly(_ o: Open) async throws -> (going: Task<Void, Never>, held: LeaveGate) {
        try await make(.highlight, o)
        await o.model.locationDidChange(try #require(o.page.currentLocation))
        try #require(o.saved?.href.string != o.start.href.string, "setup: the jump's place wasn't kept")
        let held = LeaveGate()
        o.page.backWait = { await held.wait() }
        let going = Task { await o.model.goBack() }
        await held.arrival()
        return (going, held)
    }

    /// He closes the book while Back's chapter still loads: it reopens where Back was going, also once Readium has named
    /// that chapter's first page on the way (anyhoo#1552).
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func closingTheBookDuringASlowBackKeepsThePageHeAskedFor(_ chaptersStartNamed: Bool) async throws {
        let o = try await open()
        let (going, held) = try await goBackSlowly(o)
        if chaptersStartNamed {
            let first = place(o, 0, total: 0.27)
            o.page.currentLocation = first
            await o.model.locationDidChange(first)
        }
        o.model.close()
        #expect(o.saved?.href.string == o.start.href.string, "the book reopens at the page he left with Back")
        #expect(o.saved?.locations.progression == 0.4)
        await held.open()
        await going.value
        for _ in 0..<50 { await Task.yield() }
        #expect(o.saved?.href.string == o.start.href.string)
        #expect(o.saved?.locations.progression == 0.4, "something from before the close took Back's place")
    }

    /// Back's page is saved as his with the book still open: closing it would save where Back was going anyway.
    private func expectBacksPageKept(_ o: Open) async throws {
        for _ in 0..<400 where o.saved?.href.string != o.start.href.string || o.saved?.locations.progression != 0.4 {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(o.saved?.href.string == o.start.href.string)
        #expect(o.saved?.locations.progression == 0.4, "Back's page wasn't kept as his place")
    }

    /// When the layout changes on a slow Back (anyhoo#1503).
    enum Turned: String, CaseIterable, Sendable { case never, onTheWay, asItLands }

    /// Readium names the first page of Back's chapter while that loads, then Back's page: he is on Back's page, and the book
    /// reopens there, also when the iPad is turned on the way or as Back lands (anyhoo#1503).
    @Test(.timeLimit(.minutes(1)), arguments: [PageTurnStyle.curl, .slide], Turned.allCases)
    func aSlowBacksPageIsHisPlaceOnceItsChaptersStartWasNamed(_ pageTurn: PageTurnStyle, _ turned: Turned) async throws {
        let o = try await open()
        o.model.setPreferences { $0.pageTurn = pageTurn }
        func turn() { o.model.keeper.reflowWillBegin(.rotation); o.model.reflowDidBegin() }
        func turnEnds() async {
            o.model.keeper.restoreDidComplete()
            o.model.reflowDidFinish(visible: await o.page.visibleRange())
        }
        let (going, held) = try await goBackSlowly(o)
        if turned == .onTheWay {
            turn()
            await turnEnds()
        }
        let first = place(o, 0, total: 0.27)
        o.page.currentLocation = first
        await o.model.locationDidChange(first)
        if turned == .asItLands { turn() }
        await held.open()
        await going.value
        await o.model.locationDidChange(o.start)
        if turned == .asItLands { await turnEnds() }
        try await expectBacksPageKept(o)
        o.model.close()
        for _ in 0..<50 { await Task.yield() }
        #expect(o.saved?.href.string == o.start.href.string)
        #expect(o.saved?.locations.progression == 0.4, "the book reopens at the start of Back's chapter")
    }

    /// Back's page is on the screen, and Readium names only its chapter's first page, before Back is done or just after.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aBackWhosePageIsNeverNamedIsHisPlace(_ namedAfter: Bool) async throws {
        let o = try await open()
        let (going, held) = try await goBackSlowly(o)
        let first = place(o, 0, total: 0.27)
        if !namedAfter { await o.model.locationDidChange(first) }
        await held.open()
        await going.value
        if namedAfter { await o.model.locationDidChange(first) }
        try await expectBacksPageKept(o)
        o.model.close()
        for _ in 0..<50 { await Task.yield() }
        #expect(o.saved?.href.string == o.start.href.string)
        #expect(o.saved?.locations.progression == 0.4, "the start of Back's chapter was kept as his place")
    }

    /// A tap, or a finger resting on the page, while a jump's chapter loads took him nowhere: the chapter's start, named
    /// next, is still a step on the way.
    @Test(.timeLimit(.minutes(1)), arguments: [PageTurnStyle.curl, .slide], [true, false])
    func aTapDuringASlowJumpIsNoSwipeToItsChaptersStart(_ pageTurn: PageTurnStyle, _ isBack: Bool) async throws {
        let o = try await open()
        o.model.setPreferences { $0.pageTurn = pageTurn }
        let going: Task<Void, Never>, held: LeaveGate, first: Locator
        if isBack {
            (going, held) = try await goBackSlowly(o)
            first = place(o, 0, total: 0.27)
        } else {
            let gate = LeaveGate()
            o.page.jumpWait = { await gate.wait() }
            going = Task { try? await make(.highlight, o) }
            await gate.arrival()
            held = gate
            first = try #require(o.page.sent.last).copy(locations: { $0.progression = 0 }, text: { $0 = Locator.Text() })
        }
        o.model.noteInteraction()
        o.page.currentLocation = first
        await o.model.locationDidChange(first)
        await held.open()
        await going.value
        await o.model.locationDidChange(try #require(o.page.currentLocation))
        for _ in 0..<50 { await Task.yield() }
        o.model.close()
        #expect(o.saved?.href.string == first.href.string)
        #expect(o.saved?.locations.progression == (isBack ? 0.4 : 0.5), "a tap made the chapter's start his place")
    }

    /// In Slide he swipes on while Back is still out, before or after its chapter's start is named: Back is over, and his
    /// page is on the screen and kept once Back's own jump comes in, also when that is before Back's watch has seen the
    /// swipe (anyhoo#1699).
    @Test(.timeLimit(.minutes(1)), arguments: [true, false], [false, true])
    func aSwipeDuringASlowBackEndsIt(_ startNamed: Bool, _ backIsInAtOnce: Bool) async throws {
        let o = try await open()
        o.model.setPreferences { $0.pageTurn = .slide }
        // Turned since he left it, Back's page starts a little before his place.
        if backIsInAtOnce { o.page.names = { $0.locations.progression == 0.4 ? $0.copy(locations: { $0.progression = 0.385 }) : $0 } }
        // The watch looks once as Back goes out, and not again before the test is over.
        if backIsInAtOnce { o.model.backBeat = { try? await Task.sleep(for: .seconds(20)) } }
        let (going, held) = try await goBackSlowly(o)
        if startNamed {
            let first = place(o, 0, total: 0.27)
            o.page.currentLocation = first
            await o.model.locationDidChange(first)
        }
        let swiped = place(o, 0.1, total: 0.28)
        o.model.noteInteraction()
        o.model.noteDrag()
        o.page.currentLocation = swiped
        await o.model.locationDidChange(swiped)
        if backIsInAtOnce {
            try #require(o.model.isGoingBack, "setup: Back's watch saw the swipe first")
        } else {
            for _ in 0..<400 where o.model.isGoingBack { try await Task.sleep(for: .milliseconds(25)) }
            #expect(!o.model.isGoingBack, "Back went on after his swipe")
        }
        await held.open()
        await going.value
        #expect(o.page.currentLocation?.locations.progression == 0.1, "Back took him off the page he swiped to")
        o.model.close()
        for _ in 0..<50 { await Task.yield() }
        #expect(o.saved?.locations.progression == 0.1, "Back's page was kept over his swipe")
    }

    /// Back gives up, and he is still on the page he asked from: that is his place, also when the app went inactive
    /// meanwhile. Back coming in after all is his place again.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aBackThatGaveUpIsHisPlaceOnlyOnceItComes(_ comesLate: Bool) async throws {
        let o = try await open()
        // Back's first beat waits until he has left, so it can't give up before this test's next turn (anyhoo#1693).
        let beat = LeaveGate()
        o.model.backBeat = { await beat.wait() }
        let (going, held) = try await goBackSlowly(o)
        let left = try #require(o.page.currentLocation)
        let owed = try #require(o.model.owedPlaceOnLeaving())
        try #require(o.saved?.href.string == o.start.href.string, "leaving didn't keep where Back was going")
        await o.model.keepOwedPlace(owed)
        o.model.backBeat = { await Task.yield() }
        await beat.open()
        while !o.model.backGaveUp { await Task.yield() }
        #expect(o.saved?.href.string == left.href.string, "the place is still where Back never got to")
        if comesLate {
            await held.open()
            await going.value
        }
        o.model.close()
        for _ in 0..<50 { await Task.yield() }
        #expect(o.saved?.href.string == (comesLate ? o.start : left).href.string)
        #expect(o.saved?.locations.progression == (comesLate ? 0.4 : left.locations.progression))
        await held.open()
        await going.value
    }

    /// He swipes on while Back is still out: that page is his, and closing the book keeps it.
    @Test(.timeLimit(.minutes(1))) func aSwipeDuringASlowBackIsHisPlace() async throws {
        let o = try await open()
        let (going, held) = try await goBackSlowly(o)
        let swiped = place(o, 0.1, total: 0.28)
        o.model.noteInteraction()
        o.page.currentLocation = swiped
        await o.model.locationDidChange(swiped)
        try #require(o.saved?.locations.progression == 0.1, "setup: his swipe wasn't kept")
        o.model.close()
        #expect(o.saved?.locations.progression == 0.1, "closing the book put Back's page over his swipe")
        await held.open()
        await going.value
        for _ in 0..<50 { await Task.yield() }
        #expect(o.saved?.locations.progression == 0.1)
    }

    /// Back's page comes and is reported, and only its go is still out as its reads run out: the page is his place, also when
    /// the app went inactive on the way.
    @Test(.timeLimit(.minutes(1))) func aBackWhosePageCameBeforeItsReadsRanOutStaysHisPlace() async throws {
        let o = try await open()
        o.model.backBeat = { try? await Task.sleep(for: .milliseconds(200)) }
        let (going, held) = try await goBackSlowly(o)
        await o.model.keepOwedPlace(try #require(o.model.owedPlaceOnLeaving()))
        o.page.currentLocation = o.start
        await o.model.locationDidChange(o.start)
        o.model.backBeat = { await Task.yield() }
        while o.model.isGoingBack { await Task.yield() }
        o.model.close()
        #expect(o.saved?.href.string == o.start.href.string, "the book reopens at the page he left with Back")
        #expect(o.saved?.locations.progression == 0.4)
        await held.open()
        await going.value
        for _ in 0..<50 { await Task.yield() }
        #expect(o.saved?.locations.progression == 0.4)
    }

    /// Back's reads run out with only a page before Back's there, a step on the way: Back's page never came, so it isn't his
    /// place, also when the app went inactive on the way.
    @Test(.timeLimit(.minutes(1)), arguments: [0, 0.25])
    func aBackThatOnlyCamePartwayIsNotHisPlace(_ reached: Double) async throws {
        let o = try await open()
        o.model.backBeat = { try? await Task.sleep(for: .milliseconds(200)) }
        let (going, held) = try await goBackSlowly(o)
        let left = try #require(o.page.currentLocation)
        await o.model.keepOwedPlace(try #require(o.model.owedPlaceOnLeaving()))
        try #require(o.saved?.locations.progression == 0.4, "setup: leaving keeps where Back was going")
        o.page.currentLocation = place(o, reached, total: 0.27)
        o.model.backBeat = { await Task.yield() }
        while !o.model.backGaveUp { await Task.yield() }
        #expect(o.saved?.href.string == left.href.string, "the place is still where Back never got to")
        o.model.close()
        #expect(o.saved?.locations.progression != 0.4, "closing the book kept a page Back never reached")
        await held.open()
        await going.value
    }

    /// Back's page is on the screen as its reads run out, and Readium has named only the chapter's first page: closing the
    /// book keeps Back's page, whether or not the app went inactive on the way.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aBackOnTheScreenThatReadiumHasNotNamedIsHisPlace(_ wentInactive: Bool) async throws {
        let o = try await open()
        o.model.backBeat = { try? await Task.sleep(for: .milliseconds(200)) }
        let (going, held) = try await goBackSlowly(o)
        if wentInactive { await o.model.keepOwedPlace(try #require(o.model.owedPlaceOnLeaving())) }
        let first = place(o, 0, total: 0.27)
        o.page.currentLocation = first
        await o.model.locationDidChange(first)
        // The 41st of the chapter's 100 pages.
        o.page.screen = ScreenNow(path: "/" + o.start.href.string, scrollLeft: 16_000, scrollWidth: 40_000, viewportWidth: 400)
        o.model.backBeat = { await Task.yield() }
        while o.model.isGoingBack { await Task.yield() }
        o.model.close()
        #expect(o.saved?.href.string == o.start.href.string, "the book reopens at the page he left with Back")
        #expect(o.saved?.locations.progression == 0.4, "closing the book kept a step on Back's way")
        await held.open()
        await going.value
    }

    /// Back to a chapter's start gives up and is then refused, with the leave's write of it still reading the page: that
    /// write keeps nothing, and he is still where he asked from.
    @Test(.timeLimit(.minutes(1))) func aRefusedBackToAChaptersStartIsNeverWrittenLate() async throws {
        let o = try await open()
        let first = place(o, 0, total: 0.27)
        o.model.noteInteraction()
        o.page.currentLocation = first
        await o.model.locationDidChange(first)
        o.model.backBeat = { try? await Task.sleep(for: .milliseconds(200)) }
        o.page.takesBack = false
        let (going, held) = try await goBackSlowly(o)
        let left = try #require(o.page.currentLocation)
        let owed = try #require(o.model.owedPlaceOnLeaving())
        try #require(owed.href.string == first.href.string && owed.locations.progression == 0, "setup: Back goes to the chapter's start")
        let words = LeaveGate()
        o.page.wordsWait = { await words.wait() }
        let writing = Task { await o.model.keepOwedPlace(owed) }
        await words.arrival()
        o.model.backBeat = { await Task.yield() }
        while !o.model.backGaveUp { await Task.yield() }
        try #require(o.saved?.href.string == left.href.string, "setup: giving up put his place back")
        // Only the leave's write waits on the page: Back ends first, refused.
        o.page.wordsWait = nil
        await held.open()
        await going.value
        await words.open()
        await writing.value
        o.model.close()
        for _ in 0..<50 { await Task.yield() }
        #expect(o.saved?.href.string == left.href.string, "a Back that was refused was written as his place")
    }

    /// Back is going to a page further on in the chapter he is reading, and he swipes to that chapter's first page: his.
    @Test(.timeLimit(.minutes(1))) func aSwipeToTheChaptersStartDuringASlowBackIsHisPlace() async throws {
        let o = try await open()
        o.model.setPreferences { $0.pageTurn = .slide }
        let left = place(o, 0.03, total: 0.271), first = place(o, 0, total: 0.27)
        await o.model.go(to: left, rememberBack: true)
        await o.model.locationDidChange(left)
        let held = LeaveGate()
        o.page.backWait = { await held.wait() }
        let going = Task { await o.model.goBack() }
        await held.arrival()
        o.model.noteInteraction()
        o.model.noteDrag()
        o.page.currentLocation = first
        await o.model.locationDidChange(first)
        try #require(o.saved?.locations.progression == 0, "setup: his swipe wasn't kept")
        o.model.close()
        #expect(o.saved?.locations.progression == 0, "closing the book put Back's page over his swipe")
        await held.open()
        await going.value
        for _ in 0..<50 { await Task.yield() }
        #expect(o.saved?.locations.progression == 0)
    }

    /// Two jumps in one chapter: the first lands and is reported only while Readium holds the second, which never goes. He
    /// is where the first took him.
    @Test(.timeLimit(.minutes(1))) func aJumpReportedDuringASecondThatNeverGoesIsHisPlace() async throws {
        let o = try await open()
        let first = place(o, 0.6, total: 0.33)
        o.page.outcomes = [.taken, .gaveUp]
        await o.model.go(to: first, rememberBack: true)
        let held = LeaveGate()
        o.page.jumpWait = { await held.wait() }
        o.page.refusesWhileHeld = true
        let going = Task { await o.model.go(to: place(o, 0.8, total: 0.35), rememberBack: true) }
        await held.arrival()
        await o.model.locationDidChange(first)
        await held.open()
        await going.value
        o.model.close()
        for _ in 0..<50 { await Task.yield() }
        #expect(o.saved?.locations.progression == 0.6, "the book reopens before the jump that did go")
    }
}
