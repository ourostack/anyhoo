import Foundation
import GatefoldCore
import ReadiumShared
import Testing
@testable import Gatefold

/// A page the layout moves under him, with no move of his: the words on screen are set by the test.
@MainActor
final class SettlingPage: ReaderPage {
    var currentLocation: Locator?
    /// The words on screen; nil while the page's text can't be read.
    var words: String?
    /// What a put-back leaves on screen; nil when it moves nothing.
    var putBackLeaves: String?
    private(set) var putBacks = 0
    var underHisHand = false
    var isUnderHisHand: Bool { underHisHand }

    init(at location: Locator, words: String) {
        currentLocation = location
        self.words = words
    }

    @discardableResult func go(to locator: Locator) async -> Bool { currentLocation = locator; return true }
    func go(to link: ReadiumShared.Link) async {}

    func visibleRange() async -> VisibleRange? {
        guard let here = currentLocation else { return nil }
        let start = here.locations.progression ?? 0
        return VisibleRange(href: here.href.string, start: start, end: min(1, start + 0.03), text: words.map { $0 + " and on down the page" })
    }

    func progression(of quote: String) async -> Double? { currentLocation?.locations.progression }

    func currentAnchor() async -> (ReadingAnchor, Locator)? {
        guard let here = currentLocation, let words else { return nil }
        let anchor = ReadingAnchor(href: here.href.string, progression: here.locations.progression ?? 0, text: ReaderJS.normalize(words))
        return (anchor, here.copy(text: { $0 = Locator.Text(highlight: words) }))
    }

    func keepWordsOnPage(_ anchor: ReadingAnchor, placing: Bool, stillWanted: @escaping @MainActor () -> Bool) async -> VisibleRange? {
        putBacks += 1
        guard let putBackLeaves else { return nil }
        words = putBackLeaves
        return await visibleRange()
    }
}

/// The reflow's check describes the page he sees, whatever the layout did since it was made (anyhoo#1711): once the page
/// has settled it says `anchor-visible` only with his words on the screen, and never `anchor-lost` with them there.
@MainActor @Suite(.serialized) struct SettledCheckTests {
    static let hisWords = "these are the words at the top of the page he is reading now"
    static let otherWords = "the words that start the spread before his in the new columns"

    static func open() async throws -> (model: ReaderModel, page: SettlingPage) {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "settled-check-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let href = publication.readingOrder[10].url().string
        let start = Locator(href: try #require(AnyURL(string: href)), mediaType: .xhtml,
                            locations: .init(progression: 0.4, totalProgression: 0.30))
        let page = SettlingPage(at: start, words: hisWords)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        // A report soon after a reflow is the restore's, however slow the runner.
        model.reflowReportWindow = 60
        await model.load()
        await model.locationDidChange(start)
        try await Task.sleep(for: .milliseconds(300))
        try #require(model.keeper.anchor?.text == ReaderJS.normalize(hisWords), "his words were read")
        return (model, page)
    }

    /// A reflow whose restore ended on `words`.
    static func reflow(_ model: ReaderModel, _ page: SettlingPage, endsOn words: String) async throws {
        model.keeper.reflowWillBegin(.rotation)
        model.reflowDidBegin()
        page.words = words
        let read = await page.visibleRange()
        model.keeper.restoreDidComplete()
        model.reflowDidFinish(visible: read)
        let verdict = words == hisWords ? "anchor-visible" : "anchor-lost"
        try #require(model.anchorCheck == "\(verdict) \(model.reflowNumber)", "setup: the restore ended on \(model.anchorCheck)")
    }

    /// The layout puts other words on screen and Readium names the page's new boundary.
    static func layout(_ model: ReaderModel, _ page: SettlingPage, brings words: String?, at progression: Double) async {
        page.words = words
        let here = page.currentLocation?.copy(locations: { $0.progression = progression })
        page.currentLocation = here
        if let here { await model.locationDidChange(here) }
    }

    /// The check once it reads `verdict`, or as it stands after 10 s without.
    static func check(_ model: ReaderModel, until verdict: String) async -> String {
        let deadline = ContinuousClock.now + .seconds(10)
        while model.anchorCheck != "\(verdict) \(model.reflowNumber)", ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        return model.anchorCheck
    }

    @Test(arguments: [false, true]) func aLayoutThatBringsHisWordsBackEndsTheLoss(fingerDown: Bool) async throws {
        let (model, page) = try await Self.open()
        defer { model.close() }
        try await Self.reflow(model, page, endsOn: Self.otherWords)
        if fingerDown { page.underHisHand = true; model.noteInteraction() }
        await Self.layout(model, page, brings: Self.hisWords, at: 0.41)
        let check = await Self.check(model, until: "anchor-visible")
        #expect(check == "anchor-visible \(model.reflowNumber)", "his words are on the screen, and the check says \(check)")
    }

    @Test(arguments: [false, true]) func aLayoutThatTakesHisWordsAwayEndsTheirBeingVisible(fingerDown: Bool) async throws {
        let (model, page) = try await Self.open()
        defer { model.close() }
        try await Self.reflow(model, page, endsOn: Self.hisWords)
        if fingerDown { page.underHisHand = true; model.noteInteraction() }
        await Self.layout(model, page, brings: Self.otherWords, at: 0.38)
        let check = await Self.check(model, until: "anchor-lost")
        #expect(check == "anchor-lost \(model.reflowNumber)", "his words are off the screen, and the check says \(check)")
        #expect(fingerDown || page.putBacks > 0, "setup: his words were looked for again and didn't come back")
    }

    @Test func aPutBackThatFindsHisWordsEndsTheLoss() async throws {
        let (model, page) = try await Self.open()
        defer { model.close() }
        try await Self.reflow(model, page, endsOn: Self.otherWords)
        page.putBackLeaves = Self.hisWords
        await Self.layout(model, page, brings: Self.otherWords, at: 0.38)
        let check = await Self.check(model, until: "anchor-visible")
        try #require(page.putBacks == 1, "setup: his words were put back \(page.putBacks) times, not once")
        #expect(check == "anchor-visible \(model.reflowNumber)", "the put-back brought his words, and the check says \(check)")
    }

    /// His words are looked for only a few times after a reflow; the check still follows the layouts after those.
    @Test func aLayoutAfterTheLastPutBackIsJudgedToo() async throws {
        let (model, page) = try await Self.open()
        defer { model.close() }
        try await Self.reflow(model, page, endsOn: Self.hisWords)
        for step in 1 ... 3 { await Self.layout(model, page, brings: Self.hisWords, at: 0.4 + Double(step) / 100) }
        try #require(model.landingChecks == 3, "setup: \(model.landingChecks) looks for his words were counted, not all 3")
        await Self.layout(model, page, brings: Self.otherWords, at: 0.38)
        let check = await Self.check(model, until: "anchor-lost")
        #expect(check == "anchor-lost \(model.reflowNumber)", "his words are off the screen, and the check says \(check)")
    }

    /// The restore found his words, then its columns landed late on a page whose words can't be read.
    @Test func lateColumnsNobodyCouldReadAreNotCalledHisPage() async throws {
        let (model, page) = try await Self.open()
        defer { model.close() }
        model.keeper.reflowWillBegin(.rotation)
        model.reflowDidBegin()
        let read = await page.visibleRange()
        page.words = nil
        let finished = await model.finishRestore(visible: read) { true }
        try #require(finished, "setup: the restore didn't finish")
        let check = await Self.check(model, until: "anchor-unread")
        #expect(check == "anchor-unread \(model.reflowNumber)", "no words could be read on the screen, and the check says \(check)")
    }

    /// The layout changed the page after the restore's last read of it and before the reflow ended.
    @Test func aPageThatChangedAsTheReflowEndedIsReadAgain() async throws {
        let (model, page) = try await Self.open()
        defer { model.close() }
        model.keeper.reflowWillBegin(.rotation)
        model.reflowDidBegin()
        let read = await page.visibleRange()
        await Self.layout(model, page, brings: Self.otherWords, at: 0.38)
        model.keeper.restoreDidComplete()
        model.reflowDidFinish(visible: read)
        let check = await Self.check(model, until: "anchor-lost")
        #expect(check == "anchor-lost \(model.reflowNumber)", "his words are off the screen, and the check says \(check)")
    }
}
