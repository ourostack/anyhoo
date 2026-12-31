import Foundation
import GatefoldCore
import ReadiumShared
import Testing
@testable import Gatefold

/// A move he makes while a reflow is laying out (a turn while the iPad's rotation settles) is owed: the
/// reflow's end records it. A reflow that never settles (a slow device, a load stuck as in gatefold#94)
/// never ends, so leaving dropped the move, and the reopen came back where he was before it
/// (gatefold#96). Judged in reports and reads, never seconds.
@MainActor @Suite(.serialized) struct OwedPlaceOnLeavingTests {
    @Test func aTurnUnderAReflowThatNeverSettlesIsKeptWhenHeClosesTheBook() async throws {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "owed-on-leaving-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let first = publication.readingOrder[0].url().string
        let opening = Locator(href: try #require(AnyURL(string: first)), mediaType: .xhtml,
                              locations: .init(progression: 0, totalProgression: 0))
        let page = TwoStepJumpPage(at: opening, readsToLand: 1)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        page.model = model
        await model.load()

        // He turns the iPad, and turns the page while its reflow lays out; the reflow never settles.
        model.keeper.reflowWillBegin(.rotation)
        model.reflowDidBegin()
        let turned = try #require(await ReaderSyncTests.locate(publication, 0.31))
        page.currentLocation = turned
        model.userTurnedPage()
        await PlaceInvariantTests.yieldWhile { !model.placeOwed }
        #expect(model.placeOwed, "the turn under the reflow is owed")

        // He closes the book with the reflow still under way.
        model.close()
        func savedPlace() -> Locator? {
            app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
        }
        for _ in 0..<200 where savedPlace()?.locations.progression != turned.locations.progression {
            try await Task.sleep(for: .milliseconds(25))
        }
        let saved = try #require(savedPlace(), "leaving kept no place")
        #expect(saved.href.string == turned.href.string)
        #expect(saved.locations.progression == turned.locations.progression,
                "kept at \(saved.locations.progression ?? -1) in its file, not the page he turned to (\(turned.locations.progression ?? -1))")
    }

    /// The app only went inactive (Control Center, a notification) and came back: the owed move was
    /// written as he seemed to leave, and the reflow, settling after all, still records his own words
    /// over it, as it does with no leaving at all.
    @Test func aReflowThatSettlesAfterAnInactiveMomentStillKeepsHisWords() async throws {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "owed-inactive-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let first = publication.readingOrder[0].url().string
        let opening = Locator(href: try #require(AnyURL(string: first)), mediaType: .xhtml,
                              locations: .init(progression: 0, totalProgression: 0))
        let page = TwoStepJumpPage(at: opening, readsToLand: 1)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        page.model = model
        await model.load()
        model.keeper.reflowWillBegin(.rotation)
        model.reflowDidBegin()
        let turned = try #require(await ReaderSyncTests.locate(publication, 0.31))
        page.currentLocation = turned
        model.userTurnedPage()
        await PlaceInvariantTests.yieldWhile { !model.placeOwed }
        func savedPlace() -> Locator? {
            app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
        }

        // Inactive: the owed move is written now, Readium's page only (no words yet).
        let owed = try #require(model.owedPlaceOnLeaving())
        await model.keepOwedPlace(owed)
        #expect(savedPlace()?.locations.progression == turned.locations.progression, "the inactive moment kept the turn")
        #expect(savedPlace()?.text.highlight == nil)
        #expect(model.placeOwed, "the reader is still open: the reflow still owes his words")

        // Back, and the reflow settles: his words are the place.
        model.keeper.restoreDidComplete()
        model.reflowDidFinish(visible: await page.visibleRange())
        for _ in 0..<200 where model.placeOwed || savedPlace()?.text.highlight == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(!model.placeOwed, "the reflow paid its debt")
        let saved = try #require(savedPlace())
        #expect(saved.locations.progression == turned.locations.progression)
        #expect(saved.text.highlight != nil, "the settled reflow's capture of his words was not kept last")
        model.close()
    }

    /// The reflow ends while the inactive moment's own write still waits: the owed move was judged already kept, so his
    /// words were never written, nor by any later report (gatefold#100).
    @Test func aReflowThatSettlesDuringAnInactiveMomentsWriteStillKeepsHisWords() async throws {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "owed-during-write-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let opening = Locator(href: publication.readingOrder[0].url(), mediaType: .xhtml, locations: .init(progression: 0, totalProgression: 0))
        let page = TwoStepJumpPage(at: opening, readsToLand: 1)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        page.model = model
        await model.load()
        model.keeper.reflowWillBegin(.rotation)
        model.reflowDidBegin()
        let located = await ReaderSyncTests.locate(publication, 0.31)
        let turned = try #require(located)
        page.currentLocation = turned
        model.userTurnedPage()
        await PlaceInvariantTests.yieldWhile { !model.placeOwed }
        func savedPlace() -> Locator? {
            app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
        }

        // Inactive: the leave's write waits at its gate.
        let held = LeaveGate()
        model.placeWriteWait = { await held.wait() }
        let owed = try #require(model.owedPlaceOnLeaving())
        let leave = Task { await model.keepOwedPlace(owed) }
        await held.arrival()
        // The reflow settles meanwhile, and its own write doesn't wait.
        model.placeWriteWait = {}
        model.keeper.restoreDidComplete()
        model.reflowDidFinish(visible: await page.visibleRange())
        for _ in 0..<200 where savedPlace()?.text.highlight == nil { try await Task.sleep(for: .milliseconds(25)) }
        await held.open()
        await leave.value
        let saved = try #require(savedPlace(), "no place kept")
        #expect(saved.locations.progression == turned.locations.progression)
        #expect(saved.text.highlight != nil, "the reflow ended during the leave's write, and his words were never kept")
        model.close()
    }

    /// A restore that stalls after a rotation leaves him the page as it was (gatefold#133). Closing writes
    /// that page in the close itself, before any Task or wait: the words and their mapped position may
    /// never come while the page is stalled, and the app may be ended a moment later. His words, noted
    /// before he left, go with it; the mapped position, when it comes, lands on the same place. Fails if
    /// the leave write waits on the mapping's path (`placeWriteWait`, then the mapping) or on a Task hop.
    @Test func thePageAStalledRestoreLeftIsWrittenBeforeAnyWait() async throws {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "shown-on-leaving-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let first = publication.readingOrder[0].url().string
        let opening = Locator(href: try #require(AnyURL(string: first)), mediaType: .xhtml,
                              locations: .init(progression: 0, totalProgression: 0))
        let page = TwoStepJumpPage(at: opening, readsToLand: 1)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        page.model = model
        await model.load()
        func savedPlace() -> Locator? {
            app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
        }

        // He reads on a little: a turn, kept as his place.
        let read = try #require(await ReaderSyncTests.locate(publication, 0.12))
        page.currentLocation = read
        model.userTurnedPage()
        await model.locationDidChange(read)
        await PlaceInvariantTests.yieldWhile { savedPlace()?.locations.progression != read.locations.progression }
        try #require(savedPlace()?.locations.progression == read.locations.progression, "his turn was kept")

        // He rotates; the restore stalls, and the page is shown as it is, not the page he turned to.
        model.keeper.reflowWillBegin(.rotation)
        model.reflowDidBegin()
        let shownPage = try #require(await ReaderSyncTests.locate(publication, 0.31))
        let withWords = shownPage.copy(text: { $0.highlight = "placeholder words" })
        let note = try #require(model.reflowShownUnsettled(shownPage))
        try #require(model.reflowShownUnsettled(withWords, wordsFor: note) != nil, "his words noted for the page shown")

        // The words' path never comes back while he is leaving.
        let held = LeaveGate()
        model.placeWriteWait = { await held.wait() }
        // He closes the book: the place is the shown page by the time the close returns, with no yield.
        model.close()
        let atOnce = try #require(savedPlace(), "leaving kept no place")
        #expect(atOnce.href.string == shownPage.href.string)
        #expect(atOnce.locations.progression == shownPage.locations.progression,
                "kept at \(atOnce.locations.progression ?? -1), not the shown page (\(shownPage.locations.progression ?? -1)), while the words' path waits")
        #expect(atOnce.text.highlight == withWords.text.highlight, "the first write didn't carry the words noted before he left")

        // The words come: on the same place, never another.
        await held.open()
        // The mapping reads the chapter off the main actor: bounded polls, as the tests above wait on writes.
        for _ in 0..<200 where model.shownLeaveSteps.count < 2 { try await Task.sleep(for: .milliseconds(25)) }
        #expect(model.shownLeaveSteps == ["written", "position mapped (cfi)"], "steps \(model.shownLeaveSteps)")
        let after = try #require(savedPlace())
        #expect(after.locations.progression == shownPage.locations.progression, "the mapped position moved the place")
        #expect(after.text.highlight == withWords.text.highlight, "the mapped position's write replaced his noted words")
    }

    /// The page shown under a stalled restore is the page his own turn kept, and the page gave no words
    /// before he left. Written as Readium's location alone, the leave replaced his words with a bare
    /// progression on a page boundary, and the reopen came back one page early (gatefold#133, #238's run
    /// at b7c5fc2: his page's start 616 characters into the reopened page). The same place keeps his words.
    @Test func leavingOnThePageHisTurnKeptKeepsHisWordsWhenThePageGivesNone() async throws {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "shown-same-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let first = publication.readingOrder[0].url().string
        let opening = Locator(href: try #require(AnyURL(string: first)), mediaType: .xhtml,
                              locations: .init(progression: 0, totalProgression: 0))
        let page = TwoStepJumpPage(at: opening, readsToLand: 1)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        page.model = model
        await model.load()
        func savedPlace() -> Locator? {
            app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
        }

        // He turns: the place kept carries his first words.
        let read = try #require(await ReaderSyncTests.locate(publication, 0.31))
        page.currentLocation = read
        model.userTurnedPage()
        await model.locationDidChange(read)
        await PlaceInvariantTests.yieldWhile { savedPlace()?.text.highlight == nil }
        let his = try #require(savedPlace()?.text.highlight, "his turn was kept with his words")
        try #require(savedPlace()?.locations.progression == read.locations.progression)

        // He rotates; the restore stalls on that same page, shown as it is, and no words come before he leaves.
        model.keeper.reflowWillBegin(.rotation)
        model.reflowDidBegin()
        try #require(model.reflowShownUnsettled(read.copy(text: { $0 = Locator.Text() })) != nil)
        model.close()
        let kept = try #require(savedPlace(), "leaving kept no place")
        #expect(kept.locations.progression == read.locations.progression)
        #expect(kept.text.highlight == his, "the leave write dropped his words on the same place")
        // The mapped position follows on the same place, his words with it.
        for _ in 0..<200 where model.shownLeaveSteps.count < 2 { try await Task.sleep(for: .milliseconds(25)) }
        #expect(model.shownLeaveSteps == ["written", "position mapped (cfi)"], "steps \(model.shownLeaveSteps)")
        #expect(savedPlace()?.text.highlight == his, "the mapped position's write dropped his words")
    }

    /// Opened on his saved place with words, rotated, stalled on that same page and left with no move:
    /// nothing moved since the place was kept, so it keeps his words (the gap the #133 ruling left open).
    @Test func leavingTheOpenedPageUnderAStalledRestoreKeepsItsWords() async throws {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "shown-opened-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let id = ReaderSyncTests.frankenstein.fastHash
        let place = try #require(await ReaderSyncTests.locate(publication, 0.31))
        // A stand-in for his saved words, never a book's.
        let saved = place.copy(text: { $0 = Locator.Text(highlight: "stand-in words of his saved page") })
        app.library.recordPlace(bookID: id, locatorJSON: try #require(try saved.jsonString()),
                                totalProgression: saved.locations.totalProgression ?? 0,
                                progression: saved.locations.progression ?? 0, at: Date())
        let book = try #require(app.library.book(id))
        let page = TwoStepJumpPage(at: place, readsToLand: 1)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        page.model = model
        await model.load()
        func savedPlace() -> Locator? {
            app.library.book(id)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
        }
        let kept = try #require(savedPlace())
        let words = try #require(kept.text.highlight, "the opened place has words")

        model.keeper.reflowWillBegin(.rotation)
        model.reflowDidBegin()
        try #require(model.reflowShownUnsettled(kept.copy(text: { $0 = Locator.Text() })) != nil)
        model.close()
        let left = try #require(savedPlace(), "leaving kept no place")
        #expect(left.locations.progression == kept.locations.progression)
        #expect(left.text.highlight == words, "leaving the opened page dropped its words")
    }

    /// A model opened, read on with one turn (kept with stand-in words), then rotated with the restore
    /// stalled: the shared start of gatefold#276's tests.
    private func stalledAfterATurn(_ name: String, page onPage: ((TwoStepJumpPage) -> Void)? = nil) async throws
        -> (model: ReaderModel, read: Locator, his: String, saved: () -> Locator?) {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "\(name)-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let first = publication.readingOrder[0].url().string
        let opening = Locator(href: try #require(AnyURL(string: first)), mediaType: .xhtml,
                              locations: .init(progression: 0, totalProgression: 0))
        let page = TwoStepJumpPage(at: opening, readsToLand: 1)
        onPage?(page)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        page.model = model
        await model.load()
        let saved = { app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) } }
        let read = try #require(await ReaderSyncTests.locate(publication, 0.31))
        page.currentLocation = read
        model.userTurnedPage()
        await model.locationDidChange(read)
        await PlaceInvariantTests.yieldWhile { saved()?.text.highlight == nil }
        let his = try #require(saved()?.text.highlight, "his turn was kept with his words")
        model.keeper.reflowWillBegin(.rotation)
        model.reflowDidBegin()
        return (model, read, his, saved)
    }

    /// gatefold#276 (PR #285's run 43147454242): under the stalled restore Readium still named the chapter's
    /// start while the screen showed a page further on. Left with no words, the place was that chapter
    /// start, and the reopen opened there. The page on screen is what is kept.
    @Test func leavingAStalledPageKeepsThePageOnScreenNotReadiumsStaleLocation() async throws {
        let (model, read, _, saved) = try await stalledAfterATurn("shown-stale")
        let p = try #require(read.locations.progression)
        let screen = max(0, p - 0.06)...max(0, p - 0.02)
        let stale = read.copy(locations: { $0.progression = 0 }, text: { $0 = Locator.Text() })
        let note = try #require(model.reflowShownUnsettled(stale, onScreen: screen))
        // The page's words come paired with Readium's stale name: only the words are taken.
        let named = stale.copy(text: { $0 = Locator.Text(highlight: "stand-in words of the page on screen") })
        try #require(model.reflowShownUnsettled(named, wordsFor: note) != nil, "the words noted for the page shown")
        model.close()
        let left = try #require(saved(), "leaving kept no place")
        let at = try #require(left.locations.progression)
        #expect(left.href.string == read.href.string)
        #expect(at > screen.lowerBound && at < screen.upperBound,
                "kept at in-file \(at), not on the page on screen (\(screen.lowerBound)..\(screen.upperBound))")
        #expect(left.text.highlight == named.text.highlight, "the page's words weren't kept with it")
        let total = try #require(left.locations.totalProgression)
        #expect(total > 0 && total < (read.locations.totalProgression ?? 0),
                "its total progression \(total) isn't the page on screen's, before his page")
    }

    /// gatefold#276 (CI 43075159905): Readium's location for the page shown was the page's first column,
    /// a page boundary, and the reopen landed one page early (his page's start 616 characters in). The
    /// place kept sits inside the page on screen, so the reopen can't round onto the page before.
    @Test func leavingAStalledPageKeepsAPlaceInsideItNotOnItsBoundary() async throws {
        let (model, read, _, saved) = try await stalledAfterATurn("shown-edge")
        let p = try #require(read.locations.progression)
        let start = max(0, p - 0.06)
        let screen = start...(start + 0.04)
        let edge = read.copy(locations: { $0.progression = start }, text: { $0 = Locator.Text() })
        try #require(model.reflowShownUnsettled(edge, onScreen: screen) != nil)
        model.close()
        let at = try #require(saved()?.locations.progression)
        #expect(at > screen.lowerBound + 0.01 && at < screen.upperBound - 0.01,
                "kept at in-file \(at), on the page's edge (\(screen.lowerBound)..\(screen.upperBound))")
    }

    /// The page on screen starts at his kept place: it is the page his turn kept, so his words stay
    /// with it (gatefold#133), read from the screen as from Readium.
    @Test func leavingOnHisKeptPageReadFromTheScreenKeepsHisWords() async throws {
        let (model, read, his, saved) = try await stalledAfterATurn("shown-his")
        let p = try #require(read.locations.progression)
        let screen = p...min(1, p + 0.04)
        try #require(model.reflowShownUnsettled(read.copy(text: { $0 = Locator.Text() }), onScreen: screen) != nil)
        model.close()
        let left = try #require(saved(), "leaving kept no place")
        #expect(left.locations.progression == p)
        #expect(left.text.highlight == his, "leaving his own page, read from the screen, dropped his words")
    }

    /// gatefold#346 (CI 43321734349 and 43370826599): at the watchdog the screen's span couldn't be read, and
    /// Readium still named the page from before the rotation, his kept place. Left so, that stale name took
    /// his words, and the chapter-start reopen opened on his portrait page, not the spread he saw. Read from
    /// the screen as he leaves, the page on screen is kept, without words that don't start it.
    @Test func leavingAPageNamedStaleWithItsSpanUnreadKeepsThePageOnScreenReadAsHeLeaves() async throws {
        var stub: TwoStepJumpPage?
        let (model, read, his, saved) = try await stalledAfterATurn("shown-late") { stub = $0 }
        let page = try #require(stub)
        let p = try #require(read.locations.progression)
        try #require(p > 0.02 && p < 0.96, "his page sits far enough into its file for a spread around it")
        // His kept page's start sits inside the spread on screen, not at its start.
        let screen = (p - 0.02)...(p + 0.04)
        try #require(model.reflowShownUnsettled(read.copy(text: { $0 = Locator.Text() })) != nil)
        page.spanNow = screen
        model.close()
        let left = try #require(saved(), "leaving kept no place")
        let at = try #require(left.locations.progression)
        #expect(at > screen.lowerBound && at < screen.upperBound,
                "kept at in-file \(at), not on the page on screen (\(screen.lowerBound)..\(screen.upperBound))")
        #expect(at != p, "kept at Readium's stale name, his kept place, not the page on screen")
        #expect(left.text.highlight != his, "the stale name took his words to a page that doesn't start with them")
    }

    /// The page a stalled restore left can't be read as he leaves, and Readium names another page than the one kept: the
    /// chapter's start, for all anyone knows. The place his turn kept stands (gatefold#1177).
    @Test func leavingAPageNothingCanReadKeepsThePlaceSavedBefore() async throws {
        let (model, read, his, saved) = try await stalledAfterATurn("unread-page")
        let start = read.copy(locations: { $0.progression = 0; $0.position = nil }, text: { $0 = Locator.Text() })
        try #require(read.locations.progression != 0, "his page is the chapter's start, so nothing is tested")
        try #require(model.reflowShownUnsettled(start) != nil)
        model.close()
        for _ in 0..<50 { await Task.yield() }
        let left = try #require(saved(), "leaving kept no place")
        #expect(left.locations.progression == read.locations.progression, "kept at \(left.locations.progression ?? -1), Readium's unread name")
        #expect(left.text.highlight == his, "the place kept lost his words")
    }

    /// In Scroll the chapter comes up at its start with the restore still to come, and its first words are noted with that
    /// start. Nothing can measure the page there, so the place his turn kept stands (gatefold#1477).
    @Test func leavingScrollAsTheChapterComesUpKeepsThePlaceSavedBefore() async throws {
        let (model, read, his, saved) = try await stalledAfterATurn("scroll-coming-up")
        model.setPreferences { $0.pageTurn = .scroll }
        let start = read.copy(locations: { $0.progression = 0; $0.position = nil }, text: { $0 = Locator.Text() })
        try #require(read.locations.progression != 0, "his page is the chapter's start, so nothing is tested")
        let note = try #require(model.reflowShownUnsettled(start))
        let named = start.copy(text: { $0 = Locator.Text(highlight: "the chapter's first words") })
        try #require(model.reflowShownUnsettled(named, wordsFor: note) != nil, "the words noted for the page shown")
        model.close()
        for _ in 0..<50 { await Task.yield() }
        let left = try #require(saved(), "leaving kept no place")
        #expect(left.locations.progression == read.locations.progression, "kept at \(left.locations.progression ?? -1), the chapter's start")
        #expect(left.text.highlight == his, "the place kept lost his words")
    }

    /// The app going inactive, then the book closed: the first leave reads the screen, and the second keeps
    /// that same place, never reading it again nor giving it his words.
    @Test func aSecondLeaveKeepsThePlaceTheFirstReadFromTheScreen() async throws {
        var stub: TwoStepJumpPage?
        let (model, read, his, saved) = try await stalledAfterATurn("shown-late-twice") { stub = $0 }
        let page = try #require(stub)
        let p = try #require(read.locations.progression)
        try #require(p > 0.02 && p < 0.96, "his page sits far enough into its file for a spread around it")
        try #require(model.reflowShownUnsettled(read.copy(text: { $0 = Locator.Text() })) != nil)
        let screen = (p - 0.02)...(p + 0.04)
        page.spanNow = screen
        let first = try #require(model.owedPlaceOnLeaving(), "the inactive leave owed no place")
        model.keepShownPageNow(first)
        page.spanNow = (p + 0.1)...min(1, p + 0.16)
        model.close()
        let left = try #require(saved(), "leaving kept no place")
        #expect(left.locations.progression == first.locations.progression,
                "the close kept \(left.locations.progression ?? -1), not the place the first leave read (\(first.locations.progression ?? -1))")
        #expect(left.text.highlight != his, "the second leave gave the page his words")
    }

    /// The span read as he leaves starts at his kept place: it is his kept page after all, and his words
    /// stay with it (gatefold#133).
    @Test func leavingAPageNamedAtHisPlaceWithItsSpanReadAsHeLeavesKeepsHisWords() async throws {
        var stub: TwoStepJumpPage?
        let (model, read, his, saved) = try await stalledAfterATurn("shown-late-his") { stub = $0 }
        let page = try #require(stub)
        let p = try #require(read.locations.progression)
        try #require(model.reflowShownUnsettled(read.copy(text: { $0 = Locator.Text() })) != nil)
        page.spanNow = p...min(1, p + 0.04)
        model.close()
        let left = try #require(saved(), "leaving kept no place")
        #expect(left.locations.progression == p)
        #expect(left.text.highlight == his, "leaving his own page, read as he left, dropped his words")
    }
}

/// A page whose jump goes out and is never reported: the chapter it went to is still loading (Readium's
/// spinner up, its location still the page before) when he leaves.
@MainActor
final class UnreportedJumpPage: ReaderPage {
    var currentLocation: Locator?
    private(set) var sent: [Locator] = []
    /// The words of the page once its chapter has loaded (none while it loads).
    var words: String?
    /// Holds a followed link's jump until it opens.
    var linkGate: LeaveGate?
    /// The web view's own scroll view; nil when it can't be read.
    var screen: ScreenNow?
    func screenNow() -> ScreenNow? { screen }
    /// Holds a read of the page's words until it opens.
    var wordsGate: LeaveGate?
    /// His leaf, up under his hand.
    var leafUp: LeafUp?
    var isUnderHisHand: Bool { leafUp != nil }
    init(at location: Locator) { currentLocation = location }
    @discardableResult func go(to locator: Locator) async -> Bool { sent.append(locator); return true }
    func go(to link: ReadiumShared.Link) async { await linkGate?.wait() }
    func visibleRange() async -> VisibleRange? {
        guard let words, let here = currentLocation else { return nil }
        let start = here.locations.progression ?? 0
        return VisibleRange(href: here.href.string, start: start, end: min(1, start + 0.03), text: words)
    }
    func progression(of quote: String) async -> Double? { words == nil ? nil : currentLocation?.locations.progression }
    func currentAnchor() async -> (ReadingAnchor, Locator)? {
        await wordsGate?.wait()
        guard let words, let here = currentLocation else { return nil }
        // As the host does: the place it reads carries the words it found.
        return (ReadingAnchor(href: here.href.string, progression: here.locations.progression ?? 0, text: words),
                here.copy(text: { $0 = Locator.Text(highlight: words) }))
    }
}

/// gatefold#279: a scrubber jump from the opening page whose chapter is still loading when he leaves,
/// no turn. Readium never reported the jump's page, so nothing was written, and the reopen had no place
/// at all ("opening on none"). The place he chose is kept: the jump's target, never the page before it.
@MainActor @Suite(.serialized) struct LeavingAScrubberJumpOnItsWayTests {
    private func open(_ name: String, jumpBeat: (() async -> Void)? = nil) async throws -> (AppModel, ReaderModel, UnreportedJumpPage) {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "\(name)-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let first = publication.readingOrder[0].url().string
        let opening = Locator(href: try #require(AnyURL(string: first)), mediaType: .xhtml,
                              locations: .init(progression: 0, totalProgression: 0))
        let page = UnreportedJumpPage(at: opening)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page, jumpBeat: jumpBeat)
        await model.load()
        return (app, model, page)
    }

    private func savedPlace(_ app: AppModel) -> Locator? {
        app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
    }

    @Test func closingOnAScrubberJumpStillLoadingKeepsItsTarget() async throws {
        let (app, model, page) = try await open("scrub-leave-close")
        await model.go(toProgression: 0.43, rememberBack: true)
        let target = try #require(page.sent.last, "the jump went out")
        model.close()
        for _ in 0..<200 where savedPlace(app) == nil { try await Task.sleep(for: .milliseconds(25)) }
        let saved = try #require(savedPlace(app), "leaving kept no place")
        #expect(saved.href.string == target.href.string)
        #expect(saved.locations.progression == target.locations.progression,
                "kept at \(saved.locations.progression ?? -1) in its file, not the jump's target (\(target.locations.progression ?? -1))")
    }

    /// A tapped link to a whole file, or a Contents entry for one, still loading as he leaves: the reopen came back on the
    /// page he left (gatefold#284).
    @Test(arguments: [true, false]) func leavingALinkJumpStillLoadingKeepsTheFileHeChose(fromContents: Bool) async throws {
        let (app, model, _) = try await open("link-leave-\(fromContents)")
        let link = model.publication.readingOrder[10]
        if fromContents {
            await model.go(to: TOCEntry(id: 900, title: "A whole file", level: 0, link: link, progression: 0.4))
        } else {
            // As on the page: his finger comes down on the link, then the link is followed. That touch alone lost the file he
            // chose in build 146, 2 of 2.
            model.noteInteraction()
            await model.follow(link)
        }
        model.close()
        let saved = try #require(savedPlace(app), "leaving kept no place")
        #expect(ContentsIndex.sameResource(saved.href.string, link.url().string), "kept in \(saved.href.string), not the file he chose")
        #expect(saved.locations.progression == 0)
        #expect((saved.locations.totalProgression ?? 0) > 0.01, "kept at the book's start (\(saved.locations.totalProgression ?? -1))")
    }

    /// In Scroll a Contents entry partway into its file goes by the same path: its place in the book is known, so leaving
    /// keeps that, never the file's start (gatefold#284).
    @Test func leavingAScrollModeContentsJumpKeepsThePlaceInItsFile() async throws {
        let (app, model, _) = try await open("scroll-entry-leave")
        model.setPreferences { $0.pageTurn = .scroll }
        let file = model.publication.readingOrder[10]
        let link = ReadiumShared.Link(href: "\(file.href)#partway", mediaType: file.mediaType)
        // The entry's place in the book, a little into its file.
        let positions = try await model.publication.positionsByReadingOrder().get()
        let start = try #require(positions[10].first?.locations.totalProgression)
        await model.go(to: TOCEntry(id: 901, title: "Partway", level: 0, link: link, progression: start + 0.002, placedInFile: true))
        model.close()
        let saved = try #require(savedPlace(app), "leaving kept no place")
        #expect(ContentsIndex.sameResource(saved.href.string, file.url().string), "kept in \(saved.href.string), not the file he chose")
        #expect((saved.locations.progression ?? 0) > 0, "kept at the file's start, not the entry's place")
    }

    /// The text puts the entry a little off its heading, and the reopen went past it (#1604): the heading's `id` is kept
    /// too, also for an entry picked before the open had placed it. An old-style `name` isn't ("generator"): Readium would
    /// stay at the file's start for it.
    @Test(arguments: [("chap06", ["chap06"]), ("chap%306", ["chap06"]), ("generator", [])], [true, false])
    func leavingAScrollModeContentsJumpKeepsItsHeading(entry: (spot: String, kept: [String]), placed: Bool) async throws {
        let (app, model, page) = try await open("scroll-entry-heading")
        model.setPreferences { $0.pageTurn = .scroll }
        let (file, link) = try linkIntoAFile(model, entry.spot)
        let i = try #require(model.publication.readingOrder.firstIndex { $0.href == file.href })
        let positions = try await model.publication.positionsByReadingOrder().get()
        let start = try #require(positions[i].first?.locations.totalProgression)
        await model.go(to: TOCEntry(id: 902, title: "Chapter 6", level: 0, link: link, progression: start + (placed ? 0.002 : 0), placedInFile: placed))
        await model.chosenEntryRead?.value
        #expect(page.sent.allSatisfy { $0.locations.fragments.isEmpty })
        model.close()
        let saved = try #require(savedPlace(app), "leaving kept no place")
        #expect(ContentsIndex.sameResource(saved.href.string, file.url().string), "kept in \(saved.href.string), not the file he chose")
        #expect((saved.locations.progression ?? 0) > 0, "kept at the file's start, not the entry's place")
        #expect(saved.locations.fragments == entry.kept)
    }

    /// The heading goes with its own jump only: a jump since, left on its way too, keeps its own place.
    @Test func aJumpSinceDropsTheContentsEntrysHeading() async throws {
        let (app, model, page) = try await open("scroll-entry-overtaken")
        model.setPreferences { $0.pageTurn = .scroll }
        let (file, link) = try linkIntoAFile(model)
        let i = try #require(model.publication.readingOrder.firstIndex { $0.href == file.href })
        let positions = try await model.publication.positionsByReadingOrder().get()
        let start = try #require(positions[i].first?.locations.totalProgression)
        await model.go(to: TOCEntry(id: 903, title: "Chapter 6", level: 0, link: link, progression: start + 0.002, placedInFile: true))
        await model.chosenEntryRead?.value
        await model.go(toProgression: 0.43, rememberBack: true)
        let target = try #require(page.sent.last, "the jump went out")
        model.close()
        let saved = try #require(savedPlace(app), "leaving kept no place")
        #expect(saved.locations.progression == target.locations.progression)
        #expect(saved.locations.fragments.isEmpty)
    }

    /// Under a reflow he turned, then jumped partway into a file still loading. As the reflow ends Readium names that file's
    /// start: it is not kept as the jump's place, and leaving keeps the target (gatefold#450).
    @Test func aReflowEndingUnderAJumpNeverKeepsItsFilesStart() async throws {
        let (app, model, page) = try await open("reflow-end-jump")
        model.keeper.reflowWillBegin(.rotation, move: model.hisMoves)
        model.reflowDidBegin()
        model.userTurnedPage()
        await PlaceInvariantTests.yieldWhile { !model.placeOwed }
        await model.go(toProgression: 0.43, rememberBack: true)
        let target = try #require(page.sent.last, "the jump went out")
        try #require((target.locations.progression ?? 0) > 0, "the jump goes to a file's start, so nothing is tested")
        page.currentLocation = target.copy(locations: { $0.progression = 0; $0.position = nil })
        model.keeper.restoreDidComplete()
        model.reflowDidFinish(visible: nil)
        for _ in 0..<50 { try await Task.sleep(for: .milliseconds(10)) }
        model.close()
        for _ in 0..<200 where savedPlace(app) == nil { try await Task.sleep(for: .milliseconds(25)) }
        let saved = try #require(savedPlace(app), "leaving kept no place")
        #expect(saved.href.string == target.href.string)
        #expect(saved.locations.progression == target.locations.progression,
                "kept at \(saved.locations.progression ?? -1) in its file, not the jump's target (\(target.locations.progression ?? -1))")
    }

    /// A link to a place inside a file, whose place isn't known until the file loads: nothing is written for it, never the
    /// file's start (gatefold#254).
    @Test func leavingALinkIntoAFileStillLoadingWritesNoFileStart() async throws {
        let (app, model, page) = try await open("anchor-leave")
        let file = model.publication.readingOrder[10]
        let opened = try #require(page.currentLocation)
        await model.follow(ReadiumShared.Link(href: "\(file.href)#somewhere", mediaType: file.mediaType))
        model.close()
        for _ in 0..<50 { await Task.yield() }
        #expect(savedPlace(app).map { $0.href.string == opened.href.string } ?? true, "kept at the start of a file he never chose")
    }

    /// The file of `chap06`, a real place partway into one, and a link to it as a book writes it.
    private func linkIntoAFile(_ model: ReaderModel, _ spot: String = "chap06") throws -> (file: ReadiumShared.Link, link: ReadiumShared.Link) {
        let file = try #require(model.publication.readingOrder.first { $0.href.contains("-h-11.htm") })
        return (file, ReadiumShared.Link(href: "\(file.href)#\(spot)", mediaType: file.mediaType))
    }

    enum PickedFrom: String, CaseIterable { case thePage, contents, contentsPlaced }
    /// The link tapped on the page, or picked in Scroll's Contents before the open had placed it (#1604) or once it had (#1653).
    private func follow(_ link: ReadiumShared.Link, from: PickedFrom, _ model: ReaderModel) async {
        guard from != .thePage else { return await model.follow(link) }
        model.setPreferences { $0.pageTurn = .scroll }
        await model.go(to: TOCEntry(id: 904, title: "Chapter 6", level: 0, link: link, progression: from == .contents ? 0.3 : await placeInBook(link, model),
                                   placedInFile: from == .contentsPlaced))
    }

    /// A place in the book a little into the link's file, as the open works one out from the text.
    private func placeInBook(_ link: ReadiumShared.Link, _ model: ReaderModel) async -> Double {
        let i = model.publication.readingOrder.firstIndex { ContentsIndex.sameResource($0.href, link.url().removingFragment().string) }
        let positions = (try? await model.publication.positionsByReadingOrder().get()) ?? []
        return (i.flatMap { positions[$0].first?.locations.totalProgression } ?? 0) + 0.002
    }

    private func place(in file: ReadiumShared.Link, _ progression: Double) -> Locator {
        Locator(href: file.url(), mediaType: .xhtml, locations: .init(progression: progression, totalProgression: 0.3 + progression * 0.05))
    }

    private func isKept(_ file: ReadiumShared.Link, _ app: AppModel) -> Bool {
        savedPlace(app).map { ContentsIndex.sameResource($0.href.string, file.url().string) } ?? false
    }

    /// Leaving while a link's file loads keeps the spot it goes to, read from the file's text (#1561), also when the link
    /// writes the spot's name with an escape.
    @Test(arguments: ["chap06", "chap%306"]) func leavingALinkIntoAFileStillLoadingKeepsItsSpot(spot: String) async throws {
        let (app, model, _) = try await open("spot-leave")
        let (file, link) = try linkIntoAFile(model, spot)
        await model.follow(link)
        await model.chosenEntryRead?.value
        model.close()
        let saved = try #require(savedPlace(app), "leaving kept no place")
        #expect(ContentsIndex.sameResource(saved.href.string, file.url().string), "kept in \(saved.href.string), not the file he chose")
        #expect((saved.locations.progression ?? 0) > 0, "kept at the file's start, not the link's spot")
        #expect(saved.locations.fragments == ["chap06"], "the reopen has only the text's guess to go by, a page off at times")
    }

    /// The spot's name goes with its own page only: kept with a page turned to since, it reopened the book at the link.
    @Test func aPageMeasuredOnScreenDropsTheLinksSpot() async throws {
        let (_, model, _) = try await open("spot-dropped")
        let (file, _) = try linkIntoAFile(model)
        let linked = Locator(href: file.url(), mediaType: .xhtml, locations: .init(fragments: ["chap06"], progression: 0.6))
        let shown = model.shownLocator(linked, at: 0.7)
        #expect(shown.locations.progression == 0.7 && shown.locations.fragments.isEmpty)
        model.close()
    }

    /// Readium names a linked file's start, then the spot. The start took the move's one write, and the spot was refused as
    /// already kept (#1561).
    @Test func aLinksSpotReportedAfterItsFilesStartIsKept() async throws {
        let (app, model, page) = try await open("spot-after-start")
        let (file, link) = try linkIntoAFile(model)
        model.linksPlaceGraceLooks = .max
        await model.follow(link)
        let start = place(in: file, 0)
        page.currentLocation = start
        await model.locationDidChange(start)
        #expect(!isKept(file, app), "the file's start was kept on the way")
        let spot = place(in: file, 0.6)
        page.words = "stand-in-words-of-the-linked-page"
        page.currentLocation = spot
        await model.locationDidChange(spot)
        for _ in 0..<200 where savedPlace(app)?.locations.progression != 0.6 { try await Task.sleep(for: .milliseconds(25)) }
        #expect(savedPlace(app)?.locations.progression == 0.6, "kept at \(savedPlace(app)?.locations.progression ?? -1) in its file, not the link's spot")
        model.close()
    }

    enum Touch: String, CaseIterable, Sendable { case tapInCurl, tapInSlide, swipeInSlide }

    /// He taps, or rests a finger on the page, while a link's file loads: the file's start, named next, is still a step on the
    /// way, and the spot named after it is kept. A swipe to that start is his (anyhoo#1700).
    @Test(.timeLimit(.minutes(1)), arguments: Touch.allCases) func aTapAsALinksFileLoadsDoesNotKeepItsStart(_ touch: Touch) async throws {
        let (app, model, page) = try await open("spot-tapped-\(touch.rawValue)")
        let (file, link) = try linkIntoAFile(model)
        model.setPreferences { $0.pageTurn = touch == .tapInCurl ? .curl : .slide }
        model.linksPlaceGraceLooks = .max
        let gate = LeaveGate()
        page.linkGate = gate
        let jump = Task { await model.follow(link) }
        await gate.arrival()
        model.noteInteraction()
        if touch == .swipeInSlide { model.noteDrag() }
        let start = place(in: file, 0)
        page.currentLocation = start
        await model.locationDidChange(start)
        #expect(isKept(file, app) == (touch == .swipeInSlide), "the file's start: \(savedPlace(app)?.locations.progression ?? -1)")
        await gate.open()
        await jump.value
        if touch != .swipeInSlide {
            let spot = place(in: file, 0.6)
            page.currentLocation = spot
            await model.locationDidChange(spot)
            for _ in 0..<200 where savedPlace(app)?.locations.progression != 0.6 { try await Task.sleep(for: .milliseconds(25)) }
        }
        model.close()
        #expect(isKept(file, app))
        #expect(savedPlace(app)?.locations.progression == (touch == .swipeInSlide ? 0 : 0.6))
    }

    /// A link whose spot is on its file's first page has only the start to report: that page is kept once it has settled,
    /// also when a rotation came as it loaded, a touch that moved nothing, or he went inactive for a moment (#1561).
    @Test(arguments: ["left alone", "rotated", "touched", "inactive", "inactive then rotated"], PickedFrom.allCases)
    func aLinkToItsFilesFirstPageKeepsThatPage(how: String, from: PickedFrom) async throws {
        let (app, model, page) = try await open("spot-first-page-\(how)")
        let (file, link) = try linkIntoAFile(model)
        await follow(link, from: from, model)
        await model.chosenEntryRead?.value
        page.words = "stand-in-words-of-the-first-page"
        let start = place(in: file, 0)
        page.currentLocation = start
        await model.locationDidChange(start)
        if how.hasPrefix("inactive") {
            let owed = try #require(model.owedPlaceOnLeaving(), "leaving owed no place")
            await model.keepOwedPlace(owed)
            try #require((savedPlace(app)?.locations.progression ?? 0) > 0, "leaving kept no spot, so nothing is tested")
        }
        if how.hasSuffix("rotated") {
            model.keeper.reflowWillBegin(.rotation, move: model.hisMoves)
            model.reflowDidBegin()
            try await Task.sleep(for: .milliseconds(200))
            model.keeper.restoreDidComplete()
            model.reflowDidFinish(visible: nil)
        }
        if how == "touched" { model.noteInteraction() }
        for _ in 0..<800 where !isKept(file, app) || savedPlace(app)?.locations.progression != 0 { try await Task.sleep(for: .milliseconds(25)) }
        #expect(isKept(file, app), "the page the link opened was never kept")
        #expect(savedPlace(app)?.locations.progression == 0)
        #expect(savedPlace(app)?.text.highlight == page.words)
        model.close()
    }

    /// A link to something already on his page moves nothing: leaving keeps his page and its words, not where the file's
    /// text puts the spot, also with a leaf held up from it (#1561).
    @Test(arguments: [false, true]) func leavingAfterALinkToHisOwnPageKeepsItsWords(leafHeld: Bool) async throws {
        let (app, model, page) = try await open("spot-same-page-\(leafHeld)")
        let (file, link) = try linkIntoAFile(model)
        await model.follow(link)
        page.words = "stand-in-words-of-his-page"
        let his = place(in: file, 0.6)
        page.currentLocation = his
        await model.locationDidChange(his)
        for _ in 0..<200 where savedPlace(app)?.text.highlight == nil { try await Task.sleep(for: .milliseconds(25)) }
        try #require(savedPlace(app)?.text.highlight != nil, "his page was never kept, so nothing is tested")
        await model.follow(link)
        await model.chosenEntryRead?.value
        if leafHeld {
            page.leafUp = LeafUp(screen: ScreenNow(path: "/" + his.href.string, scrollLeft: 21_600, scrollWidth: 36_000, viewportWidth: 900))
            page.screen = ScreenNow(path: "/" + his.href.string, scrollLeft: 22_500, scrollWidth: 36_000, viewportWidth: 900)
            page.currentLocation = place(in: file, 0.625)
        }
        model.close()
        for _ in 0..<50 { await Task.yield() }
        let saved = try #require(savedPlace(app))
        #expect(saved.locations.progression == 0.6, "kept at \(saved.locations.progression ?? -1), not his page")
        #expect(saved.text.highlight == page.words)
    }

    /// A link further into his own chapter, left before Readium names the page it opened: the page on the screen is kept,
    /// not the one he tapped (#1561).
    @Test func leavingBeforeALinkInHisOwnChapterIsNamedKeepsTheScreensPage() async throws {
        let (app, model, page) = try await open("spot-same-chapter")
        let (file, link) = try linkIntoAFile(model)
        await model.follow(link)
        page.words = "stand-in-words-of-his-page"
        let his = place(in: file, 0.6)
        page.currentLocation = his
        await model.locationDidChange(his)
        for _ in 0..<200 where savedPlace(app)?.text.highlight == nil { try await Task.sleep(for: .milliseconds(25)) }
        try #require(savedPlace(app)?.locations.progression == 0.6, "his page was never kept, so nothing is tested")
        await model.follow(link)
        await model.chosenEntryRead?.value
        page.screen = ScreenNow(path: "/" + his.href.string, scrollLeft: 28_800, scrollWidth: 36_000, viewportWidth: 900)
        model.close()
        #expect(savedPlace(app)?.locations.progression == 0.8, "kept at \(savedPlace(app)?.locations.progression ?? -1), not the page on the screen")
    }

    /// A touch that moved nothing on the page a link opened, then leaving before that page is kept: still the link's file,
    /// never the page before it (#1561).
    @Test(arguments: PickedFrom.allCases) func leavingALinksPageAfterATouchKeepsItsFile(from: PickedFrom) async throws {
        let (app, model, page) = try await open("spot-touch-leave")
        let (file, link) = try linkIntoAFile(model)
        await follow(link, from: from, model)
        await model.chosenEntryRead?.value
        let start = place(in: file, 0)
        page.currentLocation = start
        await model.locationDidChange(start)
        model.noteInteraction()
        model.close()
        #expect(isKept(file, app), "leaving after a touch kept the page before the link")
    }

    /// A spot that isn't in its file's text opens the file's start: leaving right away keeps that page, also after a touch
    /// (#1655). Should the page find the spot after all, that is his place.
    @Test(arguments: [PickedFrom.thePage, .contents], ["closed", "touched", "found later"])
    func leavingAsASpotNotInItsFileOpensKeepsTheFile(from: PickedFrom, how: String) async throws {
        let (app, model, page) = try await open("no-spot-leave")
        let (file, link) = try linkIntoAFile(model, "no-such-spot")
        model.linksPlaceGraceLooks = .max
        await follow(link, from: from, model)
        await model.chosenEntryRead?.value
        let start = place(in: file, 0)
        page.currentLocation = start
        await model.locationDidChange(start)
        if how == "touched" { model.noteInteraction() }
        if how == "found later" {
            let spot = place(in: file, 0.6)
            page.currentLocation = spot
            await model.locationDidChange(spot)
            for _ in 0..<200 where savedPlace(app)?.locations.progression != 0.6 { try await Task.sleep(for: .milliseconds(25)) }
        }
        model.close()
        for _ in 0..<80 where !isKept(file, app) { try await Task.sleep(for: .milliseconds(25)) }
        #expect(isKept(file, app), "leaving kept the page before the jump")
        #expect(savedPlace(app)?.locations.progression == (how == "found later" ? 0.6 : 0))
    }

    /// A layout change named his page at its chapter's start, his words a little further in. He follows a link in that chapter
    /// to a spot its text doesn't have, and leaves before the jump is back: his own place stands (#1655).
    @Test func leavingMidLinkInHisOwnChapterKeepsHisPlace() async throws {
        let (app, model, page) = try await open("no-spot-own-chapter")
        let (file, link) = try linkIntoAFile(model, "no-such-spot")
        page.words = "stand-in-words-of-his-page"
        let his = place(in: file, 0.02)
        page.currentLocation = his
        model.userTurnedPage()
        await model.locationDidChange(his)
        for _ in 0..<200 where savedPlace(app)?.locations.progression != 0.02 { try await Task.sleep(for: .milliseconds(25)) }
        let start = place(in: file, 0)
        page.currentLocation = start
        await model.locationDidChange(start)
        try #require(savedPlace(app)?.locations.progression == 0.02, "setup: the layout's report moved his place")
        let gate = LeaveGate()
        page.linkGate = gate
        let jump = Task { await model.follow(link) }
        await gate.arrival()
        await model.chosenEntryRead?.value
        model.close()
        for _ in 0..<50 { await Task.yield() }
        #expect(savedPlace(app)?.locations.progression == 0.02, "kept at \(savedPlace(app)?.locations.progression ?? -1), not his place")
        await gate.open()
        await jump.value
    }

    /// He turns or swipes off the page a link opened, into the chapter before, and leaves before that page is kept: his own
    /// page is kept, not the link's. A leaf only held up is no turn yet: he is still on the link's page (#1561).
    @Test(arguments: ["turned", "inactive then turned", "swiped", "leaf held"]) func leavingAsHeMovesOffALinksPageKeepsHisPage(_ how: String) async throws {
        let (app, model, page) = try await open("spot-moved-off-\(how)")
        let (file, link) = try linkIntoAFile(model)
        let i = try #require(model.publication.readingOrder.firstIndex { $0.href == file.href })
        let before = model.publication.readingOrder[i - 1]
        await model.follow(link)
        await model.chosenEntryRead?.value
        let start = place(in: file, 0), his = how == "leaf held" ? place(in: file, 0.9) : place(in: before, 0.9)
        page.currentLocation = start
        await model.locationDidChange(start)
        if how.hasPrefix("inactive") { await model.keepOwedPlace(try #require(model.owedPlaceOnLeaving(), "leaving owed no place")) }
        model.noteInteraction()
        page.currentLocation = his
        page.screen = ScreenNow(path: "/" + his.href.string, scrollLeft: 32_400, scrollWidth: 36_000, viewportWidth: 900)
        let gate = LeaveGate()
        var swipe: Task<Void, Never>?
        switch how {
        case "turned", "inactive then turned": model.turnCommitted()
        case "swiped":
            page.wordsGate = gate
            swipe = Task { await model.locationDidChange(his) }
            await gate.arrival()
        default: page.leafUp = LeafUp(screen: ScreenNow(path: "/" + start.href.string, scrollLeft: 0, scrollWidth: 36_000, viewportWidth: 900))
        }
        model.close()
        let saved = try #require(savedPlace(app), "leaving kept no place")
        if how == "leaf held" {
            #expect(isKept(file, app))
            #expect(saved.locations.progression == 0, "kept at \(saved.locations.progression ?? -1), not the page he lifted the leaf from")
        } else {
            #expect(saved.href.string == his.href.string, "kept at \(saved.href.string), not the page he went to")
            #expect(saved.locations.progression == 0.9)
        }
        await gate.open()
        await swipe?.value
    }

    /// He goes inactive as the link loads, and the file's start is named while the leave's write is under way: the start is
    /// still only a step, and the spot named after it is kept (#1561).
    @Test func aLinksFileStartNamedDuringALeavesWriteIsNotKept() async throws {
        let (app, model, page) = try await open("spot-inactive")
        let (file, link) = try linkIntoAFile(model)
        model.linksPlaceGraceLooks = .max
        await model.follow(link)
        await model.chosenEntryRead?.value
        let gate = LeaveGate()
        model.placeWriteWait = { await gate.wait() }
        let owed = try #require(model.owedPlaceOnLeaving(), "leaving owed no place")
        let leave = Task { await model.keepOwedPlace(owed) }
        await gate.arrival()
        model.placeWriteWait = {}
        let start = place(in: file, 0)
        page.currentLocation = start
        await model.locationDidChange(start)
        #expect((savedPlace(app)?.locations.progression ?? 0) > 0, "the file's start was kept over the link's spot")
        await gate.open()
        await leave.value
        let spot = place(in: file, 0.6)
        page.currentLocation = spot
        await model.locationDidChange(spot)
        for _ in 0..<200 where savedPlace(app)?.locations.progression != 0.6 { try await Task.sleep(for: .milliseconds(25)) }
        #expect(savedPlace(app)?.locations.progression == 0.6, "kept at \(savedPlace(app)?.locations.progression ?? -1) in its file, not the link's spot")
        model.close()
    }

    /// A link's jump back only after its veil let go, with its file's start showing: the start is not kept as his place, and
    /// the spot named after it is (#1561).
    @Test func aLinkBackPastItsVeilKeepsItsSpot() async throws {
        let (app, model, page) = try await open("spot-past-veil", jumpBeat: { await Task.yield() })
        let (file, link) = try linkIntoAFile(model)
        model.linksPlaceGraceLooks = .max
        let gate = LeaveGate()
        page.linkGate = gate
        let jump = Task { await model.follow(link) }
        for _ in 0..<800 where model.jumpsPastTheVeil == 0 { try await Task.sleep(for: .milliseconds(25)) }
        try #require(model.jumpsPastTheVeil == 1, "the veil never let go, so nothing is tested")
        page.currentLocation = place(in: file, 0)
        await gate.open()
        await jump.value
        #expect(!isKept(file, app), "the file's start was kept as the jump came back")
        let spot = place(in: file, 0.6)
        page.currentLocation = spot
        await model.locationDidChange(spot)
        for _ in 0..<200 where savedPlace(app)?.locations.progression != 0.6 { try await Task.sleep(for: .milliseconds(25)) }
        #expect(savedPlace(app)?.locations.progression == 0.6, "kept at \(savedPlace(app)?.locations.progression ?? -1) in its file, not the link's spot")
        model.close()
    }

    @Test func goingInactiveOnAScrubberJumpStillLoadingKeepsItsTarget() async throws {
        let (app, model, page) = try await open("scrub-leave-inactive")
        await model.go(toProgression: 0.43, rememberBack: true)
        let target = try #require(page.sent.last, "the jump went out")
        // As the app does when it goes inactive (GatefoldApp's scene phase).
        let owed = try #require(model.owedPlaceOnLeaving(), "leaving owed no place")
        model.keepShownPageNow(owed)
        await model.keepOwedPlace(owed)
        for _ in 0..<200 where savedPlace(app) == nil { try await Task.sleep(for: .milliseconds(25)) }
        let saved = try #require(savedPlace(app), "leaving kept no place")
        #expect(saved.href.string == target.href.string)
        #expect(saved.locations.progression == target.locations.progression)

        // He comes back, the chapter loads, and Readium reports the jump's page: that report still writes
        // his page and its words over the target the leave kept (the debt left open for it).
        page.words = "stand-in-words-of-the-jumped-page"
        page.currentLocation = target
        await model.locationDidChange(target)
        for _ in 0..<200 where savedPlace(app)?.text.highlight == nil { try await Task.sleep(for: .milliseconds(25)) }
        #expect(savedPlace(app)?.text.highlight != nil, "the jump's own report wrote no words after the inactive leave")
        #expect(!model.placeOwed, "the jump's report left the leave's debt standing")
        model.close()
    }

    /// gatefold#309: the leave's ordinary write reads the page first, and the chapter still loading held that
    /// read until iOS had ended Gatefold: the target was logged as kept and never written. It is written as he
    /// leaves, in leaving's own turn, before any wait (the write's wait held for good here).
    @Test func goingInactiveOnAScrubberJumpStillLoadingWritesItsTargetBeforeAnyWait() async throws {
        let (app, model, page) = try await open("scrub-leave-at-once")
        await model.go(toProgression: 0.43, rememberBack: true)
        let target = try #require(page.sent.last, "the jump went out")
        model.placeWriteWait = { await LeaveGate().wait() }
        let owed = try #require(model.owedPlaceOnLeaving(), "leaving owed no place")
        model.keepShownPageNow(owed)
        let saved = try #require(savedPlace(app), "leaving wrote nothing before its wait")
        #expect(saved.href.string == target.href.string)
        #expect(saved.locations.progression == target.locations.progression)
    }

    @Test func closingOnAScrubberJumpStillLoadingWritesItsTargetBeforeAnyWait() async throws {
        let (app, model, page) = try await open("scrub-close-at-once")
        await model.go(toProgression: 0.43, rememberBack: true)
        let target = try #require(page.sent.last, "the jump went out")
        model.placeWriteWait = { await LeaveGate().wait() }
        model.close()
        let saved = try #require(savedPlace(app), "the close wrote nothing before its wait")
        #expect(saved.href.string == target.href.string)
        #expect(saved.locations.progression == target.locations.progression)
    }

    /// The same inactive leave, with the jump's own report arriving while the leave still writes its
    /// target (held in its wait): the report is his page and its words, never dropped as already kept,
    /// and the target written after it never replaces them.
    @Test func theJumpsOwnReportDuringTheInactiveLeavesWriteKeepsHisWords() async throws {
        let (app, model, page) = try await open("scrub-leave-race")
        // Readium names the opening page before the jump, as it does once the book opens.
        let opening = try #require(page.currentLocation)
        await model.locationDidChange(opening)
        await model.go(toProgression: 0.43, rememberBack: true)
        let target = try #require(page.sent.last, "the jump went out")
        let gate = LeaveGate()
        model.placeWriteWait = { await gate.wait() }
        let owed = try #require(model.owedPlaceOnLeaving(), "leaving owed no place")
        model.keepShownPageNow(owed)
        let leave = Task { await model.keepOwedPlace(owed) }
        let reached = HangGuard(.seconds(60))
        while await gate.waiters < 1, !reached.hasPassed { await Task.yield() }
        #expect(await gate.waiters == 1, "the leave's write reached its wait")

        // A re-report of the page before the jump (the layout as the app goes inactive) is not the jump's.
        let stray = Task { await model.locationDidChange(opening) }
        await stray.value
        #expect(await gate.waiters == 1, "a re-report of the page before the jump was written as his move")

        // The chapter loads and Readium reports the jump's page while the leave's write waits.
        page.words = "stand-in-words-of-the-jumped-page"
        page.currentLocation = target
        let report = Task { await model.locationDidChange(target) }
        let both = HangGuard(.seconds(60))
        while await gate.waiters < 2, !both.hasPassed { await Task.yield() }
        #expect(await gate.waiters == 2, "the jump's report was dropped as already kept")
        await gate.open()
        await leave.value
        await report.value
        for _ in 0..<200 where savedPlace(app)?.text.highlight == nil { try await Task.sleep(for: .milliseconds(25)) }
        let saved = try #require(savedPlace(app))
        #expect(saved.text.highlight != nil, "his page's words were lost to the target the leave wrote")
        #expect(saved.locations.progression == target.locations.progression)

        // The layout then names a boundary on the same page, with no move of his since: one move, one place,
        // so his words stand (the leave handed nothing back after the report wrote).
        let boundary = target.copy(locations: { $0.progression = max(0, ($0.progression ?? 0) - 0.01) })
        page.words = nil
        page.currentLocation = boundary
        await model.locationDidChange(boundary)
        try await Task.sleep(for: .milliseconds(300))
        #expect(savedPlace(app)?.text.highlight == saved.text.highlight, "a later layout report wrote over his words")
        model.close()
    }
}

/// A wait that holds until it is opened.
actor LeaveGate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var watching: [CheckedContinuation<Void, Never>] = []
    var waiters: Int { waiting.count }
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation {
            waiting.append($0)
            watching.forEach { $0.resume() }
            watching = []
        }
    }
    /// Returns once a write is waiting here: the event itself (gatefold#350).
    func arrival() async {
        if !waiting.isEmpty { return }
        await withCheckedContinuation { watching.append($0) }
    }
    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
        watching.forEach { $0.resume() }
        watching = []
    }
}
