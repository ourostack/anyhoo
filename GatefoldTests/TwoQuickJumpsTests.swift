import Foundation
import GatefoldCore
import ReadiumShared
import Testing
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
    func release() { let all = held; held = []; holds = false; all.forEach { $0.resume() } }

    init(at location: Locator) { currentLocation = location }

    @discardableResult func go(to locator: Locator) async -> Bool {
        sent.append(locator.href.string)
        if holds { await withCheckedContinuation { held.append($0) } }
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
    func pageRange() async -> VisibleRange? { await visibleRange() }
    func progression(of quote: String) async -> Double? { currentLocation?.locations.progression }
    func progression(ofFragment id: String) async -> Double? { 0.5 }
    func currentAnchor() async -> (ReadingAnchor, Locator)? {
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
            saved().map { $0.href == place.href && $0.locations.progression == place.locations.progression } ?? false
        }
        func expectSaved(_ place: Locator, _ why: Comment) async throws {
            for _ in 0..<80 where !isSaved(place) { try await Task.sleep(for: .milliseconds(25)) }
            let tag = saved().map { "\($0.href.string) @\($0.locations.progression ?? -1)" } ?? "nothing"
            #expect(isSaved(place), "\(why): saved \(tag), not \(place.href.string) @\(place.locations.progression ?? -1)")
        }
    }

    /// The book open partway into its sixth file, that place kept.
    private func open() async throws -> Opened {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "two-quick-jumps-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let start = Locator(href: try #require(AnyURL(string: publication.readingOrder[5].url().string)), mediaType: .xhtml,
                            locations: .init(progression: 0.4, totalProgression: 0.2))
        let page = LateReportPage(at: start)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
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

    /// Both places on one page: Readium names that page once, while the second jump is on its way, and it is his place.
    @Test func twoPlacesOnOnePageKeepThatPage() async throws {
        let o = try await open()
        defer { o.model.close() }
        await o.model.go(to: try o.place(10, 0.200), rememberBack: true)
        o.page.holds = true
        let jump = Task { await o.model.go(to: try o.place(10, 0.215), rememberBack: true) }
        try await o.untilHeld()
        let shown = try o.place(10, 0.195)
        await o.reports(shown)
        o.page.release()
        try await jump.value
        try await o.expectSaved(shown, "the page both jumps go to wasn't kept")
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
}
