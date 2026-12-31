import Foundation
import GatefoldCloud
import GatefoldCore
import ReadiumShared
import Testing
import UIKit
@testable import Gatefold

/// A page whose jumps come back when the test says, and whose reports the test sends: Readium names a chapter only once
/// it has loaded, which can be after his next jump has begun.
@MainActor
final class LateReportPage: ReaderPage {
    var currentLocation: Locator?
    /// Jumps sent, by the file each goes to.
    private(set) var sent: [String] = []
    /// Jumps wait here until released.
    var holds = false
    /// What the held jump answers when it comes back.
    var takes = true
    private var held: [CheckedContinuation<Void, Never>] = []
    var isHolding: Bool { !held.isEmpty }
    /// Whether a held jump waits because Readium has refused it so far.
    var refusesWhileHeld = false
    var holdsHisJump: Bool { refusesWhileHeld && isHolding }
    var heldNow: Int { held.count }
    /// The first jump sent comes back, the ones after it still held.
    func releaseFirst() { if !held.isEmpty { held.removeFirst().resume() } }
    func release() { let all = held; held = []; holds = false; all.forEach { $0.resume() } }

    /// The files in view, when they aren't only the one Readium names.
    var spread: [String]?
    var filesInView: [String] { spread ?? currentLocation.map { [$0.href.string] } ?? [] }
    /// A jump moves the page to where it was sent as it comes back.
    var landsWhereSent = false
    /// The file's start is named first, as Readium can on its way to a spot.
    var namesTheStartFirst = false
    /// Reads of the first words wait here until released.
    var holdsWords = false
    private var reads: [CheckedContinuation<Void, Never>] = []
    var isReading: Bool { !reads.isEmpty }
    var readsHeld: Int { reads.count }
    func releaseWords() { let all = reads; reads = []; holdsWords = false; all.forEach { $0.resume() } }
    /// Where the words looked for are found.
    var found: Double?
    /// The chapter is still loading.
    var isLoadingChapter = false
    /// The screen as the web view's scroll view has it.
    var screen: ScreenNow?
    func screenNow() -> ScreenNow? { screen }
    var isUnderHisHand = false
    var isTurning = false

    init(at location: Locator) { currentLocation = location }

    @discardableResult func go(to locator: Locator) async -> Bool {
        sent.append(locator.href.string)
        if holds { await withCheckedContinuation { held.append($0) } }
        if landsWhereSent { currentLocation = locator.copy(locations: { if self.namesTheStartFirst { ($0.progression, $0.fragments) = (0, []) } }, text: { $0 = Locator.Text() }) }
        if landsWhereSent, let length = screen?.scrollWidth { screen?.scrollLeft = (currentLocation?.locations.progression ?? 0) * length }
        return takes
    }
    func go(to link: ReadiumShared.Link) async {
        sent.append(link.url().string)
        if holds { await withCheckedContinuation { held.append($0) } }
    }
    /// Each page has words of its own: the same words again are the layout moving, not him.
    private static func words(on page: Locator) -> String {
        "words of \(page.href.string) from \(page.locations.progression ?? 0) on"
    }
    func visibleRange() async -> VisibleRange? {
        guard let here = currentLocation else { return nil }
        let start = here.locations.progression ?? 0
        return VisibleRange(href: here.href.string, start: start, end: min(1, start + 0.03), text: Self.words(on: here))
    }
    /// The page the screen shows, when Readium still names an earlier one.
    var onScreen: Locator?
    /// Two facing pages of a fixed layout never answer.
    var answersPageRange = true
    /// Reads of the page's range wait here until released: a jump's veil waits for one before it lifts.
    var holdsRange = false
    private var ranges: [CheckedContinuation<Void, Never>] = []
    var isReadingRange: Bool { !ranges.isEmpty }
    func releaseRange() { let all = ranges; ranges = []; holdsRange = false; all.forEach { $0.resume() } }
    func pageRange() async -> VisibleRange? {
        guard answersPageRange else { return nil }
        if holdsRange { await withCheckedContinuation { ranges.append($0) } }
        guard let onScreen else { return await visibleRange() }
        let start = onScreen.locations.progression ?? 0
        return VisibleRange(href: onScreen.href.string, start: start, end: min(1, start + 0.03))
    }
    func progression(of quote: String) async -> Double? { found ?? currentLocation?.locations.progression }
    func progression(ofFragment id: String) async -> Double? { 0.5 }
    func currentAnchor() async -> (ReadingAnchor, Locator)? {
        if holdsWords { await withCheckedContinuation { reads.append($0) } }
        guard let here = currentLocation else { return nil }
        return (ReadingAnchor(href: here.href.string, progression: here.locations.progression ?? 0, text: Self.words(on: here)), here)
    }
}

/// Two moves of his, the second a moment after the first (anyhoo#1500): the first one's page is reported once the second
/// has begun. The place saved is the second's, never the first's, so the app opens where he ended.
@MainActor @Suite(.serialized) struct TwoQuickJumpsTests {
    @MainActor private struct Opened {
        let app: AppModel
        let model: ReaderModel
        let page: LateReportPage
        let publication: Publication

        func saved() -> Locator? {
            app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
        }
        func place(_ file: Int, _ progression: Double) throws -> Locator {
            Locator(href: try #require(AnyURL(string: publication.readingOrder[file].url().string)), mediaType: .xhtml,
                    locations: .init(progression: progression, totalProgression: (Double(file) + progression) / Double(publication.readingOrder.count)))
        }
        /// Readium names `place` on its own.
        func reports(_ place: Locator) async {
            page.currentLocation = place
            await model.locationDidChange(place)
        }
        func untilHeld() async throws {
            for _ in 0..<400 where !page.isHolding { try await Task.sleep(for: .milliseconds(10)) }
            try #require(page.isHolding, "his second move was never sent")
        }
        func isSaved(_ place: Locator) -> Bool {
            // Saved as text, a number can come back a hair off.
            saved().map { $0.href == place.href && abs(($0.locations.progression ?? -1) - (place.locations.progression ?? -2)) < 1e-9 } ?? false
        }
        func expectSaved(_ place: Locator, _ why: Comment, looks: Int = 80) async throws {
            for _ in 0..<looks where !isSaved(place) { try await Task.sleep(for: .milliseconds(25)) }
            let tag = saved().map { "\($0.href.string) @\($0.locations.progression ?? -1)" } ?? "nothing"
            #expect(isSaved(place), "\(why): saved \(tag), not \(place.href.string) @\(place.locations.progression ?? -1)")
        }
    }

    /// The book open partway into its sixth file, that place kept. `fixed`: with the pages of a fixed-layout one.
    private func open(fixed: Bool = false, jumpBeat: (() async -> Void)? = nil) async throws -> Opened {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "two-quick-jumps-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = fixed ? try await BookOpener.shared.open(try FacingPagesBook.write()) : try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let start = Locator(href: try #require(AnyURL(string: publication.readingOrder[5].url().string)), mediaType: .xhtml,
                            locations: .init(progression: 0.4, totalProgression: 0.2))
        let page = LateReportPage(at: start)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page, jumpBeat: jumpBeat)
        await model.load()
        await model.locationDidChange(start)
        return Opened(app: app, model: model, page: page, publication: publication)
    }

    enum Second: String, CaseIterable, CustomTestStringConvertible {
        case scrub, contents, contentsInsideAFile, link, bookmark, back
        var testDescription: String { rawValue }
    }

    /// Two scrubs, and a scrub then every other kind of jump.
    @Test(arguments: Second.allCases) func theSecondJumpsPlaceIsSaved(second: Second) async throws {
        let o = try await open()
        defer { o.model.close() }
        let left = try #require(o.page.currentLocation)
        // The first jump is taken at once, and its chapter loads after.
        await o.model.go(toProgression: 0.8, rememberBack: true)
        let firstFile = try #require(o.page.sent.last)
        o.page.holds = true
        let link = o.publication.readingOrder[10]
        let jump = Task { @MainActor in
            switch second {
            case .scrub: _ = await o.model.go(toProgression: 0.5, rememberBack: true)
            case .contents: await o.model.go(to: TOCEntry(id: 900, title: "A file", level: 0, link: link, progression: 0.4))
            case .contentsInsideAFile:
                await o.model.go(to: TOCEntry(id: 901, title: "Partway", level: 0,
                                              link: ReadiumShared.Link(href: "\(link.href)#partway", mediaType: link.mediaType), progression: 0.4))
            case .link: await o.model.follow(link)
            case .bookmark: await o.model.go(to: try o.place(10, 0.5), rememberBack: true)
            case .back: await o.model.goBack()
            }
        }
        try await o.untilHeld()
        let secondFile = try #require(o.page.sent.last.flatMap { AnyURL(string: $0)?.removingFragment().string })
        try #require(secondFile != firstFile, "both jumps go to one file, so nothing is tested")

        // The first jump's chapter has loaded: Readium names its page, with the second jump still on its way.
        let first = Locator(href: try #require(AnyURL(string: firstFile)), mediaType: .xhtml, locations: .init(progression: 0.1, totalProgression: 0.79))
        await o.reports(first)
        // Then the second's.
        let place = second == .back ? left
            : Locator(href: try #require(AnyURL(string: secondFile)), mediaType: .xhtml, locations: .init(progression: 0.5, totalProgression: 0.45))
        await o.reports(place)
        o.page.release()
        try await jump.value
        try await o.expectSaved(place, "the first jump's place was kept over the second's (\(second.rawValue))")
    }

    /// Both places in one file: the first's page is known by the place it was sent to.
    @Test func theSecondOfTwoPlacesInOneFileIsSaved() async throws {
        let o = try await open()
        defer { o.model.close() }
        await o.model.go(to: try o.place(10, 0.2), rememberBack: true)
        o.page.holds = true
        let jump = Task { await o.model.go(to: try o.place(10, 0.8), rememberBack: true) }
        try await o.untilHeld()
        await o.reports(try o.place(10, 0.19))
        let second = try o.place(10, 0.79)
        await o.reports(second)
        o.page.release()
        try await jump.value
        try await o.expectSaved(second, "the first jump's place was kept over the second's")
    }

    /// A link to a spot partway into a file, by its name there: one the file has, or one it hasn't, so the text never says
    /// where it is.
    enum Spot: String, CaseIterable, CustomTestStringConvertible {
        case found = "chap06", neverFound = "nowhere"
        var testDescription: String { rawValue }
    }
    private func link(to spot: Spot, in o: Opened) async throws -> (link: ReadiumShared.Link, file: Int, at: Double) {
        let i = try #require(o.publication.readingOrder.firstIndex { $0.href.contains("-h-11.htm") })
        let file = o.publication.readingOrder[i]
        nonisolated(unsafe) let resource = o.publication.get(file)
        let read = try await resource?.read().get()
        let data = try #require(read)
        let at = try #require(FragmentPlace.fraction(of: Spot.found.rawValue, in: data))
        try #require(at > 0.02 && at < 0.9, "the spot is too near an end of its file for the pages below: \(at)")
        return (ReadiumShared.Link(href: "\(file.href)#\(spot.rawValue)", mediaType: file.mediaType), i, at)
    }

    /// A jump, then at once a link to a spot in the same file. The jump's page is reported with the link on its way, or once
    /// the link is back and Readium has yet to name its page (anyhoo#1573).
    @Test(arguments: Spot.allCases, [false, true]) func aLinkJustAfterAJumpInItsFileIsSaved(spot: Spot, linkIsBack: Bool) async throws {
        let o = try await open()
        defer { o.model.close() }
        let (link, file, at) = try await link(to: spot, in: o)
        let away = at > 0.5 ? at - 0.35 : at + 0.35
        await o.model.go(to: try o.place(file, away), rememberBack: true)
        o.page.holds = true
        let jump = Task { await o.model.follow(link) }
        try await o.untilHeld()
        await o.model.chosenEntryRead?.value
        if linkIsBack {
            o.page.release()
            await jump.value
        }
        await o.reports(try o.place(file, away - 0.01))
        let second = try o.place(file, at - 0.01)
        await o.reports(second)
        o.page.release()
        await jump.value
        try await o.expectSaved(second, "the first jump's place was kept over the link's", looks: 400)
    }

    /// The link first, then a jump at once in its file. The jump can be back with Readium still naming the link's page
    /// (anyhoo#1573).
    @Test(arguments: Spot.allCases, [false, true]) func aJumpJustAfterALinkInItsFileIsSaved(spot: Spot, jumpIsBack: Bool) async throws {
        let o = try await open()
        defer { o.model.close() }
        let (link, file, at) = try await link(to: spot, in: o)
        let away = at > 0.5 ? at - 0.35 : at + 0.35
        await o.model.follow(link)
        await o.model.chosenEntryRead?.value
        o.page.holds = true
        let jump = Task { await o.model.go(to: try o.place(file, away), rememberBack: true) }
        try await o.untilHeld()
        await o.reports(try o.place(file, at - 0.01))
        if jumpIsBack {
            o.page.release()
            try await jump.value
        }
        let second = try o.place(file, away - 0.01)
        await o.reports(second)
        o.page.release()
        try await jump.value
        try await o.expectSaved(second, "the link's place was kept over the jump's", looks: 400)
    }

    /// A Contents entry inside the file finds its own page, so that page is kept as the jump ends: closing the book right
    /// away loses nothing (anyhoo#1573).
    @Test(arguments: [false, true]) func aContentsEntryInTheFileIsSavedAtOnce(afterALink: Bool) async throws {
        let o = try await open()
        let (link, file, at) = try await link(to: .found, in: o)
        if afterALink { await o.model.follow(link) } else { await o.model.go(to: try o.place(file, at), rememberBack: true) }
        o.page.holds = true
        let entry = TOCEntry(id: 902, title: "Partway", level: 0, link: ReadiumShared.Link(href: "\(link.href.prefix { $0 != "#" })#partway", mediaType: link.mediaType), progression: 0.4)
        let jump = Task { await o.model.go(to: entry) }
        try await o.untilHeld()
        // Where the page finds "partway" (`LateReportPage.progression(ofFragment:)`).
        let shown = try o.place(file, 0.5)
        o.page.currentLocation = shown
        o.page.release()
        await jump.value
        o.model.close()
        try await o.expectSaved(shown, "the entry's page wasn't kept as its jump ended")
    }

    enum Leave: String, CaseIterable, CustomTestStringConvertible {
        case closes, tapsThenCloses, closesWithAFingerDown, goesInactive
        var testDescription: String { rawValue }
    }
    /// In Scroll nothing says where in the file a Contents entry goes, so its page is kept only once it has stood a while. He
    /// leaves before that, with the first jump's page the last one reported: the page on the screen is saved (anyhoo#1573).
    @Test(arguments: Leave.allCases, [false, true]) func leavingBeforeAContentsEntrysPageIsKeptSavesIt(leave: Leave, atTheFilesTop: Bool) async throws {
        let o = try await open()
        defer { o.model.close() }
        o.model.setPreferences { $0.pageTurn = .scroll }
        o.model.linksPlaceGraceLooks = .max
        let (link, file, spot) = try await link(to: .found, in: o)
        let first = try o.place(file, spot > 0.5 ? spot - 0.35 : spot + 0.35)
        let at = atTheFilesTop ? 0 : spot
        o.page.landsWhereSent = true
        await o.model.go(to: first, rememberBack: true)
        o.page.landsWhereSent = false
        o.page.holds = true
        o.page.refusesWhileHeld = true
        let entry = TOCEntry(id: 903, title: "Partway", level: 0, link: link, progression: 0.4)
        let jump = Task { await o.model.go(to: entry) }
        try await o.untilHeld()
        // The entry's place, read from the file's text, is for a leave before the page is up (anyhoo#1604).
        await o.model.chosenEntryRead?.value
        await o.reports(first)
        // The page goes there, and Readium still names the first one.
        func shows(_ progression: Double) {
            o.page.screen = ScreenNow(path: "/\(link.href.prefix { $0 != "#" })", scrollLeft: 0, scrollWidth: 400, viewportWidth: 400,
                                      down: .init(length: 100_000, top: progression * 100_000, viewport: 800))
        }
        shows(at)
        o.page.release()
        await jump.value
        if leave == .tapsThenCloses || leave == .closesWithAFingerDown { o.model.noteInteraction() }
        o.page.isUnderHisHand = leave == .closesWithAFingerDown
        guard leave == .goesInactive else {
            o.model.close()
            return try await o.expectSaved(try o.place(file, at), "leaving didn't keep the page on the screen")
        }
        let owed = try #require(o.model.owedPlaceOnLeaving(), "leaving owed no place")
        await o.model.keepOwedPlace(owed)
        try await o.expectSaved(try o.place(file, at), "going inactive didn't keep the page on the screen")
        // Back in the app, the page is still waited for, and is his place where it comes to stand.
        shows(at + 0.02)
        o.model.linksPlaceGraceLooks = 4
        try await o.expectSaved(try o.place(file, at + 0.02), "the page wasn't kept once it stood", looks: 400)
    }

    /// The jump after a link is back, its page not reported yet, and his tap has moved Readium to the next page, the leaf not
    /// yet falling. He leaves: the page he turned to is saved, not the one the jump went to (anyhoo#1573).
    @Test func leavingAsATapTurnsTheJumpsPageSavesTheNextOne() async throws {
        let o = try await open()
        defer { o.model.close() }
        let (link, file, at) = try await link(to: .found, in: o)
        let away = at > 0.5 ? at - 0.35 : at + 0.35
        await o.model.follow(link)
        await o.model.chosenEntryRead?.value
        o.page.holds = true
        let jump = Task { await o.model.go(to: try o.place(file, away), rememberBack: true) }
        try await o.untilHeld()
        await o.reports(try o.place(file, at - 0.01))
        o.page.release()
        try await jump.value
        let turned = try o.place(file, away + 0.05)
        o.model.noteInteraction()
        o.page.isTurning = true
        o.page.currentLocation = turned
        o.page.screen = ScreenNow(path: "/\(link.href.prefix { $0 != "#" })", scrollLeft: (away + 0.05) * 40_000, scrollWidth: 40_000, viewportWidth: 400)
        o.model.turnMovedBeneath()
        o.model.close()
        try await o.expectSaved(turned, "leaving didn't keep the page his tap turned to")
    }

    /// The two go to neighbouring pages. A page is named by its start and a jump by a place on it, so the first one's page
    /// can be nearer where the second goes than where it went itself (anyhoo#1573).
    @Test(arguments: [false, true]) func theSecondOfTwoNeighbouringPagesIsSaved(linkFirst: Bool) async throws {
        let o = try await open()
        defer { o.model.close() }
        let (link, file, at) = try await link(to: .found, in: o)
        // Pages 0.02 apart: the link's spot is on the first, and the jump's place is on the one after it or before it.
        let linksPage = try o.place(file, at - 0.015)
        let jumpsPage = try o.place(file, linkFirst ? at - 0.035 : at + 0.005)
        let target = try o.place(file, linkFirst ? at - 0.018 : at + 0.02)
        if linkFirst {
            await o.model.follow(link)
        } else {
            await o.model.go(to: target, rememberBack: true)
        }
        o.page.holds = true
        let second = Task {
            if linkFirst { await o.model.go(to: target, rememberBack: true) } else { await o.model.follow(link) }
        }
        try await o.untilHeld()
        await o.model.chosenEntryRead?.value
        await o.reports(linkFirst ? linksPage : jumpsPage)
        let shown = linkFirst ? jumpsPage : linksPage
        await o.reports(shown)
        o.page.release()
        await second.value
        try await o.expectSaved(shown, "the first one's page was kept over the second's", looks: 400)
    }

    /// The link is back before its page is up, so the words taken as it came back are the page's he left. Until his place
    /// is kept, a fold must find words of the file he went to, not those.
    @Test func theWordsOfThePageHeLeftGoOnceTheLinksFileIsNamed() async throws {
        let o = try await open()
        defer { o.model.close() }
        let (link, file, at) = try await link(to: .found, in: o)
        let left = try #require(o.page.currentLocation)
        await o.model.go(to: try o.place(file, at + 0.35), rememberBack: true)
        await o.model.follow(link)
        await o.model.captureAnchor()
        try #require(o.model.keeper.anchor?.href == left.href.string, "setup: his words aren't the page's he left")
        // Loading for good, so nothing is kept meanwhile.
        o.page.isLoadingChapter = true
        let shown = try o.place(file, at + 0.34)
        await o.reports(shown)
        let hang = HangGuard(.seconds(60))
        while o.model.keeper.anchor?.href != shown.href.string, !hang.hasPassed { try await Task.sleep(for: .milliseconds(20)) }
        #expect(o.model.keeper.anchor?.href == shown.href.string, "a fold would put back the page he left")
        #expect(!o.isSaved(shown), "the jump's page was kept as the link's")
    }

    /// A link to a spot a page away from the page he is on, with no jump just before it, is kept as Readium reports it.
    @Test func aLinkAPageFromTheOneHeLeftIsSaved() async throws {
        let o = try await open()
        defer { o.model.close() }
        let (link, file, at) = try await link(to: .found, in: o)
        let left = try o.place(file, at + 0.05)
        await o.model.go(to: left, rememberBack: true)
        await o.reports(left)
        try await o.expectSaved(left, "the page he follows the link from wasn't kept")
        o.page.holds = true
        let jump = Task { await o.model.follow(link) }
        try await o.untilHeld()
        await o.model.chosenEntryRead?.value
        let shown = try o.place(file, at + 0.03)
        await o.reports(shown)
        try await o.expectSaved(shown, "the link's own page was turned away")
        o.page.release()
        await jump.value
        #expect(o.isSaved(shown), "the link's page was kept, then lost")
    }

    /// Both places on one page: Readium names that page once, while the second jump is on its way or Readium
    /// still refuses it, and it is his place.
    @Test(arguments: [false, true]) func twoPlacesOnOnePageKeepThatPage(refused: Bool) async throws {
        let o = try await open()
        defer { o.model.close() }
        // Refused, the second is asked for on the first one's page.
        o.page.landsWhereSent = refused
        await o.model.go(to: try o.place(10, 0.200), rememberBack: true)
        o.page.landsWhereSent = false
        o.page.holds = true
        o.page.refusesWhileHeld = refused
        let jump = Task { await o.model.go(to: try o.place(10, 0.215), rememberBack: true) }
        try await o.untilHeld()
        let shown = try o.place(10, 0.195)
        await o.reports(shown)
        o.page.release()
        try await jump.value
        try await o.expectSaved(shown, "the page both jumps go to wasn't kept")
    }

    /// The second jump is back, and Readium still names the first one's page though the screen has left it: not his place,
    /// whether or not Readium had named that page's file when he asked for the second.
    @Test(arguments: [false, true]) func aPageReadiumStillNamesOnceTheSecondIsBackIsNotKept(named: Bool) async throws {
        let o = try await open()
        defer { o.model.close() }
        o.page.landsWhereSent = named
        await o.model.go(to: try o.place(10, 0.2), rememberBack: true)
        o.page.landsWhereSent = false
        o.page.holds = true
        o.page.refusesWhileHeld = true
        let target = try o.place(10, 0.8)
        let jump = Task { await o.model.go(to: target, rememberBack: true) }
        try await o.untilHeld()
        await o.reports(try o.place(10, 0.195))
        o.page.onScreen = target
        o.page.release()
        await jump.value
        await o.reports(target)
        try await o.expectSaved(target, "the page Readium named late was kept over the second jump's")
    }

    /// He leaves with the second jump still on its way, the first one's page just reported: the second's place is kept.
    @Test func leavingWithTheSecondOnItsWayKeepsItsTarget() async throws {
        let o = try await open()
        await o.model.go(to: try o.place(14, 0.2), rememberBack: true)
        o.page.holds = true
        let target = try o.place(10, 0.8)
        let jump = Task { await o.model.go(to: target, rememberBack: true) }
        try await o.untilHeld()
        await o.reports(try o.place(14, 0.19))
        o.model.close()
        try await o.expectSaved(target, "leaving kept the first jump's place")
        o.page.release()
        await jump.value
    }

    /// The second jump never goes: he is on the first one's page, and that is his place.
    @Test func aSecondJumpThatNeverGoesLeavesTheFirstsPlace() async throws {
        let o = try await open()
        defer { o.model.close() }
        await o.model.go(to: try o.place(14, 0.2), rememberBack: true)
        o.page.holds = true
        let jump = Task { await o.model.go(to: try o.place(10, 0.8), rememberBack: true) }
        try await o.untilHeld()
        let first = try o.place(14, 0.19)
        await o.reports(first)
        o.page.takes = false
        o.page.release()
        try await jump.value
        try await o.expectSaved(first, "the page he is on wasn't kept")
    }

    /// The same with a link to a spot on its file's first page: only the start is named, and the second jump comes before
    /// that page is kept, also when he turns the iPad with the second one out (#1561).
    @Test(arguments: [false, true]) func aSecondJumpThatNeverGoesLeavesTheLinksFirstPage(rotated: Bool) async throws {
        let o = try await open()
        defer { o.model.close() }
        let first = try o.place(14, 0)
        await o.model.follow(ReadiumShared.Link(href: first.href.string + "#spot", mediaType: .xhtml))
        await o.reports(first)
        try #require(!o.isSaved(first), "the file's start was kept at once, so nothing is tested")
        o.page.holds = true
        o.page.takes = false
        let jump = Task { await o.model.go(to: try o.place(10, 0.8), rememberBack: true) }
        try await o.untilHeld()
        if rotated {
            beginReflow(o)
            await endReflow(o)
        }
        o.page.release()
        try await jump.value
        try await o.expectSaved(first, "the page the link opened wasn't kept")
    }

    /// The same with Back as the second move (#1561): one to a chapter's start is refused, and one to partway into a chapter
    /// gives up after a touch, which leaves the page to be kept only once Back is over.
    @Test(.timeLimit(.minutes(1)), arguments: [0.42, 0]) func aBackThatNeverGoesLeavesTheLinksFirstPage(from progression: Double) async throws {
        let o = try await open()
        defer { o.model.close() }
        let left = try o.place(5, progression)
        o.model.noteInteraction()
        await o.reports(left)
        try await o.expectSaved(left, "setup: the page he follows the link from is kept")
        let first = try o.place(14, 0)
        await o.model.follow(ReadiumShared.Link(href: first.href.string + "#spot", mediaType: .xhtml))
        await o.reports(first)
        o.page.holds = true
        o.page.takes = false
        let back = Task { await o.model.goBack() }
        try await o.untilHeld()
        if progression > 0 {
            o.model.noteInteraction()
            o.model.backBeat = { await Task.yield() }
            while !o.model.backGaveUp { await Task.yield() }
        }
        try #require(!o.isSaved(first), "the file's start was kept before Back was over, so nothing is tested")
        o.page.release()
        await back.value
        try await o.expectSaved(first, "the page the link opened wasn't kept")
    }

    /// A turn, then a jump at once: Readium's report of the turned page comes with the jump on its way.
    @Test(arguments: [true, false]) func aJumpJustAfterATurnIsSaved(scrubbed: Bool) async throws {
        let o = try await open()
        defer { o.model.close() }
        let turned = try o.place(5, 0.43)
        o.page.currentLocation = turned
        o.model.userTurnedPage()
        o.page.holds = true
        let jump = Task { @MainActor in
            if scrubbed { _ = await o.model.go(toProgression: 0.8, rememberBack: true) } else { await o.model.go(to: try o.place(14, 0.5), rememberBack: true) }
        }
        try await o.untilHeld()
        await o.model.locationDidChange(turned)
        let file = try #require(o.page.sent.last.flatMap { AnyURL(string: $0) })
        let place = Locator(href: file, mediaType: .xhtml, locations: .init(progression: 0.49, totalProgression: 0.79))
        await o.reports(place)
        o.page.release()
        try await jump.value
        try await o.expectSaved(place, "the turned page was kept over the jump's")
    }

    /// The turn's second look, 0.7 s on, finds the jump's file at its start, a step on the jump's way: it isn't the turn's
    /// page, and it isn't kept as his place.
    @Test func aTurnsSecondLookNeverKeepsAJumpsFileStart() async throws {
        let o = try await open()
        defer { o.model.close() }
        o.page.currentLocation = try o.place(5, 0.43)
        o.model.userTurnedPage()
        let look = try #require(o.model.turnLook)
        o.page.holds = true
        let jump = Task { await o.model.go(to: try o.place(14, 0.5), rememberBack: true) }
        try await o.untilHeld()
        o.page.currentLocation = try o.place(14, 0)
        await look.value
        let place = try o.place(14, 0.49)
        await o.reports(place)
        o.page.release()
        try await jump.value
        try await o.expectSaved(place, "the jump's file start was kept as his place")
    }

    // MARK: Facing pages of a fixed layout

    /// Readium names two facing pages by the first one's file, and his jump goes to the second: that spread is its page,
    /// whether or not the page already says which files it shows as the report comes.
    @Test(arguments: [true, false]) func aJumpToTheSecondOfTwoFacingPagesIsSaved(filesKnownAtOnce: Bool) async throws {
        let o = try await open()
        defer { o.model.close() }
        let first = try o.place(10, 0), second = try o.place(11, 0)
        o.page.holds = true
        let jump = Task { await o.model.go(to: second, rememberBack: true) }
        try await o.untilHeld()
        let files = [first.href.string, second.href.string]
        o.page.spread = filesKnownAtOnce ? files : []
        await o.reports(first)
        o.page.spread = files
        o.page.release()
        try await jump.value
        try await o.expectSaved(first, "the facing pages he jumped to weren't kept")
        #expect(o.model.location?.href == first.href, "the running head and the scrubber stay on \(o.model.location?.href.string ?? "nothing")")
    }

    /// A jump lands on two facing pages, and he asks for the second of them before Readium has named them: they are his place.
    @Test func aJumpWithinTwoFacingPagesNotNamedYetKeepsThem() async throws {
        let o = try await open()
        defer { o.model.close() }
        let first = try o.place(10, 0), second = try o.place(11, 0)
        o.page.answersPageRange = false
        o.page.landsWhereSent = true
        await o.model.go(to: first, rememberBack: true)
        o.page.landsWhereSent = false
        o.page.spread = [first.href.string, second.href.string]
        o.page.holds = true
        o.page.refusesWhileHeld = true
        let jump = Task { await o.model.go(to: second, rememberBack: true) }
        try await o.untilHeld()
        await o.reports(first)
        o.page.release()
        await jump.value
        try await o.expectSaved(first, "the facing pages he is on weren't kept")
    }

    /// A jump to a page, then at once a Contents entry inside that page. A fixed-layout page is one place, so its report is his
    /// place though nothing says where in it the entry is, and leaving at once keeps it.
    @Test func aContentsEntryInsideAFixedPageHeJustWentToIsSaved() async throws {
        let o = try await open(fixed: true)
        defer { o.model.close() }
        try #require(!o.model.isReflowable, "setup: the book isn't a fixed layout")
        let shown = try o.place(7, 0)
        o.page.answersPageRange = false
        o.page.spread = [shown.href.string, try o.place(8, 0).href.string]
        await o.model.go(to: shown, rememberBack: true)
        let file = o.publication.readingOrder[7]
        await o.model.go(to: TOCEntry(id: 904, title: "Inside", level: 0,
                                      link: ReadiumShared.Link(href: "\(file.href)#inside", mediaType: file.mediaType), progression: 0.7))
        await o.reports(shown)
        o.model.close()
        try await o.expectSaved(shown, "the page he went to wasn't kept")
    }

    enum InsideAPage: String, CaseIterable, CustomTestStringConvertible {
        case entry, entryPlaced, link
        var testDescription: String { rawValue }
    }
    /// A slow jump, then a Contents entry or a link to a place inside another page, both past their veils. The slow one's page
    /// comes up last, and Readium still names it as the second is back: the second is sent again, and its page is saved
    /// (anyhoo#1659).
    @Test(arguments: InsideAPage.allCases) func aSlowJumpLandingLateNeverTakesThePlaceInsideAFixedPage(_ second: InsideAPage) async throws {
        let o = try await open(fixed: true)
        defer { o.model.close() }
        try #require(!o.model.isReflowable, "setup: the book isn't a fixed layout")
        let slow = try o.place(2, 0), page = try o.place(7, 0)
        let file = o.publication.readingOrder[7]
        let link = ReadiumShared.Link(href: "\(file.href)#inside", mediaType: file.mediaType)
        func untilPastItsVeil(_ n: Int) async throws {
            for _ in 0..<1000 where o.page.heldNow < n || o.model.jumpsPastTheVeil < n { try await Task.sleep(for: .milliseconds(10)) }
            try #require(o.page.heldNow == n && o.model.jumpsPastTheVeil == n, "setup: jump \(n) is out, past its veil")
        }
        o.page.holds = true
        o.page.landsWhereSent = true
        let first = Task { await o.model.go(to: slow, rememberBack: true) }
        try await untilPastItsVeil(1)
        let jump = Task {
            switch second {
            case .link: await o.model.follow(link)
            case .entry, .entryPlaced:
                await o.model.go(to: TOCEntry(id: 908, title: "Inside", level: 0, link: link, progression: 0.75, placedInFile: second == .entryPlaced))
            }
        }
        try await untilPastItsVeil(2)
        o.page.releaseFirst()
        for _ in 0..<400 where o.page.currentLocation?.href != slow.href { try await Task.sleep(for: .milliseconds(10)) }
        try #require(o.page.currentLocation?.href == slow.href, "setup: the slow jump never landed")
        o.page.release()
        await jump.value
        await first.value
        #expect(o.page.sent.count == 3, "the second jump was not sent again: \(o.page.sent)")
        try await o.expectSaved(page, "the slow jump's page was kept over the one he picked")
    }

    /// He leaves with a jump inside a page still on its way: that page is kept, as for a jump to a whole page.
    @Test(arguments: InsideAPage.allCases) func leavingAJumpInsideAFixedPageKeepsThatPage(_ how: InsideAPage) async throws {
        let o = try await open(fixed: true)
        defer { o.model.close() }
        let file = o.publication.readingOrder[7]
        let link = ReadiumShared.Link(href: "\(file.href)#inside", mediaType: file.mediaType)
        o.page.holds = true
        let jump = Task {
            switch how {
            case .link: await o.model.follow(link)
            case .entry, .entryPlaced:
                await o.model.go(to: TOCEntry(id: 909, title: "Inside", level: 0, link: link, progression: 0.75, placedInFile: how == .entryPlaced))
            }
        }
        try await o.untilHeld()
        o.model.close()
        o.page.release()
        await jump.value
        try await o.expectSaved(try o.place(7, 0), "the page he picked wasn't kept")
    }

    /// He asks for the first of two facing pages, then the second, and the first is reported late, once the page already names
    /// the second: the second is his place.
    @Test func theSecondOfTwoFacingPagesIsSavedOverALateReportOfTheFirst() async throws {
        let o = try await open(fixed: true)
        defer { o.model.close() }
        let first = try o.place(7, 0), second = try o.place(8, 0)
        o.page.answersPageRange = false
        await o.model.go(to: first, rememberBack: true)
        o.page.holds = true
        let jump = Task { await o.model.go(to: second, rememberBack: true) }
        try await o.untilHeld()
        o.page.spread = [first.href.string, second.href.string]
        o.page.currentLocation = second
        await o.model.locationDidChange(first)
        o.page.release()
        await jump.value
        try await o.expectSaved(second, "the page he asked for second wasn't kept")
    }

    // MARK: A layout change while the jumps are out

    private func beginReflow(_ o: Opened) {
        o.model.keeper.reflowWillBegin(.rotation, move: o.model.reflowMove())
        o.model.reflowDidBegin()
    }
    /// As the host's restore starts and ends: it gives way to a jump still out, or puts his page back.
    private func endReflow(_ o: Opened) async {
        o.model.takeTurnUnderReflow()
        if o.model.keeper.restoreMayMove(move: o.model.hisMoves) {
            o.model.keeper.restoreDidComplete()
            o.model.reflowDidFinish(visible: await o.page.visibleRange())
        } else {
            o.model.keeper.restoreGaveWay()
            o.model.reflowDidFinish(visible: nil)
        }
    }

    /// A Contents entry picked in Scroll, placed by the open already or not, is back, and he turns the iPad before its page's words
    /// are read: the page stays where the jump put it. The file's text puts the heading a little off (anyhoo#1604, #1653).
    @Test(arguments: [false, true]) func aRotationAsAContentsEntryLandsNeverMovesItToWhereTheTextPutsIt(placed: Bool) async throws {
        let o = try await open()
        defer { o.model.close() }
        o.model.setPreferences { $0.pageTurn = .scroll }
        let (link, file, _) = try await link(to: .found, in: o)
        nonisolated(unsafe) let publication = o.publication
        let positions = try await publication.positionsByReadingOrder().get()
        let at = try #require(positions[file].first?.locations.totalProgression) + 0.002
        o.page.holds = true
        let jump = Task { await o.model.go(to: TOCEntry(id: 905, title: "Partway", level: 0, link: link, progression: placed ? at : 0.4, placedInFile: placed)) }
        try await o.untilHeld()
        await o.model.chosenEntryRead?.value
        o.page.holdsWords = true
        o.page.release()
        for _ in 0..<400 where !o.page.isReading { try await Task.sleep(for: .milliseconds(10)) }
        try #require(o.page.isReading, "setup: the jump never came back")
        beginReflow(o)
        o.model.takeTurnUnderReflow()
        #expect(!o.model.keeper.restoreMayMove(move: o.model.hisMoves), "the restore moves the page off the heading")
        o.page.releaseWords()
        await jump.value
    }

    enum ToASpot: String, CaseIterable, CustomTestStringConvertible {
        case link, entry, entryPlaced
        var testDescription: String { rawValue }
    }
    /// A slow jump, then in Scroll a link or a Contents entry to another chapter, both past their veils. The slow one's page
    /// comes up last, and Readium still names it as the second is back: the second is sent again, and its page is saved,
    /// never its file's start named on the way (anyhoo#1653).
    @Test(arguments: ToASpot.allCases, [false, true]) func aSlowJumpLandingLateNeverTakesTheSpotsPlace(_ second: ToASpot, startFirst: Bool) async throws {
        let o = try await open(jumpBeat: { await Task.yield() })
        defer { o.model.close() }
        o.model.setPreferences { $0.pageTurn = .scroll }
        let (link, file, inFile) = try await link(to: .found, in: o)
        nonisolated(unsafe) let publication = o.publication
        let positions = try await publication.positionsByReadingOrder().get()
        let at = try #require(positions[file].first?.locations.totalProgression) + 0.002
        func untilPastItsVeil(_ n: Int) async throws {
            for _ in 0..<1000 where o.page.heldNow < n || o.model.jumpsPastTheVeil < n { try await Task.sleep(for: .milliseconds(10)) }
            try #require(o.page.heldNow == n && o.model.jumpsPastTheVeil == n, "setup: jump \(n) is out, past its veil")
        }
        o.page.holds = true
        o.page.landsWhereSent = true
        let slow = try o.place(2, 0.5)
        let first = Task { await o.model.go(to: slow, rememberBack: true) }
        try await untilPastItsVeil(1)
        let jump = Task {
            switch second {
            case .link: await o.model.follow(link)
            case .entry, .entryPlaced:
                await o.model.go(to: TOCEntry(id: 906, title: "Partway", level: 0, link: link, progression: second == .entryPlaced ? at : 0.4,
                                              placedInFile: second == .entryPlaced))
            }
        }
        try await untilPastItsVeil(2)
        await o.model.chosenEntryRead?.value
        o.page.releaseFirst()
        for _ in 0..<400 where o.page.currentLocation?.href != slow.href { try await Task.sleep(for: .milliseconds(10)) }
        try #require(o.page.currentLocation?.href == slow.href, "setup: the slow jump never landed")
        o.page.namesTheStartFirst = startFirst
        o.page.release()
        await jump.value
        await first.value
        #expect(o.page.sent.count == 3, "the second jump was not sent again: \(o.page.sent)")
        let spot = try o.place(file, inFile)
        if startFirst { await o.reports(spot) }
        for _ in 0..<80 where o.saved()?.href != spot.href || (o.saved()?.locations.progression ?? 0) == 0 { try await Task.sleep(for: .milliseconds(25)) }
        #expect(o.saved()?.href == spot.href, "the slow jump's chapter was saved")
        #expect(abs((o.saved()?.locations.progression ?? 0) - inFile) < 0.01, "saved at \(o.saved()?.locations.progression ?? -1) in its chapter, not the spot at \(inFile)")
    }

    /// The same in one chapter, to a Contents entry the open placed by its file's text alone (an old-style `name`): sent
    /// again over a page far from it. Within a screen of it the page can be the entry's own, and stays (anyhoo#1653).
    @Test(arguments: [false, true]) func aSlowJumpInItsChapterNeverTakesAPlacedEntrysPlace(near: Bool) async throws {
        let o = try await open(jumpBeat: { await Task.yield() })
        defer { o.model.close() }
        o.model.setPreferences { $0.pageTurn = .scroll }
        let (link, file, inFile) = try await link(to: .neverFound, in: o)
        nonisolated(unsafe) let publication = o.publication
        let starts = try await publication.positionsByReadingOrder().get().map { $0.first?.locations.totalProgression }
        let start = try #require(starts[file]), end = try #require(starts[file + 1])
        func untilPastItsVeil(_ n: Int) async throws {
            for _ in 0..<1000 where o.page.heldNow < n || o.model.jumpsPastTheVeil < n { try await Task.sleep(for: .milliseconds(10)) }
            try #require(o.page.heldNow == n && o.model.jumpsPastTheVeil == n, "setup: jump \(n) is out, past its veil")
        }
        o.page.holds = true
        o.page.landsWhereSent = true
        let away = inFile + (inFile > 0.5 ? -1 : 1) * (near ? 0.05 : 0.35)
        let slow = try o.place(file, away)
        let first = Task { await o.model.go(to: slow, rememberBack: true) }
        try await untilPastItsVeil(1)
        let jump = Task {
            await o.model.go(to: TOCEntry(id: 907, title: "Partway", level: 0, link: link, progression: start + inFile * (end - start), placedInFile: true))
        }
        try await untilPastItsVeil(2)
        await o.model.chosenEntryRead?.value
        o.page.releaseFirst()
        for _ in 0..<400 where o.page.currentLocation?.locations.progression != away { try await Task.sleep(for: .milliseconds(10)) }
        try #require(o.page.currentLocation?.locations.progression == away, "setup: the slow jump never landed")
        o.page.screen = ScreenNow(path: "/\(slow.href.string)", scrollLeft: away * 10_000, scrollWidth: 10_000, viewportWidth: 1000)
        o.page.release()
        await jump.value
        await first.value
        #expect(o.page.sent.count == (near ? 2 : 3), "sent: \(o.page.sent)")
        guard !near else { return }
        for _ in 0..<80 where abs((o.saved()?.locations.progression ?? 0) - inFile) >= 0.01 { try await Task.sleep(for: .milliseconds(25)) }
        let saved = o.saved()?.locations.progression ?? -1
        #expect(abs(saved - inFile) < 0.01, "saved at \(saved) in its chapter, not the entry at \(inFile)")
    }

    /// He turns the iPad with both jumps out, and the second never goes: he is on the first one's page, and it is saved.
    @Test func aRotationUnderASecondJumpThatNeverGoesLeavesTheFirstsPlace() async throws {
        let o = try await open()
        defer { o.model.close() }
        await o.model.go(to: try o.place(14, 0.2), rememberBack: true)
        o.page.holds = true
        let jump = Task { await o.model.go(to: try o.place(10, 0.8), rememberBack: true) }
        try await o.untilHeld()
        beginReflow(o)
        let first = try o.place(14, 0.17)
        await o.reports(first)
        await endReflow(o)
        o.page.takes = false
        o.page.release()
        try await jump.value
        try await o.expectSaved(first, "the page he is on wasn't kept")
        // From here on a report with no move of his is the layout's again.
        o.model.reflowReportWindow = 0
        await o.reports(try o.place(14, 0.1))
        try await Task.sleep(for: .milliseconds(300))
        #expect(o.isSaved(first), "a later page of the layout's was kept as his")
    }

    /// The same with one jump, or with a first that never moved the page: the page Readium names is the one he never left,
    /// laid out anew, and it is never saved as a move of his. The layout change ends before the jump does, or after.
    @Test(arguments: [true, false], [true, false]) func aRotationUnderAJumpThatNeverGoesSavesNothingOfTheLayouts(endsFirst: Bool, two: Bool) async throws {
        let o = try await open()
        defer { o.model.close() }
        // His page kept, as reading leaves it.
        o.page.currentLocation = try o.place(5, 0.42)
        o.model.userTurnedPage()
        let his = try o.place(5, 0.42)
        try await o.expectSaved(his, "setup: his page wasn't kept")
        if two { await o.model.go(to: try o.place(14, 0.2), rememberBack: true) }
        o.page.holds = true
        let jump = Task { await o.model.go(to: try o.place(10, 0.8), rememberBack: true) }
        try await o.untilHeld()
        beginReflow(o)
        await o.reports(try o.place(5, 0.38))
        if endsFirst { await endReflow(o) }
        o.page.takes = false
        o.page.release()
        try await jump.value
        if !endsFirst { await endReflow(o) }
        try await Task.sleep(for: .milliseconds(700))
        let saved = o.saved()
        #expect(saved?.href == his.href && saved?.locations.progression == 0.42,
                "the layout's page was kept as his: \(saved?.href.string ?? "nothing") @\(saved?.locations.progression ?? -1)")
    }

    /// A layout change held the first jump's place, and he jumps again as its end reads that page's words: the page isn't
    /// the second jump's, and the second's own report, which comes next, is his and not the layout's.
    @Test func aJumpAsALayoutChangesEndKeepsTheFirstsPlaceIsSaved() async throws {
        let o = try await open()
        defer { o.model.close() }
        beginReflow(o)
        await o.model.go(to: try o.place(14, 0.2), rememberBack: true)
        await o.reports(try o.place(14, 0.19))
        try #require(o.model.placeOwed, "setup: the layout change held no place")
        o.page.holdsWords = true
        await endReflow(o)
        for _ in 0..<400 where !o.page.isReading { try await Task.sleep(for: .milliseconds(10)) }
        try #require(o.page.isReading, "setup: the held place's words were never read")
        o.page.holds = true
        let jump = Task { await o.model.go(to: try o.place(10, 0.8), rememberBack: true) }
        try await o.untilHeld()
        o.page.releaseWords()
        try await Task.sleep(for: .milliseconds(300))
        let second = try o.place(10, 0.79)
        await o.reports(second)
        o.page.release()
        try await jump.value
        try await o.expectSaved(second, "the second jump's page was taken for the layout's")
    }

    /// A layout change holds the first jump's place, he jumps again as it settles, and that jump is refused with its veil still
    /// up as the held place comes due. He is on the first one's page, and it is saved. `namedLate`: Readium names the page
    /// before it a moment longer, and the screen can be read to tell or not (`readable`).
    @Test(arguments: [(false, true), (true, true), (true, false)])
    func aRefusedJumpStillVeiledAsTheHeldPlaceComesDueLeavesTheFirstsPlace(namedLate: Bool, readable: Bool) async throws {
        let o = try await open()
        defer { o.model.close() }
        beginReflow(o)
        await o.model.go(to: try o.place(14, 0.2), rememberBack: true)
        let first = try o.place(14, 0.19)
        await o.reports(first)
        try #require(o.model.placeOwed, "setup: the layout change held no place")
        o.page.holds = true
        let jump = Task { await o.model.go(to: try o.place(10, 0.8), rememberBack: true) }
        try await o.untilHeld()
        await endReflow(o)
        // The screen stands off the place named, so the veil waits to read the page.
        o.page.screen = ScreenNow(path: "/\(first.href.string)", scrollLeft: 0.5 * 40_000, scrollWidth: 40_000, viewportWidth: 400)
        o.page.holdsRange = true
        o.page.takes = false
        o.page.release()
        for _ in 0..<400 where !o.page.isReadingRange { try await Task.sleep(for: .milliseconds(10)) }
        try #require(o.page.isReadingRange, "setup: the refused jump's veil never waited")
        o.page.screen = nil
        try await Task.sleep(for: .milliseconds(500))
        try #require(!o.isSaved(first), "the held place was kept under the veil, so nothing is tested")
        if namedLate {
            o.page.onScreen = first
            o.page.currentLocation = try o.place(14, 0.16)
            o.page.answersPageRange = readable
        }
        o.page.releaseRange()
        if namedLate {
            try await Task.sleep(for: .milliseconds(300))
            o.page.currentLocation = first
        }
        try await jump.value
        if !readable { await o.reports(first) }
        try await o.expectSaved(first, "the page he is on wasn't kept")
    }

    /// The first jump's page is being saved, its words still being read or its write under way, as he jumps again. He leaves the
    /// app for a moment or not, and the second jump is refused: he is on the first one's page, and it is saved.
    @Test(arguments: [true, false], [true, false]) func aSecondJumpThatNeverGoesAsTheFirstIsSavedLeavesIt(writing: Bool, leaves: Bool) async throws {
        let o = try await open()
        defer { o.model.close() }
        let first = try o.place(14, 0.19), gate = LeaveGate()
        await o.model.go(to: try o.place(14, 0.2), rememberBack: true)
        if writing { o.model.placeWriteWait = { await gate.wait() } } else { o.page.holdsWords = true }
        let saving = Task { await o.reports(first) }
        if writing {
            for _ in 0..<400 where await gate.waiters < 1 { try await Task.sleep(for: .milliseconds(10)) }
        } else {
            for _ in 0..<400 where !o.page.isReading { try await Task.sleep(for: .milliseconds(10)) }
        }
        let underWay = writing ? await gate.waiters > 0 : o.page.isReading
        try #require(underWay, "setup: the first page's save never began")
        o.page.holds = true
        o.page.takes = false
        let jump = Task { await o.model.go(to: try o.place(10, 0.8), rememberBack: true) }
        try await o.untilHeld()
        var leave: Task<Void, Never>?
        if leaves {
            let owed = try #require(o.model.owedPlaceOnLeaving(), "setup: leaving owed no place")
            leave = Task { await o.model.keepOwedPlace(owed) }
            try await Task.sleep(for: .milliseconds(200))
        }
        let reads = o.page.readsHeld
        o.page.release()
        // The page looked at again waits for its words too, and the jump for it.
        if !writing { for _ in 0..<200 where o.page.readsHeld <= reads { try await Task.sleep(for: .milliseconds(10)) } }
        await gate.open()
        o.page.releaseWords()
        try await jump.value
        await saving.value
        await leave?.value
        try await Task.sleep(for: .milliseconds(300))
        try await o.expectSaved(first, "the page he is on wasn't kept")
    }

    /// The same, and he swipes on while the page he is on is read again: the page he swiped to is saved. `afterATap`: he
    /// touched the page before that read, and a tap for the controls came before the swipe.
    @Test(arguments: [false, true]) func aSwipeAsTheFirstPageIsReadAgainIsSaved(afterATap: Bool) async throws {
        let o = try await open()
        defer { o.model.close() }
        let first = try o.place(14, 0.19), next = try o.place(14, 0.22)
        await o.model.go(to: try o.place(14, 0.2), rememberBack: true)
        o.page.holdsWords = true
        let saving = Task { await o.reports(first) }
        for _ in 0..<400 where !o.page.isReading { try await Task.sleep(for: .milliseconds(10)) }
        o.page.holds = true
        o.page.takes = false
        let jump = Task { await o.model.go(to: try o.place(10, 0.8), rememberBack: true) }
        try await o.untilHeld()
        if afterATap { o.model.noteInteraction() }
        let reads = o.page.readsHeld
        o.page.release()
        for _ in 0..<400 where o.page.readsHeld <= reads { try await Task.sleep(for: .milliseconds(10)) }
        try #require(o.page.readsHeld > reads, "setup: the page he is on was never read again")
        if afterATap { o.model.controlsTapped(visible: true) }
        o.model.noteInteraction()
        o.model.noteDrag()
        o.page.releaseWords()
        try await jump.value
        await saving.value
        await o.reports(next)
        try await o.expectSaved(next, "his swipe's page wasn't kept")
    }

    /// The second jump goes, in the same chapter, and Readium names the first one's page a moment longer, with no range to
    /// tell them apart: the first page isn't taken for the second's.
    @Test func aSecondJumpThatGoesAsTheFirstIsReadIsSaved() async throws {
        let o = try await open()
        defer { o.model.close() }
        let first = try o.place(14, 0.19), second = try o.place(14, 0.8)
        await o.model.go(to: try o.place(14, 0.2), rememberBack: true)
        o.page.holdsWords = true
        let saving = Task { await o.reports(first) }
        for _ in 0..<400 where !o.page.isReading { try await Task.sleep(for: .milliseconds(10)) }
        try #require(o.page.isReading, "setup: the first page's save never began")
        o.page.holds = true
        o.page.answersPageRange = false
        let jump = Task { await o.model.go(to: second, rememberBack: true) }
        try await o.untilHeld()
        o.page.releaseWords()
        await saving.value
        o.page.release()
        try await jump.value
        await o.reports(second)
        try await o.expectSaved(second, "the second jump's page wasn't kept")
    }

    // MARK: Three moves

    /// Two jumps after a jump or a turn, and neither goes: he is still on that first move's page, reported while the second
    /// was out, and it is saved. After a turn the iPad is turned too, when only a page he went to is his.
    /// `wordsLate`: the page he turned to is still being read as he asks for both, so the turn isn't kept.
    @Test(arguments: [(true, false), (true, true), (false, false)]) func twoJumpsThatNeverGoLeaveTheFirstMovesPlace(afterATurn: Bool, wordsLate: Bool) async throws {
        let o = try await open()
        defer { o.model.close() }
        o.page.holdsWords = wordsLate
        let first = try o.place(afterATurn ? 5 : 14, afterATurn ? 0.43 : 0.19)
        if afterATurn {
            o.page.currentLocation = first
            o.model.userTurnedPage()
        } else {
            await o.model.go(to: try o.place(14, 0.2), rememberBack: true)
        }
        o.page.holds = true
        let second = Task { await o.model.go(to: try o.place(10, 0.8), rememberBack: true) }
        try await o.untilHeld()
        await o.reports(first)
        let sent = o.page.sent.count
        let third = Task { await o.model.go(to: try o.place(12, 0.5), rememberBack: true) }
        for _ in 0..<400 where o.page.sent.count == sent { try await Task.sleep(for: .milliseconds(10)) }
        try #require(o.page.sent.count > sent, "setup: his third move was never sent")
        if wordsLate {
            try #require(!o.isSaved(first), "setup: the turn was kept at once")
            o.page.releaseWords()
        }
        if afterATurn {
            beginReflow(o)
            await endReflow(o)
        }
        o.page.takes = false
        o.page.release()
        try await second.value
        try await third.value
        try await o.expectSaved(first, "the page he is on wasn't kept")
    }

    // MARK: The app goes inactive with the second jump on its way

    enum LeaveCase: String, CaseIterable, CustomTestStringConvertible {
        case otherFile, sameFile, ownReportMeanwhile
        var testDescription: String { rawValue }
    }
    /// The first jump's page is reported while the leave still writes the second's target: it isn't the second's page, whose
    /// own report, then or after, is saved.
    @Test(arguments: LeaveCase.allCases) func theFirstsReportDuringALeavesWriteIsNotTheSeconds(which: LeaveCase) async throws {
        let o = try await open()
        defer { o.model.close() }
        let file = which == .sameFile ? 10 : 14
        await o.model.go(to: try o.place(file, 0.2), rememberBack: true)
        o.page.holds = true
        let jump = Task { await o.model.go(to: try o.place(10, 0.8), rememberBack: true) }
        try await o.untilHeld()
        let gate = LeaveGate()
        o.model.placeWriteWait = { await gate.wait() }
        let owed = try #require(o.model.owedPlaceOnLeaving(), "setup: leaving owed no place")
        let leave = Task { await o.model.keepOwedPlace(owed) }
        for _ in 0..<200 where await gate.waiters < 1 { try await Task.sleep(for: .milliseconds(10)) }
        let writing = await gate.waiters
        try #require(writing == 1, "setup: the leave's write isn't waiting")
        let first = try o.place(file, 0.19), second = try o.place(10, 0.79)
        // Never awaited here: taken for the second's page, it waits at the gate too.
        let late = Task { await o.reports(first) }
        try await Task.sleep(for: .milliseconds(300))
        let after = await gate.waiters
        #expect(after == 1, "the first jump's late page started a write as the second's")
        var own: Task<Void, Never>?
        if which == .ownReportMeanwhile {
            own = Task { await o.reports(second) }
            try await Task.sleep(for: .milliseconds(300))
        }
        await gate.open()
        await leave.value
        await late.value
        await own?.value
        if own == nil { await o.reports(second) }
        o.page.release()
        try await jump.value
        try await o.expectSaved(second, "the first jump's place was kept over the second's")
    }

    // MARK: A search result in the file he is reading

    /// The jump lands where the result was looked for, and that page's report is still reading its words when the result is
    /// found nearer the page he left: the page it is on is saved, not the one passed through.
    @Test func aSearchResultFoundNearerThePageHeLeftIsSaved() async throws {
        let o = try await open()
        defer { o.model.close() }
        o.page.holds = true
        o.page.landsWhereSent = true
        o.page.found = 0.45
        let result = try o.place(5, 0.6).copy(text: { $0 = Locator.Text(highlight: "the words of the result he picked") })
        let jump = Task { await o.model.go(to: result, rememberBack: true, markingTheMatch: true) }
        try await o.untilHeld()
        o.page.holdsWords = true
        let passed = try o.place(5, 0.59)
        let report = Task { await o.reports(passed) }
        for _ in 0..<200 where !o.page.isReading { try await Task.sleep(for: .milliseconds(10)) }
        try #require(o.page.isReading, "setup: the first report never read its words")
        o.page.release()
        for _ in 0..<400 where o.page.currentLocation?.locations.progression != 0.45 { try await Task.sleep(for: .milliseconds(10)) }
        try #require(o.page.currentLocation?.locations.progression == 0.45, "setup: the page never went to the result")
        let place = try o.place(5, 0.45)
        // Its own words may be read too, and they are held as the first's are.
        let second = Task { await o.model.locationDidChange(place) }
        for _ in 0..<50 where o.page.readsHeld < 2 { try await Task.sleep(for: .milliseconds(10)) }
        o.page.releaseWords()
        await report.value
        await second.value
        await jump.value
        try await Task.sleep(for: .milliseconds(300))
        let saved = o.saved()
        #expect(saved?.href == place.href && saved?.locations.progression == 0.45,
                "the page passed through was kept: \(saved?.href.string ?? "nothing") @\(saved?.locations.progression ?? -1)")
    }
}

/// The same fault in a real fixed-layout book, whose pages Readium shows two at a time on an iPad on its side.
@MainActor @Suite(.serialized, .oneHostAtATime) struct FacingPagesJumpHostTests {
    @Test(.timeLimit(.minutes(5)), .noPageCount) func aJumpToTheRightHandPageIsSaved() async throws {
        let publication = try await BookOpener.shared.open(try FacingPagesBook.write())
        try #require(publication.metadata.layout == .fixed, "setup: the book isn't a fixed layout")
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        let app = AppModel(sync: FakeSyncService(), libraryRoot: URL.temporaryDirectory.appending(path: "facing-\(UUID().uuidString)"))
        await app.library.merge([CloudBook(fastHash: "facing", name: "facing.epub", title: "Facing pages")])
        let model = ReaderModel(book: try #require(app.library.book("facing")), publication: publication, app: app)
        let host = try #require(model.hostController)
        root.addChild(host)
        host.view.frame = root.view.bounds
        root.view.addSubview(host.view)
        host.didMove(toParent: root)
        defer {
            model.close()
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
            window.isHidden = true
        }
        Task { await model.load() }
        // A hang guard, not a bar.
        func until(_ seconds: Int = 60, _ done: () -> Bool) async throws {
            let ends = ContinuousClock.now + .seconds(seconds)
            while !done(), ContinuousClock.now < ends { try await Task.sleep(for: .milliseconds(50)) }
        }
        try await until { model.pageReady }
        try #require(model.pageReady, "setup: the book never opened")
        func file(_ i: Int) -> String { publication.readingOrder[i].url().string }
        func saved() -> String? { app.library.book("facing")?.locatorJSON.flatMap { try? Locator(jsonString: $0) }?.href.string }
        // The cover stands alone, so 3 and 4 face each other, and 7 and 8.
        for (left, right) in [(3, 4), (7, 8)] {
            let target = Locator(href: try #require(AnyURL(string: file(right))), mediaType: .xhtml,
                                 locations: .init(progression: 0, totalProgression: Double(right) / Double(publication.readingOrder.count)))
            await model.go(to: target, rememberBack: true)
            try await until(20) { saved() == file(left) || saved() == file(right) }
            print("FACING jumped to \(file(right)): Readium names \(host.currentLocation?.href.string ?? "nothing"), in view \(host.filesInView), saved \(saved() ?? "nothing"), head \(model.location?.href.string ?? "nothing")")
            #expect(host.navigator.currentLocation?.href.string == file(left), "Readium doesn't name facing pages by the first")
            #expect(host.filesInView == [file(left), file(right)], "the files in view are \(host.filesInView)")
            #expect(saved() == file(right), "his place is \(saved() ?? "nothing"), not the facing pages he jumped to")
            #expect(model.location?.href.string == file(right), "the head stays on \(model.location?.href.string ?? "nothing")")
        }
    }
}

/// A synthetic picture book of ten fixed pages.
enum FacingPagesBook {
    static func write(language: String = "en", rightToLeft: Bool = false) throws -> URL {
        let pages = 0..<10
        func page(_ body: String, viewport: Bool = true) -> String {
            """
            <?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">\
            <head><title>Page</title>\(viewport ? "<meta name=\"viewport\" content=\"width=600, height=800\"/>" : "")</head><body>\(body)</body></html>
            """
        }
        var files: [(name: String, data: Data)] = []
        func add(_ name: String, _ text: String) { files.append((name, Data(text.utf8))) }
        add("mimetype", "application/epub+zip")
        add("META-INF/container.xml", """
        <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles>\
        <rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
        """)
        add("book.opf", """
        <?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">\
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">anyhoo-facing</dc:identifier>\
        <dc:title>Facing pages</dc:title><dc:language>\(language)</dc:language><meta property="dcterms:modified">2026-01-01T00:00:00Z</meta>\
        <meta property="rendition:layout">pre-paginated</meta></metadata>\
        <manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>\
        \(pages.map { "<item id=\"p\($0)\" href=\"p\($0).xhtml\" media-type=\"application/xhtml+xml\"/>" }.joined())</manifest>\
        <spine\(rightToLeft ? " page-progression-direction=\"rtl\"" : "")>\(pages.map { "<itemref idref=\"p\($0)\"/>" }.joined())</spine></package>
        """)
        add("nav.xhtml", page("<nav epub:type=\"toc\"><ol><li><a href=\"p0.xhtml\">Start</a></li></ol></nav>", viewport: false))
        for i in pages { add("p\(i).xhtml", page("<p>The picture on page \(i), and a line of words under it.</p>")) }
        let url = URL.temporaryDirectory.appending(path: "facing-\(UUID().uuidString).epub")
        try RightToLeftBook.stored(files).write(to: url)
        return url
    }
}
