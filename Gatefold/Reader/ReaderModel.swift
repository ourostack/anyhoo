import GatefoldCloudReadium
import GatefoldCore
import Observation
import ReadiumNavigator
import ReadiumShared
import SwiftUI

/// A table-of-contents row.
struct TOCEntry: Identifiable, Hashable {
    let id: Int
    let title: String
    let level: Int
    let link: ReadiumShared.Link
    let progression: Double
    /// Its progression was read from the file, at its fragment (`placeFragments`), not the file's start.
    var placedInFile = false
}

/// Everything the reader screen shows, and the reader's actions.
@MainActor @Observable
final class ReaderModel {
    let bookID: String
    /// The title a reader would say ("Frankenstein"); `fullTitle` keeps the subtitle for VoiceOver.
    let title: String
    let fullTitle: String
    nonisolated(unsafe) let publication: Publication
    private let app: AppModel
    /// His library's small settings (`LibraryStore.settings(for:)`): the app's own for his library, a test's own for one
    /// a test makes.
    var librarySettings: UserDefaults { app.library.settings }

    private(set) var location: Locator? { didSet { updateCurrentTOCEntry() } }
    private(set) var chapterMap = ChapterMap(chapters: [], positionCount: 1) { didSet { updateCurrentTOCEntry() } }
    private(set) var toc: [TOCEntry] = [] {
        didSet {
            currentContents = CurrentContentsEntry(entries: toc.map {
                .init(id: $0.id, href: $0.link.url().removingFragment().string, fragment: $0.link.url().fragment, level: $0.level)
            })
            updateCurrentTOCEntry()
        }
    }
    private(set) var chromeVisible = false
    private(set) var layout = ReaderLayoutResolver.resolve(.init(containerSize: CGSize(width: 400, height: 800)))
    private(set) var isBookmarked = false
    private(set) var bookmarks = BookmarkList()
    var suggestion: JumpSuggestion?
    /// Exactly where the suggestion goes (the other device's CFI, found in this book), when known.
    private var suggestionLocator: Locator?
    /// Turns places into PocketBook CFIs and back, from this book's own spine and XHTML.
    private var mapper: PositionMapper?
    private(set) var contents = ContentsIndex(entries: [], readingOrder: [])
    /// Where back matter (a Project Gutenberg licence) begins; turning past it closes the book.
    private(set) var storyEnd: ContentsIndex.Entry?
    private(set) var readingOrderHrefs: [String] = []
    private var resourceStarts: [Double] = []
    /// The contents anchor above the first line on screen (from the web view).
    var contentsFragment: String? { didSet { updateCurrentTOCEntry() } }
    /// Where the reader was before a jump, so Back can return there.
    private(set) var backLocator: Locator?
    var errorMessage: String?
    /// The paper slip under the top bar: the sync landed, or the other device is further on.
    enum SlipKind: Equatable { case landed, ahead }
    private(set) var slip: SyncSlip?
    private(set) var slipKind: SlipKind?
    /// The "read on without you" slip, tucked into a tab at the page's top edge: a turn means stay.
    private(set) var slipFolded = false
    private(set) var aheadTab: String?
    /// The ahead slip's own words, kept so its number can be redone once the pages are counted (gatefold#314).
    @ObservationIgnored private var aheadSlipParts: (device: String, approximate: Bool, percent: Int?, updated: Date?, passage: String?, pages: Int?)?
    /// Whether the ahead slip's number is counted screen pages, not Readium's positions. UI tests read it.
    private(set) var aheadPagesCounted = false
    /// Bumped each time a slip appears, for its haptic.
    private(set) var slipCount = 0
    /// After any jump that is not a turn, the way back stays on screen with the controls hidden, until
    /// he has read on `JumpBack.turnsToKeep` turns or taken it.
    private(set) var showJumpBack = false
    /// Turns since the way back came up.
    @ObservationIgnored private(set) var turnsSinceJump = 0
    @ObservationIgnored private var slipTask: Task<Void, Never>?
    /// The end leaf, once the reader turns past the story's last page.
    private(set) var endLeaf: EndLeaf?
    /// The book's cover, shown while the first page lays out and on the end leaf. Asked of the shelf each time: a
    /// book opened as the app launches may come up before its cover has been read from disk.
    var cover: UIImage? { app.library.cover(id: bookID) }
    /// The InkPad's highlights and notes, and the reader's own (Highlights.swift).
    let highlights: HighlightStore
    /// The first page is on screen and legible.
    private(set) var pageReady = false
    /// The opening cover has finished fading off the first page: until then the controls sit above it (#104).
    private(set) var coverLifted = false
    /// Reopened at launch: the page as he left it, shown until the live page has laid out beneath it.
    var reopenPicture: UIImage? {
        didSet { if reopenPicture != nil { reopened = true } }
    }
    /// Opened at launch over his page's picture (stays true after the picture goes): the reader then
    /// came up without the zoom from its cover, and must keep that one presentation throughout.
    private(set) var reopened = false
    /// Comes up zooming from its cover on the shelf. The root decides once, as it puts the reader up: only a cover
    /// mostly in view (`AppModel.zoomsFromCover`); with none, UIKit's zoom grew the reader out of the shelf's middle.
    var zoomsFromCover = false
    /// The page frame the reopen picture was laid out with, if known.
    var reopenPageFrame: CGRect?
    /// The reading view's frame in the picture, and whether it was a spread: the leaf a tap lifts.
    var reopenLeaf: CGRect?
    var reopenSpread = false
    var reopenCurl: CurlModel { app.reopenCurl }
    /// A reopen's: set before the reader is asked for, and never changed.
    @ObservationIgnored var reopenCover: ReopenCover?
    /// The live page laid out differently from the picture (the first launch after an install can
    /// place the page a little lower): the picture then fades out instead of being swapped away.
    private(set) var reopenFades = false
    let openedAt = Date()
    /// When the reader asked for the book: the tap, for a book opened ahead of it behind the shelf.
    var askedAt = Date()
    /// When this open finished each step it reports (`GatefoldTelemetry.OpenStep`, gatefold#1063).
    @ObservationIgnored private var openSteps: [GatefoldTelemetry.OpenStep: Date] = [:]
    /// An open from the shelf or a launch: when its book was parsed, and when the reader came up over the shelf.
    @ObservationIgnored var parsedAt: Date?
    @ObservationIgnored var shownAt: Date? {
        didSet {
            guard let ms = upAfterParseMs, oldValue == nil else { return }
            readerLog.notice("open: the reader up \(ms, privacy: .public) ms after the parse")
        }
    }
    /// How long after its book's parse the reader came up: what he waits on with nothing new on screen.
    var upAfterParseMs: Int? {
        guard let parsedAt, let shownAt else { return nil }
        return Int(shownAt.timeIntervalSince(parsedAt) * 1000)
    }
    /// The shelf state a warm open was made for; a change opens it afresh.
    var warmKey: String?
    /// Opened ahead of a tap, behind the shelf: everything up to the first page, nothing the reader
    /// would notice (no session, no Cloud check, no slip) and nothing past it (no page count, no Cloud place's page,
    /// no next chapter, each its own web views while he flicks the shelf) until `activate()`.
    private(set) var isWarming = false
    private var activation: CheckedContinuation<Void, Never>?
    private var loadStarted = false
    /// A landing made behind the shelf, recorded when the reader taps the book.
    @ObservationIgnored private var pendingRecord: (@MainActor (Date) -> Void)?

    /// Opens the book behind the shelf, so a tap on it shows a page that's already there.
    func warm() {
        guard !loadStarted else { return }
        isWarming = true
        Task { await load() }
    }

    /// The reader tapped the book: carry on from wherever the warm open got to.
    func activate() {
        guard isWarming else { return }
        isWarming = false
        askedAt = Date()
        OpenHoldWatch.asked()
        readerLog.notice("open: tapped a warm book; page ready \(self.pageReady, privacy: .public)")
        hostController?.becameTheOpenBook()
        if pageReady { readerLog.notice("first page ready after 0 s (opened ahead of the tap)") }
        activation?.resume()
        activation = nil
        foldOnceSeen()
        if let record = pendingRecord {
            pendingRecord = nil
            record(Date())
        } else if hasMoved, moves != recordedMoves, landingMove == nil {
            // (A landing still waiting on a reflow records itself.)
            Task { [weak self] in await self?.keepMoveMadeBehindTheShelf() }
        }
        if standbyOwed != nil {
            // Behind the shelf it waited for him: it loads once the zoom has brought the page up.
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(600))
                guard let self, !self.isClosed, self.pageReady, let owed = self.standbyOwed else { return }
                self.standbyOwed = nil
                self.page?.prepareStandby(at: owed)
            }
        }
        if let landed = pendingLanded {
            pendingLanded = nil
            // After the zoom has brought the page up, so the line draws in where the reader can see it.
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                guard !isClosed else { return }
                showLanded(landed.slip, underline: landed.underline)
            }
        }
    }

    /// A jump made while the book warmed behind the shelf (a test's launch jump reaches every book that
    /// opens) wrote nothing then; at his tap it is his, so the page he sees becomes the place, and a
    /// fresh open shows that page rather than making the jump afresh.
    /// A test's launch jump not yet made or still on its way: from init until load() has ended it. The cover's
    /// forced reveal waits for it (`forceReady`), as for the open's settle.
    @ObservationIgnored private var launchJumpOwed = false
    /// A test's launch jump is still on its way to its page.
    @ObservationIgnored private var launchJumpInFlight = false { didSet { if !launchJumpInFlight { launchJumpDone() } } }
    @ObservationIgnored private var launchJumpWaiters: [CheckedContinuation<Void, Never>] = []
    /// Returns once a launch jump on its way has landed or given up (or the reader closed): an event,
    /// not a count of beats, so a starved host's slow reads can't outlast the wait.
    private func waitForLaunchJump() async {
        guard launchJumpInFlight, !isClosed else { return }
        await withCheckedContinuation { launchJumpWaiters.append($0) }
    }
    private func launchJumpDone() {
        let waiting = launchJumpWaiters
        launchJumpWaiters = []
        waiting.forEach { $0.resume() }
    }

    private func keepMoveMadeBehindTheShelf() async {
        // A jump still on its way is kept where it lands, not where it passes through.
        // Twice the landing's reads in beats: a read also asks the web view for its page, so it runs longer than a beat.
        await waitForLaunchJump()
        guard !isClosed, moves != recordedMoves, let here = page?.currentLocation else { return }
        readerLog.notice("place: a move made behind the shelf is kept at the tap (reported \(Self.placeTag(here), privacy: .public))")
        layoutOnly = false
        // Under a reflow the report is owed, and the reflow's end records it.
        guard keeper.reflowing == nil else { return await locationDidChange(here) }
        await captureAnchor()
        guard !isClosed, moves != recordedMoves, let now = page?.currentLocation else { return }
        let movesNow = moves
        recordingOwedMove = moves
        await locationDidChange(now)
        recordingOwedMove = nil
        if moves == movesNow, !touchedSinceLocation { layoutOnly = true }
    }

    private func untilActive() async {
        guard isWarming, !isClosed else { return }
        await withCheckedContinuation { activation = $0 }
    }
    /// Set once the reader has settled after a reflow (for UI tests): whether the anchor is on screen.
    private(set) var anchorCheck = "pending 0"
    private var anchorReady = false
    /// For UI tests: what the last check compared.
    private(set) var anchorDetail = ""
    /// The bands above and below the text on the page (the host's own measure of where the words
    /// start and end), for the running heads and page numbers that sit in them.
    var textBand: (top: CGFloat, bottom: CGFloat) = (28, 28)
    /// A tablet page's Apple Books bands and furniture sizes; nil on a phone.
    var tabletBands: TabletPage.Bands?
    /// For UI tests: how the last turn landed: "landed <n> leaf <frames> page <frames> in place|moved".
    var turnPlacement = "none"
    /// For UI tests: "appeared <n>", how often a standby page has come up under the page (the host's).
    var standbyProbe = ""
    /// For UI tests: turn-zone taps caught before WebKit's, those left to the page, and links followed
    /// ("caught <n> page <n> followed <n>"), from the host.
    var turnZoneProbe = ""
    /// For UI tests: a spot on one of the book's own links that lies in a turn zone, as fractions of the window ("x y"), or "".
    var turnZoneLinkProbe = ""
    /// UI tests: a turn is under way, from its start until it lands or springs back (the host's `isTurning`).
    var turningProbe = false
    /// UI tests: "<turn> <looks> <crossed> <ms>": the newest turn, how many looks it waited for the page beneath to
    /// paint, whether it crossed into another chapter (1) and how long from its tap the page beneath was pictured.
    var turnWaitProbe = ""
    /// For UI tests: how far a spread's outer page ever strayed from its rest, frame by frame, from the
    /// turn's last leg until 0.5 s after it landed: "settle <n> frames <k> worst <pt> pt".
    var turnSettle = "none"

    var keeper = AnchorKeeper()
    private var anchorLocator: Locator? {
        didSet {
            anchorReadOn = anchorLocator == nil ? nil : page?.screenNow()
            wordsInNewLayout = nil
        }
    }
    /// The scroll view as his words were taken as `anchorLocator`: a progression is a place in one layout only.
    @ObservationIgnored private var anchorReadOn: ScreenNow?
    /// His words' place in the page as laid out again since they were read (`laidOutSinceWordsRead`), once looked for:
    /// what a jump of his remembers for Back until they are put back.
    @ObservationIgnored private var wordsInNewLayout: Locator?
    /// His words seen on the page as it is laid out now (a restore's, a late look's or a put-back's read): that layout
    /// is the one they were read on from here.
    private func wordsSeenInThisLayout(_ visible: VisibleRange?) {
        guard anchorLocator != nil, let anchor = keeper.anchor, visible?.contains(anchor) == true else { return }
        anchorReadOn = page?.screenNow()
        wordsInNewLayout = nil
    }
    /// The page was laid out again under his words since they were read: the scroll view's width changed and its offset
    /// didn't (columns that landed late). Their progression and the page's are then places in two layouts, and neither
    /// says which comes first: main's run 46820264138 at e70c37de read his words at 0.162162 of a 50912 pt layout, took
    /// them as before a page at 0.2 of 41280 pt, and read his anchor again from the next page's words. A page whose
    /// offset moved too was moved by Readium, not by the layout under it: its end hold took a turn back into a chapter
    /// still laying out from the end it had so far to its real end (#911's head, ipad-rotate-midturn :462), and words
    /// read on the half-laid end are not his.
    /// `then` is a screen read once the scroll view had its document's length (`screenNow`); nil when his words were read
    /// before it had, and then nothing here says the page was laid out again. `now` is the scroll view as it is: a new
    /// width on the same document, at the same offset, is a new layout even before the page has answered that it is its
    /// length, and Readium's report of the page it left on screen can come in that gap.
    private var laidOutSinceWordsRead: Bool {
        guard let then = anchorReadOn, let now = page?.screenNow() ?? page?.screenAsItIs(), then.path == now.path else { return false }
        return abs(then.scrollWidth - now.scrollWidth) >= 1 && abs(then.scrollLeft - now.scrollLeft) < 1
    }
    private var pendingReflowReason: ReflowReason?
    weak var host: ReaderHostController?
    /// A picture of the page taken as the hinge started to move (`ReaderHostController.holdPageForUnfold`).
    /// It lives here, not in the host, so it survives the app moving to the Duo's inner screen.
    @ObservationIgnored var heldPicture: UIImage?
    @ObservationIgnored var heldPage: HeldPage?
    private(set) var hostController: ReaderHostController?
    /// An open whose host waits for the warm page (`RootView.open`, `hostWaits`): makes the host, once.
    @ObservationIgnored private var makeHost: (() -> Void)?
    /// `load()` waiting for `makeHost` to have run, or for the close.
    @ObservationIgnored private var hostWaiters: [CheckedContinuation<Void, Never>] = []
    /// A scripted page for unit tests; the app always reads the host's.
    @ObservationIgnored private var injectedPage: (any ReaderPage)?
    private var page: (any ReaderPage)? { injectedPage ?? host }
    /// This device's place when the book was opened, for the "further ahead" comparison.
    private let openedSnapshot: ProgressSnapshot?
    /// First open here of a book the InkPad has a place in: the cover stays up until the reader has
    /// landed there, so the book's first page never flashes past (or loads blank) on the way.
    private var awaitingLanding: Bool
    /// A landing made behind the shelf says so once the reader is looking.
    private var pendingLanded: (slip: SyncSlip, underline: Locator?)?
    /// Where the book opened; nothing is recorded or pushed until the reader moves from it,
    /// so opening a book never overwrites a further-ahead place on the other device.
    private var hasMoved = false
    /// The saved place, with the first words that were on screen.
    private let initialLocator: Locator?
    /// `-GatefoldGoTo`, if it applies to this open (see `init`).
    private let launchGoTo: Double?
    /// The wait between a launch jump's reads of the page; tests pass a yield (counted in reads, either way).
    private let jumpBeat: () async -> Void
    /// Counts every move of the page (a turn, a jump, a landing, the close). A settle or a landing
    /// that started before the latest move has been overtaken and must not move or record anything.
    /// Every move of his counts a step too (see `steps`).
    private var moves = 0 { didSet { layoutOnly = false; draggedSinceReflow = false; dragOwesItsPage = false; reportedAsItStands = nil; tappedTOCEntryID = nil; if moves > oldValue { steps += 1 } } }
    /// His own moves only (his turns, the jumps and links he chose, the offer he took): never the app's (a
    /// launch jump, a Cloud landing, the close). A restore gives way once this has changed since its reflow
    /// began; a restore's own moves go straight to the navigator and are not counted at all.
    @ObservationIgnored private(set) var hisMoves = 0 { didSet { if hisMoves > oldValue { hisSteps += 1 } } }
    /// Every move of his, a swipe too (which counts no move): a jump that outlived its veil gives way
    /// only to one of these, never to a landing of ours (gatefold#173).
    @ObservationIgnored private(set) var hisSteps = 0 {
        // Any move of his since: a jump that gave up is no longer the one he wants, and the pill's try again goes.
        didSet { tappedTOCEntryID = nil; if jumpGaveUp { clearJumpRetry() }; if hisSteps > oldValue { leavePicked() } }
    }
    /// Set from the moment the reader closes; nothing moves the page or records a place after it.
    private(set) var isClosed = false
    /// While a landing settles, the navigator's in-between locations are not places: the landing
    /// records once, when it has settled. Any later move ends it.
    private var landingMove: Int?
    /// The step the landing in flight began on: the veil it may outlive is its own, or one taken inside it.
    /// A landing made inside a veil (a catch-up's) begins on that veil's step (gatefold#173: begun after it,
    /// the catch-up's own veil never let his swipe through).
    @ObservationIgnored private var landingStep = 0
    /// Where in the book the landing in flight is bound, and its file: a report there is its own, whatever
    /// touch is counted.
    @ObservationIgnored private var landingAim = -1.0
    @ObservationIgnored private var landingAimFile: String?
    /// The reading-order file at a point in the book, with no wait (as `screenPage(atTotal:)` finds it).
    private func file(atTotal total: Double) -> String? {
        guard let index = resourceStarts.lastIndex(where: { $0 <= total }), index < readingOrderHrefs.count else { return nil }
        return readingOrderHrefs[index]
    }
    /// A report of the landing's own: the page it is bound for (the same screen page, or the same Readium
    /// position while the screens aren't counted), its file's first page (a two-step jump names that
    /// first), or a report naming no place. Judged in pages, never a fraction of the book, and as tight as
    /// that: a swipe of his a page from his own page, a page or more from the Cloud's, must count (a
    /// chapter was too coarse, his page and the Cloud's are often one file). The cost of erring the other
    /// way is small: a stray touch on the landing's own report ends it quietly on the page it was bound
    /// for, with no way back offered. A swipe of his that ends on the landing's page is taken as the
    /// landing's: he is where it was going. So is a report naming no place (rare), his or not.
    /// The file's first page is not the landing's when his page before it was the file just before (a
    /// swipe of his onto the next chapter, one page on) or further into that same file (a swipe of his
    /// back to its start): neither is a jump's first step. Before the book is indexed the percent path
    /// has no file, and its first step is judged by page alone.
    private func isLandingsOwnPage(_ l: Locator, after before: Locator?) -> Bool {
        isOwnPage(l, of: landingAim, file: landingAimFile, after: before)
    }
    /// The same for any jump of ours bound for `aim` in `aimFile`; `slack` pages either side of it count as its own.
    private func isOwnPage(_ l: Locator, of aim: Double, file: String?, after before: Locator?, slack: Int = 0) -> Bool {
        guard let total = l.locations.totalProgression else { return true }
        if let aimFile = file, l.href.string == aimFile, (l.locations.progression ?? 0) == 0 {
            guard let before else { return true }
            if before.href.string == aimFile, (before.locations.progression ?? 0) > 0 { return false }
            guard let i = readingOrderHrefs.firstIndex(of: aimFile), i > 0, before.href.string == readingOrderHrefs[i - 1] else { return true }
            return false
        }
        if let a = screenPage(atTotal: total), let b = screenPage(atTotal: aim) { return abs(a - b) <= slack }
        guard chapterMap.positionCount > 1 else { return abs(total - aim) < 0.000_1 }
        return abs(chapterMap.page(at: total) - chapterMap.page(at: aim)) <= slack
    }
    private var landing: Bool { landingMove == moves }
    /// The Cloud place behind the banner, so accepting it records that exact place.
    private var suggestionRemote: ReadingPosition?
    /// The Cloud's own progress at the suggested place, for keeping our numbers on its scale.
    private var suggestionCloud: Double?
    /// A remote check is running; another request runs once it ends instead of alongside it.
    private var checkingRemote = false
    private var recheckRemote = false

    /// Which reader a log line came from: two readers of one book can be alive at once (warm and opened).
    private static var made = 0
    let readerNumber: Int = { ReaderModel.made += 1; return ReaderModel.made }()

    /// `goTo`: tests name the launch jump here rather than through the shared `-GatefoldGoTo` default,
    /// which another suite's reader running alongside would pick up too. `jumpBeat`: the wait between
    /// the jump's reads of the page.
    /// `hostWaits`: the reader comes up now, over the shelf with its cover, and its host (Readium's navigator, whose
    /// first spread takes a web view) is made at `hostMayLoad()`, once the open's warm page is up (`RootView.open`).
    init(book: LibraryBook, publication: Publication, app: AppModel, page: (any ReaderPage)? = nil, goTo: Double? = nil,
         jumpBeat: (() async -> Void)? = nil, hostWaits: Bool = false) {
        self.jumpBeat = jumpBeat ?? { try? await Task.sleep(for: .milliseconds(200)) }
        self.bookID = book.id
        self.fullTitle = publication.metadata.title ?? book.title
        self.title = BookTitle.display(fullTitle)
        self.publication = publication
        self.app = app
        self.bookmarks = book.bookmarks
        self.openedSnapshot = book.localSnapshot
        self.awaitingLanding = book.localSnapshot == nil
            && ((book.remote?.totalProgression ?? 0) > JumpSuggestion.threshold || (book.cloud?.readPercent ?? 0) > 0)
        self.highlights = HighlightStore(bookID: book.id, cloudBook: book.cloud, sync: app.sync)
        let saved = book.locatorJSON.flatMap { try? Locator(jsonString: $0) }
        // Every book is laid out as one page first, so it opens on the place he picked; two pages put his saved place back
        // on the left (`takePlaceOpenedOn`).
        let picked = book.picked.flatMap { $0.isBeside(book.locatorJSON) ? (try? Locator(jsonString: $0.locatorJSON)) : nil }
        if let picked, let saved { openedBeside = (saved, picked) }
        let initial = picked ?? saved
        self.initialLocator = initial
        // From the first moment: Readium reports its first page while load() is still reading the
        // book, before the settle has begun, and that report must not reveal the page either.
        self.openSettling = initial != nil
        // A test's launch jump sets up the book it opens, once: a book he already has a place in (or
        // another book opened in the same launch) opens on its own place. Jumping every open re-made
        // the jump on a return and called the page it reached his (CI's page-numbers check).
        self.launchGoTo = initial == nil && (LaunchOptions.openBook == nil || LaunchOptions.openBook == book.id) ? (goTo ?? LaunchOptions.goTo) : nil
        self.launchJumpOwed = launchGoTo != nil
        readerLog.notice("place read [r\(self.readerNumber, privacy: .public)]: \(book.id, privacy: .public) opening on \(initial.map(Self.placeTag) ?? "none", privacy: .public)")
        // UI tests: the place read carries his words or not (a reopen of a bare progression lands on a boundary).
        if LaunchOptions.isUITest { self.savedWordsProbe = saved?.text.highlight.map(ReaderJS.normalize) ?? "" }
        // UI tests: a reopen holds the place it read as kept until a move of his writes another; empty, a
        // reopen that never moved could not be judged against the place it showed.
        if LaunchOptions.isUITest { self.savedPlaceProbe = saved.map(Self.probeTag) ?? "" }
        // His saved words are the place from the first frame. A reflow can start before the page has
        // shown any words (an iPad relaunched in landscape lays out in portrait first, then rotates);
        // with nothing held, the spread stayed where Readium's re-layout guessed: two spreads early,
        // on the chapter opening before his (the build 15 review's page 98).
        openedOnSavedPlace = initial != nil
        if let anchor = Self.openingAnchor(from: initial) {
            keeper = AnchorKeeper(anchor: anchor)
            anchorLocator = initial
        } else if let initial {
            // A place with no words holds no anchor: a restore whose page stalled on the chapter's start
            // left him there (gatefold#250). Kept to put him back once, while the open's restore is pending.
            openedOnBarePlace = initial
            landingGuardPlace = initial
        }
        let prefs = app.preferences.effective(for: book.id)
        if let page {
            injectedPage = page
            return
        }
        let openingWidth = layout.pageFrame.width > 0 ? layout.pageFrame.width : 402
        let opening = Self.epubPreferences(prefs, theme: prefs.resolvedTheme(systemIsDark: false), columns: .one, viewWidth: openingWidth, language: Self.hyphenationLanguage(publication),
                                           fixedLayout: publication.metadata.layout == .fixed)
        let openingBand = Self.marginBand(columns: .one, viewWidth: openingWidth)
        marginsLaidFor = openingBand
        appliedPageMargins = opening.pageMargins
        marginsBasis = MarginsBasis(choice: prefs.margins, columns: .one, band: openingBand)
        let initialLocation = Self.openingAnchor(from: initial) == nil
            ? (LaunchOptions.reopenOnChapterStart ? initial?.copy(locations: { $0 = Locator.Locations(progression: 0) }) : initial)
            : (LaunchOptions.reopenOffHisWords
               ? initial?.copy(locations: { $0 = Locator.Locations(progression: 0) }, text: { $0 = Locator.Text() }) : initial)
        let make = { [unowned self] in
            do {
                hostController = try ReaderHostController(model: self, publication: publication, initialLocation: initialLocation,
                                                          preferences: opening)
            } catch {
                errorMessage = FriendlyError.unreadable.message
            }
        }
        if hostWaits { makeHost = make } else { make() }
        if LaunchOptions.showChrome { chromeVisible = true }
    }

    // MARK: Derived

    var preferences: ReaderPreferences { app.preferences.effective(for: bookID) }
    var followsDefault: Bool { app.preferences.followsDefault(bookID) }
    var systemIsDark = false
    var theme: ReaderTheme { preferences.resolvedTheme(systemIsDark: systemIsDark) }
    var reduceMotion = false
    /// The device has a hinge or a fold (a Duo), or a posture is forced: its spread opens with the unfold and shuts
    /// with the fold. Without one (an iPad) a new layout comes from turning the device, and fades in (gatefold#537).
    @ObservationIgnored var hasFold = false
    /// When the hinge last moved, or a forced posture's switch stood in for it, since the last change of posture: only
    /// a change of posture within a few seconds of it may play a leaf (`PostureLeaf`). A turn of the device moves no
    /// hinge. A real unfold resizes the window 1.1 to 1.6 s after the hinge opens (real-unfold log, run 46047807595), and
    /// the window bounds it so a jiggle of the hinge long ago can't make a later turn of the device swing a leaf.
    @ObservationIgnored private var hingeMovedAt: ContinuousClock.Instant?
    func noteHingeMoved() { hingeMovedAt = .now }
    var hingeMovedLately: Bool { hingeMovedAt.map { ContinuousClock.now - $0 < .seconds(4) } ?? false }
    /// The leaf the last change of posture plays (`PostureLeaf`), set as the layout changes: the host lifts the
    /// unfold's leaf only when this is `.unfold`.
    @ObservationIgnored private(set) var postureLeaf: PostureLeaf?
    var pageTurn: PageTurnStyle { preferences.effectivePageTurn(reduceMotion: reduceMotion) }
    /// The book's words flow to fit the page; a fixed-layout page is a picture fitted to the screen.
    var isReflowable: Bool { publication.metadata.layout != .fixed }
    /// A reflowable book scrolling: its page can stay at the screen's top with its text inset below the camera
    /// (`PageSafeArea.placing`). A fixed-layout page keeps Readium's own insets.
    var scrollsReflowable: Bool { pageTurn == .scroll && isReflowable }
    var totalProgression: Double { location?.locations.totalProgression ?? 0 }
    /// Where the scrubber's thumb stands when he isn't dragging it: on the page on screen. A jump's veil keeps
    /// the old page up until the new one has painted, while Readium already names the new place; the thumb
    /// waits with the page (review panel 2026-11-22, ipad-dark-12).
    var scrubberPlace: Double { veiledFrom ?? totalProgression }
    /// The place of the page a jump's veil keeps on screen, while it is up.
    private var veiledFrom: Double?
    /// The heading above the first line on screen, for books without contents.
    var heading: String?
    /// The running head held on the old page's chapter while a jump's veil or riffle still shows that
    /// page; nil when it follows the page (see `runningHead`).
    var heldRunningHead: String??
    /// What the running head shows: the chapter of the page the reader can see.
    var runningHead: String? {
        if let held = heldRunningHead { return held }
        return chapterTitle
    }
    /// The words of the running head: its chapter, or the book's title on a page in none (the cover).
    var runningHeadWords: String { runningHead ?? title }
    /// The chapter, as the book's contents name it; the page's heading only when there are no contents.
    var chapterTitle: String? {
        if let href = location?.href.string, let title = contents.title(href: href, precedingFragment: contentsFragment) {
            return ReaderJS.tidyHeading(title)
        }
        if let heading { return heading }
        // Before the first chapter (a cover the contents don't list) the page is in no chapter: the head names the
        // book. Readium's own title for the page stands in only for a book with no contents at all.
        return chapterMap.chapters.isEmpty ? location?.title : chapterMap.chapter(at: totalProgression)?.title
    }
    /// The contents entry the reader is in: the one he just tapped, until he moves on (its page can start with the last
    /// lines of the entry before: anyhoo#1337), else the one whose anchor is above the first line on screen,
    /// else the file's own entry, else the chapter by progression (`CurrentContentsEntry`). Kept, and worked out again
    /// only when the place, the anchor or the contents change, so a Contents row reads it for free.
    private(set) var currentTOCEntryID: Int?
    /// The contents with each entry's file normalized once, for `currentTOCEntryID`.
    @ObservationIgnored private var currentContents = CurrentContentsEntry(entries: [])

    /// The entry a jump from Contents landed on, until the next move or swipe.
    @ObservationIgnored private var tappedTOCEntryID: Int? {
        didSet { if tappedTOCEntryID != oldValue { updateCurrentTOCEntry() } }
    }

    private func updateCurrentTOCEntry() {
        let progression = totalProgression
        let id = tappedTOCEntryID ?? currentContents.id(href: location?.href.string, fragment: contentsFragment) { [chapterMap] in
            chapterMap.chapterIndex(at: progression)
        }
        if id != currentTOCEntryID { currentTOCEntryID = id }
    }

    /// "12 of 340", in the pages he sees; empty until the book is counted at this layout, as Apple Books.
    var pageLabel: String {
        guard let page = screenNumbers?.compactMap({ $0 }).first, let total = screenPages?.total else { return "" }
        return "\(page) of \(total)"
    }
    var pagesLeftLabel: String? {
        // A fixed-layout book's file is one page, always the last in its file.
        guard isReflowable, let (href, geometry) = lastGeometry, let left = screenPages?.pagesLeft(href: href, column: geometry.column - (geometry.verso ? 1 : 0)) else { return nil }
        switch left {
        case 0, 1: return "Last page in chapter"
        default: return "\(left) pages left in chapter"
        }
    }

    // MARK: Screen pages

    /// The numbers on the pages in view, one a page (nil for a blank page); nil until they're known.
    /// They're the pages he sees, as Apple Books numbers them (`ScreenPageMap`), not Readium's positions.
    private(set) var screenNumbers: [Int?]? {
        didSet {
            if screenNumbers != oldValue {
                readerLog.debug("pages: numbers now \(String(describing: self.screenNumbers), privacy: .public)")
            }
            guard !numberShown, screenNumbers?.contains(where: { $0 != nil }) == true else { return }
            numberShown = true
            // A reopen's picture carries the kept number, so a number already up counts as at once.
            firstNumberAt = Date()
            firstNumberDelay = pageShownAt.map { Date().timeIntervalSince($0) } ?? 0
            readerLog.notice("pages: first number after \(Date().timeIntervalSince(self.openedAt), privacy: .public) s from open, \(self.pageShownAt.map { Date().timeIntervalSince($0) } ?? -1, privacy: .public) s from the page showing")
        }
    }
    @ObservationIgnored private var numberShown = false
    /// Seconds from the page (or the reopen picture) showing to its first number, for the timing test:
    /// the app's own clock, which a slow accessibility read can't stretch.
    private(set) var firstNumberDelay: TimeInterval?
    @ObservationIgnored private var firstNumberAt: Date?
    /// Seconds from his tap to the page's first number, 0 for a number there before it (a book counted behind the
    /// shelf or before); nil until he has tapped and a number has come. By the app's clock, as `firstNumberDelay`.
    var numberAfterTap: TimeInterval? {
        guard firstNumberDelay != nil, !isWarming, let at = firstNumberAt else { return nil }
        return max(0, at.timeIntervalSince(askedAt))
    }
    /// When the live page took over from the cover or the reopen picture.
    @ObservationIgnored private var pageShownAt: Date?
    private(set) var screenPages: ScreenPageMap?
    /// The page is up in a paged layout and its number isn't known yet (its count not loaded, or
    /// chapters before it still being counted): the number's slot says so quietly instead of staying
    /// blank, which took half a minute on a Duo.
    /// Not after a count that ended with chapters still uncounted, nor after a minute in which nothing
    /// was counted (a count stopped and not restarted, or one that never began): the slot goes quiet
    /// again rather than promising a number that isn't coming. Counting moving again brings it back.
    /// A count held back (the page not up, the reopen picture, a reflow, Your Page) isn't stalled: the
    /// minute starts once it can run (gatefold#262).
    var countingPages: Bool { screenNumbers == nil && awaitingNumber }
    /// The page is up in a paged layout and its number is still coming: no count has given up or stalled.
    var awaitingNumber: Bool {
        pageReady && screenLayout != nil && !countGaveUp && !countStalled
    }
    /// The count can't run yet: the page isn't up, the reopen picture still covers it, or a reflow is under way
    /// (each one's end starts the count).
    private var countHeld: Bool { !pageReady || reopenPicture != nil || keeper.reflowing != nil }
    /// Your Page is open: he is still tuning the page, so no count starts behind it (gatefold#162). Each
    /// Justify tap in a landscape spread began a count (four to six hidden web views) that the next tap
    /// threw away before it counted a chapter, and making them held the page for seconds a tap. Closing it
    /// counts the layout he chose.
    @ObservationIgnored var tuning = false {
        didSet {
            guard oldValue, !tuning, countHeldForTuning else { return }
            countHeldForTuning = false
            Task { await refreshScreenNumbers(recount: true) }
        }
    }
    /// A count Your Page held back; only then does closing it count (a count still running is left alone).
    @ObservationIgnored private var countHeldForTuning = false
    /// No chapter counted, and no count begun, for a minute.
    private(set) var countStalled = false
    @ObservationIgnored private var stallTimer: Task<Void, Never>?
    /// Tests only: the minute's watch for a count that never moves is running.
    var countStallArmed: Bool { stallTimer != nil }
    private func countMoved() {
        countStalled = false
        stallTimer?.cancel()
        stallTimer = Task { [weak self] in
            try? await Task.sleep(for: Self.countStallWait)
            guard !Task.isCancelled, let self else { return }
            // Held, not stalled (gatefold#262): a count waiting on the page or its reflow hasn't stopped, and its
            // minute starts again. A fresh open on the iPad's side whose opening reflow ran past a minute blanked the slot.
            if self.countHeld { self.countMoved(); return }
            self.countStalled = true
            if self.screenNumbers == nil, self.screenLayout != nil {
                readerLog.error("pages: nothing counted for a minute and no number yet; the slot goes quiet")
            }
        }
    }
    /// How long a count may go without counting a chapter before the slot goes quiet; a unit test shortens its own.
    @TaskLocal static var countStallWait: Duration = .seconds(60)
    /// UI tests: "Counting pages…" was drawn at least once (CI's slow reads can miss it on screen).
    var countingShownProbe = false
    /// UI tests: how many times the number's slot was drawn empty on a page he can see, with page numbers on
    /// in a paged layout: neither the number nor "Counting pages…" (gatefold#262). Never set outside UI tests.
    var slotBlankProbe = 0
    /// UI tests: display frames an unfold's leaf stood risen, waiting on its spread (gatefold#302).
    var leafStoodFramesProbe = 0
    /// UI tests: the leaves a change of posture has played over the page, the unfold's and the fold's.
    var postureLeavesProbe = 0
    /// UI tests: display frames, from a turn of the device until its reflow is shown, that showed a page other than
    /// whole: a picture cut off, short of the page or out of its own proportions, a leaf over it, or the page itself
    /// mid-layout ("3 broken (cover squeezed, leaf)", gatefold#537). Never set outside UI tests.
    var turnFramesProbe = ""
    /// UI tests: the frames of his last swipe whose turn waited for Readium, and their verdict
    /// (`DeferredSwipeFrames`): "whole; ..." or "not whole; ...". Never set outside UI tests.
    var deferredSwipeProbe = ""
    /// UI tests: a jump has arrived under its veil (`ReaderHostController.holdVeilAfterArrivalForTest`).
    var veilArrivedProbe = false
    /// UI tests: the fold's leaf (`UnfoldLeaf`) is on screen.
    @ObservationIgnored var foldLeafUp = false
    /// UI tests: reflows that found their page loaded anew (the chapter thrown away and reloaded; gatefold#302).
    var reflowFreshPagesProbe = 0
    /// UI tests: counters that stopped answering and were replaced by fresh ones (gatefold#378).
    var countersReplacedProbe = 0
    /// UI tests: times the 12 s reflow watchdog showed the page as it was, its restore unsettled (gatefold#366).
    var shownUnsettledProbe = 0
    /// UI tests only: the latest reflow's number and how far it has got ("3 reflowing", "3 placed", then
    /// "3 settled" once its page is fully shown, its cover faded or its swing played; a restore that gave way
    /// to his move counts as settled when its page starts showing), so a test can let a reflow settle before
    /// its next touch (gatefold#175). Never set outside UI tests.
    var reflowProbe = ""
    /// UI tests only: "<number> <ms>", how long the latest settled reflow kept its page from him, from its start to its
    /// page shown (`reader.reflowShown`), by the app's own clock rather than a test's reads.
    var reflowShownProbe = ""
    @ObservationIgnored private var reflowBegan = ContinuousClock.now
    /// The last count ended by itself with chapters it couldn't count; cleared when a count starts.
    private(set) var countGaveUp = false
    private var lastGeometry: (href: String, geometry: ScreenPageGeometry)?
    private static let sharedPageStore: ScreenPageStore = {
        let directory = URL.cachesDirectory.appending(path: "ScreenPages", directoryHint: .isDirectory)
        // A clean start (`-GatefoldReset`) counts every book again.
        if LaunchOptions.resetState { try? FileManager.default.removeItem(at: directory) }
        return ScreenPageStore(directory: directory)
    }()
    /// Where this reader keeps the book's screen-page counts; tests give each reader its own.
    @ObservationIgnored var pageStore: ScreenPageStore = ReaderModel.sharedPageStore

    /// What the book's pages are cut by now; nil in scroll, which has no pages.
    var screenLayout: ScreenPageLayout? {
        let prefs = preferences
        guard prefs.pageTurn != .scroll, !readingOrderHrefs.isEmpty else { return nil }
        let epub = Self.epubPreferences(prefs, theme: theme, columns: layout.columns, viewWidth: layout.pageFrame.width)
        return ScreenPageLayout(width: layout.pageFrame.width, height: layout.pageFrame.height,
                                columnsPerScreen: layout.columns == .two && isReflowable ? 2 : 1, fontScale: prefs.fontScale,
                                lineHeight: epub.lineHeight ?? 0, margins: appliedPageMargins ?? epub.pageMargins ?? 1,
                                font: prefs.font.rawValue, justify: prefs.justify)
    }

    /// The page a place in the book falls on, once its chapter and those before it are counted.
    func screenPage(atTotal total: Double) -> Int? {
        guard let map = screenPages, let index = resourceStarts.lastIndex(where: { $0 <= total }), index < readingOrderHrefs.count else { return nil }
        let start = resourceStarts[index]
        let end = index + 1 < resourceStarts.count ? resourceStarts[index + 1] : 1
        return map.number(href: readingOrderHrefs[index], progression: end > start ? (total - start) / (end - start) : 0)
    }

    /// Pages from one place to another: screen pages once counted, Readium's positions until then.
    func pagesBetween(_ from: Double, _ to: Double) -> Int? {
        if let counted = countedPagesBetween(from, to) { return counted }
        guard chapterMap.positionCount > 1 else { return nil }
        return chapterMap.page(at: to) - chapterMap.page(at: from)
    }

    /// Pages from one place to another on counted screen pages only: nil until both chapters are counted.
    func countedPagesBetween(_ from: Double, _ to: Double) -> Int? {
        guard let a = (from == totalProgression ? screenNumbers?.compactMap({ $0 }).first : nil) ?? screenPage(atTotal: from),
              let b = screenPage(atTotal: to) else { return nil }
        return b - a
    }

    /// Numbers the screen in view. A new layout (size, spread, type) starts from its own kept counts,
    /// or none, and counts the rest behind the page; `recount` restarts that after a reflow stopped it.
    func refreshScreenNumbers(recount: Bool = false) async {
        guard !isClosed, let key = screenLayout else {
            if screenPages != nil { page?.stopCounting() }
            screenPages = nil; screenNumbers = nil; lastGeometry = nil
            return
        }
        if screenPages?.layout != key {
            screenPages = pageStore.load(book: bookID, layout: key, readingOrder: readingOrderHrefs)
            // A fixed-layout book's files are its pages: numbered at once. Laid out to be counted, a pair never settled.
            if !isReflowable { readingOrderHrefs.forEach { screenPages?.record(href: $0, columns: 1) } }
            screenNumbers = nil
            lastGeometry = nil
            // A new layout's count owes nothing to the last one's.
            countGaveUp = false
            countMoved()
            startCounting()
        } else if recount {
            startCounting()
        }
        // Mid-reflow the web view is between layouts; the reflow's end numbers the page.
        guard keeper.reflowing == nil, let (href, geometry) = await page?.screenGeometry(), screenLayout == key, screenPages?.layout == key else { return }
        // The chapter in view counts too, from its layout once that has its load, its stylesheets and its fonts
        // (`ReaderPage.layoutSettled`), looked at again then: a web view measured before they came reads short, however
        // many looks agree, and two looks 200 ms apart kept that short count for the layout.
        var looked = geometry
        if screenPages?.pages(of: href) == nil, geometry.isClean, await page?.layoutSettled(within: LastResort.settleLimit) == true,
           let (again, settled) = await page?.screenGeometry(), again == href, settled.isClean,
           keeper.reflowing == nil, screenPages?.layout == key {
            screenPages?.record(href: href, geometry: settled)
            if let map = screenPages { pageStore.save(map) }
            looked = settled
        }
        guard screenPages?.layout == key else { return }
        lastGeometry = (href, looked)
        screenNumbers = isReflowable ? screenPages?.screen(href: href, geometry: looked) : fixedNumbers(from: href)
        // A count kept from before, or the chapter in view just counted, can be the last piece the slip needed.
        recountAheadSlip()
        if screenNumbers == nil {
            readerLog.debug("pages: no number yet for \(href, privacy: .public): \(self.screenPages?.uncounted.count ?? -1, privacy: .public) uncounted, clean \(geometry.isClean, privacy: .public), this chapter \(self.screenPages?.pages(of: href).map(String.init) ?? "nil", privacy: .public)")
        }
    }

    /// A fixed-layout book's numbers: each page on screen its own. A page alone where two fit, such as a cover,
    /// stands between the two places a number goes, and has none.
    private func fixedNumbers(from href: String) -> [Int?]? {
        guard let first = screenPages?.number(href: href, progression: 0) else { return nil }
        guard layout.columns == .two else { return [first] }
        return host?.pagesOnScreen == 2 ? [first, first + 1] : [nil, nil]
    }

    private func startCounting() {
        // Never during a reflow: a second web view loading then holds up the reflow's own look at the
        // page and loses his place (a posture change on the Duo). The reflow's end starts it.
        guard pageReady, reopenPicture == nil, keeper.reflowing == nil,
              let map = screenPages, !map.uncounted.isEmpty else { return }
        // Held, not stalled: the slot keeps saying "Counting pages…" (never blank) until he closes it.
        guard !tuning else { countHeldForTuning = true; stallTimer?.cancel(); stallTimer = nil; countStalled = false; return }
        let key = map.layout
        countGaveUp = false
        countMoved()
        page?.countPages(map.uncounted, record: { [weak self] href, columns in
            guard let self, self.screenPages?.layout == key else { return }
            self.countMoved()
            // The page is the truth: a chapter it already counted itself (his own, as it showed) keeps its
            // count, whichever chapter he's in by the time the counter's figure arrives.
            if let kept = self.screenPages?.columns[href] {
                if kept != columns {
                    readerLog.error("pages: counter disagrees with the page on \(href, privacy: .public): \(columns, privacy: .public) against \(kept, privacy: .public); the page's kept")
                }
                self.recountAheadSlip()
                return
            }
            self.screenPages?.record(href: href, columns: columns)
            if let map = self.screenPages { self.pageStore.save(map) }
            if let (here, geometry) = self.lastGeometry {
                self.screenNumbers = self.screenPages?.screen(href: here, geometry: geometry)
                self.recountAheadSlip()
            } else {
                // No look at the page has landed yet (a reopen's picture swapping out, a reflow ending as
                // the count began): take one, or a finished count never shows its number.
                Task { await self.refreshScreenNumbers() }
            }
        }, finished: { [weak self] in
            guard let self, self.screenPages?.layout == key else { return }
            self.countGaveUp = self.screenPages?.uncounted.isEmpty == false
            if self.countGaveUp {
                readerLog.error("pages: count ended with \(self.screenPages?.uncounted.count ?? 0, privacy: .public) chapters uncounted; no number this time")
            }
        })
    }

    // MARK: Loading

    func load() async {
        guard !loadStarted else { activate(); return }
        loadStarted = true
        if !isWarming { OpenHoldWatch.asked() }
        // Everything below reads the page: it starts with the host, as when the host came with the reader.
        if makeHost != nil {
            await withCheckedContinuation { hostWaiters.append($0) }
            guard !isClosed else { return }
        }
        // Every open has the same bound on its cover, the placeholder's or a reopen's picture (which
        // has no placeholder behind it): a page that hasn't shown by then is forced, counted in looks.
        // Only looks while he has the book open count: a book warming behind the shelf has no cover he
        // can see, and forcing it there would show him its unsettled page when he taps it.
        Task { [weak self] in
            var looks = 0
            while looks < Self.coverLooks {
                guard let model = self, !model.pageReady, !model.isClosed else { return }
                if !model.isWarming { looks += 1 }
                _ = consume model
                try? await Task.sleep(for: .milliseconds(50))
            }
            self?.forceReady()
        }
        let positions = (try? await publication.positionsByReadingOrder().get()) ?? []
        let count = positions.reduce(0) { $0 + $1.count }
        readerLog.notice("open: positions after \(Date().timeIntervalSince(self.openedAt), privacy: .public) s; location \(self.page?.currentLocation != nil, privacy: .public)")
        var starts: [String: Double] = [:]
        for (i, link) in publication.readingOrder.enumerated() where i < positions.count {
            starts[link.url().removingFragment().string] = positions[i].first?.locations.totalProgression ?? 0
        }
        let tocLinks = (try? await publication.tableOfContents().get()) ?? []
        var entries: [TOCEntry] = []
        func walk(_ links: [ReadiumShared.Link], level: Int) {
            for link in links {
                let key = link.url().removingFragment().string
                entries.append(TOCEntry(id: entries.count, title: link.title ?? "Untitled", level: level, link: link, progression: starts[key] ?? 0))
                walk(link.children, level: level + 1)
            }
        }
        walk(tocLinks, level: 0)
        readerLog.notice("open: toc after \(Date().timeIntervalSince(self.openedAt), privacy: .public) s")
        let raw = entries.map { ContentsIndex.Entry(title: $0.title, href: $0.link.url().removingFragment().string, fragment: $0.link.url().fragment, level: $0.level) }
        // Contents start at chapter one, with human titles; the licence marks where the story ends.
        let kept = ContentsCleaner.clean(raw, bookTitle: fullTitle)
        toc = kept.enumerated().map { i, k in
            let e = entries[k.index]
            return TOCEntry(id: i, title: k.title, level: k.level, link: e.link, progression: e.progression, placedInFile: e.placedInFile)
        }
        if toc.isEmpty { toc = entries }
        if let count = LaunchOptions.syntheticContents { toc = Self.synthetic(toc, count: count) }
        readerLog.notice("open: cleaned after \(Date().timeIntervalSince(self.openedAt), privacy: .public) s")
        storyEnd = BookEnd.backMatter(in: raw)
        readingOrderHrefs = publication.readingOrder.map { $0.url().removingFragment().string }
        resourceStarts = readingOrderHrefs.map { starts[$0] ?? 0 }
        Task { await refreshScreenNumbers() }
        contents = ContentsIndex(
            entries: toc.map { .init(title: $0.title, href: $0.link.url().removingFragment().string, fragment: $0.link.url().fragment, level: $0.level) },
            readingOrder: readingOrderHrefs
        )
        mapper = await BookPositions.mapper(for: publication)
        if let mapper { Task { await highlights.start(model: self, mapper: mapper) } }
        readerLog.notice("open: mapper after \(Date().timeIntervalSince(self.openedAt), privacy: .public) s; location \(self.page?.currentLocation != nil, privacy: .public)")
        chapterMap = ChapterMap(chapters: toc.filter { $0.level == 0 }.map { .init(title: $0.title, start: $0.progression) }, positionCount: max(1, count))
        // Chapters that begin partway through a file take their own page, after the page is up.
        Task { [weak self] in await self?.placeFragments(starts: starts, positionCount: max(1, count)) }
        // A place of ours in the front matter is still his place: the InkPad's further one is offered
        // once the page shows, never landed over (build 21).

        // The first page can take seconds to lay out on a cold web view; nothing below means anything
        // until the navigator reports where it is.
        await waitForLocation()
        readerLog.notice("open: location after \(Date().timeIntervalSince(self.openedAt), privacy: .public) s")
        if launchGoTo == nil, let initialLocator {
            // The cover stays up until his words are on screen: Readium's first report can arrive
            // before this finds them, and showing it then showed another page and jumped to his about
            // 10 s later (a cold relaunch with no picture of his page, build 20).
            // A starved host can outlast the cover's bound: then the page is already in view when his
            // words are found, and it stays where it is, with his place offered as a Jump.
            await settle(on: placeOpenedOn() ?? initialLocator, move: moves, offerOnceInView: true)
        }
        openSettling = false
        openSteps[.settled] = Date()
        readerLog.notice("open: settled after \(Date().timeIntervalSince(self.openedAt), privacy: .public) s")
        // A test's launch jump shows its page once, after the jump, not the book's start first.
        if launchGoTo == nil { markReady() }
        if let goTo = launchGoTo, let locator = await publication.locate(progression: goTo) {
            launchJumpInFlight = true
            noteLeftBehind()
            hasMoved = true
            moves += 1
            let jumpMove = moves
            // Sent until the page says it is there: Readium refuses a jump until it is idle, and a
            // web view still loading can take one, open the file's first page and drop the place inside
            // it (CI's Duo opened a jump to 0.993 at 0.938 and stayed; #30). Counted in reads.
            // Landed when the page on screen holds the target's place in its file (`JumpLanding`). A place
            // with no progression in its file can't be checked, so it is sent once and not called landed.
            let target = locator.locations.totalProgression ?? goTo
            let landed: Bool
            // Past the cap. It counts from the first go's return, not its send: into another chapter Readium's go comes
            // back only once the chapter has loaded and Readium has made its own move there, and the cap judges the
            // landing, not the load. Counted from the send, a load that took most of it left the landing no read or
            // resend (run 47221739074, duo-reviewer-rest: the document reached the server 10.6 s late, the go came back
            // with the page on its file's first page, the first look came past the cap, and the jump to 0.993 was
            // finished on 0.938). The load itself isn't bounded here: `stillWanted` is asked only once a go is back.
            // A go Readium refuses doesn't start it: its navigator answers false at once until it is idle (before it has made
            // its spreads, which waits on the book's positions, or while another go or a turn is out), so a jump sent then
            // would spend the cap on that wait (main run 47209166097, ipad-rotate-restore:
            // the taken go came back on its file's first page, the cap ran out 0.44 s later and kept that page; Screenshots
            // run 47274657781 put such a page in an App Store shot).
            // Its limit counts from the first send, taken or not: a go Readium refuses for good never starts the cap, and
            // the reads' beats stretch under load, so the limit is what bounds such a jump in time.
            var capped = false
            var limited = false
            var capAt: ContinuousClock.Instant?
            let cap = landingCap
            let limitAt = ContinuousClock.now + launchJumpLimit
            if let inFile = locator.locations.progression {
                let aim = ReadingAnchor(href: locator.href.string, progression: inFile, text: nil)
                landed = await JumpLanding.land(
                    target: aim,
                    go: { [weak self] in
                        let went = await self?.page?.go(to: locator) == true
                        if went, capAt == nil { capAt = ContinuousClock.now + cap }
                        return went
                    },
                    visible: { [weak self] in await self?.page?.pageRange() },
                    // Where the page is: Readium's report, or the scroll view when it shows the jump's page and Readium's
                    // report hasn't caught up (main run 46790996619, duo-position-rest: the page at 4660 of 32154 pt for
                    // 15 s while Readium stayed on the cover's file, and the jump never ended). The screen is what he sees.
                    reported: { [weak self] in self?.reportOrScreen(locator) },
                    // A turn of his ends it: a page forced into view while the jump still reads as loading
                    // takes his tap, and a resend then put the page back over his turn (CI's Duo at c57dfcd).
                    // So does the cap: past it the landing is finished from the screen.
                    stillWanted: { [weak self] in
                        guard let self, self.moves == jumpMove, !self.isClosed else { return false }
                        if let capAt, ContinuousClock.now >= capAt { capped = true; return false }
                        if ContinuousClock.now >= limitAt { limited = true; return false }
                        return true
                    },
                    beat: jumpBeat)
            } else {
                await page?.go(to: locator)
                landed = false
            }
            // Landed by the screen while Readium's report still names another page.
            let byScreen = landed && readiumBehindScreen(locator)
            launchJumpEnd = landed ? byScreen ? .landedOnScreen : .landed : capped ? .capped : limited ? .limited
                : locator.locations.progression == nil ? .sentOnce : .outOfReads
            readerLog.notice("open: the launch jump to \(target, privacy: .public) \(landed ? byScreen ? "landed on the screen (Readium's report not caught up)" : "landed" : capped ? "wasn't judged done by its \(self.landingCap) cap" : limited ? "wasn't taken by Readium within its \(self.launchJumpLimit) limit from its first send" : locator.locations.progression == nil ? "was sent once (no place in its file to check)" : "ran out of reads", privacy: .public) at \(self.page?.currentLocation?.locations.totalProgression ?? -1, privacy: .public)")
            launchJumpInFlight = false
            // The jump is one move, kept where it ended: Readium's reports on the way (its file's first page)
            // were not places, and a report can't be counted on after it (gatefold#83).
            // It is his move even if a reflow ended while it was on its way and marked reports as layout.
            layoutOnly = false
            if moves != jumpMove {
                // He moved while the jump was on its way (its reports were dropped): his page is the place.
                if let here = page?.currentLocation { await locationDidChange(here) }
            } else if landed, !byScreen {
                if let here = page?.currentLocation { await locationDidChange(here) }
            } else if capped || limited, let shown = placeAsShown(naming: locator) {
                // Not judged done by the cap, and the screen shows another page: that page is the place, as he sees it, and
                // the cover lifts on it. Its write is named the cap's, not a move of his: he never moved there.
                readerLog.notice("open: the launch jump finished from the screen at its \(capped ? "cap" : "limit", privacy: .public): the scroll view shows \(Self.placeTag(shown), privacy: .public), not the jump's \(Self.placeTag(locator), privacy: .public)")
                await locationDidChange(shown, placeOnly: true, writtenAs: "the launch jump's cap, as the screen shows it")
            } else {
                // Not landed (the page never showed it, or Readium's own report never caught up), or landed on the screen
                // ahead of Readium's report: the place kept is where he was sent, never the file start it passed through.
                // Only the place: the running head and the end check stay with what Readium names until it reports again.
                owedJumpTarget = (locator, jumpMove)
                await locationDidChange(locator, placeOnly: true)
                if !placeOwed { owedJumpTarget = nil }
            }
        }
        launchJumpOwed = false
        // A book about to land on the InkPad's place takes its first place there, not on the cover.
        if !awaitingLanding {
            try? await Task.sleep(for: .milliseconds(300))
            await captureAnchor()
            markReady()
        }
        // A book landing on the InkPad's place lands before it shows, warm or not.
        var checked = false
        if awaitingLanding {
            await checkRemote()
            checked = true
            // Landed (or there was nowhere to land): show the page.
            awaitingLanding = false
            openSteps[.settled] = Date()
            markReady()
        }
        await untilActive()
        guard !isClosed else { return }
        app.library.noteSession(bookID)
        if !checked { await checkRemote() }
    }

    /// The first page has painted: the cover placeholder cross-fades to it.
    /// Tests: the open's reveal was held (`LaunchOptions.holdOpenReveal`), logged once.
    private var revealHeldForTest = false
    /// Unit tests: the page stays under its opening cover until `forceReady()`.
    @ObservationIgnored var holdsRevealForTest = false

    private func markReady() {
        guard !pageReady, !awaitingLanding, !revealing, !openSettling, page?.currentLocation != nil else { return }
        guard !LaunchOptions.holdOpenReveal, !holdsRevealForTest else {
            if !revealHeldForTest { readerLog.notice("open: the reveal held, for the test (GatefoldHoldOpenReveal)") }
            revealHeldForTest = true
            return
        }
        revealing = true
        Task {
            // A reflow under way when the page is ready (an iPad opened in landscape lays out upright
            // first, then turns) is still moving the spread under its cover, a picture that can be half
            // painted: the page shows once it has placed his words. Counted in looks.
            var looks = 0
            while keeper.reflowing != nil, looks < Self.revealLooks, !isClosed {
                looks += 1
                try? await Task.sleep(for: .milliseconds(50))
            }
            await host?.waitForReadyPage(why: "the open's reveal")
            // The cover stays until Readium has finished loading the page it reports (its spinner).
            let held = Date()
            // Checked often, and a page Readium would hold back after it has scrolled into place is
            // shown as soon as it has painted (`unveilPlacedPages`).
            // Waited out in looks, however long the chapter takes: the cover gave up after 8 s and
            // showed a blank page and a spinner on a slow device (#38).
            await host?.waitWhileLoading()
            if openSteps[.loaded] == nil { openSteps[.loaded] = Date() }
            readerLog.notice("open: Readium's loading held \(Date().timeIntervalSince(held), privacy: .public) s (asked \(Date().timeIntervalSince(self.askedAt), privacy: .public) s ago)")
            guard !pageReady, !isClosed else { revealing = false; return }
            Task { [weak self] in await self?.host?.logTypography() }
            await holdForOpenPlace()
            // A restore still hiding the page (an iPad opened on its side lays out upright first, then turns) keeps
            // the cover up until it has laid the page out and shown it: lifted sooner, the cover gave way to paper and
            // the loading sign, then the page (gatefold#964). Its own uncovering ends the wait; the cap below still
            // lifts the cover if it never comes.
            let heldForRestore = Date()
            await host?.untilPageUncovered()
            let heldMs = Int(Date().timeIntervalSince(heldForRestore) * 1000)
            if heldMs > 0 {
                readerLog.notice("open: the cover held \(heldMs, privacy: .public) ms for the restore to show the page\(self.pageReady ? "; it lifted at its cap meanwhile" : "", privacy: .public)")
            }
            revealing = false
            guard !pageReady, !isClosed else { return }
            let webView = host?.navigator.firstSpreadWebView?.rawValue
            readerLog.notice("first page ready after \(Date().timeIntervalSince(self.isWarming ? self.openedAt : self.askedAt), privacy: .public) s\(self.isWarming ? " (behind the shelf)" : "", privacy: .public); its web view \(self.host?.firstSpreadWarmth ?? "unknown", privacy: .public)")
            host?.markWarmthForTest()
            reportOpen(forced: false, webView: webView)
            showPage()
        }
    }
    private var revealing = false
    /// What an open's times count from: his tap, or, still behind the shelf, the open itself.
    private var openStart: Date { isWarming ? openedAt : askedAt }
    /// The reader named the open's first place (`GatefoldTelemetry.OpenStep.location`).
    func openNamedAPlace() { if openSteps[.location] == nil { openSteps[.location] = Date() } }
    private func reportOpen(forced: Bool, webView: String?) {
        guard GatefoldTelemetry.shared.sends(from: openStart) else { return }
        GatefoldTelemetry.shared.capture("gatefold_open", properties: GatefoldTelemetry.openProperties(
            msToFirstPage: Int(Date().timeIntervalSince(openStart) * 1000), behindShelf: isWarming, forced: forced,
            webView: webView, steps: openStepTimes(from: openStart)))
    }
    private func openStepTimes(from start: Date) -> [GatefoldTelemetry.OpenStep: Int] {
        var at = openSteps
        at[.book] = openedAt
        return GatefoldTelemetry.OpenStep.times(at, from: start)
    }
    /// The Cloud place's page, to load behind this one once the first page has shown (`showPage`).
    @ObservationIgnored private var standbyOwed: Locator?
    /// Loads the page an offer would land on behind this one, so the tap only swaps it in. Never while the opening
    /// cover is up: loaded beside the first page, it raced it for the web views, and on CI's iPad every first open
    /// with the Cloud ahead showed only by the cover's forced reveal (13 to 28 s after the tap), and at 55344d8 both
    /// pages were still loading 52 s after it. Like the page count, it waits until the first page is up.
    private func prepareStandbyOnceShown(_ locator: Locator) {
        // Nor behind the shelf: it loads at his tap (`activate`).
        guard pageReady, !isWarming else { standbyOwed = locator; return }
        standbyOwed = nil
        page?.prepareStandby(at: locator)
    }
    /// A saved place not yet settled on: from init until load() has settled the page on his words,
    /// nothing but the placeholder's bounded `forceReady` reveals the page.
    @ObservationIgnored private var openSettling = false
    /// Looks (one check every 50 ms) the reveal waits for the open's settle or a reflow before showing
    /// anyway: 60, about 3 s. The settle itself is bounded at 4 rounds of two page reads; this only
    /// bounds a page whose reads never come back.
    static let revealLooks = 60
    /// Looks (one every 50 ms) the cover waits for a reopen's own place to be put on screen: 900, about 45 s.
    /// Past it the page shows as it is and a place with his words is offered, as before (gatefold#310).
    static let openPlaceLooks = 900
    /// This reader's bound, `openPlaceLooks` unless a test sets a shorter one to reach the fallback past it.
    @ObservationIgnored var openPlaceBound = ReaderModel.openPlaceLooks
    /// The reader opened on a saved place (his, or the Cloud's), not a book's first open.
    @ObservationIgnored private var openedOnSavedPlace = false
    /// The open's saved place is still to be put on screen: its settle on his words, or the restore of a reflow
    /// begun as it opened, hasn't landed, and he hasn't moved.
    private var openPlaceOwed: Bool {
        guard openedOnSavedPlace, hisMoves == 0, !touchedSinceLocation, !isClosed else { return false }
        return openSettling || openSettleGoing || keeper.reflowing != nil || barePutBackGoing
    }
    /// The cover's own put-back of a bare place is under way (`putBackBarePlaceUnderCover`).
    @ObservationIgnored private var barePutBackGoing = false

    /// A place with no words is put back only by a reflow's restore (gatefold#250), and a reopen may run none:
    /// on #341's iPad the page opened on its file's first page, no reflow came, and it showed there. So while the
    /// cover holds, with no reflow going, the page is read and, if his place is off screen, moved to it, once.
    /// Never once the page is in view: then a place found late is not moved to.
    func putBackBarePlaceUnderCover() {
        guard openedOnBarePlace != nil, keeper.reflowing == nil, !barePutBackGoing, !pageReady, let page else { return }
        barePutBackGoing = true
        Task { [weak self] in
            // The page's own columns, both ends (gatefold#780): `visibleRange` starts at Readium's named place, and with
            // Readium naming the file's start and an end read on his spread, a page at the start passed as on his place.
            let first = await Self.ownRange(of: page)
            guard let self else { return }
            defer { self.barePutBackGoing = false }
            guard let first, !self.pageReady, !self.isClosed, self.keeper.reflowing == nil,
                  let (anchor, bare) = self.openPlaceToReapply(visible: first, underCover: true) else { return }
            // As the restore's put-back (gatefold#250): a jump made while the book still loads can land short, so
            // up to 3 tries, each read back; a reflow begun meanwhile takes over, and a page in view is never moved.
            var landed = false, tries = 0
            while tries < 3, !landed, !self.pageReady, !self.isClosed, self.keeper.reflowing == nil {
                tries += 1
                _ = await page.go(to: bare)
                try? await Task.sleep(for: .milliseconds(160))
                landed = await Self.ownRange(of: page)?.contains(anchor) == true
            }
            // The cover lifts on a loaded page, never a spinner (#38).
            await self.host?.waitWhileLoading()
            readerLog.notice("open: the bare place \(landed ? "put back" : "not reached", privacy: .public) under the cover in \(tries, privacy: .public) tries, no reflow having come")
        }
    }

    /// What the page itself shows, both ends from its own columns (`pageRange`); Readium's named place and the page's
    /// end (`visibleRange`) only when its columns can't be read. A bare place is judged by it (gatefold#780).
    static func ownRange(of page: ReaderPage) async -> VisibleRange? {
        if let own = await page.pageRange() { return own }
        return await page.visibleRange()
    }

    /// The cover stays while a reopen's place is still owed (gatefold#310). On CI's starved iPad, Readium put a
    /// reopen on its file's first page while the chapter loaded, and the page then answered no script for over
    /// 14 s. Shown then, it was the wrong page, and his place could only be offered or put back under his eyes.
    /// HX ruling: a longer cover beats a wrong page. Build 21's rule (a place found once the page is in view is
    /// offered, never moved to) still holds, but only past this bound. Counted in looks, never seconds.
    /// A turn he asks of the reopen picture ends the hold, as it ends the picture's own wait in `showPage`.
    /// UI tests only: when `holdOpeningCover`'s hold ends, set by whichever reveal (ready or forced) reached it first;
    /// the other waits for the same end.
    @ObservationIgnored private var openCoverHeldUntil: Date?

    private func holdForOpenPlace() async {
        if let hold = LaunchOptions.holdOpeningCover {
            let until = openCoverHeldUntil ?? Date().addingTimeInterval(hold)
            if openCoverHeldUntil == nil {
                openCoverHeldUntil = until
                readerLog.notice("UI test: the open's cover is held \(hold, privacy: .public) s more (GatefoldHoldOpeningCover)")
            }
            let left = until.timeIntervalSinceNow
            if left > 0 { try? await Task.sleep(for: .seconds(left)) }
        }
        putBackBarePlaceUnderCover()
        // A turn asked of the reopen picture waits for his place too: it is a turn from his page (gatefold#140).
        guard openPlaceOwed else { return }
        var looks = 0
        while openPlaceOwed, looks < openPlaceBound { looks += 1; try? await Task.sleep(for: .milliseconds(50)) }
        let why = openPlaceOwed ? "still owed; shown as it is" : "placed"
        readerLog.notice("open: the cover held \(looks, privacy: .public) looks for the reopen's place (\(why, privacy: .public))")
    }
    /// How long Catch up, taken over the opening cover, waits for the first page to show, in looks: past
    /// the cover's own worst case (its 11.5 s, `revealLooks`, then a load waited out over up to 1200 looks
    /// that each take longer than 50 ms), so on a starved host it never lands into a page still loading.
    static let catchUpReadyLooks = 6000
    /// Looks (one every 50 ms) any open keeps its cover before the page is forced: 230, about 11.5 s,
    /// the placeholder's own timeout. A UI test may set another cap (`LaunchOptions.coverCapSeconds`).
    static var coverLooks: Int { LaunchOptions.coverCapSeconds.map { Int(($0 * 20).rounded()) } ?? 230 }
    /// Looks (one every 50 ms) a reopen's picture of his page waits for the open's settle: 900, about 45 s.
    /// The picture is his page, so waiting costs nothing he can see; the settle ends long before on a
    /// device (29 s on CI's starved Duo).
    static let pictureSettleLooks = 900
    /// Looks (one every 50 ms) the cover's forced reveal waits for a test's launch jump still on its way: 900,
    /// about 45 s. The jump ends itself in reads (`JumpLanding`); this only bounds one whose page never answers.
    static let launchJumpLooks = 900
    /// Whether the web view's own scroll view shows `place`'s page now: false when it can't be read (a reflow or a load).
    private func screenShows(_ place: Locator) -> Bool {
        guard keeper.reflowing == nil, let screen = page?.screenNow(), let progression = place.locations.progression,
              ScreenPageGeometry.document(screen.path, isChapter: place.href.string) else { return false }
        if let down = screen.down { return down.shows(progression) }
        return ScreenPageGeometry.shows(progression: progression, scrollWidth: screen.scrollWidth,
                                        scrollLeft: screen.scrollLeft, viewportWidth: screen.viewportWidth)
    }

    /// Readium's report is behind the screen: the web view's own scroll view shows `target`'s page, and Readium's report
    /// names another page (one it hasn't caught up from). What he sees is the page, so a landing judged by Readium's
    /// report alone waited on it, resent the jump and kept the report's page (main run 46790996619: a launch jump shown at
    /// 4660 of 32154 pt for 15 s while Readium stayed on the cover's file).
    private func readiumBehindScreen(_ target: Locator) -> Bool {
        guard screenShows(target) else { return false }
        return !(page?.currentLocation.map(screenShows) ?? false)
    }

    /// The page the scroll view shows `target` on, with the screen's first words, read off the page at the moment it is
    /// kept: its place is the read's own (the page's start, as Readium names a page once its report catches up), never
    /// the entry's place inside the page. A place write carries the screen's words or doesn't write: #913's head on
    /// ipad-place-rest (run 46848609081) kept CHAPTER XL at 0.779565, the entry's own place on the page starting 0.777778,
    /// with no words, and the reopen restored a bare place off screen at the file's start. Nil when the words can't be
    /// read on that page.
    private func screensWords(_ target: Locator) async -> Locator? {
        guard let words = await page?.wordsOnPage(), words.text.highlight?.isEmpty == false,
              screenShows(words), screenShows(target) else { return nil }
        return words
    }

    /// Where the page is, for a jump's landing (`JumpLanding.land`'s `reported`): Readium's report, or `target` itself
    /// when the scroll view shows it and Readium's report is behind (`readiumBehindScreen`). The screen rule, one for
    /// every jump that waits on Readium's report: the launch jump, a contents jump inside its file and Back.
    private func reportOrScreen(_ target: Locator) -> ReadingAnchor? {
        if readiumBehindScreen(target), let inFile = target.locations.progression {
            return ReadingAnchor(href: target.href.string, progression: inFile, text: nil)
        }
        return page?.currentLocation.map { ReadingAnchor(href: $0.href.string, progression: $0.locations.progression ?? 0, text: nil) }
    }

    /// How long a test's launch jump may take to be judged done before it is finished from the screen and says why: 15 s,
    /// as the reflow's cover waits for his words (gatefold#868), counted from the return of the first go Readium takes
    /// (its load isn't counted). Past it the page shown stays shown, and the cover lifts. The launch jump's alone, with `launchJumpLimit`: a
    /// contents jump and Back have no clock, and read and resend within `JumpLanding`'s budget.
    @ObservationIgnored var landingCap: Duration = .seconds(15)
    /// How long a test's launch jump may run from its first send, whether or not Readium ever takes a go. Its cap counts
    /// only from a go Readium takes, so a go refused for good would otherwise hold the open on `JumpLanding`'s reads,
    /// whose beats stretch under load. 65 s: about 1.5 times the longest a jump that lands may take, measured on main's
    /// launch jumps (#987): refused for up to 11.3 s, its taken go held by a load for up to 16.4 s, then the 15 s cap.
    @ObservationIgnored var launchJumpLimit: Duration = .seconds(65)
    /// How a test's launch jump ended; its log line says so too.
    enum LaunchJumpEnd: Equatable { case landed, landedOnScreen, capped, limited, outOfReads, sentOnce }
    @ObservationIgnored private(set) var launchJumpEnd: LaunchJumpEnd?

    /// The cover gives way to the page. A reopen's picture of the page stays over it a moment longer,
    /// while the running head and footer come up beneath, then goes at once: the two are the same
    /// page, so nothing moves.
    @discardableResult
    func queueReopenTurn(forward: Bool) -> Bool {
        let kept = app.queueReopenTurn(forward: forward)
        if kept { movesAtQueuedTurn = hisMoves }
        return kept
    }
    /// His moves when he asked the picture for a turn. One made since, with the controls over the picture, is where he
    /// went instead, and that turn would move him off it (gatefold#237).
    @ObservationIgnored private var movesAtQueuedTurn = 0

    /// The picture was made for this launch from one in another paper or window: never pixel for
    /// pixel the live page, so it fades.
    var reopenAdapted = false

    /// The count gave up waiting for the reopen's picture: the picture's lift counts the book instead.
    @ObservationIgnored private var countsWhenPictureLifts = false

    private func showPage(forced: Bool = false) {
        // Shown with no restore under way: nothing pending to put the open's bare place back.
        if keeper.reflowing == nil { openedOnBarePlace = nil }
        if landingGuardPlace != nil { Task { [weak self] in await self?.guardLanding() } }
        withAnimation(.easeOut(duration: 0.3)) { pageReady = true } completion: { [weak self] in
            self?.coverLifted = true
            // Once the cover is off: the next chapter loads beside the page when no count is under way.
            self?.host?.prepareNextChapter()
        }
        host?.resumeIfUncovered(all: true)
        if LaunchOptions.isUITest { host?.notePageWebView() }
        if LaunchOptions.isUITest, !isWarming, let host {
            let restoring = keeper.reflowing != nil, hidden = host.pageHiddenByRestore
            Task { await host.checkLiftedPage(forced: forced, restoring: restoring, hidden: hidden) }
        }
        if LaunchOptions.slowChapterSeconds != nil { BookOpener.slowChaptersArmed.withLock { $0 = true } }
        if LaunchOptions.probeJumps != nil, !jumpProbeRan { jumpProbeRan = true; runJumpProbe() }
        // The open put the page on its place itself, with no restore to check Readium's place as its cover lifted: a
        // load's move Readium never heard of leaves it naming the file's start under his page (App run 46762668411:
        // h-5 shown at 0.154, Readium at 0.0), and the running head, the page number and the Cloud's "here" with it.
        // Checked once the cover has lifted, never before: the cover never waits on it.
        if keeper.reflowing == nil, let page { Task { await page.checkReadiumAtOpenLift() } }
        if anchorPutOff { anchorPutOff = false; Task { await captureAnchor() } }
        if let owed = standbyOwed, !isClosed, !isWarming { standbyOwed = nil; page?.prepareStandby(at: owed) }
        foldOnceSeen()
        page?.keepKeys()
        if reopenPicture == nil {
            pageShownAt = Date()
            // The words as the page comes up, read again: the last report can be from before Readium had loaded the
            // page (a book tapped before its warm page was ready), and the bookmark ribbon and a test's read of the
            // words kept those (gatefold#675). A reopen reads them as its picture lifts, below.
            Task { [weak self] in
                guard let self, !self.isClosed else { return }
                self.refreshBookmarkState(await self.page?.visibleRange())
            }
        }
        // Counting the book's pages waits until the open has settled (the reopen picture gone too), so
        // it never slows the first page.
        Task {
            for _ in 0..<120 where reopenPicture != nil { try? await Task.sleep(for: .milliseconds(250)) }
            // A picture still up (a long settle beneath it) counts the book itself when it lifts.
            guard reopenPicture == nil else { countsWhenPictureLifts = true; return }
            try? await Task.sleep(for: .milliseconds(400))
            await refreshScreenNumbers(recount: true)
        }
        guard reopenPicture != nil else { return }
        Task {
            // Long enough for the page's first paint to be the one that stays (two equal pictures of
            // it in a row); 400 ms here only made the picture stand longer.
            try? await Task.sleep(for: .milliseconds(100))
            if let hold = LaunchOptions.holdReopenPicture {
                readerLog.notice("UI test: the reopen picture is held \(hold, privacy: .public) s (GatefoldHoldReopenPicture)")
                let until = Date().addingTimeInterval(hold)
                while Date() < until, app.reopenQueuedTurn == nil, !isClosed { try? await Task.sleep(for: .milliseconds(50)) }
            }
            await host?.waitForSettledPage(why: "the reopen picture lifts")
            // A reflow under way still moves the page (an iPad relaunched in landscape lays out in
            // portrait first, then rotates): the picture stays until it has placed his words. Build 15
            // lifted it seconds before, onto an empty spread with grey where the right page would be.
            let reflowBudget = Date().addingTimeInterval(12)
            if keeper.reflowing != nil {
                while keeper.reflowing != nil, Date() < reflowBudget, !isClosed { try? await Task.sleep(for: .milliseconds(100)) }
                await host?.waitForSettledPage(why: "the reopen picture lifts after a reflow")
            }
            // The picture is his page: it stays while the open settles, so the settle moves the page beneath
            // it, not in view. A starved Duo forced the page at 27 s, lifted the picture onto the page
            // Readium guessed (306, his was 326), then found his words and could only offer them (#46).
            // Bounded. A turn he asks of the picture waits as well: played from the page Readium guessed, it landed him
            // pages away from his next one (gatefold#140); the leaf he lifted has already answered his finger.
            for _ in 0..<Self.pictureSettleLooks where openSettling && !isClosed {
                try? await Task.sleep(for: .milliseconds(50))
            }
            // The picture never lifts onto a page still loading (#38), nor one the open's settle is moving.
            await host?.waitWhileLoading()
            // A turn asked of the picture: its lifted leaf lands on the live page beneath, then the
            // picture goes. Without a lifted leaf (no leaf to lift), the turn plays on the live page.
            // Asked after a jump still on its way, it is the newer move: it is played where the jump lands.
            // One asked before the jump is dropped below, and holds nothing.
            // Both waited for together: a settle that began its move during the wait for the jump was still moving the page
            // as the picture lifted, or turned the leaf's own turn away (gatefold#66).
            await Self.untilNothingMoves(
                // For a turn, Readium's own work too: it refuses a turn while busy, and his swipe was lost (gatefold#1457).
                settling: { (self.openSettleGoing || self.app.reopenQueuedTurn != nil && self.hisMoves == self.movesAtQueuedTurn
                              && self.host?.navigator.isNavigating == true) && !self.isClosed },
                jumping: { self.app.reopenQueuedTurn != nil && self.host?.jumpUnderWay == true && self.hisMoves == self.movesAtQueuedTurn && !self.isClosed },
                beat: { try? await Task.sleep(for: .milliseconds(50)) })
            // Closed meanwhile: the picture and its turn went with the book.
            guard !isClosed else { return }
            let same = !reopenAdapted && (reopenPageFrame.map { abs($0.minY - layout.pageFrame.minY) < 1 && abs($0.height - layout.pageFrame.height) < 1 && abs($0.width - layout.pageFrame.width) < 1 } ?? true)
            let queued = hisMoves == movesAtQueuedTurn ? app.reopenQueuedTurn : nil
            if queued == nil, app.reopenQueuedTurn != nil { readerLog.notice("reopen: the turn asked of the picture is dropped: he has gone elsewhere since") }
            app.reopenQueuedTurn = nil
            var landed: Bool?
            if let forward = queued, app.reopenCurl.isActive, let host {
                landed = await host.landLiftedTurn(forward: forward, curl: app.reopenCurl)
                readerLog.notice("reopen: landed the lifted \(forward ? "forward" : "back", privacy: .public) turn at \(LaunchClock.sinceLaunch, privacy: .public) s after launch (moved \(landed ?? false, privacy: .public))")
            }
            if same || landed == true {
                reopenPicture = nil
            } else {
                reopenFades = true
                withAnimation(.easeInOut(duration: 0.3)) { reopenPicture = nil }
            }
            app.reopenCurl.reset()
            if countsWhenPictureLifts {
                countsWhenPictureLifts = false
                Task { [weak self] in try? await Task.sleep(for: .milliseconds(400)); await self?.refreshScreenNumbers(recount: true) }
            }
            if landed == true { userTurnedPage() }
            if let forward = queued, landed == nil {
                readerLog.notice("reopen: played the kept \(forward ? "forward" : "back", privacy: .public) turn at \(LaunchClock.sinceLaunch, privacy: .public) s after launch")
                host?.turn(forward: forward)
            }
            pageShownAt = Date()
            if LaunchOptions.isUITest { refreshBookmarkState(await page?.visibleRange()) }
            readerLog.notice("reopen: the live page took the picture's place at \(LaunchClock.sinceLaunch, privacy: .public) s after launch (\(same ? "same layout, swapped" : "laid out differently, faded", privacy: .public))")
        }
    }

    /// Waits, in looks, until neither the open's settle nor a jump of his is moving the page, each look asking both. Each
    /// has its own bound, so a move that never ends can't keep the picture up.
    static func untilNothingMoves(settling: () -> Bool, jumping: () -> Bool, settleLooks: Int = revealLooks, jumpLooks: Int = 240,
                                  beat: () async -> Void) async {
        var settled = 0, jumped = 0
        while true {
            let settle = settled < settleLooks && settling(), jump = jumped < jumpLooks && jumping()
            guard settle || jump else { return }
            if settle { settled += 1 }
            if jump { jumped += 1 }
            await beat()
        }
    }

    /// The cover placeholder's own timeout: a page that never reports in still shows.
    func forceReady() {
        guard !pageReady else { return }
        // UI tests: when the cap first fired, from the open, so a test can hold the cap to its 11.5 s (OpenLiftUITests).
        if LaunchOptions.isUITest { host?.markCoverCapFired(afterMs: Int(Date().timeIntervalSince(openedAt) * 1000)) }
        Task {
            // The open's settle on his words is bounded in rounds; this bounds the wait for it in looks,
            // so a settle whose page never answers can't leave him looking at the cover.
            var looks = 0
            while openSettling, looks < Self.revealLooks, !isClosed {
                looks += 1
                try? await Task.sleep(for: .milliseconds(50))
            }
            // A move the settle has begun finishes behind the cover: shown mid-move, the page jumps.
            // A page still loading isn't forced into view: a blank page and a spinner is no first page.
            // A later round can begin a move while it loads, so both are waited for together.
            looks = 0
            repeat {
                while openSettleGoing, looks < Self.revealLooks, !isClosed {
                    looks += 1
                    try? await Task.sleep(for: .milliseconds(50))
                }
                await host?.waitWhileLoading()
            } while openSettleGoing && looks < Self.revealLooks && !isClosed
            if openSteps[.loaded] == nil { openSteps[.loaded] = Date() }
            // A test's launch jump shows its page once, after the jump, like the open's settle above: forced
            // mid-jump, the page showed where Readium first put it and moved to the jump's place 12 s later,
            // under a test reading its words (gatefold#262: iPad on its side, shown at 0.3003, landed 0.3099).
            looks = 0
            if launchJumpOwed {
                while launchJumpOwed, looks < Self.launchJumpLooks, !isClosed {
                    looks += 1
                    try? await Task.sleep(for: .milliseconds(50))
                }
                // The jump can land with its chapter still loading or a reflow still placing it: shown then, the
                // page moves again. The same bounded waits as `markReady`.
                looks = 0
                while keeper.reflowing != nil, looks < Self.revealLooks, !isClosed {
                    looks += 1
                    try? await Task.sleep(for: .milliseconds(50))
                }
                await host?.waitWhileLoading()
            }
            await holdForOpenPlace()
            guard !pageReady, !isClosed else { return }
            let webView = host?.navigator.firstSpreadWebView?.rawValue
            readerLog.notice("first page forced ready after \(Date().timeIntervalSince(self.openedAt), privacy: .public) s; its web view \(self.host?.firstSpreadWarmth ?? "unknown", privacy: .public)")
            host?.markWarmthForTest()
            reportOpen(forced: true, webView: webView)
            showPage(forced: true)
        }
    }

    /// UI tests only (`LaunchOptions.syntheticContents`): `toc` grown to `count` entries, each chapter followed by
    /// sections a level below it, at its place.
    static func synthetic(_ toc: [TOCEntry], count: Int) -> [TOCEntry] {
        guard !toc.isEmpty, count > toc.count else { return toc }
        let extra = count - toc.count
        var grown: [TOCEntry] = []
        for (i, entry) in toc.enumerated() {
            grown.append(TOCEntry(id: grown.count, title: entry.title, level: entry.level, link: entry.link,
                                  progression: entry.progression, placedInFile: entry.placedInFile))
            let sections = extra / toc.count + (i < extra % toc.count ? 1 : 0)
            for k in 0..<sections {
                grown.append(TOCEntry(id: grown.count, title: "Section \(k + 2)", level: entry.level + 1, link: entry.link,
                                      progression: entry.progression, placedInFile: entry.placedInFile))
            }
        }
        return grown
    }

    /// Moves each contents entry that names a place inside its file (`ch.xhtml#ch8`) from the file's first
    /// page to its own: several chapters in one file otherwise all show that file's first page.
    private func placeFragments(starts: [String: Double], positionCount: Int) async {
        var ends: [String: Double] = [:]
        for (i, href) in readingOrderHrefs.enumerated() {
            ends[href] = i + 1 < readingOrderHrefs.count ? (starts[readingOrderHrefs[i + 1]] ?? 1) : 1
        }
        var files: [String: Data] = [:]
        var placed = toc
        for (i, entry) in toc.enumerated() {
            guard let fragment = entry.link.url().fragment, !fragment.isEmpty else { continue }
            let file = entry.link.url().removingFragment()
            let href = file.string
            guard let start = starts[href], let end = ends[href], end > start else { continue }
            if files[href] == nil {
                guard let data = try? await BookOpener.appReading.withValue(true, operation: { try await publication.get(file)?.read().get() })
                else { continue }
                files[href] = data
            }
            guard !isClosed, let data = files[href], let fraction = FragmentPlace.fraction(of: fragment, in: data) else { continue }
            let progression = FragmentPlace.progression(fileStart: start, fileEnd: end, fraction: fraction)
            placed[i] = TOCEntry(id: entry.id, title: entry.title, level: entry.level, link: entry.link, progression: progression, placedInFile: true)
        }
        guard !isClosed, placed != toc else { return }
        toc = placed
        chapterMap = ChapterMap(chapters: toc.filter { $0.level == 0 }.map { .init(title: $0.title, start: $0.progression) }, positionCount: positionCount)
        readerLog.notice("contents: placed \(placed.filter { $0.link.url().fragment != nil }.count, privacy: .public) chapters inside their files")
    }

    private func waitForLocation() async {
        for _ in 0..<150 where page?.currentLocation == nil {
            try? await Task.sleep(for: .milliseconds(200))
        }
        if location == nil { location = page?.currentLocation }
    }

    /// Ask the other device where it is; offer a jump if it's further ahead. A request that arrives while
    /// one is running (the app coming back to the foreground mid-load) runs once that one ends.
    func checkRemote() async {
        guard !isClosed else { return }
        if checkingRemote {
            recheckRemote = true
            return
        }
        checkingRemote = true
        defer { checkingRemote = false }
        repeat {
            recheckRemote = false
            await checkRemoteOnce()
        } while recheckRemote && !isClosed
    }

    private func checkRemoteOnce() async {
        guard let book = app.library.book(bookID), let remote = await app.library.remotePosition(for: book),
              !isClosed else { return }
        // Our own place coming back is not news, except on a fresh install (a reinstall wipes the
        // shelf but not the Cloud): then it's where to open, and it's ours, never the InkPad's.
        let ours = remote.source == .gatefold
        if ours, openedSnapshot != nil || hasMoved { return }
        let target = await place(of: remote)
        guard !isClosed else { return }
        // A place the Cloud only has as a whole percent compares as one: our own 30.1% reads back as 31%.
        let percentOnly = target.locator == nil
        readerLog.notice("remote check: remote \(target.totalProgression, privacy: .public) here \(self.totalProgression, privacy: .public)")
        guard JumpSuggestion.isAhead(remote: target.totalProgression, percentOnly: percentOnly, local: totalProgression) else { return }
        let aim = landingTarget(remote, at: target.totalProgression)
        // First time this book opens here, the cover still up: there's no place of ours to protect, so
        // just open where the InkPad is, like picking the book up off the nightstand. Only on its exact
        // words: a place the Cloud has as a whole percent can land pages away. Anything else (a place
        // of ours, a percent, a page he can already see) is offered, never landed on: only he moves
        // the place (build 20 moved it under him on a foreground check).
        // A launch jump still to go is a place of this device's, made as the book opened: the newer of it and the
        // Cloud's place, each by its own time, is where the book opens, so an older Cloud place is neither landed on
        // ahead of it nor offered once it has gone (gatefold#1049: one Screenshots pass opened Moby-Dick at the fake
        // Cloud's two-hour-old place, the app's check on becoming active having run before the jump went).
        let owedJump = launchJumpOwed ? launchGoTo.map {
            ProgressSnapshot(totalProgression: $0, updated: openedAt, device: "")
        } : nil
        let jumpIsNewer = owedJump.map { remote.updated <= $0.updated } ?? false
        let landed = ours
            ? SyncSlip.resumed(updated: remote.updated, now: Date())
            : SyncSlip.landed(device: remote.deviceName, updated: remote.updated, now: Date())
        if Self.landsAtOpen(neverOpenedHere: openedSnapshot == nil,
                            exact: target.locator != nil, coverUp: awaitingLanding && !pageReady, moved: hasMoved || jumpIsNewer) {
            readerLog.notice("first open: landing on the Cloud place \(remote.pointer ?? "no pointer", privacy: .public)")
            await land(on: target.locator, progression: target.totalProgression, target: aim, cloud: remote.totalProgression, rememberBack: true)
            guard !isClosed else { return }
            awaitingLanding = false
            markReady()
            if isWarming {
                pendingLanded = (landed, target.locator)
            } else {
                showLanded(landed, underline: target.locator)
            }
            return
        }
        // An earlier offer's place being landed on now settles first: what follows is judged from where it ends.
        if landingLate {
            for _ in 0..<Self.catchUpReadyLooks where landingLate { try? await Task.sleep(for: .milliseconds(50)) }
            guard !isClosed, !(ours && hasMoved),
                  JumpSuggestion.isAhead(remote: target.totalProgression, percentOnly: percentOnly, local: totalProgression) else { return }
        }
        // Come late, onto the book's cover: a picture with no words is no page he is reading (`landsOnItsCover`).
        let late = openedSnapshot == nil && owedJump == nil
            ? target.locator.map { LatePlace(locator: $0, progression: target.totalProgression, aim: aim, cloud: remote.totalProgression, slip: landed) } : nil
        // What an offer compares with, taken first: a turn of his that stops the landing still leaves him the offer.
        let local = owedJump ?? (hasMoved ? app.library.book(bookID)?.localSnapshot : openedSnapshot)
        if let late, pageReady, await landsOnItsCover(late) { return }
        guard !isClosed else { return }
        // Ours on a fresh install, not landed (a percent, or the cover already gone): offered like the
        // InkPad's, never dropped.
        let made = JumpSuggestion.make(
            local: local,
            remote: ProgressSnapshot(totalProgression: target.totalProgression, updated: remote.updated, device: remote.deviceName),
            totalPages: chapterMap.positionCount > 1 ? chapterMap.positionCount : nil,
            remotePercentOnly: percentOnly
        )
        guard let made else { return }
        readerLog.notice("remote ahead: \(remote.pointer ?? "no pointer", privacy: .public) → \(target.locator?.text.highlight ?? "no text", privacy: .private)")
        offersHisPlace = false
        suggestionLocator = target.locator
        suggestionRemote = aim
        suggestionCloud = remote.totalProgression
        withAnimation(Motion.banner) { suggestion = made }
        if let late, !pageReady {
            // Offered over the opening cover, while the first page loads: if that page turns out to be the book's
            // cover, he is taken there after all, unless he has answered the offer or it has folded.
            Task { [weak self] in
                for _ in 0..<Self.catchUpReadyLooks {
                    guard let self, !self.isClosed, self.suggestion == made else { return }
                    if self.pageReady { break }
                    try? await Task.sleep(for: .milliseconds(50))
                }
                _ = await self?.landsOnItsCover(late, offered: made)
            }
        }
        let percent = ReadingPercent.whole(target.totalProgression) - ReadingPercent.whole(totalProgression)
        // A place the Cloud only has as a percent still gets its words: the sentence starting there.
        var passage = target.locator?.text.highlight
        if passage == nil, let found = await sentence(atTotalProgression: target.totalProgression) {
            passage = found.text
            // The words give the jump an exact place to land and a line to underline.
            if suggestionLocator == nil { suggestionLocator = found.locator }
        }
        // Taken, or landed on over the book's cover, while the words were read: no slip for it now.
        guard !isClosed, suggestion == made else { return }
        // The tap should land at once: load the Cloud place's page behind this one, once this one has shown.
        if let locator = suggestionLocator { prepareStandbyOnceShown(locator) }
        // Counted after the awaits above, so a count that finished during them is the one shown.
        let counted = countedPagesBetween(totalProgression, target.totalProgression)
        let pages = counted ?? pagesBetween(totalProgression, target.totalProgression)
        aheadPagesCounted = counted != nil
        aheadSlipParts = (remote.deviceName, percentOnly, percent, remote.updated, passage, pages)
        aheadTab = SyncSlip.tab(device: remote.deviceName, pagesAhead: pages)
        aheadTarget = (target.totalProgression, remote.deviceName)
        slipFolded = false
        showSlip(.ahead(
            device: remote.deviceName,
            pagesAhead: pages,
            approximate: percentOnly,
            percentAhead: percent,
            updated: remote.updated,
            now: Date(),
            passage: passage
        ), kind: .ahead)
    }

    /// Another device's exact place, come after a book never opened here had begun to show.
    private struct LatePlace {
        let locator: Locator
        let progression: Double
        let aim: ReadingPosition?
        let cloud: Double
        let slip: SyncSlip
    }

    /// Takes him to a place that came late, with Back to undo, when the page showing is the book's own cover: a picture
    /// with no words, at the book's start, that nobody has touched since the book opened (gatefold#99). False, with
    /// nothing moved, when he may be reading: a page with words, a page still blank, or any touch, even one that only
    /// brought up the controls, so the place is offered as before. Asked again once the veil has pictured the cover,
    /// right before the page moves. `offered`: the place is up as an offer, which must still stand and goes with the move.
    private func landsOnItsCover(_ late: LatePlace, offered: JumpSuggestion? = nil) async -> Bool {
        guard !landingLate else { return false }
        landingLate = true
        defer { landingLate = false }
        let his = hisSteps
        let untouched = { [weak self] () -> Bool in
            guard let self, !self.isClosed, self.pageReady, !self.isWarming, !self.touchedSinceOpen, !self.hasMoved,
                  self.hisMoves == 0, self.hisSteps == his, !self.chromeVisible, self.keeper.reflowing == nil,
                  // Its swipes read the page without a touch we see.
                  !UIAccessibility.isVoiceOverRunning, self.publication.metadata.layout != .fixed,
                  self.page?.currentLocation.map({ self.isBooksStart($0) }) == true else { return false }
            // An offer that folded was up a while and not taken: he may be looking at the cover.
            return (offered == nil || self.suggestion == offered) && !(self.suggestion != nil && self.slipFolded)
        }
        guard untouched(), await page?.pageIsWordless() == true, untouched() else { return false }
        var went = false
        var back: Int?
        let jump = await veiled(toward: late.locator.href) {
            guard untouched() else { return }
            readerLog.notice("first open: on the book's cover, untouched; landing on the Cloud place that came late")
            back = await self.land(on: late.locator, progression: late.progression, target: late.aim, cloud: late.cloud,
                                   rememberBack: true, publishes: false, hisAtTap: his) {
                went = true
                // Any offer still up goes with the move, an older one too. A turn of his that stops the landing keeps it.
                guard self.suggestion != nil else { return }
                self.offersHisPlace = false
                withAnimation(Motion.banner) { self.suggestion = nil }
                self.hideSlip()
                self.suggestionLocator = nil
                self.suggestionRemote = nil
                self.suggestionCloud = nil
            }
        }
        guard went else {
            // His turn stopped it: the way back it had taken note of goes too, and with it the room kept for the pill.
            if let back, pendingBack?.jump == back { pendingBack = nil }
            return false
        }
        if endedQuietly(jump, back: back) { return true }
        guard !isClosed else { return true }
        publishBack(back)
        showLanded(late.slip, underline: late.locator)
        return true
    }

    /// A place that came late is being weighed or landed on (`landsOnItsCover`): one at a time.
    @ObservationIgnored private var landingLate = false

    /// The first page of the book's first file.
    private func isBooksStart(_ here: Locator) -> Bool {
        guard let first = publication.readingOrder.first else { return false }
        return here.href.string == first.url().removingFragment().string && (here.locations.progression ?? 0) == 0
    }

    /// Whether a Cloud place is landed on rather than offered: a book never opened here, on the Cloud's
    /// exact words, before its first page has shown.
    nonisolated static func landsAtOpen(neverOpenedHere: Bool, exact: Bool, coverUp: Bool, moved: Bool) -> Bool {
        neverOpenedHere && exact && coverUp && !moved
    }

    /// The first words of the sentence at a place in the book, read from the book itself, and a
    /// locator that finds them.
    /// Unit tests: a percent place whose words aren't found (a page with no sentence there), so the landing goes by the
    /// percent alone (`keepPercentLanding`).
    @ObservationIgnored var findsSentences = true

    private func sentence(atTotalProgression total: Double) async -> (text: String, locator: Locator?)? {
        guard findsSentences, let index = resourceStarts.lastIndex(where: { $0 <= total }), index < publication.readingOrder.count else { return nil }
        let start = resourceStarts[index]
        let end = index + 1 < resourceStarts.count ? resourceStarts[index + 1] : 1
        let within = end > start ? (total - start) / (end - start) : 0
        nonisolated(unsafe) let publication = publication
        let link = publication.readingOrder[index]
        guard let found = publication.get(link) else { return nil }
        nonisolated(unsafe) let resource = found
        guard let data = try? await BookOpener.appReading.withValue(true, operation: { try await resource.read().get() }),
              let text = PassageText.sentence(inHTML: String(decoding: data, as: UTF8.self), at: within) else { return nil }
        // Cut at a word's end, so the underline that marks it never stops mid-word.
        let words = WordEdge.complete(highlight: String(text.prefix(60)), after: String(text.dropFirst(60))).highlight
        let locator = await publication.locate(link).map {
            $0.copy(locations: { $0.progression = within; $0.totalProgression = total },
                    text: { $0 = Locator.Text(highlight: words) })
        }
        return (text, locator)
    }

    @ObservationIgnored private var aheadTarget: (progression: Double, device: String)?

    /// Up to `limit` places where `query` occurs, in reading order, each with a little text around it.
    func search(_ query: String, limit: Int) async -> [Locator] {
        await BookOpener.appReading.withValue(true) { await searchReading(query, limit: limit) }
    }

    private func searchReading(_ query: String, limit: Int) async -> [Locator] {
        nonisolated(unsafe) let publication = publication
        guard case let .success(iterator) = await publication.search(query: query) else {
            readerLog.notice("search: this book can't be searched")
            return []
        }
        nonisolated(unsafe) let pages = iterator
        var found: [Locator] = []
        while found.count < limit, !Task.isCancelled, case let .success(collection?) = await pages.next() {
            found += collection.locators
        }
        pages.close()
        return Array(found.prefix(limit))
    }

    /// An ahead slip shown on Readium's positions takes the counted pages once the count reaches the
    /// other device's place, so the slip and its tab say the same number, whichever finished first:
    /// the count or the slip (two launches showed 106 and 91 for one place, gatefold#314).
    private func recountAheadSlip() {
        guard !aheadPagesCounted, slipKind == .ahead, slip != nil, let parts = aheadSlipParts, let aim = aheadTarget,
              let pages = countedPagesBetween(totalProgression, aim.progression) else { return }
        aheadPagesCounted = true
        readerLog.notice("remote ahead: \(pages, privacy: .public) counted pages, \(parts.pages.map(String.init) ?? "none", privacy: .public) before the count")
        guard pages != parts.pages else { return }
        aheadSlipParts?.pages = pages
        slip = .ahead(device: parts.device, pagesAhead: pages, approximate: parts.approximate, percentAhead: parts.percent,
                      updated: parts.updated, now: Date(), passage: parts.passage)
        refreshAheadTab()
    }

    /// The folded tab counts down as the reader catches up, and goes once they're there.
    private func refreshAheadTab() {
        if let own = ownPlaceAim { return refreshOwnPlaceTab(own) }
        guard let aim = aheadTarget, slipKind == .ahead, slip != nil, let pages = pagesBetween(totalProgression, aim.progression) else { return }
        if pages <= 0 {
            aheadTarget = nil
            dismissSuggestion()
            return
        }
        let label = SyncSlip.tab(device: aim.device, pagesAhead: pages)
        if label != aheadTab { aheadTab = label }
    }

    /// His own place's tab does the same, whichever way it lies. Only once he has moved: until then the reader's
    /// progression can still be the saved place itself, not the page he was shown. Nor while a way back is offered: he
    /// followed a link past it, and comes back to it with Back. Until the screens are counted, Readium's positions are
    /// too coarse to say he is there (several screens of large type share one), so only passing it does.
    private func refreshOwnPlaceTab(_ own: (progression: Double, ahead: Bool, steps: Int)) {
        guard slipKind == .ahead, slip != nil, hisSteps != own.steps, pendingBack == nil, !showJumpBack else { return }
        let there = countedPagesBetween(totalProgression, own.progression).map { own.ahead ? $0 <= 0 : $0 >= 0 }
            ?? (own.ahead ? totalProgression >= own.progression : totalProgression <= own.progression)
        guard !there else {
            readerLog.notice("his place on offer: reached by reading, so the offer goes")
            return dismissSuggestion()
        }
        guard let pages = pagesBetween(totalProgression, own.progression), pages != 0 else { return }
        let label = SyncSlip.ownPlaceTab(pagesOn: pages)
        if label != aheadTab { aheadTab = label }
    }

    /// A page turn while the slip is up means "carry on here": it folds into its tab.
    func foldSlip() {
        guard slipKind == .ahead, slip != nil, !slipFolded else { return }
        slipTask?.cancel()
        foldOwed = false
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.4, bounce: 0.15)) { slipFolded = true }
    }

    /// The tab, tapped: the slip opens again with its offer.
    func unfoldSlip() {
        guard slipFolded else { return }
        touchedSinceOpen = true
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.4, bounce: 0.2)) { slipFolded = false }
        foldSlipLater()
    }

    /// Unanswered, the offer folds itself away after a while rather than sitting on the page. The while
    /// counts from when he can see it and answer: an offer made behind the shelf, or under the opening
    /// cover, waits for the tap and the page (`foldOnceSeen`). Made at a warm open's start, it folded about
    /// 10 s later, before a starved iPad's page had shown, and Catch up found only its tab (gatefold#156).
    private func foldSlipLater() {
        slipTask?.cancel()
        guard !isWarming, pageReady else {
            foldOwed = true
            return
        }
        foldOwed = false
        slipTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(self?.offerFoldSecondsForTest ?? LaunchOptions.offerFoldSeconds))
            guard !Task.isCancelled else { return }
            self?.foldSlip()
        }
    }

    /// An offer whose fold waits for him to see it.
    @ObservationIgnored private var foldOwed = false

    /// Unit tests only: this reader's wait before an unanswered offer folds, in place of `LaunchOptions.offerFoldSeconds`,
    /// so a test can wait out the fold without waiting 10 s, and without changing it for tests running beside it.
    @ObservationIgnored var offerFoldSecondsForTest: Double?

    /// He can see the offer now (the book tapped, its page up): its wait before folding starts.
    private func foldOnceSeen() {
        guard foldOwed else { return }
        guard slipKind == .ahead, slip != nil, !slipFolded, !isClosed else { foldOwed = false; return }
        foldSlipLater()
    }

    private func showLanded(_ landed: SyncSlip, underline: Locator?) {
        showSlip(landed, kind: .landed)
        if let underline { host?.underline(underline, color: theme.palette.accent) }
    }

    private func showSlip(_ new: SyncSlip, kind: SlipKind) {
        slipTask?.cancel()
        withAnimation(Motion.banner) {
            slip = new
            slipKind = kind
        }
        slipCount += 1
        // "From your e-reader" is news, not a question: it goes by itself. An offer folds away.
        guard kind == .landed else { return foldSlipLater() }
        slipTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.hideSlip()
        }
    }

    func hideSlip() {
        slipTask?.cancel()
        foldOwed = false
        withAnimation(.easeOut(duration: 0.35)) {
            slip = nil
            slipKind = nil
            slipFolded = false
        }
    }

    /// The other device's place as we would record it: its own CFI, on our scale.
    private func landingTarget(_ remote: ReadingPosition, at totalProgression: Double) -> ReadingPosition {
        var aim = remote
        aim.totalProgression = totalProgression
        return aim
    }

    /// Where a Cloud position is in this book: the exact spot when its CFI resolves, on Readium's own
    /// scale so it compares fairly with ours; else the Cloud's percent.
    private func place(of remote: ReadingPosition) async -> (locator: Locator?, totalProgression: Double) {
        guard let mapper, let found = await mapper.location(for: remote),
              let index = readingOrderHrefs.firstIndex(where: { ContentsIndex.sameResource($0, found.href) }),
              let total = ReadingScale.totalProgression(resourceIndex: index, progression: found.progression ?? 0, resourceStarts: resourceStarts),
              let start = await publication.locate(publication.readingOrder[index]) else {
            return (nil, remote.totalProgression)
        }
        // The first words at the spot let Readium land on the exact page, whatever the layout.
        let words = found.textAfter.map {
            let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return WordEdge.complete(highlight: String(trimmed.prefix(48)), after: String(trimmed.dropFirst(48))).highlight
        }
        let locator = start.copy(
            locations: {
                $0.progression = found.progression
                $0.totalProgression = total
            },
            text: { $0 = Locator.Text(highlight: words.flatMap { $0.count >= 8 ? $0 : nil }) }
        )
        return (locator, total)
    }

    /// His own saved place, found only after a forced reveal: offered through the Jump banner, landed on
    /// (and underlined) only when he taps it. A Cloud place offered later replaces it.
    private func offerHisPlace(_ locator: Locator, at exact: Double) async {
        guard !isClosed, suggestion == nil else { return }
        // The page in view is where he is now: a reflow keeps it, not the place on offer.
        await captureAnchor()
        guard !isClosed, suggestion == nil else { return }
        let total = locator.locations.totalProgression ?? totalProgression
        // Counted from the page in view (Readium's guess), not the place saved: that's what he sees.
        let shown = page?.currentLocation?.locations.totalProgression
        let pages = shown.flatMap { from in locator.locations.totalProgression.flatMap { pagesBetween(from, $0) } }
        suggestionLocator = locator.copy(locations: { $0.progression = exact })
        suggestionRemote = nil
        suggestionCloud = nil
        offersHisPlace = true
        withAnimation(Motion.banner) {
            suggestion = .ownPlace(at: total, page: chapterMap.positionCount > 1 ? chapterMap.page(at: total) : nil)
        }
        prepareStandbyOnceShown(suggestionLocator ?? locator)
        aheadTab = SyncSlip.ownPlaceTab(pagesOn: pages)
        aheadTarget = nil
        ownPlaceAim = (total, (shown ?? totalProgression) <= total, hisSteps)
        aheadSlipParts = nil
        aheadPagesCounted = false
        slipFolded = false
        showSlip(.ownPlace(pagesAway: pages, passage: locator.text.highlight), kind: .ahead)
    }
    /// The slip up is his own place, offered after a forced reveal (not another device's).
    @ObservationIgnored private var offersHisPlace = false { didSet { if !offersHisPlace { ownPlaceAim = nil } } }
    /// Where his own place on offer is, whether it lies ahead of the page he was shown, and his steps as it was offered.
    @ObservationIgnored private var ownPlaceAim: (progression: Double, ahead: Bool, steps: Int)?

    /// A jump of his own went: he has chosen where to read, and the offer of where he stopped is behind him (anyhoo#66).
    /// Another device's offer stays, counting down, until he passes it (`refreshAheadTab`).
    private func hisJumpWent() {
        if offersHisPlace { dismissSuggestion() }
    }
    /// The open's settle is moving the page: a forced reveal waits for the move to finish.
    @ObservationIgnored private var openSettleGoing = false

    func acceptSuggestion() async {
        guard let s = suggestion, !isClosed else { return }
        countTurnStillFalling()
        hisMoves += 1
        let asked = hisJumpBegins(toward: nil, counted: false), wordsBefore = keeper.anchor
        defer { hisJumpEnds(asked) }
        // His tap is this landing's move: any move of his after it (a scrub while the page still loads, or while the
        // veil pictures the page he left) is newer, and the landing gives way to it (his jump beats our own).
        let hisAtTap = hisSteps
        withAnimation(Motion.banner) { suggestion = nil }
        hideSlip()
        let locator = suggestionLocator, aim = suggestionRemote, cloud = suggestionCloud
        // His own place: the guessed page he was shown is not a place to come back to.
        let own = offersHisPlace
        offersHisPlace = false
        let tapped = ContinuousClock.now
        readerLog.notice("catch-up: tapped (exact place \(locator != nil, privacy: .public))")
        if LaunchOptions.holdOpeningLoadUntilCatchUp { host?.releaseHoldForCatchUp() }
        suggestionLocator = nil
        suggestionRemote = nil
        suggestionCloud = nil
        // Taken while the first page still loads behind the opening cover (the offer sits above it):
        // Readium refuses a jump then, and the landing's few reads can't outwait a chapter's load. The
        // landing goes once the page shows, which the cover itself bounds (`forceReady`); counted in looks.
        for _ in 0..<Self.catchUpReadyLooks where !pageReady && !isClosed { try? await Task.sleep(for: .milliseconds(50)) }
        guard !isClosed, hisSteps == hisAtTap else { return }
        // Known to stay inside his chapter, a landing that never comes back is given up on too (`watchVeil`, anyhoo#1558).
        hisJump?.toward = locator?.href.string ?? file(atTotal: s.targetProgression)
        // The pages riffle past on the way, the way a thumb finds a place in a real book.
        var back: Int?
        let jump = await veiled(riffle: true, forward: s.targetProgression >= totalProgression, from: .offer) {
            back = await self.land(on: locator, progression: s.targetProgression, target: aim, cloud: cloud,
                                   rememberBack: !own, publishes: false, hisAtTap: hisAtTap,
                                   arrived: { [weak self] in self?.offerArrived(asked) })
            self.hisJumpIsBack(asked, went: true, at: locator)
            // The landing takes its own words; under a reflow it can't, and then its place stands in for them.
            if self.hisNewestJump?.count == asked, self.keeper.anchor != wordsBefore { self.hisJump = nil }
        }
        // Overtaken past its veil by a move of his: it didn't land where he sees it, so no way back to
        // offer and no success.
        if endedQuietly(jump, back: back) { return }
        publishBack(back)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        if let locator {
            host?.underline(locator, color: theme.palette.accent)
            watchUnderline()
        }
        readerLog.notice("catch-up: underlined \(Self.ms(since: tapped), privacy: .public) ms after the tap")
    }

    /// For UI tests: the underline boxes drawn on screen, read every quarter second while it lasts.
    private(set) var underlineProbe = ""
    @ObservationIgnored private var underlineWatch: Task<Void, Never>?

    /// UI tests (`reader.jumpLanding`): whether the newest search jump's veil lifted onto its match's page and that page
    /// still shows half a second after it landed; or the page moved again after the veil had lifted, or the veil lifted
    /// onto a page without the match (gatefold#653).
    private(set) var jumpLandingProbe = ""

    /// UI tests (`reader.pageWebView`): the page's file, which web view shows it, numbered as each is first seen, and
    /// how many documents that web view has held, as the page first showed and as each jump arrived. A jump to another
    /// chapter in a web view that held one before kept its page process, already running; a new web view waited
    /// seconds on a cold one (run 46342268336).
    var pageWebViewProbe = ""

    private func watchUnderline() {
        guard LaunchOptions.isUITest else { return }
        underlineWatch?.cancel()
        underlineWatch = Task { [weak self] in
            for _ in 0..<44 {
                guard let self, !Task.isCancelled, let host = self.host else { return }
                self.underlineProbe = "underline \(await host.underlineProbe())"
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    static func ms(since start: ContinuousClock.Instant) -> Int {
        let d = ContinuousClock.now - start
        return Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000)
    }

    /// The Back pill comes up after a jump, controls or not, and stays until he reads on: a timer took
    /// it away before he noticed a jump he never meant (build 20), and then the way back took two taps.
    private func holdJumpBack() {
        turnsSinceJump = 0
        readerLog.notice("back: up \(self.backLocator != nil, privacy: .public)")
        withAnimation(Motion.chrome) { showJumpBack = backLocator != nil }
    }

    /// A turn or a scroll of his: after a few the jump is where he reads, and the pill goes.
    private func readOnAfterJump() {
        guard showJumpBack else { return }
        turnsSinceJump += 1
        readerLog.notice("back: read on \(self.turnsSinceJump, privacy: .public)")
        if turnsSinceJump >= JumpBack.turnsToKeep { withAnimation(Motion.chrome) { showJumpBack = false; backGaveUp = false } }
    }

    /// What the pill says: the start, or just "where you were" (a counted page number could still be the
    /// page before a jump within the chapter, and Readium's positions are not the pages he sees).
    var backLabel: String {
        if jumpGaveUp { return "Couldn't get there. Try again" }
        if backGaveUp { return "Couldn't go back. Try again" }
        // A pending jump's way back sizes the pill's kept place too, so the pill lands in a place its own width.
        if ((backLocator ?? pendingBack?.locator)?.locations.totalProgression ?? 1) < 0.005 { return "Back to the start" }
        return "Back to where you were"
    }

    /// The pages jumps have left since his place was last kept, as Readium last named each: a report of
    /// exactly one of them, while Readium names another page and the newest move isn't kept, is a late
    /// one (gatefold#174). Every jump adds its page, so a second jump before the first is kept still
    /// knows the first page left. A turn or scroll back to such a page has his touch, or Readium naming
    /// it, so it is never taken for one. The rule rests on Readium's own page, not the jump's target:
    /// Readium reports its page boundary, which a target needn't match, and the report reaches here
    /// through a task hop, by which time Readium has usually moved on (when it hasn't, the late
    /// report is still kept).
    @ObservationIgnored private var pagesLeft: [Locator] = []
    /// A report whose reads outlasted a newer move: that move's own report keeps the place.
    private func noteOvertaken(_ l: Locator) {
        readerLog.notice("place: a report from before move \(self.moves, privacy: .public) (\(Self.placeTag(l), privacy: .public)); that move keeps the place")
    }
    private func noteLeftBehind() {
        if let here = page?.currentLocation, !pagesLeft.contains(where: { Self.samePage($0, here) }) { pagesLeft.append(here) }
    }
    private func isLateReportOfThePageLeft(_ l: Locator) -> Bool {
        guard recordedMoves < moves, pagesLeft.contains(where: { Self.samePage(l, $0) }),
              let now = page?.currentLocation, !Self.samePage(now, l) else { return false }
        return true
    }

    /// His newest jump, from the moment it is made until its page is kept: the file it goes to (nil while a scrub still
    /// finds its place in the book), whether it is back, and whether an earlier move's report was turned away for it.
    private struct AwaitedJump {
        let move: Int
        let href: String?
        /// Where in the file, when `jumpOnItsWay` doesn't say (Back).
        let progression: Double?
        var isBack = false
        var turnedOneAway = false
        /// The page of the move before was reported, and its words were still being read as he asked for this one: that report
        /// keeps nothing (`noteOvertaken`), so should this jump never go, the page he is on is still to be kept.
        var overtookAReport = false
        /// It has found its own page (a Contents entry inside a file), and names it itself.
        var namesItsPage = false
        /// The one turned away was his swipe's, or his last landed jump's. A jump that never goes makes it his place again
        /// (`hisJumpEnds`); one that lands on that same page gets no report of its own.
        var turnedSwipeAway = false
        /// The page last reported as his before it, never an overtaken jump's.
        let from: Locator?
        /// The screen showed `from` as he asked: Readium can still name a page he has left.
        let fromWasShown: Bool
        /// He asked for it, or for a jump it overtook, on a page he had just turned to, not kept yet.
        let followsTurn: Bool
        /// The reflows begun by then, and whether one was under way.
        let reflows: Int
        let underReflow: Bool
    }
    @ObservationIgnored private var awaitedJump: AwaitedJump?
    /// Where jumps he overtook were going, since his place was last kept. No progression: only the file is known (a link to
    /// a spot inside it).
    @ObservationIgnored private var overtakenTargets: [(href: String, progression: Double?)] = []
    /// His place is kept: nothing he left before it can be named for it any more.
    private func placesLeftBehind() {
        pagesLeft = []
        overtakenTargets = []
    }
    /// His newest move's place is still to come: not kept, or only its target written as he left (`keepOwedPlace`).
    private var newestMoveIsOpen: Bool { recordedMoves < moves || leaveWriteMove == moves }

    /// His jump, the newest move, goes to `href`. Called in the same turn as `moves` counts it, so no report comes between.
    private func awaitJump(to href: String?, progression: Double? = nil) {
        let before = awaitedJump
        if let before, before.move != moves, recordedMoves < before.move, let file = before.href {
            overtakenTargets.append((file, placeInItsFile(of: before)))
        }
        let same = before.flatMap { $0.move == moves ? $0 : nil }
        // A jump he overtook before its page was kept: what was turned away for it is still kept nowhere.
        let open = before.flatMap { recordedMoves < $0.move || leaveWriteMove == $0.move ? $0 : nil }
        let overtakesAReport = claimedMove == moves - 1 && recordedMoves < moves - 1
        let from = same?.from ?? (overtakesAReport || open?.turnedOneAway == true || open?.overtookAReport == true ? open?.from : nil)
            ?? lastReported ?? page?.currentLocation
        awaitedJump = AwaitedJump(move: moves, href: href, progression: progression,
                                  turnedOneAway: (same ?? open)?.turnedOneAway == true,
                                  overtookAReport: same?.overtookAReport ?? (overtakesAReport || open?.overtookAReport == true),
                                  turnedSwipeAway: (same ?? open)?.turnedSwipeAway == true || heldPageTakenByJump == moves,
                                  from: from, fromWasShown: same?.fromWasShown ?? (from.map(screenShows) == true),
                                  followsTurn: same?.followsTurn ?? (open?.followsTurn == true || (lastTurnMove == moves - 1 && recordedMoves < moves - 1)),
                                  reflows: same?.reflows ?? reflowSerial, underReflow: same?.underReflow ?? (keeper.reflowing != nil))
    }

    private func placeInItsFile(of jump: AwaitedJump) -> Double? {
        jump.progression ?? jumpOnItsWay.flatMap { $0.move == jump.move ? $0.target.locations.progression : nil }
    }

    /// His newest jump and one he overtook go to the same file, and where in it one of them goes isn't known: a link names
    /// its spot, and the place read for it from the file's text can be a page off. No report there tells whose page it is,
    /// so the page on screen once it stands is kept (`keepPageOnceShown`, anyhoo#1573). A fixed-layout page is one place.
    private var sharesItsFileUnplaced: Bool {
        guard isReflowable, let jump = awaitedJump, jump.move == moves, !jump.namesItsPage, let href = jump.href else { return false }
        let overtaken = overtakenTargets.filter { ContentsIndex.sameResource($0.href, href) }
        return !overtaken.isEmpty && (placeInItsFile(of: jump) == nil || overtaken.contains { $0.progression == nil })
    }

    /// Readium's report of a page an earlier move of his went to, come once his newest jump had begun and before that
    /// jump's place is kept. Kept, it took the jump's move, the jump's own report was then turned away, and the app opened
    /// on the earlier page (anyhoo#1500: two scrubs 0.2 s apart). While the jump is out Readium can still name the earlier
    /// page, so the jump's own file tells them apart, and in one file, which place the page is nearer.
    private func isReportOfAnEarlierMove(_ l: Locator) -> Bool {
        guard let jump = awaitedJump, jump.move == moves, newestMoveIsOpen else { return false }
        // Back, and Readium names this page now: it is where the jump ended.
        if jump.isBack, !sharesItsFileUnplaced, page?.currentLocation.map({ Self.samePage($0, l) }) != false { return false }
        guard let href = jump.href else { return true }
        guard ContentsIndex.sameResource(l.href.string, href) else {
            // Of two facing pages, the one the page names now is his: a report of the other is an earlier jump's.
            return !isSpread(l, with: href) || page?.currentLocation.map { ContentsIndex.sameResource($0.href.string, href) } == true
        }
        // The jump's own first report is still reading its words: a second one, of a search hit found a page or more from
        // where it was looked for, is settled between them by the page on screen (`contestingReport`).
        if claimedMove == moves { return false }
        // The file's start, a step on the way, is waited past below.
        if sharesItsFileUnplaced { return !isJumpsFileStart(l) && !isLinksFileStart(l) }
        guard let at = l.locations.progression else { return false }
        guard let target = placeInItsFile(of: jump) else {
            if isRelaid(since: jump), jump.fromWasShown, let from = jump.from, holds(l, thePlaceHeLeft: from) { return true }
            return pagesLeft.contains { Self.samePage($0, l) }
        }
        let earlier = pagesLeft.map { (href: $0.href.string, progression: $0.locations.progression) } + overtakenTargets
        return earlier.contains { ContentsIndex.sameResource($0.href, href) && abs(($0.progression ?? -1) - at) < abs(target - at) }
    }

    /// `l` is the page he followed a link from, laid out anew at another boundary (anyhoo#1502): the place he left is on the
    /// screen that starts there. The link's spot, when read from the file's text, can only say it isn't: that can be far off.
    /// The link's own page fits only within a screen before the place he left, and is looked at again once the link is back.
    private func holds(_ l: Locator, thePlaceHeLeft from: Locator) -> Bool {
        guard ContentsIndex.sameResource(l.href.string, from.href.string), let at = l.locations.progression,
              let left = from.locations.progression, at <= left,
              let screen = screenInItsFile(l.href.string), left < at + screen else { return false }
        guard let link = linkInsideFile, link.move == moves, let spot = link.target?.locations.progression else { return true }
        return left - at < abs(spot - at)
    }

    /// How much of `href` one screen shows, when it is the file on screen.
    private func screenInItsFile(_ href: String) -> Double? {
        guard let screen = page?.screenNow() ?? page?.screenAsItIs(), ScreenPageGeometry.document(screen.path, isChapter: href) else { return nil }
        let (shown, length) = screen.down.map { ($0.viewport, $0.length) } ?? (screen.viewportWidth, screen.scrollWidth)
        return length > 0 ? shown / length : nil
    }

    /// Readium names two facing pages of a fixed layout by the first one's file: `l` names those, and `href` is the other.
    private func isSpread(_ l: Locator, with href: String) -> Bool {
        let files = page?.filesInView ?? []
        return files.contains { ContentsIndex.sameResource($0, l.href.string) } && files.contains { ContentsIndex.sameResource($0, href) }
    }

    /// The layout has changed, or is changing, since he asked for `jump`.
    private func isRelaid(since jump: AwaitedJump) -> Bool { jump.underReflow || jump.reflows != reflowSerial }

    /// The page Readium names is where a move before his refused jump put him, not the page before both, laid out anew.
    private func isWhereAnEarlierMoveWent(_ here: Locator, before jump: AwaitedJump) -> Bool {
        if jump.followsTurn { return true }
        guard let from = jump.from else { return false }
        // A layout change never leaves the file.
        guard ContentsIndex.sameResource(here.href.string, from.href.string) else { return true }
        guard let at = here.locations.progression, let left = from.locations.progression else { return false }
        return overtakenTargets.contains { ContentsIndex.sameResource($0.href, here.href.string) && $0.progression.map { abs($0 - at) < abs(left - at) } == true }
    }

    /// His jump for `move` is over. With a report turned away and none kept, the page Readium names now is looked at again:
    /// the earlier move's page can be the jump's too, or, when the jump never `went`, is the page he is still on.
    private func awaitedJumpEnded(_ move: Int, went: Bool = true) async {
        let touches = touchesMade
        guard let jump = awaitedJump, jump.move == move, moves == move, !isClosed else { return }
        if went { awaitedJump?.isBack = true } else { awaitedJump = nil }
        if went, jump.turnedOneAway || jump.turnedSwipeAway, sharesItsFileUnplaced, let href = jump.href {
            Task { await keepPageOnceShown(move: move, href: href) }
            return
        }
        guard jump.turnedOneAway || (went ? jump.turnedSwipeAway : jump.overtookAReport), newestMoveIsOpen, claimedMove != moves, var here = page?.currentLocation,
              !went || jump.href.map({ ContentsIndex.sameResource(here.href.string, $0) || isSpread(here, with: $0) }) == true else { return }
        if went {
            // Readium can still name the page before the jump a moment after the screen has left it: his only if the screen
            // shows it. An earlier move's page is also taken when the screen can't be read, as nothing else would name it, and so
            // are a fixed layout's two facing pages, whose read never answers: each is a file of its own, checked above.
            let shown = await page?.pageRange()
            let place = ReadingAnchor(href: here.href.string, progression: here.locations.progression ?? 0, text: nil)
            guard shown?.contains(place) ?? (jump.turnedOneAway || (page?.filesInView.count ?? 0) > 1), moves == move, newestMoveIsOpen, claimedMove != moves, !isClosed,
                  page?.currentLocation.map({ Self.samePage($0, here) }) == true else { return }
        }
        // A layout change while the jump was out has left reports to the layout (`hisJumpEnds`), and the page he is on to be
        // named anew: only one an earlier move of his went to is his place. One the layout still owes him is such a page.
        let relaid = !went && isRelaid(since: jump)
        if relaid, !isWhereAnEarlierMoveWent(here, before: jump) {
            // A fixed layout's range is made from the page Readium names, so it can't tell.
            guard placeOwed, isReflowable else { return }
            // Just after a layout change Readium can still name a page that isn't the one shown. One known only by the
            // layout's debt is kept once the screen shows it; until then its own report keeps it.
            await waitUntilReadiumNamesThePageShown()
            let shown = await page?.pageRange()
            guard placeOwed, moves == move, newestMoveIsOpen, claimedMove != moves, !isClosed, let named = page?.currentLocation,
                  shown?.contains(ReadingAnchor(href: named.href.string, progression: named.locations.progression ?? 0, text: nil)) == true
            else { return }
            here = named
        }
        let layouts = relaid && layoutOnly
        if layouts { layoutOnly = false }
        defer { if layouts, moves == move, !touchedSinceLocation { layoutOnly = true } }
        readerLog.notice("place: his jump is over with its page not kept (went \(went, privacy: .public)); the page he is on is looked at again (\(Self.placeTag(here), privacy: .public))")
        await locationDidChange(here, duringTurn: page?.isTurning == true, leavesTouchesSince: went ? nil : touches)
    }

    /// A jump keeps the old page on screen, dimmed, until the new one has painted, then cross-fades.
    /// Returns the jump's step; `step` is one the caller took for it beforehand.
    /// `aim`: where the page is sent, when that isn't where his newest jump asked to go.
    @discardableResult
    private func veiled(riffle: Bool = false, forward: Bool = true, step: Int? = nil, toward: AnyURL? = nil,
                        from: ChapterArrival.From = .other,
                        keepsItsOwnWatch: Bool = false, recheck: (() async -> Bool)? = nil, unveiled: Bool = false,
                        aim: Locator? = nil, _ body: @escaping () async -> Void) async -> Int {
        let jump = step ?? takeStep()
        // The outermost veil holds the thumb on the page it keeps up, until it lifts.
        let holdsThumb = veiledFrom == nil
        if holdsThumb { veiledFrom = totalProgression }
        defer { if holdsThumb { veiledFrom = nil } }
        let watch = VeilWatch()
        let his = hisSteps
        let movesAtStart = moves
        noteLeftBehind()
        // Where the newest move left the page, noted the moment its jump is back: a jump overtaken
        // meanwhile (a Back freed by its count) that lands late is put back there.
        let tracked: () async -> Void = { [weak self] in
            await body()
            watch.back = true
            guard let self else { return }
            var here = self.page?.currentLocation
            if watch.letGo {
                // Nothing may suspend between the late jump's return and this reset: a tap swallowed
                // meanwhile (no report) must not make the late jump's own report a swipe of his.
                self.touchesSinceLocation = 0
                self.dragOwesItsPage = false
                self.layoutOnly = false
                if self.strayJump?.jump == jump { self.strayJump = nil }
                if self.hisSteps != his {
                    // Overtaken: Readium's report of the page it landed on is late, not his move.
                    if let here, !self.lateLandings.contains(where: { Self.samePage($0, here) }) { self.lateLandings.append(here) }
                }
            }
            // The newest jump, back onto a page an overtaken jump landed on while it was out (Readium reports
            // a jump's page before it returns, so the late one can land after the newest one's report): that
            // page may be the late one's, not its own. Judged below, by the page on screen.
            if watch.letGo, self.hisSteps == his, self.moves == movesAtStart, self.steps == jump, !self.isClosed,
               self.resentTargetForMove != movesAtStart,
               let here, self.lateLandings.contains(where: { Self.samePage($0, here) }),
               let target = self.targetToSendAgain(over: here) {
                watch.backOnLateLanding = target
                return
            }
            // The jump's page on the screen before its veil lifts (gatefold#793's path). A screen that stands off Readium's
            // stale place is the jump's page: that is where it landed, and the place kept below (App run 47455350788:
            // the page at h-11 @0.41855, Readium still at the file's start, and the file's start was written as his place).
            if let named = here, self.steps == jump, !self.isClosed, let shown = await self.jumpOnScreen(named, jump: jump, aim: aim) {
                here = shown
            }
            // Landed by a page swapped in at its place: that place stands. Readium's new navigator names its file's start
            // first, and taken for the landing, that start is where an overtaken jump coming back late put the page
            // (gatefold#947).
            // Nor is Readium's page the landing of a contents jump that ended off it: an overtaken jump coming back late would
            // put him back on the page he left. That jump named its own landing (`land(on:inside:)`, gatefold#827).
            if self.landedBySwapStep != jump, self.contentsEndedOffReport != movesAtStart { self.landed(jump, at: here) }
            // The newest jump, back after its veil let go, with no move of his since: its page is his
            // place, whatever a late report of an overtaken jump kept meanwhile (Readium can report a
            // jump's page before the jump returns, so the drop above can come too late).
            // Not one a swap landed: Readium's report then is the swapped page's file start, not its page (gatefold#947).
            // Nor a contents jump that ended off Readium's page and has judged its own place (`contentsEndedOffReport`).
            if watch.letGo, self.hisSteps == his, self.moves == movesAtStart, self.steps == jump, !self.isClosed,
               self.landedBySwapStep != jump, self.contentsEndedOffReport != movesAtStart, self.contentsPlaceUnread != movesAtStart,
               // Nor one refused: the page is the one he asked from, and his words on it stand (anyhoo#1504).
               self.moveOfAJumpRefused != movesAtStart,
               // Nor a link's file start: the spot may still be on its way (`keepLinksPageOnceShown`, #1561).
               let here, !self.isLinksFileStart(here), self.recordedMoves < self.moves || self.keptPage.map({ !Self.samePage($0, here) }) == true {
                readerLog.notice("veil: jump \(jump, privacy: .public) back past its veil; its page is his place")
                await self.locationDidChange(here, hisMove: true)
            }
        }
        // Every jump but Back's (its trip keeps its own watch), and not one made inside another's veil (a
        // landing's own percent step): a load that never ends must not hold the screen behind the veil
        // (gatefold#173). At the veil's old limit it lets go, the chapter shows its own loading, and the
        // jump goes on and lands when the load comes in. Inside, not alongside: a jump of his made while a
        // hung one is still out is watched too.
        // Keyed on Back's own flag, not on a step taken beforehand: a Contents jump into a chapter's
        // fragment takes its step first too, and must still let go at the limit.
        if !keepsItsOwnWatch, Self.outerVeil == nil { watchVeil(jump: jump, toward: toward, offer: from == .offer, watch) }
        // A veil inside another's (a landing's own step) is part of his jump, from where he tapped for it.
        let tappedFrom = Self.outerFrom ?? from
        await Self.$outerVeil.withValue(Self.outerVeil ?? jump) { await Self.$outerFrom.withValue(tappedFrom) {
            // Behind the cover placeholder there's nothing to veil.
            if let host, pageReady {
                await host.veiledJump(riffle: riffle && !reduceMotion && pageTurn == .curl, forward: forward, jump: jump,
                                      from: tappedFrom, recheck: recheck, unveiled: unveiled, tracked)
            } else {
                await tracked()
                await landedPageBeingPictured()
            }
        } }
        watch.back = true
        watch.lifted = true
        if strayJump?.jump == jump { strayJump = nil }
        // Let go before its page was pictured (his tap, or its limit), a search's look for its match never ran under
        // the veil: `go(to:)` runs it once the page stands still.
        if recheck != nil, watch.letGo || watch.letGoAfterBack { searchRecheckOwed = jump }
        if let target = watch.backOnLateLanding {
            let range = await page?.pageRange()
            guard hisSteps == his, moves == movesAtStart, steps == jump, !isClosed else { return jump }
            let shown = range?.contains(ReadingAnchor(href: target.href.string, progression: target.locations.progression ?? 0, text: nil)) == true
            if shown, let here = page?.currentLocation {
                // Its target is on the page shown: the late jump landed on its page too. It is his.
                landed(jump, at: here)
                readerLog.notice("veil: jump \(jump, privacy: .public) back past its veil; its page is his place")
                await locationDidChange(here, hisMove: true)
            } else if host?.isTurning != true {
                // Once per move: a re-sent target that outlives its own veil lands as any jump does.
                resentTargetForMove = movesAtStart
                readerLog.notice("veil: jump \(jump, privacy: .public) came back onto an overtaken jump's late page; its own target is sent again")
                await putBack(to: target, forMove: movesAtStart)
            }
            return jump
        }
        // Past its veil, a move of his meanwhile (a turn, a swipe, another jump) ended it quietly: the
        // late jump moved the page, so it goes back where his newest move left it, and that is kept. A
        // landing of ours that only took long is where the page belongs.
        guard watch.letGo, hisSteps != his else { return jump }
        overtakenJumps.insert(jump)
        if newestHasLanded, host?.isTurning != true, !isClosed, let newest = lastLanded {
            // Its go never moved the page (a page swapped in under it, `landedBySwap`): nothing to put back.
            if let here = page?.currentLocation, Self.samePage(here, newest) {
                readerLog.notice("veil: jump \(jump, privacy: .public) came back after a move of his; the page is still on his newest landing")
                return jump
            }
            // The page shown holds his newest landing: Readium names the start of the page it stands on, which can be
            // short of the place a swap put it at (gatefold#947: put at 0.8, it named 0.78846, and the put-back took him
            // to the book's start).
            let move = moves
            let landing = ReadingAnchor(href: newest.href.string, progression: newest.locations.progression ?? 0, text: nil)
            if let range = await page?.pageRange(), range.contains(landing) {
                readerLog.notice("veil: jump \(jump, privacy: .public) came back after a move of his; the page shown still holds his newest landing")
                return jump
            }
            guard moves == move, newestHasLanded, host?.isTurning != true, !isClosed,
                  let still = lastLanded, Self.samePage(still, newest) else { return jump }
            readerLog.notice("veil: jump \(jump, privacy: .public) came back after a move of his; page put back")
            await putBack(to: newest, forMove: moves)
        }
        return jump
    }

    /// A jump ends on the screen (gatefold#793's path; the sweep after main runs 46762668411 and 46780060763): the page it
    /// landed on, and the web view's own scroll view on that spread. Judged first off the scroll view alone, with no
    /// script and no wait: a scroll view on Readium's place is the common case and costs nothing. Off it, the page's
    /// script says which lags. The script on the scroll view's page: Readium's report is the stale one, and the screen is
    /// right (#860's stand-in answers that). The script on Readium's: the scroll view lags, and is put there and waited for.
    /// The script on neither: it has the jump's page, and Readium's report, which comes 0.3 s after the page last moved, still
    /// names the page an earlier jump went to. The scroll view is put on the script's page, never on that one: two jumps in
    /// one chapter left him at the first one's place (anyhoo#1608). The scroll view can still be on that page too, so its
    /// agreeing with Readium isn't taken unless it also holds the place he asked for, or, with that not known (a link to a
    /// spot inside a file), he overtook no jump in this file. A place known by its words or a fragment is only an estimate,
    /// which can fall on the page beside, so it settles nothing either once he has overtaken a jump in this file.
    /// The jump's page when it isn't Readium's place; nil when Readium's place is the screen's, or the scroll view was put on it.
    private func jumpOnScreen(_ here: Locator, jump: Int, aim: Locator?) async -> Locator? {
        let move = moves, his = hisSteps
        // Read once the scroll view has the document's length: read off a size from the page before, the screen would
        // name the wrong place, and unread it would let a lagging screen stand (gatefold#1097).
        _ = await page?.screenWhenSized(within: nil)
        guard moves == move, hisSteps == his, steps == jump, !isClosed else { return nil }
        let target = aim ?? jumpOnItsWay.flatMap { $0.move == move ? $0.target : nil }
        let shown = placeAsShown(naming: here) == nil
        let hasOvertaken = overtakenTargets.contains { ContentsIndex.sameResource($0.href, here.href.string) }
        let isDoubted = target.map { !screenHolds($0) || (hasOvertaken && Self.isEstimated($0)) } ?? hasOvertaken
        guard !shown || isDoubted, let page else { return nil }
        let from = page.screenNow()?.down?.top
        guard let range = await page.pageRange(), range.href == here.href.string, moves == move, hisSteps == his,
              steps == jump, !isClosed else { return nil }
        let onReadiums = range.contains(ReadingAnchor(href: range.href, progression: here.locations.progression ?? 0, text: nil))
        if shown, onReadiums { return nil }
        let scripts = shownLocator(here, at: pageEdge(of: range))
        guard placeAsShown(naming: scripts) != nil else {
            readerLog.notice("jump \(jump, privacy: .public): the scroll view shows the page's own \(Self.placeTag(scripts), privacy: .public), off Readium's \(Self.placeTag(here), privacy: .public); the screen stands, and its place is the jump's")
            return scripts
        }
        guard onReadiums else {
            readerLog.notice("jump \(jump, privacy: .public): the page's own \(Self.placeTag(scripts), privacy: .public) is off Readium's \(Self.placeTag(here), privacy: .public), and the scroll view isn't there yet; it is put there")
            return await landingOnScreen(scripts, move: move, his: his, downFrom: from ?? page.screenNow()?.down?.top) ?? scripts
        }
        _ = await landingOnScreen(here, move: move, his: his)
        return nil
    }

    /// Where the page the script read starts: its range begins 2 pt before that (`ReaderJS.pageRange`), which is on the page
    /// before.
    func pageEdge(of range: VisibleRange) -> Double {
        guard range.start > 0, let screen = page?.screenNow() else { return range.start }
        let length = screen.down?.length ?? screen.scrollWidth
        return length > 0 ? min(range.end, range.start + ReaderJS.pageRangeLead / length) : range.start
    }

    /// The page finds `place` by its words or a fragment, so its progression is a guess at where they are.
    private static func isEstimated(_ place: Locator) -> Bool {
        place.text.highlight?.isEmpty == false || !place.locations.fragments.isEmpty
    }

    /// The scroll view's screen holds `place`; true when it can't be read, or `place` says no more than its file.
    private func screenHolds(_ place: Locator) -> Bool {
        guard keeper.reflowing == nil, let at = place.locations.progression, let screen = page?.screenNow() else { return true }
        guard ScreenPageGeometry.document(screen.path, isChapter: place.href.string) else { return false }
        if let down = screen.down { return down.shows(at) }
        return ScreenPageGeometry.holds(progression: at, scrollWidth: screen.scrollWidth, scrollLeft: screen.scrollLeft,
                                        viewportWidth: screen.viewportWidth)
    }

    /// Sends the page to `place` under its own veil, for his move `move`, and keeps where it lands as his.
    private func putBack(to place: Locator, forMove move: Int) async {
        jumpsPutBack += 1
        let restore = await veiled(aim: place) { _ = await self.send(place, forMove: move, "a put-back") }
        overtakenJumps.remove(restore)
        // A link's file start can be a step on the way: `linkIsBack` waits past it.
        // Readium can still name the page he was put back from: the one on screen is kept, a whole page under his hand.
        if steps == restore, !isClosed, let here = page?.currentLocation, !isLinksFileStart(here) {
            let shown = page?.isUnderHisHand == true ? pageUnderHisHand(naming: here) : placeAsShown(naming: here)
            await locationDidChange(shown ?? here, hisMove: true)
        }
    }
    /// Where to send his newest jump again, back with Readium naming `late`. A place known only from the file's text can be a
    /// page off, so within its chapter it is good enough only over a page more than a screen away.
    private func targetToSendAgain(over late: Locator) -> Locator? {
        if let jump = jumpOnItsWay, jump.move == moves { return jump.target }
        guard let link = linkInsideFile, link.move == moves, let target = link.target else { return nil }
        if target.locations.fragments.isEmpty, ContentsIndex.sameResource(late.href.string, link.href),
           let at = late.locations.progression, let to = target.locations.progression, let screen = screenInItsFile(link.href),
           abs(to - at) <= screen { return nil }
        return target
    }
    /// The move whose newest jump has had its target sent again (`backOnLateLanding`), once.
    @ObservationIgnored private var resentTargetForMove: Int?
    /// The move of his newest progression jump once it was back and its place never reported was checked
    /// (`keepPlaceNeverReported`): a file's start named after that is checked again.
    @ObservationIgnored private var placeCheckedForMove: Int?
    /// Pages overtaken jumps landed on since his place was last kept: Readium's report of one, with no
    /// touch or turn of his, while Readium already names another page (the newer move's) and that move
    /// isn't kept, is the overtaken jump's late report, not his move (a second jump made while the first
    /// was past its veil: the first's report claimed the second's move and was kept).
    /// A stale entry only ever drops a report of a page other than the one Readium names now.
    @ObservationIgnored private var lateLandings: [Locator] = []
    /// The page last kept as his place by this reader (Readium's report of it, or the landing's).
    @ObservationIgnored private var keptPage: Locator?
    private func isLateLandingReport(_ l: Locator) -> Bool {
        guard recordedMoves < moves, lateLandings.contains(where: { Self.samePage(l, $0) }),
              let now = page?.currentLocation, !Self.samePage(now, l) else { return false }
        return true
    }
    private static func samePage(_ a: Locator, _ b: Locator) -> Bool {
        guard a.href == b.href, let pa = a.locations.progression, let pb = b.locations.progression else { return false }
        return abs(pa - pb) < 0.000_1
    }
    /// A veiled jump's watch: whether it is back, whether its veil let go first, and whether the veil is up.
    @MainActor private final class VeilWatch {
        var back = false
        var letGo = false
        /// Let go after the jump was back, while its page was still being pictured.
        var letGoAfterBack = false
        /// The veil is off the page. A jump is back before its veil lifts: the host still pictures the landed
        /// page under it, which waits on a chapter still loading, so the watch runs until then.
        var lifted = false
        /// The newest jump came back onto a page an overtaken jump landed on meanwhile: its own target,
        /// sent again once the jump is out of its veil.
        var backOnLateLanding: Locator?
    }
    /// The outer veil's jump, for the work inside it (a landing's own percent step runs there): only the
    /// outer veil is watched, and a landing inside it is that veil's. Task-local, so a jump started
    /// alongside one still out is not taken as inside it. An unstructured `Task {}` started inside a veil
    /// inherits it too: a jump started from one would go unwatched and land on that veil's step.
    @TaskLocal private static var outerVeil: Int?
    /// Where he tapped for the outermost veil's jump (`ChapterArrival.From`).
    @TaskLocal private static var outerFrom: ChapterArrival.From?
    /// Late jumps put back where his newest move left the page (tests read it).
    @ObservationIgnored private(set) var jumpsPutBack = 0
    /// The search jump whose veil let go before its page was pictured: its look for the match is still owed.
    @ObservationIgnored private var searchRecheckOwed: Int?
    /// A jump past its veil's limit, still out: its step and the chapter it goes to (if known). A swipe
    /// meanwhile is a step of his; a report from that chapter may be the jump landing.
    @ObservationIgnored private var strayJump: (jump: Int, href: AnyURL?)?
    /// Jumps that outlived their veil and were overtaken by a move of his: no way back, no words taken.
    @ObservationIgnored private var overtakenJumps: Set<Int> = []
    private func endedQuietly(_ jump: Int, back: Int?) -> Bool {
        guard overtakenJumps.remove(jump) != nil else { return false }
        if let back, pendingBack?.jump == back { pendingBack = nil }
        readerLog.notice("veil: jump \(jump, privacy: .public) ended quietly by a move of his; no way back for it")
        return true
    }
    /// A veil at its limit lets go only onto words or the spinner, never a bare page (`JumpLanding.letsGo`), unless it
    /// has held one for `JumpLanding.veilHoldsAtMost`. With no page in front (tests' fake pages), it lets go as it
    /// always has.
    private func veilMayLetGo(_ limit: JumpLanding.VeilLimit) -> Bool {
        guard let host else { return true }
        return JumpLanding.letsGo(onto: host.pageShowsNow, heldFor: limit.held)
    }

    private func watchVeil(jump: Int, toward: AnyURL?, offer: Bool, _ watch: VeilWatch) {
        let his = hisSteps
        // On the clock as well as in beats (`JumpLanding.VeilLimit`): a beat stretches under load, and 150
        // of them took 31.9 s on CI's iPad at load 360 (main run 46165507672).
        let limit = veilLimit()
        Task { [weak self] in
            var beats = 0
            while !limit.reached(beats: beats) {
                guard let self, !watch.lifted, !self.isClosed else { return }
                await self.jumpBeat()
                beats += 1
            }
            guard let self, !watch.lifted, !self.isClosed else { return }
            // Its limit (or his tap) has come, but it lets go only onto words or the spinner, never a bare page: it
            // holds, the loading sign over it, until the page shows something: this jump's chapter, the reload's or the
            // last resort's, or a newer jump's. His tap meanwhile brings up the controls. A page that never shows
            // anything is let go at `JumpLanding.veilHoldsAtMost`, onto the loading sign.
            var heldBare = false
            while !self.veilMayLetGo(limit) {
                if !heldBare {
                    heldBare = true
                    readerLog.notice("veil: jump \(jump, privacy: .public) at its limit over a bare page; held until the page shows something")
                }
                await self.jumpBeat()
                guard !watch.lifted, !self.isClosed else { return }
            }
            if watch.back {
                // Back, its page still being pictured under the veil (a chapter still loading): the veil lets go
                // and the page shows its own loading. The jump has landed, so nothing is still on its way.
                self.veilsLetGoWithTheirJumpBack += 1
                watch.letGoAfterBack = true
                readerLog.notice("veil: jump \(jump, privacy: .public) back but its page not yet pictured after \(beats, privacy: .public) beats (\(limit.heldSeconds, privacy: .public) s\(limit.byTap ? ", his tap" : "", privacy: .public)); the veil lets go")
                self.host?.abandonVeil(jump: jump, after: limit.letGo, jumpBack: true)
                return
            }
            watch.letGo = true
            self.strayJump = (jump, toward)
            self.jumpsPastTheVeil += 1
            readerLog.notice("veil: jump \(jump, privacy: .public) still on its way after \(beats, privacy: .public) beats (\(limit.heldSeconds, privacy: .public) s\(limit.byTap ? ", his tap" : "", privacy: .public)); the veil lets go, the jump goes on")
            self.host?.abandonVeil(jump: jump, after: limit.letGo)
            // Inside the chapter he is in, no watch of the host's ends a jump whose go never returns (`watchPlacement`).
            // The offer counts its move once its veil is up (`land(on:)`), so only a move of his since makes it an older one (anyhoo#1558).
            guard let out = self.hisNewestJump, self.steps == jump || (offer && self.hisSteps == his), let from = out.from, let to = out.toward,
                  ContentsIndex.sameResource(from, to) else { return }
            while self.strayJump?.jump == jump, self.page?.isLoadingChapter == true, !self.isClosed { await self.jumpBeat() }
            if self.strayJump?.jump == jump { self.hisJumpHangs(out.count) }
        }
    }
    /// Every move of the page, his or ours: a jump, a turn, a swipe. Only the newest one's landing is
    /// where the page belongs.
    @ObservationIgnored private var steps = 0
    @ObservationIgnored private var landedStep = 0
    @ObservationIgnored private var lastLanded: Locator?
    /// The move a page swapped in at its place landed (`landedBySwap`): its own go coming back later keeps that place.
    @ObservationIgnored private var landedBySwapStep: Int?
    private func takeStep() -> Int { steps += 1; return steps }
    private func landed(_ step: Int, at here: Locator?) {
        guard step == steps, let here else { return }
        lastLanded = here
        landedStep = step
    }
    /// The page is on the newest move's landing (none still on its way).
    private var newestHasLanded: Bool { landedStep == steps }

    /// A jump of his landed by a page swapped in at its place (`ReaderHostController.reloadNeverPlaced`), not by its
    /// own go: that go may have given up first and been taken for a landing on the page that stood there then (main
    /// run 46775851771: the book's start, where an overtaken jump coming back late then put the page). The swap's
    /// place is the newest move's landing.
    /// `fragment`: the element the page was swapped in at.
    func landedBySwap(at place: Locator, fragment: String? = nil) {
        guard !isClosed else { return }
        landed(steps, at: place)
        landedBySwapStep = steps
        if let jump = hisNewestJump { hisJumpIsBack(jump.count, went: true, at: place, fragment: fragment) }
        readerLog.notice("place: his jump landed by a page swapped in at \(Self.placeTag(place), privacy: .public); that is his newest landing")
    }

    /// Sends the page to `locator` for his move `move`. Once a newer move of his has overtaken it, it is dropped and
    /// never moves the page: an overtaken jump's late steps are not his (gatefold#888).
    @discardableResult
    private func send(_ locator: Locator, forMove move: Int, _ what: String) async -> Bool {
        guard moves == move, !isClosed else {
            readerLog.notice("go: \(what, privacy: .public) for move \(move, privacy: .public) dropped, never sent: his move \(self.moves, privacy: .public) overtook it (\(Self.placeTag(locator), privacy: .public))")
            return false
        }
        return await page?.go(to: locator) == true
    }

    /// Goes to another device's place: the exact spot when its CFI resolved, else its percent.
    /// Records the place once, when the page has settled, and never earlier than `target`.
    /// Returns the way back it remembered. `publishes` false hands it to the caller, which puts it up
    /// only if the landing wasn't ended quietly past its veil (`acceptSuggestion`).
    /// `arrived`: runs as the page's go returns, before the landing settles.
    @discardableResult
    private func land(on locator: Locator?, progression: Double, target: ReadingPosition?, cloud: Double? = nil,
                      rememberBack: Bool, publishes: Bool = true, hisAtTap: Int? = nil,
                      onGo: (@MainActor () -> Void)? = nil, arrived: (@MainActor () -> Void)? = nil) async -> Int? {
        // A swipe of his meanwhile takes a step without counting a move: past its veil, the landing gives
        // way to it too, and writes nothing (gatefold#173 re-review). A landing he asked for (catch-up) counts from
        // his tap, so a move of his while it waited for the page or its veil is newer, and it never goes.
        let hisAtStart = hisAtTap ?? hisSteps
        guard !isClosed, hisSteps == hisAtStart else { return nil }
        // A Cloud landing makes his own place's offer stale.
        if offersHisPlace { dismissSuggestion() }
        guard let locator else {
            // A place the Cloud holds only as a percent. The page this lands on is his place from now:
            // kept nothing, every reopen landed on the percent afresh and the spread could fall on the
            // page beside the one he left (build 20's reopen loop, 3 in 19). The landing's own steps are
            // not places (as below): `go` counts this move first thing.
            // Its way back is this landing's, remembered here so the caller can hold it (`publishes`).
            let back = rememberBack ? rememberPlace() : nil
            defer { if publishes { publishBack(back) } }
            let move = moves + 1
            landingMove = move
            landingStep = Self.outerVeil ?? steps
            landingAim = progression
            landingAimFile = file(atTotal: progression)
            await go(toProgression: progression, rememberBack: false, his: false, arrived: arrived, unless: { [weak self] in self?.hisSteps != hisAtStart })
            guard moves == move, hisSteps == hisAtStart, !isClosed else {
                if landingMove == move { landingMove = nil }
                return back
            }
            guard keeper.reflowing != nil else {
                await keepPercentLanding(move: move, his: hisAtStart, target: target, cloud: cloud)
                return back
            }
            // A reflow under way (a warm open laid out upright, then turned) moves the page: keep the
            // words it settles on, not the boundary before it. Waited for apart from the landing, so the
            // cover never stays up for the reflow (on a slow runner that held a blank page past 20 s).
            Task { [weak self] in
                for _ in 0..<80 {
                    guard let self, self.keeper.reflowing != nil, self.moves == move, self.hisSteps == hisAtStart, !self.isClosed else { break }
                    try? await Task.sleep(for: .milliseconds(250))
                }
                await self?.keepPercentLanding(move: move, his: hisAtStart, target: target, cloud: cloud)
            }
            return back
        }
        hasMoved = true
        let back = rememberBack ? rememberPlace() : nil
        defer { if publishes { publishBack(back) } }
        moves += 1
        let move = moves
        let step = steps
        landingMove = move
        landingStep = Self.outerVeil ?? steps
        landingAim = locator.locations.totalProgression ?? progression
        landingAimFile = locator.href.string
        defer { if landingMove == move { landingMove = nil } }
        let started = ContinuousClock.now
        let stillWanted = { [weak self] in self.map { $0.moves == move && $0.hisSteps == hisAtStart && !$0.isClosed } ?? false }
        let ready = await page?.promoteStandby(for: locator, stillWanted: stillWanted) ?? false
        if ready, keeper.reflowing != nil { endReflowForSwap() }
        // The wait for the Cloud's page can be up to 1.5 s: a move of his meanwhile owns the page.
        guard ready || stillWanted() else { return back }
        onGo?()
        if !ready { await page?.go(to: locator) }
        arrived?()
        let went = Self.ms(since: started)
        // Opening another chapter, Readium places the page by progression before the chapter has laid
        // out; once it has, the same jump finds the exact words. Retry until they're on screen.
        await settle(on: locator, move: move, his: hisAtStart, loaded: ready)
        // Overtaken by a turn, another jump or the close: that move owns the place now.
        guard moves == move, hisSteps == hisAtStart, !isClosed else { return back }
        // The spread the place it keeps reopens on: its words to the top of a left page, as a restore
        // puts them. Given way to any move of his, another jump or the close meanwhile.
        // The landing's words, when the settle's column break put them at the top of the left page.
        var wordsOnTop: String?
        if let words = locator.text.highlight.map(ReaderJS.normalize), !words.isEmpty {
            let his = hisMoves, step = steps
            let anchor = ReadingAnchor(href: locator.href.string, progression: locator.locations.progression ?? 0, text: words)
            // A reflow's restore owns the page once it begins (one settler at a time), and a swipe of his
            // takes a step without counting a move.
            settlingLanding = (move, locator)
            let onTop = await page?.settleLanding(anchor) { [weak self] in
                guard let self else { return false }
                return self.moves == move && self.hisMoves == his && self.steps == step
                    && self.keeper.reflowing == nil && !self.turnFalling && !self.isClosed
            } ?? false
            if settlingLanding?.move == move { settlingLanding = nil }
            if onTop { wordsOnTop = words }
        }
        let settled = Self.ms(since: started)
        guard moves == move, hisSteps == hisAtStart, !isClosed else { return back }
        let takenBefore = anchorsTaken
        if let wordsOnTop {
            await captureLandingsWords(wordsOnTop, landing: locator, move: move, his: hisAtStart)
        } else {
            await captureAnchor()
        }
        let anchored = Self.ms(since: started)
        guard moves == move, hisSteps == hisAtStart, !isClosed, let readium = page?.currentLocation else { return back }
        // The landing's place is the read that gave its words: its place, its words and its spread from one measure,
        // never Readium's report beside another spread's words (main run 46762668411, Words3 round 3: the script read
        // the words at 8256 pt while Readium's last report and the scroll view were the spread before, and the write
        // paired the two). Readium's place only when no read gave words.
        let named = landingRead(since: takenBefore, readium: readium)
        // Done when the screen is there (gatefold#793): the spread the web view's scroll view shows, not the script's.
        let onScreen = await landingOnScreen(named, move: move, his: hisAtStart)
        guard moves == move, hisSteps == hisAtStart, !isClosed else { return back }
        let here = onScreen ?? named
        // Landed on the other device's page: that's the reader's place now.
        landed(step, at: here)
        // The spread on screen when the scroll view never came: no words of its own to take again.
        await recordLanding(here, target: target, cloud: cloud, retake: onScreen == nil, wordsOnTop: onScreen == nil ? wordsOnTop : nil)
        readerLog.notice("landing timing (standby \(ready, privacy: .public)): go \(went, privacy: .public) ms, settled \(settled, privacy: .public) ms, anchored \(anchored, privacy: .public) ms, recorded \(Self.ms(since: started), privacy: .public) ms")
        return back
    }

    /// A landing is done when the screen is there (gatefold#793). A Cloud catch-up's settle put the words on the left page
    /// of the spread at 8256 pt; the page's script, Readium and the landing's write all named it while the web view's own
    /// scroll view stayed at 6880, a spread back, for as long as he stayed (main run 46709687455), and the reopen came
    /// back a spread later than the page he left. Judged off the scroll view (`placeAsShown`): when it doesn't show
    /// Readium's place, it is put there and waited for (`ReaderPage.bringScreen`). Nil when the screen shows the landing,
    /// at once or once put there; the screen's own place when it never came, which is what he sees and what is kept.
    /// Down a chapter the screen is moved only from `downFrom`, where it was as `named` was read off the page's own script.
    private func landingOnScreen(_ named: Locator, move: Int, his: Int, downFrom: Double? = nil) async -> Locator? {
        // As `jumpOnScreen`: once the scroll view has the document's length, so "it already shows the landing" isn't
        // read off the page before's size, which would skip `bringScreen` and its wait (gatefold#1097).
        _ = await page?.screenWhenSized(within: nil)
        guard moves == move, hisSteps == his, !isClosed else { return nil }
        guard let lagging = placeAsShown(naming: named), let page else { return nil }
        // Down a chapter Readium scrolls the page itself. It scrolls under VoiceOver too, whatever the page turn.
        let runsDown = page.screenNow()?.down != nil
        if pageTurn == .scroll || runsDown, !(downFrom != nil && runsDown), lagging.href == named.href { return nil }
        let started = ContinuousClock.now
        let came = await page.bringScreen(to: named, from: downFrom)
        guard moves == move, hisSteps == his, !isClosed else { return nil }
        landingScreenLags += 1
        let shown = came ? nil : placeAsShown(naming: named)
        readerLog.notice("landing_screen_lag \(self.landingScreenLags, privacy: .public): the scroll view showed \(Self.placeTag(lagging), privacy: .public), off the landing's \(Self.placeTag(named), privacy: .public); \(came ? "put there, it showed it" : "it never came", privacy: .public) after \(Self.ms(since: started), privacy: .public) ms\(shown.map { "; the screen's \(Self.placeTag($0)) is kept" } ?? "", privacy: .public)")
        GatefoldTelemetry.shared.capture("gatefold_landing_screen_lag", properties: ["came": .bool(came)])
        guard let shown else { return nil }
        keeper.userSettled(on: ReadingAnchor(href: shown.href.string, progression: shown.locations.progression ?? 0, text: nil))
        anchorLocator = nil
        return shown
    }
    /// Landings whose scroll view didn't show the landing's place (gatefold#793), counted for tests and the log.
    @ObservationIgnored private(set) var landingScreenLags = 0

    /// The settle put the landing's words at the top of the left page with a column break, so the page's first words
    /// begin with them now. A read that finds other words read the page as it was before that move: on a starved
    /// iPad, 113 ms after the move, the left page before it, kept as his place, and the reopen came back one spread
    /// early while the screen showed the right one (gatefold#562). So the first words are read again, a beat apart,
    /// until they begin with the landing's (`PlacedWords`); if the page never shows them, the landing's own words are
    /// his place, as the settle placed them and a reopen will.
    private func captureLandingsWords(_ words: String, landing: Locator, move: Int, his: Int) async {
        func current() -> Bool { moves == move && hisSteps == his && !isClosed && keeper.reflowing == nil }
        let taken = await PlacedWords.read({ await self.captureAnchor()?.text }, placed: words,
                                           beat: { try? await Task.sleep(for: .milliseconds(250)) }, current: current)
        guard current() else { return }
        if taken.begun {
            if taken.reads > 1 {
                readerLog.notice("place: the landing's first words read again; read \(taken.reads, privacy: .public) times before they were the words its settle put on top (the earlier reads were the page before the move)")
            }
            return
        }
        guard let here = page?.currentLocation else { return }
        // The words keep their own place, the landing's, where the settle put them: never Readium's report or the spread
        // the reads found beside them (main run 46790996619, Words5: the settle's words on top at 8256, eight reads and
        // Readium at 6880, and the write paired 6880 with the words, so the reopen went a spread on). The landing then
        // brings the screen to it (`landingOnScreen`).
        let wordsAt = landing.href == here.href && landing.locations.progression != nil ? landing : here
        readerLog.notice("place: \(taken.reads, privacy: .public) reads of the first words never found the words the landing's settle put on top; its own words are kept at their own place, \(Self.placeTag(wordsAt), privacy: .public) (Readium names \(Self.placeTag(here), privacy: .public))")
        keeper.userSettled(on: ReadingAnchor(href: wordsAt.href.string, progression: wordsAt.locations.progression ?? 0, text: words))
        anchorLocator = wordsAt.copy(text: { $0 = Locator.Text(highlight: landing.text.highlight ?? words) })
    }

    /// The reader built a silent page again during a reflow and swapped it in (`ReaderHostController.rebuildPage`,
    /// gatefold#1037): the reflow ends with the page it was laying out. False when there was no reflow of its own to end.
    @discardableResult
    func pageRebuiltDuringReflow() -> Bool {
        guard !isClosed, keeper.reflowing != nil else { return false }
        endReflowForSwap()
        return true
    }

    /// The standby page swapped in was laid out at the size the open reflow brought; the page that
    /// reflow was laying out is retired, so it can never settle. Left open, it held every settle and
    /// retake of the landing's words for good, and the place kept was Readium's boundary, which
    /// reopened on another page (gatefold#261, a catch-up tapped while a reflow restarted).
    private func endReflowForSwap() {
        readerLog.notice("reflow: a standby page swapped in during reflow \(self.reflowCount, privacy: .public); the reflow ends with the page it was laying out")
        keeper.restoreGaveWay()
        page?.endReflowForSwap()
        reflowDidFinish(visible: nil)
        reflowShown(reflowCount)
    }

    /// A landing's place from the read that gave its words (main run 46762668411, Words3): its words, its place and its
    /// spread from one measure, never Readium's report beside another spread's words. Readium's place only when no read
    /// since `takenBefore` gave words in its file.
    private func landingRead(since takenBefore: Int, readium: Locator) -> Locator {
        let read = anchorsTaken != takenBefore ? anchorLocator : nil
        return read.flatMap { $0.href == readium.href && $0.text.highlight != nil ? $0 : nil } ?? readium
    }

    /// Keeps the page a percent landing settled on, unless he has moved since: its read's place, once the screen shows it
    /// (gatefold#793's path, as a landing on words ends).
    private func keepPercentLanding(move: Int, his: Int, target: ReadingPosition?, cloud: Double?) async {
        defer { if landingMove == move { landingMove = nil } }
        guard moves == move, hisSteps == his, !isClosed else { return }
        let takenBefore = anchorsTaken
        await captureAnchor()
        guard moves == move, hisSteps == his, !isClosed, let readium = page?.currentLocation else { return }
        let named = landingRead(since: takenBefore, readium: readium)
        let onScreen = await landingOnScreen(named, move: move, his: his)
        guard moves == move, hisSteps == his, !isClosed else { return }
        await recordLanding(onScreen ?? named, target: target, cloud: cloud, retake: onScreen == nil)
    }

    /// A place in the log without its words: the file, the progression in it and in the book.
    nonisolated static func placeTag(_ l: Locator) -> String {
        let file = l.href.string.split(separator: "/").last.map(String.init) ?? l.href.string
        return String(format: "%@ @%.5f total %.5f", file, l.locations.progression ?? -1, l.locations.totalProgression ?? -1)
    }

    /// Records a settled landing. The first words on screen are the place, unless they come before the
    /// place we landed on (the page starts a few lines above it): then the target itself is, so the
    /// other device's place comes back unchanged instead of a few lines behind.
    /// `wordsOnTop`: the landing's words, when its settle put them at the top of the left page; a retake takes only
    /// first words that begin with them (`captureLandingsWords`).
    private func recordLanding(_ here: Locator, target: ReadingPosition?, cloud: Double? = nil, retake: Bool = true,
                               wordsOnTop: String? = nil) async {
        // The move this landing records. Mapping its position can outlast a turn of his: his page is the place
        // then, and the landing's write kept its own page over it, with his move marked kept.
        let move = moves, his = hisSteps
        location = here
        let fresh = anchorLocator.flatMap { a in
            a.href == here.href && a.locations.progression == here.locations.progression ? a : nil
        }
        let settledLocator = fresh ?? here
        let now = Date()
        await landingWriteWait()
        let settled = await mapper?.position(for: BookLocation(settledLocator), at: now)
            .map { var p = $0; p.totalProgression = here.locations.totalProgression ?? p.totalProgression; return p }
        guard !isClosed else { return }
        guard moves == move, hisSteps == his else {
            readerLog.notice("place: a landing's record gave way to a move of his while it mapped its position; not written over it")
            return
        }
        let chosen = LandingPlace.choose(settled: settled, target: target, at: now)
        let landedAt = target?.totalProgression ?? here.locations.totalProgression
        let json = try? settledLocator.jsonString()
        // The landed page is the place now: until he turns, jumps or touches, a later report is the
        // layout settling (build 20's loop rewrote it to the chapter's first page and reopened beside him).
        layoutOnly = true
        dragOwesItsPage = false
        let record: @MainActor (Date) -> Void = { [weak self] at in
            guard let self else { return }
            // The Cloud's percent for this place stands; reading on adds to it (`CloudScale`).
            if let cloud, let landedAt {
                self.app.library.landedOnCloudPlace(bookID: self.bookID, cloud: cloud, landed: landedAt)
                readerLog.notice("landed: the Cloud says \(cloud, privacy: .public), Readium \(landedAt, privacy: .public)")
            }
            if let json {
                self.recordedMoves = self.moves
                self.lateLandings = []
                self.placeWrites += 1
                self.swipeUnkept = nil
                self.keptPage = settledLocator
                self.placesLeftBehind()
                self.newestWrittenMove = max(self.newestWrittenMove, self.moves)
                readerLog.notice("place write [r\(self.readerNumber, privacy: .public)]: landing (\(fresh != nil ? "his first words" : "Readium's boundary", privacy: .public)) \(Self.placeTag(settledLocator), privacy: .public); kept total \(chosen?.totalProgression ?? here.locations.totalProgression ?? 0, privacy: .public); move \(self.moves, privacy: .public)")
                self.placeRecords += 1
                self.placeWrittenFor = max(self.placeWrittenFor, self.moves)
                if LaunchOptions.isUITest { self.savedPlaceProbe = Self.probeTag(settledLocator) }
                self.app.library.recordPlace(
                    bookID: self.bookID,
                    locatorJSON: json,
                    totalProgression: chosen?.totalProgression ?? here.locations.totalProgression ?? 0,
                    progression: here.locations.progression ?? 0,
                    position: chosen.map { var p = $0; p.updated = at; return p },
                    at: at
                )
            }
        }
        // Behind the shelf nothing is opened yet: recording now would make the book "just read",
        // shuffle Reading Now under the reader's eyes and send the Cloud a place nobody read. The tap records it.
        if fresh == nil, retake {
            // His first words weren't captured on this page (a reflow that wouldn't settle cut the
            // capture short): Readium's boundary reopens a page beside the one he sees. Keep it only for
            // now, and once the layout is still, take his first words and keep those instead.
            if isWarming {
                pendingRecord = { [weak self] _ in
                    Task { [weak self] in await self?.retakeLanding(move: move, target: target, cloud: cloud, wordsOnTop: wordsOnTop, orKeep: record) }
                }
            } else {
                record(now)
                Task { [weak self] in await self?.retakeLanding(move: move, target: target, cloud: cloud, wordsOnTop: wordsOnTop, orKeep: nil) }
            }
        } else if isWarming {
            pendingRecord = record
        } else {
            record(now)
        }
        openedLocation = here
        refreshBookmarkState(await page?.visibleRange())
    }

    /// A landing kept on Readium's boundary is provisional: when no reflow is moving the page, take his
    /// first words and keep them as the landing, unless he has moved since. `orKeep` (behind the shelf)
    /// is the boundary's record, kept at the tap if his words can't be had.
    private func retakeLanding(move: Int, target: ReadingPosition?, cloud: Double?, wordsOnTop: String? = nil,
                               orKeep: (@MainActor (Date) -> Void)?) async {
        var captures = 0
        for _ in 0..<120 where !isClosed && moves == move && captures < 8 {
            if keeper.reflowing == nil {
                captures += 1
                await captureAnchor()
                guard !isClosed, moves == move else { return }
                // The read's own place with its words (one read, as a landing's), in Readium's file; then the screen.
                if keeper.reflowing == nil, let now = page?.currentLocation, let a = anchorLocator, a.href == now.href,
                   wordsOnTop.map({ PlacedWords.begin(a.text.highlight, with: $0) }) != false {
                    readerLog.notice("place: the landing's first words taken once the layout was still (try \(captures, privacy: .public))")
                    let onScreen = await landingOnScreen(a, move: move, his: hisSteps)
                    guard !isClosed, moves == move else { return }
                    return await recordLanding(onScreen ?? a, target: target, cloud: cloud, retake: false)
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        if !isClosed, moves == move, let orKeep {
            readerLog.notice("place: no first words for the landing; keeping Readium's boundary")
            orKeep(Date())
        } else if !isClosed, moves == move {
            readerLog.notice("place: no first words for the landing after \(captures, privacy: .public) captures (reflow open \(self.keeper.reflowing != nil, privacy: .public)); Readium's boundary stays")
        }
    }

    /// Readium places the page by its own progression, which counts layout, not text; once the
    /// chapter is on screen, find the locator's words in it and turn to their page. Stops as soon as
    /// anything else moves the page (`move` is no longer the latest) or the reader closes.
    /// `offerOnceInView`: the open's settle under the cover. If the cover's bound has already shown the
    /// page (forced ready, no picture over it), moving it now would jump a page he can see, so his place
    /// is offered as a Jump instead (build 21 on a starved iPad: forced at 25.3 s, moved 0.5 s later).
    /// `his`: his steps when the landing began; a swipe of his since (no move counted) ends it too.
    /// The words `settle` looks for on screen: the start of the locator's quote, nil when it is too short to tell.
    static func settleProbe(_ locator: Locator) -> String? {
        guard let words = locator.text.highlight.map(ReaderJS.normalize), words.count >= 8 else { return nil }
        return String(words.prefix(24))
    }

    /// How long a settle waits for Readium to show the spread it reads (`ReaderPage.untilSpreadShown`). The move and the
    /// show come 0.2 to 0.5 s after the load on a quick device; past this the settle reads the page as it is.
    var settleShownBound: Duration = .seconds(3)

    private func settle(on locator: Locator, move: Int, his: Int? = nil, loaded: Bool = false, offerOnceInView: Bool = false) async {
        guard let words = locator.text.highlight.map(ReaderJS.normalize), let probe = Self.settleProbe(locator) else { return }
        // A turn of his that has committed counts as a move only once its leaf lands (gatefold#66).
        func current() -> Bool { moves == move && his.map { hisSteps == $0 } != false && !turnFalling && !isClosed }
        let t0 = ContinuousClock.now
        for round in 0..<4 {
            // A page already loaded (the standby) can be read at once.
            if round > 0 || !loaded { try? await Task.sleep(for: .milliseconds(250)) }
            // A page still loading is read only once Readium has made its own move to the place, which it makes at
            // least 0.2 s after the load and then shows the spread: a read before it found the chapter's start, and its
            // go and Readium's move together left the page a page short (main run 47944536245). Bounded, so a spread
            // never shown still settles; how often that happens is counted.
            if round == 0, !loaded, await page?.untilSpreadShown(within: settleShownBound) == false {
                readerLog.notice("settle 0: the spread wasn't shown within \(Int(self.settleShownBound / .milliseconds(1)), privacy: .public) ms; reading it anyway")
                GatefoldTelemetry.shared.capture("gatefold_settle_unshown", properties: [:])
            }
            guard current() else { return }
            let onScreen = await page?.visibleRange()?.text.map(ReaderJS.normalize) ?? ""
            let read = Self.ms(since: t0)
            guard current() else { return }
            if onScreen.contains(probe) { readerLog.notice("settle \(round, privacy: .public): on screen at \(read, privacy: .public) ms"); return }
            guard let exact = await page?.progression(of: words) else { readerLog.notice("settle \(round, privacy: .public): words not found at \(Self.ms(since: t0), privacy: .public) ms (read \(read, privacy: .public))"); continue }
            let found = Self.ms(since: t0)
            guard current() else { return }
            if offerOnceInView, pageReady, reopenPicture == nil {
                // A reflow under way puts his saved words back itself, and would move the page under the offer: the
                // look below is made of the page it ends on (anyhoo#66).
                for _ in 0..<Self.revealLooks where keeper.reflowing != nil && current() { try? await Task.sleep(for: .milliseconds(50)) }
                // The read can take seconds on a starved host: look again, he may be on his words by now.
                let now = await page?.visibleRange()?.text.map(ReaderJS.normalize) ?? ""
                guard current(), !now.contains(probe) else { return }
                // A Cloud landing is on its way: it moves the page itself, and his own place isn't news.
                guard !awaitingLanding else { return }
                readerLog.notice("settle \(round, privacy: .public): found at \(found, privacy: .public) ms with the page in view; offering his place, not moving it")
                await offerHisPlace(locator, at: exact)
                return
            }
            if offerOnceInView { openSettleGoing = true }
            _ = await send(locator.copy(locations: { $0.fragments = []; $0.progression = exact }, text: { $0 = Locator.Text() }), forMove: move, "a settle's go")
            if offerOnceInView { openSettleGoing = false }
            readerLog.notice("settle \(round, privacy: .public): read \(read, privacy: .public), found \(found, privacy: .public), went \(Self.ms(since: t0), privacy: .public) ms")
        }
    }

    /// The reader closed the book: whatever is still settling or landing stops here, so nothing moves
    /// the page or records a place after the close has sent the last one.
    /// The open's warm page is up, or its wait ran out (`RootView.open`): the host is made, unless the reader closed
    /// meanwhile, and `load()` goes on.
    func hostMayLoad() {
        if let make = makeHost {
            makeHost = nil
            if !isClosed { make() }
        }
        let waiters = hostWaiters
        hostWaiters = []
        waiters.forEach { $0.resume() }
    }

    func close() {
        if isWarming, !pageReady { hostController?.halt() }
        // A move a reflow still owes is his place: kept now, since that reflow will never end (gatefold#96).
        let owed = owedPlaceOnLeaving(closing: true)
        // Closing ends his last turn's own write if its words are still being read, as the app going inactive can.
        if owed == nil { keepTurnNow() }
        isClosed = true
        lateLandings = []
        launchJumpDone()
        stallTimer?.cancel()
        activation?.resume()
        activation = nil
        moves += 1
        slipTask?.cancel()
        slip = nil
        suggestion = nil
        page?.dropStandby()
        page?.stopCounting()
        hostController?.close()
        // A host still waiting for the warm page is never made, and a load waiting on it ends.
        makeHost = nil
        hostMayLoad()
        suggestionLocator = nil
        suggestionRemote = nil
        suggestionCloud = nil
        if let owed {
            keepShownPageNow(owed)
            Task {
                await keepOwedPlace(owed)
                // Sent now: the close's own send may have gone before this write.
                app.library.flushPushes()
            }
        }
    }

    /// What a reflow still owes as he leaves: an unreached jump's target, or the page he is on. Read
    /// before the page goes, so a reflow that never settles (a slow device, a load stuck as in gatefold#94)
    /// can't drop the move he made under it (gatefold#96). Not a peek: a contents jump's target owed here is
    /// written at once, before it returns (gatefold#259).
    /// `closing`: false as the app only goes inactive, with his finger perhaps still on the page (`hisHandLeavesWithTheApp`).
    func owedPlaceOnLeaving(closing: Bool = false) -> Locator? {
        guard !isClosed, !isWarming else { return nil }
        // A jump of his still on its way (its chapter loading, Readium's page not yet reported) is owed its
        // target: the page on screen is still the one before it, and with no report nothing was written,
        // so the reopen had no place at all (gatefold#279). Not once a touch or a report has made the page his.
        // An earlier leave's target for the link isn't owed once he has turned or swiped off its page.
        if isOffTheLinksPage, owedJumpTarget?.1 == moves {
            owedJumpTarget = nil
            if keeper.reflowing == nil { placeOwed = false }
        }
        // A touch of the page a link opened leaves it the link's page, unless it took him off it (`targetOnItsWay`).
        // So does one of a page whose jump is waited on (`pageOfAJumpNotReported`).
        let touched = touchedSinceLocation && !(linkInsideFile?.move == moves && linkInsideFile?.isBack == true) && pageOfAJumpNotReported == nil
        // A Back still out can have named its chapter's start already, a step on the way. Not once he has swiped on from it.
        // Out of reads with its page on the screen (`backsPageIsHere`), it is still out.
        if let (target, move, _) = targetOnItsWay, move == moves, !touched,
           recordedMoves != moves || (move == backMove && (goingBack != nil || strayBack?.jump == steps) && swipedInMove != move),
           fragmentJumpMove != moves {
            readerLog.notice("place: leaving a jump still on its way; its target kept at \(Self.placeTag(target), privacy: .public)")
            noteTargetLeftFor(target)
            owedJumpTarget = (target, move)
            placeOwed = true
            // Written now, in the caller's own turn: the leave's ordinary write first reads the page, which
            // the chapter still loading holds, and iOS ended Gatefold before it landed (gatefold#309).
            writeJumpTargetAtOnce(target)
        }
        // His swipe's page, seen on the screen, whose words are still being read (`lookForThePageHisDragBrought`).
        if let swipe = swipeBeingSaved, let place = swipe.place, swipe.move == moves, swipe.drags == drags {
            readerLog.notice("place: leaving as his swipe's page is saved; kept at \(Self.placeTag(place), privacy: .public)")
            // A page the layout named before it, its write still on its way, never lands over it. The swipe's own write, with
            // its words and exact position, still does.
            if !swipe.writes { placeWrites += 1 }
            leavePicked()
            writeJumpTargetAtOnce(place)
            return nil
        }
        // So is a contents jump's: the chapter he chose, never the file's first page on its way and never
        // the place before the jump (gatefold#259). The reopen lands it as a place with no words (#250).
        if fragmentJumpMove == moves, recordedMoves != moves, let target = contentsJumpTargetOnLeaving() {
            readerLog.notice("place: leaving mid contents jump; the chapter he chose kept at \(Self.placeTag(target), privacy: .public)")
            noteTargetLeftFor(target)
            owedJumpTarget = (target, moves)
            placeOwed = true
            leavingOnShownPage = nil
            contentsLeftMove = moves
            // Written now, in the caller's own turn: the leave's ordinary write reads the page, which the
            // chapter still loading can hold past the app's suspension (CI run 43222781890 logged the target
            // and never wrote it). That write still follows, and the landing writes over both.
            writeContentsTargetAtOnce(target)
            return target
        }
        // A contents jump still on its way whose chapter has no place yet (an entry never placed inside its
        // file) shows its file's first page, a place he never chose: nothing is written, whether the move is owed
        // or a reflow left that page shown (gatefold#281). The place saved before stands, and a jump that goes on
        // writes its own place where it ends (gatefold#254).
        if fragmentJumpMove == moves {
            leavingOnShownPage = nil
            if closing { takePageNamedMidDragAsHeLeaves() }
            keepSwipeNow()
            readerLog.notice("place: leaving mid contents jump; the page on its way (\(self.page?.currentLocation.map(Self.placeTag) ?? "none", privacy: .public)) is not written")
            return nil
        }
        // No move owed, but a restore that never settled left him the page as it was: that page is what he
        // saw, so it is what the reopen shows (gatefold#133).
        if !placeOwed {
            // Named once, here, before the close counts its move: the write, the inactive write and the
            // reopen picture's tag all carry the same place (`withKeptWords`).
            leavingOnShownPage = shownOnLeavingReadNow().map(withKeptWords)
            if closing { takePageNamedMidDragAsHeLeaves() }
            if leavingOnShownPage == nil { keepSwipeNow() }
            return leavingOnShownPage
        }
        return owedJumpTarget.flatMap { $0.1 == moves && !touched ? $0.0 : nil } ?? page?.currentLocation
    }

    /// Leaving with his last swipe's page not yet written (anyhoo#1534): written now, before any wait. Should the app live
    /// on, whatever write was still to come goes over it. A turn since the swipe is newer, and has its own (`keepTurnNow`).
    private func keepSwipeNow() {
        guard let swipe = moveUnkept else {
            // Its words are read and its write is under way, waiting for the exact position (`writeStillToCome`). That
            // write still follows.
            guard let place = writeStillToCome, keptPlace.map({ Self.samePage($0, place) }) != true,
                  let json = try? place.jsonString() else { return }
            writeAtOnce(place, json, as: "a place whose own write is under way, on leaving")
            // As its own early save counts it (`unmappedPlaceWait`), which now has nothing to do.
            placeKeptUnmappedFor = max(placeKeptUnmappedFor, newestWrittenMove)
            return
        }
        swipeUnkept = nil
        turnUnkept = nil
        savedInHaste = swipe.place
        // A swipe back to the page saved beside his pick writes nothing below, and still leaves the pick.
        if swipe.move == moves { leavePicked() }
        let place = anchorLocator.flatMap { Self.samePage($0, swipe.place) && $0.text.highlight != nil ? $0 : nil } ?? swipe.place
        // Writes from before the swipe, still on their way, give way to it.
        newestWrittenMove = max(newestWrittenMove, swipe.move)
        placeWrites += 1
        // A turn before the swipe has nothing left to keep (`keepTurnNow`).
        placeWrittenFor = max(placeWrittenFor, swipe.move)
        if let kept = keptPlace, Self.samePage(kept, place) { return }
        guard let json = try? place.jsonString() else { return }
        writeAtOnce(place, json, as: "his swipe or turn, on leaving")
    }

    /// The page `keepSwipeNow` wrote, perhaps without its words and always without its exact position.
    @ObservationIgnored private var savedInHaste: Locator?

    /// The page of his last swipe not yet written, or of a turn whose write a jump since has ended.
    private var moveUnkept: (place: Locator, move: Int)? {
        if let swipe = swipeUnkept, (lastTurnMove ?? -1) <= swipe.move { return (swipe.place, swipe.move) }
        guard let turn = turnUnkept, turn.move < moves, max(placeWrittenFor, newestWrittenMove) < turn.move else { return nil }
        return turn
    }

    /// The newest place write under way: its place is chosen, and its exact position is still being mapped.
    @ObservationIgnored private var writeOnItsWay: (place: Locator, move: Int, write: Int)?
    /// Its place, unless a newer write has taken over or it has landed.
    private var writeStillToCome: Locator? {
        writeOnItsWay.flatMap { $0.move == newestWrittenMove && $0.write == placeWrites ? $0.place : nil }
    }

    private func writeAtOnce(_ place: Locator, _ json: String, position: ReadingPosition? = nil, as what: String) {
        placeRecords += 1
        if LaunchOptions.isUITest {
            savedPlaceProbe = Self.probeTag(place)
            savedWordsProbe = place.text.highlight.map(ReaderJS.normalize) ?? ""
        }
        keepingPicked(with: place, json) {
            app.library.recordPlace(bookID: bookID, locatorJSON: json, totalProgression: place.locations.totalProgression ?? 0,
                                    progression: place.locations.progression ?? 0, position: position, at: Date())
        }
        app.library.flushPushes()
        readerLog.notice("place write [r\(self.readerNumber, privacy: .public)]: \(what, privacy: .public), at once, at \(Self.placeTag(place), privacy: .public)")
    }

    /// A jump's target written because the app went inactive with the jump on its way, and what stood before it, should
    /// that jump never go (`jumpNeverWent`).
    @ObservationIgnored private var targetLeftFor: (target: Locator, move: Int, place: Locator?, reported: Locator?, recorded: Int, owed: Bool)?
    private func noteTargetLeftFor(_ target: Locator) {
        guard targetLeftFor?.move != moves else { return }
        let turn = turnPlaceOnItsWay.flatMap { $0.move > placeWrittenFor ? $0.place : nil }
        targetLeftFor = (target, moves, moveUnkept?.place ?? writeStillToCome ?? turn ?? keptPlace, lastReported, recordedMoves, placeOwed)
    }

    /// His jump of `move` never went, so where it was bound is never his place (anyhoo#1533): not on leaving from now, and
    /// one kept already, as the app went inactive with the jump held, gives way to the place before it.
    private func jumpNeverWent(_ move: Int) {
        if jumpOnItsWay?.move == move { jumpOnItsWay = nil }
        if linkInsideFile?.move == move { linkInsideFile = nil }
        // A heading's jump holds off every report while it lands: left set, his next swipes were never kept.
        if fragmentJumpMove == move { fragmentJumpMove = nil }
        guard let left = targetLeftFor, left.move == move, moves == move, !isClosed else { return }
        targetLeftFor = nil
        targetNeverReached = (left.target, move)
        if let owed = owedJumpTarget, owed.1 == move { owedJumpTarget = nil; placeOwed = left.owed }
        recordedMoves = left.recorded
        if lastReported.map({ Self.samePage($0, left.target) }) == true { lastReported = left.reported }
        // The leave's own write of the target, still on its way, gives way too.
        newestWrittenMove = max(newestWrittenMove, move)
        placeWrites += 1
        guard let before = left.place, keptPlace.map({ Self.samePage($0, left.target) }) == true,
              let json = try? before.jsonString() else { return }
        keptPage = before
        writeAtOnce(before, json, as: "the place before a jump that never went")
    }
    /// That target and its move: a leave's write of it that is still reading the page writes nothing.
    @ObservationIgnored private var targetNeverReached: (target: Locator, move: Int)?
    private func isTargetNeverReached(_ l: Locator) -> Bool {
        targetNeverReached.map { $0.move == moves && Self.samePage($0.target, l) } == true
    }

    /// A jump's target, as he leaves it on its way (gatefold#309): written with no read of the page, which is
    /// still the one before the jump and whose chapter load can hold any script until iOS has ended Gatefold.
    /// As `keepTurnNow`, the move is not counted as kept: the leave's ordinary write still follows, with the
    /// mapped position, and the jump's own report, should the app live on, writes his page and its words over it.
    private func writeJumpTargetAtOnce(_ here: Locator) {
        // An older write still on its way gives way to this move, whether or not it is written again here.
        newestWrittenMove = max(newestWrittenMove, moves)
        if let kept = keptPlace, kept.href == here.href, kept.locations.progression == here.locations.progression { return }
        guard let json = try? here.jsonString() else {
            readerLog.notice("place write [r\(self.readerNumber, privacy: .public)]: the jump's target could not be encoded; not written at once")
            return
        }
        placeRecords += 1
        if LaunchOptions.isUITest {
            savedPlaceProbe = Self.probeTag(here)
            savedWordsProbe = ""
        }
        keepingPicked(with: here, json) {
            app.library.recordPlace(bookID: bookID, locatorJSON: json, totalProgression: here.locations.totalProgression ?? 0,
                                    progression: here.locations.progression ?? 0, at: Date())
        }
        app.library.flushPushes()
        readerLog.notice("place write [r\(self.readerNumber, privacy: .public)]: the jump's target written on leaving, at once, at \(here.locations.totalProgression ?? -1, privacy: .public)")
    }
    /// Writes the place a reflow owed, as he leaves: the reader may have closed, and the reflow may
    /// still be under way. Only the place; nothing on screen changes. If he hasn't closed the book
    /// (the app only went inactive), the debt stands: a reflow that settles later still records his
    /// own words over this write, as it would have without it. So does the page a stalled restore left
    /// him (`reflowDidFinish` writes the settled page back over it).
    func keepOwedPlace(_ here: Locator) async {
        keepShownPageNow(here)
        let shown = shownKeptNow.map { $0.href == here.href && $0.locations.progression == here.locations.progression } == true
        shownKeptNow = nil
        leavingOnShownPage = nil
        guard placeOwed || shown, !isWarming else { return }
        let recordedBefore = recordedMoves
        // A jump still on its way (gatefold#279): its own report may arrive during this write's waits and
        // be judged already kept, clearing the debt; the move stays open to it either way, so his page's
        // words are still written once Readium reports it.
        let jumpOwed = (linkInsideFile?.move == moves || jumpOnItsWay?.move == moves || (sharesItsFileUnplaced && awaitedJump?.isBack == true)) && owedJumpTarget.map { $0.0.href == here.href && $0.0.locations.progression == here.locations.progression } == true
        if !shown {
            readerLog.notice("place: recorded the move a reflow held, on leaving, at \(here.locations.totalProgression ?? -1, privacy: .public) moves \(self.moves, privacy: .public) recorded \(self.recordedMoves, privacy: .public)")
        }
        if isClosed { owedJumpTarget = nil }
        // Still open (the app only went inactive): once the restore settles, the page it settles on is
        // the one he sees again, and it is written back over this one. Noted before the write's own wait.
        // The shown page's write took its move when it was written (`keepShownPageNow`), not now.
        let movesAtWrite = shown ? (shownLeaveWrite?.move ?? moves) : moves
        // A contents jump left on its way (gatefold#259) that has landed since: its landing is the place,
        // and the target is not written over it.
        // A contents jump left on its way (gatefold#259): its target was written at once as he left
        // (`writeContentsTargetAtOnce`), and its landing writes over it. No write here waits on the page:
        // one held by the loading chapter could finish after the landing and stand over it. The close
        // counts its own move, so the jump's is the one before it.
        let contentsLeft = contentsLeftMove.map { $0 == moves || (isClosed && $0 == moves - 1) } == true
        if shown { await mapShownPagePosition(here) } else if contentsLeft {
            readerLog.notice("place: the contents jump left on its way had its target written at once; its landing writes over it")
            await afterLeaveWrite?()
        } else {
            if jumpOwed { leaveWriteMove = moves; reportWroteInLeave = false }
            await locationDidChange(here, hisMove: true, placeOnly: true, leaving: true)
            if jumpOwed { leaveWriteMove = nil }
            await afterLeaveWrite?()
        }
        // The restore settled during that wait: its write-back may have gone first, so this one follows it.
        if shown, !isClosed, keeper.reflowing == nil, moves == movesAtWrite, !touchedSinceLocation, let words = anchorLocator {
            shownWrittenOpen = nil
            readerLog.notice("place: the restore settled while the page it left was written; its page written back at \(words.locations.totalProgression ?? -1, privacy: .public)")
            layoutOnly = false
            await locationDidChange(words, hisMove: true, placeOnly: true)
            if moves == movesAtWrite, !touchedSinceLocation { layoutOnly = true }
        }
        // Handed back to the next report, unless the jump's own report already wrote his page meanwhile: a
        // later report of the same move (the layout settling) would then write over his words.
        if !isClosed, placeOwed || jumpOwed, recordedMoves == moves, !(jumpOwed && reportWroteInLeave) {
            recordedMoves = recordedBefore
        }
    }

    /// Leaving on the page a stalled restore left him: written now, in the caller's own turn (the close,
    /// the app going inactive), before any Task or wait. The page under a stalled restore can hold any
    /// script or resource load, and the app may be ended a moment after he leaves (gatefold#133: the
    /// write waited on the chapter's mapping, and the reopen kept the page from before the rotation).
    /// His words go with it if the page gave them; the mapped position follows on the same place (`keepOwedPlace`).
    /// Does nothing unless `owedPlaceOnLeaving` named that page; safe to call again.
    func keepShownPageNow(_ here: Locator) {
        guard let leaving = leavingOnShownPage, !isWarming else { return }
        leavingOnShownPage = nil
        guard leaving.href == here.href, leaving.locations.progression == here.locations.progression else { return }
        shownKeptNow = here
        // The page as shown is the place now: no longer the layout's, whatever the reflow before it set.
        layoutOnly = false
        readerLog.notice("place write [r\(self.readerNumber, privacy: .public)]: the page a restore left unsettled, on leaving, at \(here.locations.totalProgression ?? -1, privacy: .public)")
        writeShownPageAtOnce(here)
        if !isClosed, let written = shownLeaveWrite { shownWrittenOpen = written.move }
        // Sent now too: the caller's own send may already have gone.
        app.library.flushPushes()
    }
    @ObservationIgnored private var shownKeptNow: Locator?

    /// The place the library keeps for this book now.
    var keptPlace: Locator? { app.library.book(bookID)?.locatorJSON.flatMap { try? Locator(jsonString: $0) } }

    /// `here` with his first words when it has none and the place kept now is that very place with words
    /// (his turn's write before the stalled restore showed the same page). Readium's bare progression sits
    /// on a page boundary, and a reopen can land on either side of it (gatefold#133: one page early).
    /// Only while nothing has moved since that write (no turn, jump or landing not yet kept; or no move at
    /// all since the open, the kept place being the one opened): a new page never inherits the old page's words.
    private func withKeptWords(_ here: Locator) -> Locator {
        guard here.text.highlight == nil, !hasMoved || recordedMoves == moves,
              let kept = keptPlace,
              kept.text.highlight != nil, kept.href == here.href,
              kept.locations.progression == here.locations.progression else { return here }
        readerLog.notice("place write [r\(self.readerNumber, privacy: .public)]: the page left has no words; the kept place's words go with it (same place)")
        return here.copy(text: { $0 = kept.text })
    }

    /// The shown page's leave write, at once: the place as noted (with his first words if the page gave
    /// them before he left, `reflowShownUnsettled`), no position mapped, no wait. The words matter: under a
    /// stalled restore Readium's progression can name a page beside the one shown, and the reopen found
    /// that page (CI 43034011191: written at once, words never attached before the app was ended).
    @ObservationIgnored private var shownLeaveWrite: (records: Int, move: Int, json: String)?
    /// Each step of that write, for tests: "written", "position mapped (cfi)" or "(percent only)", "gave up".
    @ObservationIgnored private(set) var shownLeaveSteps: [String] = []
    private func writeShownPageAtOnce(_ here: Locator) {
        guard let json = try? here.jsonString() else {
            readerLog.notice("place write [r\(self.readerNumber, privacy: .public)]: the page left unsettled could not be encoded; not written")
            return
        }
        // As the ordinary leave write keeps it (`locationDidChange(leaving:)`): kept as of now.
        if isClosed { placeOwed = false }
        lastReported = here
        recordedMoves = moves
        placesLeftBehind()
        newestWrittenMove = max(newestWrittenMove, moves)
        placeRecords += 1
        placeWrittenFor = max(placeWrittenFor, moves)
        if LaunchOptions.isUITest { savedPlaceProbe = Self.probeTag(here) }
        app.library.recordPlace(bookID: bookID, locatorJSON: json, totalProgression: here.locations.totalProgression ?? 0,
                                progression: here.locations.progression ?? 0, at: Date())
        shownLeaveWrite = (placeRecords, moves, json)
        shownLeaveSteps.append("written")
        if LaunchOptions.isUITest { savedWordsProbe = here.text.highlight.map(ReaderJS.normalize) ?? "" }
        readerLog.notice("place write [r\(self.readerNumber, privacy: .public)]: the page left unsettled written on leaving, at once, at \(here.locations.totalProgression ?? -1, privacy: .public), \(here.text.highlight == nil ? "no words" : "with his first words", privacy: .public)")
    }
    /// A contents jump's target, as he leaves it on its way (gatefold#259): kept as of now, with no read of
    /// the page, which is still on the place before the jump. Unlike `writeShownPageAtOnce`, `lastReported`
    /// is left alone: the page shown is still the one from before the jump, not this target.
    private func writeContentsTargetAtOnce(_ here: Locator) {
        guard let json = try? here.jsonString() else {
            readerLog.notice("place write [r\(self.readerNumber, privacy: .public)]: the contents jump's target could not be encoded; not written at once")
            return
        }
        recordedMoves = moves
        placesLeftBehind()
        newestWrittenMove = max(newestWrittenMove, moves)
        placeWrittenFor = max(placeWrittenFor, moves)
        placeRecords += 1
        if LaunchOptions.isUITest { savedPlaceProbe = Self.probeTag(here) }
        app.library.recordPlace(bookID: bookID, locatorJSON: json, totalProgression: here.locations.totalProgression ?? 0,
                                progression: here.locations.progression ?? 0, at: Date())
        app.library.flushPushes()
        readerLog.notice("place write [r\(self.readerNumber, privacy: .public)]: the contents jump's target written on leaving, at once, at \(here.locations.totalProgression ?? -1, privacy: .public)")
    }
    /// The exact position for that same write, when the chapter's mapping comes (it reads the chapter, which a
    /// stalled page can hold: gatefold#240): written only over that very write (no newer place, no newer
    /// move, the library still holding it), the same locator, never anywhere else.
    private func mapShownPagePosition(_ here: Locator) async {
        guard let written = shownLeaveWrite else { return }
        guard here.text.highlight != nil else {
            readerLog.notice("place write [r\(self.readerNumber, privacy: .public)]: no words for the page left unsettled; its place kept without them")
            return
        }
        let now = Date()
        await placeWriteWait()
        let exact = await mapper?.position(for: BookLocation(here), at: now)
        guard placeRecords == written.records, moves == written.move, newestWrittenMove == written.move,
              app.library.book(bookID)?.locatorJSON == written.json else {
            shownLeaveSteps.append("gave up")
            readerLog.notice("place write [r\(self.readerNumber, privacy: .public)]: the position for the page left unsettled gave up (a newer place or move came first)")
            return
        }
        placeRecords += 1
        if LaunchOptions.isUITest { savedPlaceProbe = Self.probeTag(here) }
        app.library.recordPlace(bookID: bookID, locatorJSON: written.json, totalProgression: here.locations.totalProgression ?? 0,
                                progression: here.locations.progression ?? 0,
                                position: exact.map { var p = $0; p.totalProgression = here.locations.totalProgression ?? p.totalProgression; return p },
                                at: now)
        shownLeaveWrite = (placeRecords, written.move, written.json)
        shownLeaveSteps.append(exact?.cfi != nil ? "position mapped (cfi)" : "position mapped (percent only)")
        readerLog.notice("place write [r\(self.readerNumber, privacy: .public)]: position mapped for the page left unsettled, at \(here.locations.totalProgression ?? -1, privacy: .public), cfi \(exact?.cfi != nil, privacy: .public)")
    }

    /// He chose to stay on this page: the offer goes, and no place that comes later moves it.
    func stayHere() {
        touchedSinceOpen = true
        dismissSuggestion()
    }

    func dismissSuggestion() {
        offersHisPlace = false
        standbyOwed = nil
        page?.dropStandby()
        suggestionLocator = nil
        suggestionRemote = nil
        suggestionCloud = nil
        withAnimation(Motion.banner) { suggestion = nil }
        hideSlip()
    }

    // MARK: Layout

    func updateLayout(_ new: ReaderLayout, reason: ReflowReason) {
        guard new != layout else { return }
        readerLog.notice("layout \(new.posture.rawValue, privacy: .public) \(new.pageFrame.width, privacy: .public)x\(new.pageFrame.height, privacy: .public)")
        // Tabletop is the page it is flat (`ReaderLayoutResolver`): half open and back re-lays out nothing, so it names
        // no reflow either (a reason left waiting would be taken by the next one, a new look's).
        let columnsChanged = new.columns != layout.columns
        if columnsChanged || new.pageFrame.size != layout.pageFrame.size {
            pendingReflowReason = reason
        }
        let clearanceChanged = new.textTopClearance != layout.textTopClearance
        let bandChanged = new.startsAtControls != layout.startsAtControls
        postureLeaf = PostureLeaf.plays(from: layout.posture, to: new.posture, scrolls: scrollsReflowable, hasFold: hasFold,
                                        hingeMoved: hingeMovedLately)
        if new.posture != layout.posture { hingeMovedAt = nil }
        layout = new
        if clearanceChanged { host?.refreshScrollInset() }
        if bandChanged { host?.refreshPageBand() }
        if columnsChanged {
            applyPreferences(reflow: true)
        } else {
            marginsFollowLayout()
        }
    }

    /// The host has loaded its view and taken its place as `host`. It was made with the opening's one column, and a
    /// layout that came before now, with the reader up while the host waited for the warm page (`hostWaits`), reached
    /// no host: an iPad reopened in landscape had its spread laid out by Readium's guess, with no rotation reflow and
    /// so no restore, and his words on the right page (main run 47765021677). Its column change is made now, as it
    /// was when the layout came after the host.
    func hostIsHere() {
        if layout.columns != .one {
            applyPreferences(reflow: true)
        } else {
            marginsFollowLayout()
        }
    }

    /// The page opens laid out for the placeholder layout's width, a phone's, before the screen is measured. Its
    /// margins keep a share of the page's width, and that share and Readium's gutter step at a few widths, so kept,
    /// an iPad's portrait page was read with a phone's margins (while the page count used the iPad's) until its
    /// first turn on its side set the real ones; turned back, his words fell a third of a page down another page
    /// (gatefold#302). So a new layout whose width crosses one of those steps gives the page its margins, even
    /// with the same columns; within a step they stay as they are, so a live resize never reflows on every width.
    /// Called on each new layout and when the host has loaded (a layout can come before there is a page).
    func marginsFollowLayout() {
        guard host != nil, publication.metadata.layout != .fixed, layout.pageFrame.width > 0,
              Self.marginBand(columns: layout.columns, viewWidth: layout.pageFrame.width) != marginsLaidFor else { return }
        // Nothing to keep before the page is shown; after, a reflow keeps his words.
        applyPreferences(reflow: pageReady)
    }

    /// The steps the page's margins were last laid out at (`applyPreferences`, or the opening).
    @ObservationIgnored private var marginsLaidFor: MarginBand?
    /// What the page's margins (`appliedPageMargins`) were last worked out from.
    @ObservationIgnored private var marginsBasis: MarginsBasis?
    /// The margin multiplier the page was last given. Within a step it can differ from the one the width would
    /// call for, and the counters lay pages out with the page's own (`ReaderHostController.countPages`), so the
    /// counts are keyed on it (`screenLayout`).
    private var appliedPageMargins: Double?
    struct MarginBand: Equatable {
        let widePage: Bool
        let gutter: Double
    }
    /// What the page's margins are worked out from: his Margins, the columns and the width's step.
    struct MarginsBasis: Equatable {
        let choice: PageMargins
        let columns: GatefoldCore.ColumnCount
        let band: MarginBand
    }

    /// The margins a new look gives the page: the ones it was laid out with while nothing they are worked out from has
    /// changed, else `fresh`. Within a step the width alone never moves them (`marginsFollowLayout`), and a look that
    /// isn't about them mustn't either: on the folded Duo the book opens with margins worked out for the placeholder
    /// width, and the first change of Justify, a font or the paper worked them out afresh, cut the book into new pages
    /// and left his words dozens of words down the page; a change of paper has no restore to bring them back.
    static func pageMargins(fresh: Double?, applied: Double?, laidFor: MarginsBasis?, now: MarginsBasis) -> Double? {
        guard let applied, laidFor == now else { return fresh }
        return applied
    }

    /// The steps `epubPreferences`' margins take at this width: a wide page's share or a narrow one's, and
    /// Readium's gutter.
    static func marginBand(columns: GatefoldCore.ColumnCount, viewWidth: CGFloat) -> MarginBand {
        let view = Double(viewWidth)
        let page = columns == .two ? view / 2 : view
        return MarginBand(widePage: page >= PageMargins.widePage, gutter: PageMargins.readiumGutter(viewWidth: view))
    }

    func consumeReflowReason() -> ReflowReason? {
        defer { pendingReflowReason = nil }
        return pendingReflowReason
    }

    private var reflowCount = 0

    /// The page the 12 s watchdog showed him while the restore under it hadn't settled, and `moves` then.
    /// Until that restore ends or he moves, that page is the one he sees (gatefold#133).
    @ObservationIgnored private var shownUnsettled: (locator: Locator, move: Int, measured: Bool)?
    /// Leaving on that page: `keepOwedPlace` keeps it though no move is owed. Set as he leaves, before
    /// `close()` counts its own move.
    @ObservationIgnored private var leavingOnShownPage: Locator?
    private var shownOnLeaving: Locator? {
        guard let shown = shownUnsettled, shown.move == moves, keeper.reflowing != nil, !touchedSinceLocation else { return nil }
        return shown.locator
    }

    /// `shownOnLeaving`, read from the screen now when the watchdog's note couldn't be: that note is then
    /// Readium's name for the page, which under a stalled restore can still be the page before the
    /// rotation, his kept place, and so took his words to a spread that doesn't start with them
    /// (gatefold#346, CI 43321734349 and 43370826599). The span is native, so it answers while the page's
    /// scripts wait on the restore. Unread now too, Readium's name stands, as before.
    /// In Scroll the span is never read, and the words the page gives as it comes up are paired with that same name, the
    /// chapter's start: they don't make it his page either (gatefold#1477).
    private func shownOnLeavingReadNow() -> Locator? {
        guard let shown = shownOnLeaving, let note = shownUnsettled, !note.measured,
              shown.text.highlight == nil || pageTurn == .scroll else { return shownOnLeaving }
        guard let span = page?.spanOnScreenNow(of: shown) else {
            // Nothing says where that page is but Readium, whose name can be the chapter's start under a restore that
            // stalled: a place saved before it stands instead (gatefold#1177).
            // Only when that place is his newest move's: one not yet written is nearer Readium's name than the page before.
            if let kept = keptPlace, !Self.samePage(kept, shown),
               !hasMoved || (recordedMoves == moves && max(placeWrittenFor, placeKeptUnmappedFor) >= moves) {
                readerLog.notice("reflow: the page shown unsettled, unread at the watchdog, is still unread as he leaves; the place saved before stands (\(Self.placeTag(kept), privacy: .public)), not Readium's name (\(Self.placeTag(shown), privacy: .public))")
                return nil
            }
            readerLog.notice("reflow: the page shown unsettled, unread at the watchdog, is still unread as he leaves; Readium's name stands")
            return shown
        }
        let here = pageOnScreen(shown, span)
        shownUnsettled = (here, note.move, true)
        readerLog.notice("reflow: the page shown unsettled, unread at the watchdog, read from the screen as he leaves at \(here.locations.totalProgression ?? -1, privacy: .public)")
        return here
    }

    /// `moves` when the page a stalled restore left him was written while the book stayed open.
    @ObservationIgnored private var shownWrittenOpen: Int?

    /// The watchdog showed the page as it is, its restore still unsettled: noted as Readium names it, then
    /// by its first words (`words`) if the page answers while the note stands.
    /// Returns the note's number; its words come back with it (`wordsFor`), and count only while that
    /// note is still the one standing.
    @discardableResult
    func reflowShownUnsettled(_ here: Locator, onScreen: ClosedRange<Double>? = nil, wordsFor note: Int? = nil) -> Int? {
        guard keeper.reflowing != nil, !isClosed, !isWarming else { return nil }
        if let note { guard let shown = shownUnsettled, shown.move == moves, note == shownNotes else { return nil } }
        else { shownNotes += 1 }
        var here = here
        var measured = false
        if note == nil, let onScreen, here.text.highlight == nil { here = pageOnScreen(here, onScreen); measured = true }
        // The words come paired with Readium's location, the very name a note from the screen distrusts:
        // only the words are taken, on the note's own place (gatefold#276).
        if note != nil, let shown = shownUnsettled { here = shown.locator.copy(text: { $0 = here.text }); measured = shown.measured }
        shownUnsettled = (here, moves, measured)
        readerLog.notice("reflow: the page shown unsettled is at \(here.locations.totalProgression ?? -1, privacy: .public)")
        return shownNotes
    }
    @ObservationIgnored private var shownNotes = 0

    /// The page shown unsettled as the screen has it (`onScreen`: the chapter's span in view), not as
    /// Readium names it. Under a stalled restore Readium's location can be stale (the chapter's start, with
    /// the page further on: PR #285's run 43147454242), and even when right it is the page's first column,
    /// a boundary the reopen can round onto the page before (CI 43075159905). So the place is the middle of
    /// the page on screen, gatefold#276. When that page starts at his kept place and nothing has moved
    /// since, it is his kept page: its own place, so his words go with it (`withKeptWords`, gatefold#133).
    private func pageOnScreen(_ named: Locator, _ onScreen: ClosedRange<Double>) -> Locator {
        let width = onScreen.upperBound - onScreen.lowerBound
        if !hasMoved || recordedMoves == moves, let kept = keptPlace, kept.text.highlight != nil,
           kept.href == named.href, let at = kept.locations.progression, abs(at - onScreen.lowerBound) <= width * 0.05 {
            return named.copy(locations: { $0.progression = at; $0.totalProgression = kept.locations.totalProgression ?? $0.totalProgression })
        }
        let middle = onScreen.lowerBound + width / 2
        var total = named.locations.totalProgression
        let href = named.href.string
        if let i = readingOrderHrefs.firstIndex(of: href) ?? readingOrderHrefs.firstIndex(where: { href.hasPrefix($0) }),
           i < resourceStarts.count {
            let start = resourceStarts[i]
            let end = i + 1 < resourceStarts.count ? resourceStarts[i + 1] : 1
            total = start + middle * (end - start)
        }
        readerLog.notice("reflow: the page shown unsettled is on screen at \(onScreen.lowerBound, privacy: .public)..\(onScreen.upperBound, privacy: .public) of its chapter (Readium named \(named.locations.progression ?? -1, privacy: .public)); kept at its middle")
        return named.copy(locations: { $0.fragments = []; $0.progression = middle; $0.totalProgression = total })
    }

    /// `swipedBefore`: his drags had taken the page elsewhere as it began; nil when an earlier reflow was still running.
    func reflowDidBegin(swipedBefore: Bool? = nil) {
        // One turn can begin two layout changes, and only the first finds the screen as he left it.
        if page?.screenNow().map(isWhereTheScrollBegan) == true { scrollWasBackAsHeTurned = true }
        keepSwipeUnderReflow()
        // A swipe kept just now is not saved again at the words put back.
        if let swipedBefore { swipeUnsavedAtReflow = swipedBefore && swipeKeptUnderReflow == nil && dragsSinceLocation > 0 && touchedSinceLocation }
        dragsAtReflow = drags
        draggedSinceReflow = false
        dragOwesItsPage = false
        letGoOfATap("before a reflow")
        shownUnsettled = nil
        shownNotes += 1
        takePageBeingRead()
        reflowCount += 1
        reflowTouches = 0
        landingChecks = 0
        restoredMove = nil
        reflowLostHisWords = nil
        anchorCheck = "settling \(reflowCount)"
        if LaunchOptions.isUITest { reflowProbe = "\(reflowCount) reflowing"; reflowBegan = .now }
    }

    /// The last reflow began before Readium had named the page of a swipe of his.
    /// Nil with no page that measures his drags.
    @ObservationIgnored private var swipeUnsavedAtReflow: Bool?
    /// The reflow has put his words back on the screen, or no drag of his took the page anywhere since it began: one from before it brings
    /// no page any more, though his finger is still down, and the next page named is the layout's (#1727). A swipe not saved
    /// before it is saved now, at the words put back. A scroll read as the device turned is judged once he lifts (`hisHandLetGo`).
    private func letGoOfTheDragsBeforeTheReflow() {
        guard let swiped = swipeUnsavedAtReflow else { return }
        swipeUnsavedAtReflow = nil
        guard touchedSinceLocation, dragsSinceLocation > 0, drags == dragsAtReflow, dragMovesThePage, !placeOwed, !isClosed, !isWarming,
              wordsBeforeTheTurn == nil, keeper.anchor?.text != nil, restoredMove == moves || page?.hisDragsSprangBack == true else { return }
        touchesSinceLocation = 0
        readerLog.notice("reflow: his drag from before it is over; the page it was on is put back")
        guard swiped, let words = anchorLocator else { return }
        hasMoved = true
        let move = moves, reflow = reflowCount
        Task { [weak self] in
            guard let self, self.moves == move, self.reflowCount == reflow, !self.isClosed, !self.touchedSinceLocation,
                  self.keeper.reflowing == nil else { return }
            self.layoutOnly = false
            await self.locationDidChange(words, hisMove: true, placeOnly: true)
            if self.moves == move, !self.touchedSinceLocation { self.layoutOnly = true }
        }
    }

    /// The page a move of his reached, until the words there are read.
    @ObservationIgnored private var pageBeingRead: (place: Locator, move: Int, swipes: Int, read: Int)?
    @ObservationIgnored private var pageReads = 0
    private func beginReading(_ place: Locator) -> Int {
        pageReads += 1
        pageBeingRead = (place, moves, swipesReported, pageReads)
        return pageReads
    }
    /// A newer read keeps its own page.
    private func endReading(_ read: Int?) { if let read, pageBeingRead?.read == read { pageBeingRead = nil } }

    /// The layout changes while those words are read. The read counts as none (it may mix two layouts), so the words held
    /// are still an earlier page's, and the restore went back to it: a launch jump to 31% ended on the book's cover
    /// (anyhoo#1794). The page he reached is put back instead, by its place, and its words are taken once it is laid
    /// out (`reflowDidFinish`). A jump of his has its own (`takeJumpUnderReflow`).
    private func takePageBeingRead() {
        guard let read = pageBeingRead, read.move == moves, read.swipes == swipesReported, hisNewestJump == nil,
              anchorMove < moves || anchorSwipes < swipesReported, keeper.reflowing != nil, !isClosed else { return }
        pageBeingRead = nil
        keeper.turnUnderReflow(ReadingAnchor(href: read.place.href.string, progression: read.place.locations.progression ?? 0, text: nil))
        anchorLocator = read.place
        pagePutBackUnread = (read.place, moves, swipesReported)
        readerLog.notice("reflow: the page he reached was still being read; the restore puts back its place at \(Self.placeTag(read.place), privacy: .public)")
    }
    /// Such a page, and his moves and swipes as a reflow took it.
    @ObservationIgnored private var pagePutBackUnread: (place: Locator, move: Int, swipes: Int)?
    /// Such a page shown on the right of two, the words taken being the left one's.
    @ObservationIgnored private var placeOnSpread: (place: Locator, move: Int, swipes: Int)?

    /// He has swiped on from it, in a way that no count of his moves or swipes tells.
    private func letGoOfThePagePutBack() {
        pagePutBackUnread = nil
        placeOnSpread = nil
    }

    /// Two pages become one: the left page's words would bring back the page before his, as they did for a place he
    /// picked (`takeJumpOnSpread`). Until he moves on, his own is what one page shows.
    private func takePlaceOnSpread() {
        guard let his = placeOnSpread, keeper.reflowing != nil, page?.showsTwoPages == false, !isClosed else { return }
        placeOnSpread = nil
        guard his.move == moves, his.swipes == swipesReported, keeper.restoreMayMove(move: hisMoves) else { return }
        keeper.turnUnderReflow(ReadingAnchor(href: his.place.href.string, progression: his.place.locations.progression ?? 0, text: nil))
        anchorLocator = his.place
        pagePutBackUnread = his
        readerLog.notice("reflow: two pages become one; the page he had reached is what it shows, at \(Self.placeTag(his.place), privacy: .public)")
    }

    /// The move on whose page a swipe was kept as this reflow began (`keepSwipeUnderReflow`).
    @ObservationIgnored private var swipeKeptUnderReflow: Int?

    /// The layout changes before the page his finished swipe left him on is saved: it is his place, and the one the restore
    /// puts back, by its words if they were read and else by where it is in its chapter.
    private func keepSwipeUnderReflow() {
        swipeKeptUnderReflow = nil
        let end = swipeEndsAsHeTurns.flatMap { $0.move == moves && $0.reflow == reflowCount ? $0.place : nil }
        swipeEndsAsHeTurns = nil
        guard pageTurn == .slide, !isClosed, !isWarming else { return }
        let place: Locator
        if let left = pageHisHandLeft, let held = left.held, left.mark.move == moves {
            place = left.words ?? swipeUnkept.flatMap { $0.report == left.report ? $0.place : nil } ?? held
            let later = laterTouches(than: left.touches), laterDrags = max(0, drags - left.drags)
            touchesSinceLocation = later
            dragsSinceLocation = min(dragsSinceLocation, laterDrags)
        } else if let named = end ?? namedMidDrag, namedMidDrag != nil, isHeldPageDragged, end != nil || page?.isUnderHisHand != true,
                  Self.pageMoved(lastReported, named), lastReported.map({ Self.samePage($0, named) }) != true {
            letGoOfThePageNamedMidDrag()
            place = named
            touchesSinceLocation = 0
        } else {
            return
        }
        pageHisHandLeft = nil
        namedUnderHisHand = nil
        takeAsHisPlace(place)
        swipeUnkept = (place, moves, locationReports)
        keepSwipeNow()
        swipeKeptUnderReflow = moves
        readerLog.notice("reflow: his swipe's page, not yet saved, is the place the restore puts back (\(Self.placeTag(place), privacy: .public))")
    }

    /// The reader is on `place`, a page of his that no report has brought it: it is the one a layout change puts back.
    private func takeAsHisPlace(_ place: Locator) {
        letGoOfThePagePutBack()
        let anchor = ReadingAnchor(href: place.href.string, progression: place.locations.progression ?? 0,
                                   text: place.text.highlight.map(ReaderJS.normalize))
        if keeper.reflowing != nil { keeper.turnUnderReflow(anchor) } else { keeper.userSettled(on: anchor) }
        anchorLocator = place
        wordsRead(move: moves, swipes: swipesReported)
        lastReported = place
        location = place
        hasMoved = true
        readOnAfterJump()
        hisSteps += 1
        landed(takeStep(), at: place)
    }

    /// The page a finished swipe was going to as the iPad turned, until the turn's reflow begins (`keepSwipeUnderReflow`).
    @ObservationIgnored private var swipeEndsAsHeTurns: (place: Locator, move: Int, reflow: Int)?
    /// A swipe he has let go of has its page named and not saved.
    var holdsASwipe: Bool { pageTurn == .slide && namedMidDrag != nil && isHeldPageDragged }

    /// The iPad turns with his swipe over and its page not saved. The reader has put the page it was going to on the screen,
    /// before the new layout. Returns that page, whose words are still to be read (`takeSwipeWordsAsHeTurns`).
    /// `inAnotherChapter`: it is still sliding there, and that chapter's page is known only once Readium has named it.
    /// `asNamed`: the page is his swipe's before the drag under way, which Readium has named (`namedTheSwipeBefore`). Readium
    /// can have named one on that drag's way since, so it is the page `dragged` points back from the screen, if that is known.
    @discardableResult func swipeEndsNowAsHeTurns(inAnotherChapter: Bool = false, asNamed: Bool = false, dragged: Double? = nil) -> Locator? {
        guard holdsASwipe, !isClosed else { return nil }
        if asNamed {
            let place = dragged.flatMap { wholePageOnScreen(movedBy: -$0) } ?? namedMidDrag
            swipeEndsAsHeTurns = place.map { ($0, moves, reflowCount) }
            return place
        }
        let named = namedMidDrag.flatMap { $0.href != lastReported?.href ? $0 : nil }
        guard let place = inAnotherChapter ? named : wholePageOnScreen() else { return nil }
        swipeEndsAsHeTurns = (place, moves, reflowCount)
        return place
    }

    /// Its words, which find it in the new layout. Words of any other page are left.
    func takeSwipeWordsAsHeTurns(_ words: Locator) {
        guard !isClosed, let text = words.text.highlight, !text.isEmpty else { return }
        let placed = words.copy(locations: { $0.totalProgression = self.totalProgression(of: words) ?? $0.totalProgression })
        if let end = swipeEndsAsHeTurns {
            if end.move == moves, Self.samePage(end.place, words) { swipeEndsAsHeTurns?.place = placed }
            return
        }
        guard swipeKeptUnderReflow == moves, !touchedSinceLocation, keeper.reflowing != nil, let place = anchorLocator,
              place.text.highlight == nil, Self.samePage(place, words) else { return }
        keeper.turnUnderReflow(ReadingAnchor(href: words.href.string, progression: words.locations.progression ?? 0, text: ReaderJS.normalize(text)))
        anchorLocator = placed
    }

    /// Its layout has ended: the page is saved again, with its words.
    private func keepSwipeKeptUnderReflow(_ move: Int) async {
        func stands() -> Bool { moves == move && !isClosed && !touchedSinceLocation && keeper.reflowing == nil }
        guard stands() else { return }
        if keeper.anchor?.text == nil { await captureAnchor(ifStill: { stands() }) }
        guard stands(), let words = anchorLocator else { return }
        await keepAsHisPlace(words)
    }

    /// Saves words of his read before the page can be, with their exact position.
    private func keepAsHisPlace(_ words: Locator) async {
        let move = moves
        hasMoved = true
        layoutOnly = false
        await locationDidChange(words, hisMove: true, placeOnly: true)
        if moves == move, !touchedSinceLocation { layoutOnly = true }
    }

    var reflowSettledAt: Date?
    /// How long after a reflow ends a report is still the reflow's (its restore landing, the layout settling).
    /// Tests that judge such a report lengthen it, so a slow runner can't push their reports past it.
    @ObservationIgnored var reflowReportWindow: TimeInterval = 1.2
    @ObservationIgnored private(set) var landingChecks = 0

    /// The move whose reflow's restore last put his words on screen. A report with no move, jump or touch of
    /// his since then is the layout's (`isLayoutAfterRestore`).
    @ObservationIgnored private var restoredMove: Int?

    /// The move at which the last reflow's check found his words off the screen ("anchor-lost"); nil once a check
    /// finds them. A report with no move, jump or touch of his since then is the layout's, and the page it names is
    /// not his place: gatefold#1079 (main run 47602411844, "Unfold at 0.31 / Place") read his anchor again from the
    /// spread a restore had wrongly left on screen, and his place became the spread after his words.
    @ObservationIgnored private var reflowLostHisWords: Int?

    /// The words held as a reflow's restore ended with the page never read, or with his place still owed: they may be from
    /// before he came to the page (gatefold#143). Until others are read, no touch of his has them looked for again.
    @ObservationIgnored private var wordsMayNotBeHis: (reflow: Int, words: ReadingAnchor?)?
    private var holdsWordsThatMayNotBeHis: Bool {
        wordsMayNotBeHis.map { $0.reflow == reflowCount && $0.words == keeper.anchor } ?? false
    }

    /// The words held, when they were read with the page part way through a swipe (`isBetweenPages`), and the layout then.
    @ObservationIgnored private var wordsReadBetweenPages: (words: ReadingAnchor, reflow: Int, screen: ScreenNow?)?
    /// Read part way through a swipe that sprang back, his words can start on a spread's right page: he let go of that
    /// spread, so they stay on their side and are only looked for on the screen. A new layout places them as ever, one
    /// that lands late with no reflow of its own included.
    private func staysOnTheSideHeLeft(_ anchor: ReadingAnchor) -> Bool {
        guard let read = wordsReadBetweenPages, read.words == anchor, read.reflow == reflowCount else { return false }
        return Self.isOneLayout(read.screen, page?.screenAsItIs())
    }
    private static func isOneLayout(_ then: ScreenNow?, _ now: ScreenNow?) -> Bool {
        guard let then, let now else { return true }
        return then.path == now.path && abs(then.scrollWidth - now.scrollWidth) < 1 && abs(then.viewportWidth - now.viewportWidth) < 1
    }

    private var hisWordsWaitForHisHand: Bool { looksOnceHeLetsGo && letGoWatch?.placing == true }

    private func isLayoutAfterLostReflow(hisMove: Bool, duringTurn: Bool) -> Bool {
        (reflowLostHisWords == moves || (hisWordsWaitForHisHand && !holdsWordsThatMayNotBeHis)) && !hisMove && !duringTurn && !touchedSinceLocation && keeper.reflowing == nil
    }

    /// A report after a reflow's restore put his words on screen, with no move, jump or touch of his since: only
    /// the layout can have moved the page. Readium lays the page out again once the new column count reaches it,
    /// and keeps its own place, which can come after the restore's last look; on CI's loaded iPad it left him a
    /// page before or after his (gatefold#482).
    private func isLayoutAfterRestore(hisMove: Bool, duringTurn: Bool) -> Bool {
        restoredMove == moves && !hisMove && !duringTurn && !touchedSinceLocation && keeper.reflowing == nil
    }

    /// A report that is the layout's, not his move, may mean the page moved under the restore (the
    /// navigator laying out again after the restore's last look; CI's reopen landed a page beside him).
    /// Until he moves, his words are looked for on his page again, a few times per reflow. `afterRestore`:
    /// the report came after a reflow's restore with no move of his since, and his words are looked for even
    /// after earlier moves of his, as the restore itself does (gatefold#482).
    /// The restore found his words in a layout that wasn't yet the reader's (its new columns landed after): they are
    /// looked for again in the page as it is now, placed the way the restore would have, and what's on screen is
    /// recorded from it (gatefold#482).
    /// How long a late look keeps putting his words back on screen before the reflow's cover lifts anyway (gatefold#868's
    /// cap): main run 46780060763's iPad lifted its cover on the spread before his.
    @ObservationIgnored var wordsOnScreenCap: Duration = .seconds(15)
    /// Why the last late look let the cover lift without his words on screen; empty when they were.
    @ObservationIgnored private(set) var wordsOnScreenGaveUp = ""

    /// The late look's end, judged on the screen (gatefold#793's path): his words on the spread the scroll view shows.
    /// The page is asked once, which costs nothing when the screen already shows them, and again while they're off it,
    /// up to `wordsOnScreenCap`; the reflow's cover waits meanwhile, then lifts and the log says why.
    private func wordsOnScreen(_ anchor: ReadingAnchor, after moved: VisibleRange?,
                               stillWanted: @escaping @MainActor () -> Bool) async -> VisibleRange? {
        wordsOnScreenGaveUp = ""
        guard let page else { return moved }
        let began = ContinuousClock.now
        var shown = await page.wordsOnScreen(anchor, stillWanted: stillWanted)
        // His hand has the page, or it never answered: what was read before says nothing of the screen now.
        guard page.lookEnd == .judged else { return Self.screenNotKnown(shown ?? moved) }
        // A page with no screen of its own to bring (a test's): the page as the look left it.
        guard shown != nil else {
            if let moved { return moved }
            return stillWanted() ? await page.visibleRange() : nil
        }
        var asks = 1
        while stillWanted(), shown?.text != nil, shown?.contains(anchor) != true, ContinuousClock.now - began < wordsOnScreenCap {
            try? await Task.sleep(for: .milliseconds(250))
            guard stillWanted() else { return shown }
            let before = shown
            shown = await page.wordsOnScreen(anchor, stillWanted: stillWanted)
            guard page.lookEnd == .judged else { return Self.screenNotKnown(shown ?? before) }
            asks += 1
        }
        guard stillWanted() else { return shown }
        if let shown, shown.text != nil, !shown.contains(anchor) {
            wordsOnScreenGaveUp = "his words off the screen after \(asks) put-backs in \(Self.ms(since: began)) ms"
            readerLog.notice("late look: \(self.wordsOnScreenGaveUp, privacy: .public); the cover lifts at its cap (Readium's report \(shown.start, privacy: .public), his place \(anchor.progression, privacy: .public))")
        } else if asks > 1 {
            readerLog.notice("late look: his words on screen after \(asks, privacy: .public) put-backs in \(Self.ms(since: began), privacy: .public) ms")
        }
        return shown ?? moved
    }

    /// In slide, his words were to be put back as he touched the page or his finger was moving it, which stays his to move
    /// (anyhoo#1689). They are put back if his drag turns no page.
    @ObservationIgnored private var wordsOwed: (words: ReadingAnchor, move: Int, swipes: Int, reflow: Int, afterRestore: Bool)?
    private func givesWayToHisHand(_ words: ReadingAnchor, afterRestore: Bool) -> Bool {
        if pageTurn == .slide, touchedSinceLocation || page?.isMovingUnderHisHand == true { wordsOwed = (words, moves, swipesReported, reflowCount, afterRestore) }
        return wordsOwed != nil
    }

    private static func screenNotKnown(_ read: VisibleRange?) -> VisibleRange? {
        var read = read
        read?.screenUnknown = true
        return read
    }

    /// `placing`: his words are placed as a restore places them.
    func lookAgainInNewColumns(placing: Bool = true) async {
        guard let anchor = keeper.anchor, anchor.text != nil, !isClosed, keeper.reflowing == nil else { return }
        if let jump = hisNewestJump, !jump.isBack, leftAPageUnread(jump) { return }
        let movesNow = moves, swipes = swipesReported
        let reflow = reflowCount
        let mark = page?.dragMarkForALook ?? 0, touches = touchesMade
        wordsOwed = nil
        guard page?.hisHandHoldsThePage != true else {
            _ = givesWayToHisHand(anchor, afterRestore: true)
            wordsNotKnownOnScreen(reflow: reflow)
            if holdsWordsThatMayNotBeHis, touchedSinceLocation { return }
            return lookAgainOnceHeLetsGo(of: anchor, placing: placing, since: mark)
        }
        let stillWanted: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            // A report can let go of a touch of his: the look it ended stays ended.
            return !self.isClosed && self.moves == movesNow && self.swipesReported == swipes && self.keeper.reflowing == nil
                && self.reflowCount == reflow && !self.givesWayToHisHand(anchor, afterRestore: true) && !self.touchedSinceLocation
                && self.touchesMade == touches
        }
        // A touch of his ends the look, which is made again once he lets go of a page he didn't move.
        let ended: @MainActor () -> Bool = { [weak self] in
            guard let self, !stillWanted() else { return false }
            if self.touchesMade != touches, self.moves == movesNow, self.reflowCount == reflow {
                self.wordsNotKnownOnScreen(reflow: reflow)
                if !self.holdsWordsThatMayNotBeHis, self.page?.canReadItsWords != false { self.lookAgainOnceHeLetsGo(of: anchor, placing: placing, since: mark) }
            }
            return true
        }
        let number = placingLookBegins()
        defer { placingLookEnds(number) }
        let moved = staysOnTheSideHeLeft(anchor) ? nil : await page?.keepWordsOnPage(anchor, placing: placing, stillWanted: stillWanted)
        guard !ended() else { return }
        let shown = await wordsOnScreen(anchor, after: moved, stillWanted: stillWanted)
        guard !ended() else { return }
        if case let .leftToHisHand(since) = page?.lookEnd { lookAgainOnceHeLetsGo(of: anchor, placing: placing, since: since) }
        if page?.lookEnd == .chapterLoading { lookAgainOnceLoaded(of: anchor, placing: placing, since: mark) }
        // A page read without words (a picture fills it) doesn't show his, whatever the columns before these did.
        let wordless = shown != nil && shown?.text == nil && isReflowable && page?.canReadItsWords != false
        if wordless || page.map({ $0.lookEnd != .judged }) == true { wordsNotKnownOnScreen(reflow: reflow) } else { rejudgeReflow(shown, reflow: reflow) }
        refreshBookmarkState(shown)
    }

    /// `counts`: false for the late report of a page already reported as it stands (`reportedAsItStands`), whose check
    /// is that report's again. `owed`: his drag stopped a check, made again however many there have been.
    private func recheckLanding(afterRestore: Bool = false, counts: Bool = true, owed: Bool = false) {
        guard !hasMoved || afterRestore, !touchedSinceLocation, !isClosed, !isWarming, keeper.reflowing == nil,
              let anchor = keeper.anchor, anchor.text != nil, owed || landingChecks < 3 else { return }
        wordsOwed = nil
        let givesWay = givesWayToHisHand(anchor, afterRestore: afterRestore)
        if counts, !givesWay { landingChecks += 1 }
        let movesNow = moves, swipes = swipesReported, touches = touchesMade
        let stillWanted: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            // Words no longer his anchor (the landing guard set his place in their stead) are not put back, nor are those
            // from before a swipe whose own words are still being read.
            return !self.isClosed && self.moves == movesNow && self.swipesReported == swipes && (afterRestore || !self.hasMoved)
                && self.keeper.reflowing == nil && self.keeper.anchor == anchor
                && !self.givesWayToHisHand(anchor, afterRestore: afterRestore) && !self.touchedSinceLocation && self.touchesMade == touches
        }
        let mark = page?.dragMarkForALook ?? 0
        let reflow = reflowCount
        guard !givesWay, page?.hisHandHoldsThePage != true, !looksOnceHeLetsGo else {
            if afterRestore { wordsNotKnownOnScreen(reflow: reflow) }
            if holdsWordsThatMayNotBeHis { return }
            return lookAgainOnceHeLetsGo(of: anchor, placing: afterRestore, since: mark)
        }
        // Measured sideways by the page's script, words can need no move and still be off the screen: looked for there too, but
        // not beside another look, whose own moves brought this report.
        let looksAnyway = afterRestore && placingLook.map { $0.move == moves && $0.reflow == reflowCount } != true
        let number = afterRestore ? placingLookBegins() : nil
        Task { [weak self] in
            defer { self?.placingLookEnds(number) }
            let staysOnItsSide = self?.staysOnTheSideHeLeft(anchor) == true
            let moved = staysOnItsSide ? nil : await self?.page?.keepWordsOnPage(anchor, placing: afterRestore, stillWanted: stillWanted)
            guard let self else { return }
            // As in `lookAgainInNewColumns`: a touch of his ends the look, not the claim his words have on the page.
            let ended: @MainActor () -> Bool = {
                guard !stillWanted() else { return false }
                if self.touchesMade != touches, self.moves == movesNow {
                    if afterRestore { self.wordsNotKnownOnScreen(reflow: reflow) }
                    if self.page?.canReadItsWords != false { self.lookAgainOnceHeLetsGo(of: anchor, placing: afterRestore, since: mark) }
                }
                return true
            }
            guard !ended(), staysOnItsSide || moved != nil || looksAnyway else { return }
            // A put-back that moved the page ends on the screen too (gatefold#793's path), once: no cover waits here.
            let after = await self.page?.wordsOnScreen(anchor, stillWanted: stillWanted) ?? moved
            guard !ended() else { return }
            if case let .leftToHisHand(since) = self.page?.lookEnd {
                return self.lookAgainOnceHeLetsGo(of: anchor, placing: afterRestore, since: since)
            }
            if self.page?.lookEnd == .chapterLoading {
                if afterRestore { self.wordsNotKnownOnScreen(reflow: reflow) }
                return self.lookAgainOnceLoaded(of: anchor, placing: afterRestore, since: mark)
            }
            if afterRestore, self.page?.lookEnd == .judged, after?.contains(anchor) == true {
                self.rejudgeReflow(after, reflow: reflow)
            } else {
                self.wordsSeenInThisLayout(after)
            }
            // The page as the look left it: its last move (a verso put in or taken out) may bring no report, and the
            // bookmark and what's on screen stayed the page from before it (gatefold#482, probe 44389433156).
            self.refreshBookmarkState(after)
        }
    }

    /// A late look left the page to his hand. Once it is off a page it didn't move, his words are looked for again; moved,
    /// the page is his, and Readium's report of it says so. Outside the reflow, so no cover waits for his finger (#1690).
    private func lookAgainOnceHeLetsGo(of anchor: ReadingAnchor, placing: Bool, since mark: Int) {
        let movesNow = moves, reflow = reflowCount, swipes = swipesReported
        // The one already waiting knows of his earlier drags.
        if looksOnceHeLetsGo { return }
        letGoWatch?.task.cancel()
        let wanted: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            return !self.isClosed && self.moves == movesNow && self.reflowCount == reflow && self.swipesReported == swipes
                && self.keeper.reflowing == nil && self.keeper.anchor == anchor
        }
        letGoWatch = (Task { [weak self] in
            var moved = await self?.page?.hisHandMovedThePage(since: mark, stillWanted: wanted) ?? true
            // The watch on the page he held knows of one he had reached before a layout took it: it is heard first.
            while self?.handWatch != nil, wanted(), !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                if self?.handWatch == nil { moved = await self?.page?.hisHandMovedThePage(since: mark, stillWanted: wanted) ?? true }
            }
            guard let self, !Task.isCancelled else { return }
            self.letGoWatch = nil
            guard wanted(), !moved else { return }
            readerLog.notice("late look: he let go of a page he didn't move; his words are looked for again")
            // No report will come of a hand that moved nothing: counted still, the put-back's own would be taken for his move.
            self.touchesSinceLocation = 0
            self.draggedSinceReflow = false
            self.dragOwesItsPage = false
            await self.lookAgainInNewColumns(placing: placing)
        }, movesNow, reflow, swipes, placing)
    }
    @ObservationIgnored private var letGoWatch: (task: Task<Void, Never>, move: Int, reflow: Int, swipes: Int, placing: Bool)?
    private var looksOnceHeLetsGo: Bool { letGoWatch.map { $0.move == moves && $0.reflow == reflowCount && $0.swipes == swipesReported } ?? false }

    /// A late look met a chapter still loading, whose screen can't be read: once it has loaded, his words are looked for
    /// again, unless he has moved on. Asked only under the load, whether they are on the screen was never known (#1806).
    /// Outside the reflow, so no cover waits for the load.
    private func lookAgainOnceLoaded(of anchor: ReadingAnchor, placing: Bool, since mark: Int) {
        let movesNow = moves, reflow = reflowCount, swipes = swipesReported
        // The one already waiting knows of his earlier drags.
        let waiting = looksOnceLoaded ? loadWatch : nil
        let since = waiting?.mark ?? mark, places = placing || waiting?.placing == true
        loadWatch?.task.cancel()
        let wanted: @MainActor () -> Bool = { [weak self] in
            guard let self, !Task.isCancelled else { return false }
            return !self.isClosed && self.moves == movesNow && self.reflowCount == reflow && self.swipesReported == swipes
                && self.keeper.reflowing == nil && self.keeper.anchor == anchor
        }
        loadWatch = (Task { [weak self] in
            repeat { try? await Task.sleep(for: .milliseconds(100)) }
            while wanted() && (self?.page?.isLoadingChapter == true || self?.isPlacingHisWordsNow == true)
            guard let self, !Task.isCancelled else { return }
            self.loadWatch = nil
            guard wanted() else { return }
            readerLog.notice("late look: the chapter has loaded; his words are looked for again")
            // A touch or drag as it loaded, even one a report has since let go of: whether it moved the page is judged first.
            if self.touchedSinceLocation || self.page?.hisHandHoldsThePage == true || (self.page?.dragMark ?? 0) > since {
                if self.holdsWordsThatMayNotBeHis { return }
                return self.lookAgainOnceHeLetsGo(of: anchor, placing: places, since: since)
            }
            await self.lookAgainInNewColumns(placing: places)
        }, movesNow, reflow, swipes, places, since)
    }
    @ObservationIgnored private var loadWatch: (task: Task<Void, Never>, move: Int, reflow: Int, swipes: Int, placing: Bool, mark: Int)?
    private var looksOnceLoaded: Bool { loadWatch.map { $0.move == moves && $0.reflow == reflowCount && $0.swipes == swipesReported } ?? false }

    /// The look under way that puts his words back as a restore places them.
    @ObservationIgnored private var placingLook: (number: Int, move: Int, reflow: Int)?
    @ObservationIgnored private var placingLooks = 0
    private func placingLookBegins() -> Int {
        placingLooks += 1
        placingLook = (placingLooks, moves, reflowCount)
        return placingLooks
    }
    private func placingLookEnds(_ number: Int?) {
        if placingLook?.number == number { placingLook = nil }
    }

    private var isPlacingHisWordsNow: Bool { placingLook.map { $0.move == moves && $0.reflow == reflowCount } == true }

    /// His words are being put back, or will be once he lets go or the chapter has loaded: a page the layout reports
    /// meanwhile isn't his place.
    var hisWordsAreBeingPlaced: Bool {
        hisWordsWaitForHisHand || isPlacingHisWordsNow || (looksOnceLoaded && loadWatch?.placing == true)
    }

    /// A report that comes with his finger on the page while his words are being put back: a touch that dragged nothing
    /// brought no page, so it doesn't make this one his. They are looked for once he lets go (#1690).
    private func letGoOfATouchAsHisWordsArePlaced() {
        guard hisWordsAreBeingPlaced, looksOnceHeLetsGo || page?.canReadItsWords != false, !holdsWordsThatMayNotBeHis, touchedSinceLocation, dragsSinceLocation == 0 || !dragMovesThePage,
              let anchor = keeper.anchor, anchor.text != nil else { return }
        lookAgainOnceHeLetsGo(of: anchor, placing: true, since: page?.dragMarkForALook ?? 0)
        letGoOfATap("as his words were put back")
    }

    /// The latest reflow's number, for `reflowShown`.
    var reflowNumber: Int { reflowCount }

    /// UI tests only: reflow `number`'s page is fully shown. A newer reflow begun meanwhile keeps its own state.
    func reflowShown(_ number: Int) {
        guard LaunchOptions.isUITest, number == reflowCount else { return }
        reflowProbe = "\(number) settled"
        reflowShownProbe = "\(number) \(Self.ms(since: reflowBegan))"
    }

    /// The reflow's check: his anchor's words in the text on screen, never progressions (gatefold#534). Logged with
    /// numbers only (no book text), so a real unfold can be judged from the log: where his words start in the text
    /// on screen, in characters, and Readium's own report, which is not the page's range and never the verdict.
    private func judgeReflow(_ visible: VisibleRange, anchor: ReadingAnchor, when: String, probe: Bool = true) {
        let found = visible.verdict(for: anchor)
        let verdict = "\(found.rawValue) \(reflowCount)"
        // Not known to be on the screen, they are looked for as lost ones are: a report of the page is no move of his.
        // Never read at all, or on the page with his place still owed, the words held may not be his (a slow launch:
        // gatefold#143).
        let notKnown = visible.screenUnknown && visible.text != nil && (!placeOwed || visible.offset(of: anchor) == nil)
        if found == .lost || notKnown { reflowLostHisWords = moves } else if visible.contains(anchor) { reflowLostHisWords = nil }
        if probe {
            anchorCheck = verdict
            anchorDetail = "anchor \(anchor.href)@\(anchor.progression) [\(anchor.text?.prefix(40) ?? "-")] visible \(visible.href) \(visible.start)..\(visible.end) [\(visible.text?.prefix(60) ?? "nil")]"
        }
        let at = visible.offset(of: anchor).map(String.init) ?? "none"
        readerLog.notice("reflow check (\(when, privacy: .public)): \(verdict, privacy: .public) columns \(self.layout.columns == .two ? 2 : 1, privacy: .public) his words at \(at, privacy: .public) of \(visible.text?.count ?? -1, privacy: .public) characters on screen, same file \(visible.href == anchor.href, privacy: .public) (Readium's report \(visible.start, privacy: .public), his place \(anchor.progression, privacy: .public))")
    }

    /// A late look in columns that landed late ended before it knew: what the restore read was the page before them.
    private func wordsNotKnownOnScreen(reflow: Int) {
        guard keeper.anchor != nil, keeper.reflowing == nil, reflow == reflowCount else { return }
        if !holdsWordsThatMayNotBeHis, page?.canReadItsWords != false { reflowLostHisWords = moves }
        let stale = [AnchorVerdict.visible, .lost].map { "\($0.rawValue) \(reflow)" }
        if stale.contains(anchorCheck) { anchorCheck = "\(AnchorVerdict.unread.rawValue) \(reflow)" }
    }

    /// The page as reflow `reflow`'s late look left it (its new columns landed after the restore): judged again, for
    /// a verdict on the page he sees, not the one the restore read before the layout changed under it. Only for that
    /// reflow, with the page's text read (a read that missed it leaves the restore's verdict standing). The probe
    /// takes it only over that reflow's own verdict: a newer state ("ready", a newer reflow's) stays.
    func rejudgeReflow(_ visible: VisibleRange?, reflow: Int) {
        guard let visible, let anchor = keeper.anchor, keeper.reflowing == nil, reflow == reflowCount else { return }
        guard visible.text != nil else {
            readerLog.notice("reflow check (late columns): page text not read; the restore's verdict stands")
            return
        }
        wordsSeenInThisLayout(visible)
        let ownVerdict = anchorCheck.hasPrefix("anchor-") && anchorCheck.hasSuffix(" \(reflow)")
        judgeReflow(visible, anchor: anchor, when: "late columns", probe: ownVerdict)
    }

    /// The end of a reflow's restore, once it has placed the page (`visible`, as it read it). `lateColumns` waits for
    /// the new columns when the restore judged the page before they had landed, and says whether they landed late; nil
    /// when the restore was overtaken meanwhile, and nothing more is done. False then.
    /// The reflow stays open until the columns have landed: everything that takes the page as his once no reflow is
    /// running (his place taken from its first words, its place written, the landing guard's look) would read the old
    /// layout. Main's App run 46525758732: told the restore had finished, the reopen's first capture took the first
    /// words of a page still in one column, 963 characters before his, as his place. And #759's :297 (job
    /// 142033627884): a report the layout brought while the columns were late started a look of the landing guard's,
    /// still moving the page when the cover lifted. Columns that landed late are looked in once, by
    /// `lookAgainInNewColumns`.
    func finishRestore(visible: VisibleRange?, lateColumns: @MainActor () async -> Bool?) async -> Bool {
        guard let late = await lateColumns() else { return false }
        if !late { wordsSeenInThisLayout(visible) }
        keeper.restoreDidComplete()
        reflowDidFinish(visible: visible)
        if late { await lookAgainInNewColumns() }
        return true
    }

    /// A touch that moved no page is let go of as a leaf lays back, as a jump's file names its start on the way (anyhoo#1503),
    /// as a reflow begins, as it ends, and, made just after one of these, at the next report (he taps, or takes hold of the
    /// iPad again, as it turns): that report is the layout's own, and would have been taken for a swipe of his, his place saved
    /// as the page's start (anyhoo#1376). A tap moves no page, and in curl and fade no drag does either: a turn there counts
    /// itself (`userTurnedPage`).
    private func letGoOfATap(_ when: String) {
        if let before = touchedBeforeJump, before.drags == 0 || !dragMovesThePage { touchedBeforeJump = nil }
        guard touchedSinceLocation, dragsSinceLocation == 0 || !dragMovesThePage else { return }
        readerLog.notice("touch: one \(when, privacy: .public) that moved no page is no move of his")
        touchesSinceLocation = 0
        touchLetGo = true
    }

    /// A finger's drag moves the page itself (slide and scroll), with no turn of ours to count it.
    private var dragMovesThePage: Bool { pageTurn == .scroll || pageTurn == .slide }

    func reflowDidFinish(visible: VisibleRange?) {
        letGoOfATap("during a reflow")
        // A restore landed: the open's bare place is never put back after it.
        openedOnBarePlace = nil
        shownUnsettled = nil
        shownNotes += 1
        // He came back to a restore that then settled: the page it settled on is his again, not the one
        // written as he went (his words, which the restore put back on the left page).
        if let written = shownWrittenOpen {
            shownWrittenOpen = nil
            if written == moves, !isClosed, !isWarming, !touchedSinceLocation, let words = anchorLocator {
                Task { [weak self] in
                    guard let self, self.moves == written, !self.isClosed, !self.touchedSinceLocation, self.keeper.reflowing == nil else {
                        readerLog.notice("place: the settled page's write-back skipped (a move, a touch or a new reflow first)")
                        return
                    }
                    readerLog.notice("place: the restore settled after he came back; its page written back at \(words.locations.totalProgression ?? -1, privacy: .public)")
                    self.layoutOnly = false
                    await self.locationDidChange(words, hisMove: true, placeOnly: true)
                    if self.moves == written, !self.touchedSinceLocation { self.layoutOnly = true }
                }
            }
        }
        if let move = swipeKeptUnderReflow {
            swipeKeptUnderReflow = nil
            Task { [weak self] in await self?.keepSwipeKeptUnderReflow(move) }
        }
        reflowSettledAt = Date()
        // A drag made while it ran may have moved nothing: the next report can be the restore's own page.
        dragOwesItsPage = false
        movesAsReflowSettled = moves
        wordsAsReflowSettled = keeper.anchor?.text
        if LaunchOptions.isUITest { reflowProbe = "\(reflowCount) placed" }
        // A reflow throws away the page loading behind this one; the catch-up still on offer gets a new one.
        if let waiting = suggestionLocator, !isClosed { prepareStandbyOnceShown(waiting) }
        let neverRead = visible.map { $0.screenUnknown && $0.text == nil } ?? true
        wordsMayNotBeHis = neverRead || (placeOwed && !holdsHisTurnsWords) ? (reflowCount, keeper.anchor) : nil
        if let visible, let anchor = keeper.anchor {
            judgeReflow(visible, anchor: anchor, when: "restore")
            // His words are on screen as the restore ends: a later report with no move of his is the layout's.
            // Unchanged by gatefold#534's stricter check: an unread page found by its progression still marks the restore's.
            if visible.contains(anchor), !placeOwed { restoredMove = moves }
            if case let .leftToHisHand(since) = page?.lookEnd, visible.screenUnknown, !holdsWordsThatMayNotBeHis {
                lookAgainOnceHeLetsGo(of: anchor, placing: true, since: since)
            }
            if page?.lookEnd == .chapterLoading, visible.screenUnknown, !holdsWordsThatMayNotBeHis {
                lookAgainOnceLoaded(of: anchor, placing: true, since: page?.dragMarkForALook ?? 0)
            }
        } else {
            anchorCheck = "no-anchor \(reflowCount)"
        }
        var hisWordsAreOnIt = true
        if case .leftToHisHand = page?.lookEnd, visible?.screenUnknown == true { hisWordsAreOnIt = false }
        page?.reflowPlacedThePage(hisDragIsUnreported: touchedSinceLocation && drags > dragsAtReflow, hisWordsAreOnIt: hisWordsAreOnIt)
        letGoOfTheDragsBeforeTheReflow()
        leaveLinksPageToBeKept()
        refreshBookmarkState(visible)
        Task { await refreshScreenNumbers(recount: true) }
        // The page now showing names its own chapter in the running head (a spread opened onto a
        // place is laid out by the reflow, after the first look at the words).
        Task { _ = await page?.currentAnchor() }
        // What he picked, whose search can run out while a long layout change holds it off.
        if pickedJump != nil { Task { [weak self] in await self?.findPicked() } }
        // A jump of his not yet kept still has its own report to come, and that one is his; with none to come after all,
        // reports are the layout's again (`hisJumpEnds`).
        if !placeOwed {
            if hisNewestJump == nil || hisNewestJump?.hangs == true || recordedMoves == moves { layoutOnly = true } else { hisJump?.reflowEnded = true }
        }
        if !placeOwed, hisNewestJump?.hangs == true { Task { [weak self] in await self?.keepTheWordsAHungJumpLeft() } }
        // The page he had reached is back by its place alone (`takePageBeingRead`): its words are taken now.
        if !placeOwed, let unread = pagePutBackUnread, let anchor = keeper.anchor, anchor.text == nil, visible?.contains(anchor) == true {
            Task { [weak self] in
                guard let self, self.moves == unread.move, self.swipesReported == unread.swipes, self.keeper.anchor == anchor,
                      !self.isClosed, !self.isWarming, !self.touchedSinceLocation else { return }
                guard await self.captureAnchor(ifStill: { self.moves == unread.move && !self.touchedSinceLocation }) != nil,
                      self.page?.showsTwoPages == true, let words = self.anchorLocator, Self.lies(words, before: unread.place) else { return }
                self.placeOnSpread = unread
            }
        }
        // His jump came back under this reflow with its place kept already: its words couldn't be taken while the page
        // was laid out, so they are taken from it now.
        if !placeOwed, let jump = hisNewestJump, jump.isBack {
            let move = moves
            Task { [weak self] in
                guard let self, !self.isClosed, !self.isWarming else { return }
                if self.hisNewestJump?.isBack == true { await self.captureAnchor() }
                // The place kept is the left page's, the page before this one: a reopen would show that.
                guard jump.fromSpread, self.hisJump == nil, self.hisSteps == jump.count, self.moves == move, !self.isClosed,
                      !self.touchedSinceLocation, self.keeper.reflowing == nil,
                      let words = self.anchorLocator, words.text.highlight != nil else { return }
                self.layoutOnly = false
                await self.locationDidChange(words, hisMove: true, placeOnly: true)
                if self.moves == move, !self.touchedSinceLocation { self.layoutOnly = true }
            }
        }
        if placeOwed {
            // Held from now: an iPad's turn can begin its second reflow before the page is read below.
            let atOnce = launchJumpInFlight || hisJumpIsOut ? nil : owedPageNow().map { beginReading($0) }
            Task { [weak self] in
                var reading = atOnce
                defer { self?.endReading(reading) }
                guard let self, self.placeOwed, !self.isClosed, !self.isWarming, self.keeper.reflowing == nil else { return }
                // A launch jump still on its way is kept where it lands, not where it passes through: kept
                // at its file's first page, the reopen came back pages early (main at 379fda7, iPad taps).
                // Its landing's report records it; this waits as `keepMoveMadeBehindTheShelf` does.
                await self.waitForLaunchJump()
                var turnWords: Locator?
                var movesRead: Int
                repeat {
                    // So is a jump of his the restore gave way to: until it is back, Readium still names the page he is
                    // leaving (anyhoo#1476). One he left on its way has its target owed already, and that is written.
                    while self.hisJumpIsOut, self.owedJumpTarget?.1 != self.moves, self.placeOwed, !self.isClosed,
                          self.keeper.reflowing == nil { try? await Task.sleep(for: .milliseconds(100)) }
                    guard self.placeOwed, !self.isClosed, self.keeper.reflowing == nil else { return }
                    movesRead = self.moves
                    if let jump = self.hisNewestJump, jump.hangs, !jump.isBack, self.leftAPageUnread(jump) {
                        await self.waitUntilReadiumNamesThePageShown()
                        if self.moves != movesRead { continue }
                        guard self.placeOwed, !self.isClosed, self.keeper.reflowing == nil else { return }
                    }
                    // One that may never come back leaves him where he was: the layout named his page.
                    if let jump = self.hisNewestJump, jump.hangs, !jump.isBack, self.owedJumpTarget?.1 != self.moves, !self.touchedSinceLocation {
                        self.placeOwed = false
                        self.layoutOnly = true
                        await self.keepTheWordsAHungJumpLeft()
                        return
                    }
                    // His jump is back and Readium still names a page it left (reported before he asked, it was owed): the
                    // jump's own report is still to come, and keeps its place.
                    if self.owedJumpTarget?.1 != self.moves, !self.touchedSinceLocation, let here = self.page?.currentLocation,
                       self.isOfAFileHisJumpLeftUnderAReflow(here) {
                        readerLog.notice("place: owed by a reflow, but Readium still names a page his jump left (\(Self.placeTag(here), privacy: .public)); left to the jump's report")
                        self.placeOwed = false
                        return
                    }
                    movesRead = self.moves
                    // The keeper ignored the move while the reflow ran, so its words are the page before it:
                    // take them from the page he is on now. Not a turn whose page the restore put back: its words,
                    // read in the layout he turned in, are the anchor, and the restored page can open a line or two
                    // before them (gatefold#534).
                    turnWords = self.holdsHisTurnsWords ? self.anchorLocator : nil
                    // Words are read at once: Readium's own report, coming in during the wait, would save the place without them.
                    if turnWords == nil { reading = self.owedPageNow().map { self.beginReading($0) } ?? reading }
                    if turnWords == nil, await self.captureAnchor()?.text == nil {
                        await self.waitUntilReadiumNamesThePageShown()
                        await self.captureAnchor()
                    }
                    // A jump of his begun meanwhile is waited for in its turn.
                } while self.moves != movesRead
                // A turn that landed meanwhile recorded its own page and paid the debt.
                // A jump that never landed owes where he was sent, not Readium's stale file start.
                // A slide or scroll since (no move counted; a report under the reflow leaves the touch
                // pending) makes his page the place, not the target. A tap that only shows the controls doesn't.
                let target = self.owedJumpTarget.flatMap { $0.1 == self.moves && !self.touchedSinceLocation ? $0.0 : nil }
                    // His turn's page, as the restore put it back: its words, where they were in the layout he
                    // turned in, not Readium's page now, which is the new layout's boundary.
                    ?? turnWords
                guard self.placeOwed, !self.isClosed, self.keeper.reflowing == nil,
                      let here = target ?? self.page?.currentLocation else { return }
                // Kept until now: a reflow that began meanwhile owes it still.
                self.owedJumpTarget = nil
                let movesNow = self.moves
                readerLog.notice("place: recorded the move a reflow held, at \(here.locations.totalProgression ?? -1, privacy: .public) moves \(self.moves, privacy: .public) recorded \(self.recordedMoves, privacy: .public)")
                self.recordingOwedMove = movesNow
                // His move all the same when a leave's write still on its way has counted it as kept: judged already kept,
                // his words were never written, and no later report could write them (gatefold#100). Not otherwise: a
                // jump's file start is then still held back from being kept as its place (`isJumpsFileStart`).
                await self.locationDidChange(here, hisMove: self.recordedMoves == self.moves, placeOnly: target != nil)
                self.recordingOwedMove = nil
                // Kept: later reports with no move of his are the layout again. Turned away for a jump of his that began
                // meanwhile, it isn't kept, and the next report is that jump's own.
                let turnedAway = self.newestMoveIsOpen && self.awaitedJump.map { $0.move == movesNow && ($0.turnedOneAway || $0.turnedSwipeAway) } == true
                if self.moves == movesNow, !self.touchedSinceLocation, !turnedAway { self.layoutOnly = true }
            }
        }
    }
    /// Readium can still name a place just before the page a reflow's end shows, until its own report some 30 ms later. A
    /// jump there rounds down to the page before, so a page with no words, saved by that place alone, reopened a page back
    /// (anyhoo#1519). At most 10 looks, 100 ms apart, while he makes no other move; not for a jump that never landed, whose own target is the place.
    /// While it still names the chapter before, the page shown gives no range, and is looked at again too, for a second at most.
    private func waitUntilReadiumNamesThePageShown() async {
        let movesNow = moves, started = ContinuousClock.now
        for _ in 0..<10 {
            guard placeOwed, !isClosed, keeper.reflowing == nil, moves == movesNow, owedJumpTarget?.1 != moves, let page else { return }
            if let shown = await page.pageRange() {
                guard let named = page.currentLocation, shown.href == named.href.string,
                      !shown.contains(ReadingAnchor(href: shown.href, progression: named.locations.progression ?? 0, text: nil))
                else { return }
            } else if !isReflowable || started.duration(to: .now) > .seconds(1) { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
    /// A move arrived while a reflow was under way; the reflow's end records it.
    @ObservationIgnored private(set) var placeOwed = false
    /// `moves` when the place was last recorded: a reflow only owes a move not yet kept, so an
    /// ordinary rotation never swaps his exact words for Readium's page boundary.
    @ObservationIgnored private var recordedMoves = -1
    /// The newest move whose place a write has taken, never lowered (`keepOwedPlace` lowers
    /// `recordedMoves` after its write): a write still on its way for an older move yields to it.
    @ObservationIgnored private var newestWrittenMove = -1
    /// Every place write as it starts, numbered: one still on its way when a newer one starts yields.
    @ObservationIgnored private var placeWrites = 0
    /// Every place recorded, by any path: a later write-back of words counts only if none came since.
    @ObservationIgnored private(set) var placeRecords = 0
    /// The move whose first report is still reading his words before its write (`locationDidChange`).
    @ObservationIgnored private var claimedMove: Int?
    /// Reports of a move held back because an earlier write of it had claimed it (#82), counted for tests.
    @ObservationIgnored private(set) var reportsHeldByAClaim = 0
    /// A launch jump that never landed, and its move: owed by a reflow, its target is the place kept.
    @ObservationIgnored private var owedJumpTarget: (Locator, Int)?
    /// The newest jump of his to a place (the scrubber, a bookmark, a search result) and its move: the place
    /// a leave keeps while that move has no report yet (gatefold#279).
    /// `from` is Readium's last report before the jump: the page it leaves, which a leave's write never
    /// takes for the jump's own report (the leave's own call names the target as the last report).
    @ObservationIgnored private var jumpOnItsWay: (target: Locator, move: Int, from: Locator?)?
    /// The move of his newest Back.
    @ObservationIgnored private var backMove: Int?
    /// The move during which a swipe or scroll of his was last taken in as his place.
    @ObservationIgnored private var swipedInMove: Int?
    /// A jump of his to a place is being sent to the page (a UI test's `-GatefoldHoldJumpSends` holds it).
    @ObservationIgnored private(set) var isJumpingToPlace = false
    /// The move whose jump target a leave is writing (`keepOwedPlace`), while that write waits.
    @ObservationIgnored private var leaveWriteMove: Int?
    /// The jump's own report wrote while that leave's write waited.
    @ObservationIgnored private var reportWroteInLeave = false
    /// The page his latest swipe or scroll reached, from its report (numbered `report`) until that report or a newer one
    /// is dealt with. A jump begun, or the book closed, while that page's words are read ends the swipe's own write.
    @ObservationIgnored private var swipeUnkept: (place: Locator, move: Int, report: Int)?
    /// The page his latest turn landed on: a jump begun while its words are read ends the turn's write, as a swipe's.
    @ObservationIgnored private var turnUnkept: (place: Locator, move: Int)?
    /// The latest report of the claimed move that was dropped for the claim.
    @ObservationIgnored private var contestingReport: Locator?
    /// Set when a reflow ends (or an owed place is kept) and cleared by a move of his, or a report his
    /// touch brought: while
    /// it's up, a location report is the layout (a rotation, an unfold, a late report from the new
    /// spread), never a reason to rewrite the place. It stays down until the next reflow, not just the
    /// next report, so a long scroll's later reports still count.
    @ObservationIgnored private var layoutOnly = false
    /// The owed place is being recorded: its words were just taken.
    /// Only that move's: one he makes while it is being kept has words of its own to take.
    private var recordingOwed: Bool { recordingOwedMove == moves }
    @ObservationIgnored private var recordingOwedMove: Int?

    /// The saved place this reader opened on when it had no words (`init`): until the open's restore has
    /// landed or he has moved, a restore that finds the page elsewhere puts him back on it, once.
    @ObservationIgnored private var openedOnBarePlace: Locator?
    /// The open's place with no words is still to be judged by a restore (`openPlaceToReapply`).
    var holdsBarePlace: Bool { openedOnBarePlace != nil }

    /// The open's saved place when it had no words (`init`), for the landing guard. Kept past the restore's own
    /// put-back, which clears `openedOnBarePlace`; taken by the guard's one run.
    @ObservationIgnored private var landingGuardPlace: Locator?
    /// The place the landing guard is judging, while its run lasts (`guardLanding`).
    @ObservationIgnored private var guardingPlace: Locator?
    /// The landing guard's looks once the cover lifts, and the beat between them (gatefold#780): about 3 s.
    @ObservationIgnored var landingGuardLooks = 12
    @ObservationIgnored var landingGuardBeat: Duration = .milliseconds(250)
    /// How long the landing guard waits for a page it can judge (gatefold#868): App run 46612571034's chapter was still
    /// loading 9 s after the cover lifted on a starved runner.
    @ObservationIgnored var landingGuardCap: Duration = .seconds(15)
    /// Why the landing guard last ended without judging the page, empty when it judged it.
    @ObservationIgnored private(set) var landingGuardGaveUp = ""
    /// How many times this reader's landing guard has put the page back: 0 or 1.
    @ObservationIgnored private(set) var landingGuardPutBacks = 0

    /// gatefold#780's landing guard. A reopen on a place with no words was put back on his spread, then the page went
    /// to its chapter file's first spread and stayed there, 6 spreads short (main's App run 46428376091); what moved it
    /// isn't known yet. So once the cover lifts, the page's own range is read against his saved place for about 3 s.
    /// Off it (another file, or the place outside the page's columns), the page is put back once, under a picture of
    /// the page as it is, and its words are taken as his anchor. Never once he has moved, touched the page, asked a
    /// turn of the reopen picture or begun a turn, and never once the reader closes. A reflow under way owns the page
    /// until it ends. A place with his words isn't guarded: the anchor's reflow, settle and late looks find his words.
    /// Counted: the log, `gatefold_landing_guard` and, in UI tests, `reader.landingGuard`.
    func guardLanding() async {
        guard let place = landingGuardPlace, let page else { return }
        landingGuardPlace = nil
        guardingPlace = place
        defer { guardingPlace = nil }
        let anchor = ReadingAnchor(href: place.href.string, progression: place.locations.progression ?? 0, text: nil)
        let still: @MainActor () -> Bool = { [weak self] in
            guard let self, let page = self.page else { return false }
            // Any step of his, not only `hisMoves`: a swipe in slide or scroll mode is Readium's move, never counted in
            // `hisMoves`, and its report clears the touch that brought it; that report counts it in `hisSteps`. And never
            // once the page has moved off the opened place (`hasMoved`: a Back of his, or a landing of ours).
            return !self.isClosed && self.hisSteps == 0 && !self.hasMoved && !self.touchedSinceLocation && !page.isTurning
                && self.app.reopenQueuedTurn == nil
        }
        // His place is judged on `landingGuardLooks` looks at the page, each a beat apart: about 3 s of a page that can be
        // judged. A look while a reflow or a load is under way, or one the page doesn't answer, judges nothing and isn't
        // counted (gatefold#868: a load 9 s past the cover's lift spent every look, and the slip stayed). The wait is
        // capped: at the cap a page still loading is judged as it answers; a reflow still running owns the page, and a
        // page that never answers can't be judged, so the guard ends there and says why.
        let began = ContinuousClock.now
        let deadline = began + landingGuardCap
        var judged = 0, look = 0, waitedOn = ""
        landingGuardGaveUp = ""
        func giveUp(_ why: String) {
            landingGuardGaveUp = why
            readerLog.notice("landing guard: gave up after \(Self.ms(since: began), privacy: .public) ms and \(judged, privacy: .public) looks judged: \(why, privacy: .public)")
        }
        while judged < landingGuardLooks {
            if look > 0 { try? await Task.sleep(for: landingGuardBeat) }
            look += 1
            guard still() else { return }
            let atCap = ContinuousClock.now >= deadline
            if keeper.reflowing != nil {
                if atCap { giveUp("a reflow still lays the page out"); return }
                waitedOn = "a reflow"
                continue
            }
            if page.isLoadingChapter, !atCap { waitedOn = "a load"; continue }
            guard let shown = await page.pageRange(), still() else {
                if !still() { return }
                if atCap { giveUp(page.isLoadingChapter ? "the page never answered under a load" : "the page never answered"); return }
                waitedOn = "the page's answer"
                continue
            }
            guard keeper.reflowing == nil else { continue }
            judged += 1
            if !waitedOn.isEmpty {
                readerLog.notice("landing guard: judged the page after waiting \(Self.ms(since: began), privacy: .public) ms on \(waitedOn, privacy: .public)\(atCap ? ", at the cap" : "", privacy: .public)")
                waitedOn = ""
            }
            guard !shown.contains(anchor) else {
                if atCap { return }
                continue
            }
            readerLog.notice("landing guard: page at \(shown.href, privacy: .public) \(shown.start, privacy: .public)..\(shown.end, privacy: .public), his place \(Self.placeTag(place), privacy: .public), put back")
            // Words read off his place are not his: taken as his anchor as the cover lifted, the next report kept them
            // and its landing check put the page back on them (probe run 46475584623, round 3). His place stands in
            // until the page is back on it, and his words are read there.
            keeper.userSettled(on: anchor)
            if keeper.anchor == anchor { anchorLocator = place }
            let held = page.holdLandingPicture()
            let reportsBefore = locationReports
            _ = await page.go(to: place)
            try? await Task.sleep(for: .milliseconds(160))
            var landed = false
            if still() { landed = await page.pageRange()?.contains(anchor) == true }
            await page.releaseLandingPicture(landed: landed && still(), current: still)
            landingGuardPutBacks += 1
            readerLog.notice("landing guard: look \(look, privacy: .public), \(held ? "under a picture" : "with nothing over the page", privacy: .public), \(landed ? "on his place" : "not on it", privacy: .public) after the put-back")
            GatefoldTelemetry.shared.capture("gatefold_landing_guard", properties: ["landed": .bool(landed), "look": .int(look)])
            host?.noteLandingGuard(landingGuardPutBacks)
            if landed, still() {
                _ = await captureAnchor()
                // Readium named his page all along (build 78's rounds 2 and 3: "Readium names …@0.193548" as the page
                // showed its file's start), so neither the slip nor the put-back changed what it names, and it reported
                // neither: the ribbon, the running head, the page number and the words on screen stayed on the slipped
                // page. Round 1 went green only because Readium reported the slip, and so the put-back. With no report
                // since the put-back, the page is reported as it stands.
                if locationReports == reportsBefore, still() { await reportPageAsItStands(after: "the landing guard's put-back") }
            }
            return
        }
    }

    /// Every report of the page taken (`locationDidChange`), Readium's own or the reader's, so a move can tell whether one
    /// came after it.
    @ObservationIgnored private(set) var locationReports = 0

    /// Readium reports a page only when the place it names changes. A page moved under it without that (the landing
    /// guard's put-back onto the page Readium still names) is never reported, and everything hanging off a report stays
    /// on the page before: the ribbon and the words on screen (`refreshBookmarkState`), the running head, the scrubber and
    /// the Cloud's "here" (`location`), the page number, the ahead tab, the end of the book, the place Readium last named, and
    /// the host's panning, text band, neighbours and tap map. The page as it stands is reported through the same two
    /// paths Readium's report takes (`ReaderHostController.takeReport`, then `locationDidChange`). Not his move: the
    /// place he left is written only by a move of his.
    func reportPageAsItStands(after why: String) async {
        guard let here = page?.currentLocation, !isClosed else { return }
        readerLog.notice("place: no report from Readium after \(why, privacy: .public); the page reported as it stands (\(Self.placeTag(here), privacy: .public))")
        host?.takeReport()
        let reportsBefore = locationReports
        await locationDidChange(here, duringTurn: page?.isTurning == true)
        // Only if no other report came during it: one that did was Readium's late one, taken in full already, and the
        // next is not. Nor under a reflow begun meanwhile (the guard's `still()` doesn't wait one out): the report stopped
        // at the reflow, and the reflow's end refreshes the ribbon, the words and the page numbers from the page as it
        // then stands (`refreshBookmarkState(visible)` and `refreshScreenNumbers(recount:)` as the restore places it), so
        // its own report is the reflow's, with its landing check counted.
        if locationReports == reportsBefore + 1, keeper.reflowing == nil, !isClosed { reportedAsItStands = (here, reflowCount, moves) }
    }
    /// The page as the screen shows it (`at`: the screen's left edge over the chapter's width, in `named`'s file), taken
    /// in place of a report Readium owes: Readium named another page under it (`askAgainIfReadiumNamesAnotherPage`).
    /// Its words and Readium's position are left out, as they were the other page's. Not his move: nothing is written.
    func reportPageAsShown(_ named: Locator, at progression: Double) async {
        guard !isClosed else { return }
        // The open's place with no words, still the landing guard's to judge or being put back by it: a page shown off it
        // is the guard's to put back, never a place to stand in. Main's App run 46882017676 (RotationRepro:329, round 1):
        // the reopen's page slipped to its file's start as Readium named his spread, the slipped page stood in, its first
        // words became his anchor, and the spread put them back over the guard's put-back, at the file's start.
        if let guarded = landingGuardPlace ?? guardingPlace, let shown = await page?.pageRange(), !isClosed,
           !shown.contains(ReadingAnchor(href: guarded.href.string, progression: guarded.locations.progression ?? 0, text: nil)) {
            readerLog.notice("place: the page shown (\(shown.href, privacy: .public) \(shown.start, privacy: .public)..\(shown.end, privacy: .public)) is off the open's place the landing guard holds (\(Self.placeTag(guarded), privacy: .public)); no stand-in, the guard puts it back")
            return
        }
        let shown = shownLocator(named, at: progression)
        readerLog.notice("place: the page as shown stands in for Readium's report (\(Self.placeTag(shown), privacy: .public))")
        host?.takeReport()
        await locationDidChange(shown, duringTurn: page?.isTurning == true)
    }

    /// The page on screen as a place to save or remember, when Readium names another (gatefold#866, #867): the screen's
    /// own place, read off the web view at once (`ReaderPage.screenNow`), in the file the web view shows. Nil when `named`
    /// is on that screen, so Readium's place stands with its words, and nil when the screen can't be read so (a load or a
    /// reflow under way, whose restore owns the page). The one rule for every place taken from the page as shown:
    /// a leave's write (`keepTurnNow`), Back's memory (`rememberPlace`) and a restore's stand-in (#860's
    /// `askAgainIfReadiumNamesAnotherPage`, which measures by the page's script at the cover's lift).
    func placeAsShown(naming named: Locator?) -> Locator? {
        // A leaf laid back whose page isn't back yet: the web view can still show the page beneath, never his.
        if page?.leafUp != nil, page?.isTurning != true { return nil }
        return page?.screenNow().flatMap { placeAsShown(on: $0, naming: named) }
    }

    private func placeAsShown(on screen: ScreenNow, naming named: Locator?) -> Locator? {
        guard keeper.reflowing == nil else { return nil }
        let inFile = named.map { ScreenPageGeometry.document(screen.path, isChapter: $0.href.string) } ?? false
        let progression = named?.locations.progression
        let place: Double?
        if let down = screen.down {
            place = down.placeAsShown(named: progression, inShownFile: inFile)
        } else {
            place = ScreenPageGeometry.placeAsShown(named: progression, inShownFile: inFile, scrollWidth: screen.scrollWidth,
                                                    scrollLeft: screen.scrollLeft, viewportWidth: screen.viewportWidth,
                                                    runsDown: pageTurn == .scroll)
        }
        guard let at = place else { return nil }
        if let named, inFile { return shownLocator(named, at: at) }
        guard let link = publication.readingOrder.first(where: {
            ScreenPageGeometry.document(screen.path, isChapter: $0.url().removingFragment().string)
        }) else { return nil }
        return shownLocator(Locator(href: link.url().removingFragment(), mediaType: link.mediaType ?? .xhtml), at: at)
    }

    /// `placeAsShown` while his hand moves the page: the whole page nearest the screen, which is the one he set off from or
    /// the one beside it. Nil while Readium's place is within a page and a half of the screen: that is the page he set off
    /// from, and it stands. Under a leaf of his, or one laid back whose page isn't back yet, the web view shows the page
    /// beneath: the screen he lifted the leaf from is his page, and with that unread Readium's place stands.
    private func pageUnderHisHand(naming named: Locator) -> Locator? {
        if let leaf = page?.leafUp { return leaf.screen.flatMap { placeAsShown(on: $0, naming: named) } }
        guard keeper.reflowing == nil, let screen = page?.screenNow(), screen.viewportWidth > 0,
              let shown = placeAsShown(naming: named) else { return nil }
        // Down a chapter there are no pages to be between: the screen is his place wherever his hand has it.
        if screen.down != nil { return shown }
        if shown.href == named.href, let at = named.locations.progression,
           abs(at * screen.scrollWidth - abs(screen.scrollLeft)) < screen.viewportWidth * 1.5 { return nil }
        let left = (abs(screen.scrollLeft) / screen.viewportWidth).rounded() * screen.viewportWidth
        return shownLocator(shown, at: min(max(left / screen.scrollWidth, 0), 1))
    }

    /// `named`'s file at `progression`: the place of a screen Readium didn't name. Its words, its link's spot and Readium's
    /// position are left out, as they were another page's; its place in the book is worked out again.
    func shownLocator(_ named: Locator, at progression: Double) -> Locator {
        let shown = named.copy(locations: { $0.fragments = []; $0.progression = progression; $0.position = nil }, text: { $0 = Locator.Text() })
        return shown.copy(locations: { $0.totalProgression = self.totalProgression(of: shown) ?? $0.totalProgression })
    }

    /// The page last reported as it stands, the reflow it stood in and the move it was taken at, until the next report.
    /// Readium's own report of the same page next, with no reflow begun and no move made since (any move clears it), and
    /// no turn, leave or touch of his, is that report late: it is taken in full, every refresh in it the same again, but
    /// its landing check is not counted, or it spent a second of the open's three on a page already checked. No clock:
    /// the runners this exists for are the slow ones. A reflow's report (a rotation, a change of type) is never it.
    @ObservationIgnored private var reportedAsItStands: (page: Locator, reflow: Int, moves: Int)?
    /// Readium's late reports of a page already reported as it stands, their landing checks not counted.
    @ObservationIgnored private(set) var lateReportsOfThePageAsItStands = 0

    /// The open's bare place, if a restore should put it back now (gatefold#250): only while no anchor
    /// is held, the restore may still move the page, he hasn't moved since the open, and only once per
    /// open. Nil once he has turned, jumped, tapped a link or Contents, or a restore has landed.
    /// `underCover`: asked by the cover's own put-back with no reflow going (`putBackBarePlaceUnderCover`), where
    /// there is no restore to ask whether it may move; the page is not in view, so nothing he sees moves.
    func openPlaceToReapply(visible: VisibleRange, underCover: Bool = false) -> (ReadingAnchor, Locator)? {
        guard let bare = openedOnBarePlace else { return nil }
        guard keeper.anchor == nil, hisMoves == 0, !touchedSinceLocation, page?.isTurning != true,
              underCover ? keeper.reflowing == nil && !pageReady : keeper.restoreMayMove(move: hisMoves), !isClosed else {
            readerLog.notice("reflow: the open's place (no words) not put back: anchor \(self.keeper.anchor != nil, privacy: .public), moves \(self.hisMoves, privacy: .public), touched \(self.touchedSinceLocation, privacy: .public), closed \(self.isClosed, privacy: .public)")
            openedOnBarePlace = nil
            return nil
        }
        openedOnBarePlace = nil
        let anchor = ReadingAnchor(href: bare.href.string, progression: bare.locations.progression ?? 0, text: nil)
        guard !visible.contains(anchor) else {
            readerLog.notice("reflow: the open's place (no words) is on screen at \(visible.start, privacy: .public)..\(visible.end, privacy: .public); left there")
            return nil
        }
        readerLog.notice("reflow: the open's place (no words) is off screen at \(visible.start, privacy: .public)..\(visible.end, privacy: .public); put back once at \(anchor.progression, privacy: .public)")
        return (anchor, bare)
    }

    /// The saved place as an anchor, when it carries the words that opened his page.
    static func openingAnchor(from locator: Locator?) -> ReadingAnchor? {
        guard let locator, let words = locator.text.highlight.map(ReaderJS.normalize), !words.isEmpty else { return nil }
        return ReadingAnchor(href: locator.href.string, progression: locator.locations.progression ?? 0, text: words)
    }

    func locator(for anchor: ReadingAnchor) -> Locator? {
        // A landing being settled: its own words' place, not the page he left (the last one captured).
        // Its words too, not the chapter alone: a restore that overtakes the settle (a rotation) asks for
        // his kept place in the same chapter before the settle has returned.
        if let landing = settlingLanding?.locator, landing.href.string == anchor.href,
           landing.text.highlight.map(ReaderJS.normalize) == anchor.text { return landing }
        return anchorLocator
    }
    /// The landing a settle is moving the page to, while it does, and the move that made it.
    @ObservationIgnored private var settlingLanding: (move: Int, locator: Locator)?

    // MARK: Navigation events

    /// `placeOnly`: keep `locator` as the place without naming it on screen (a launch jump that never
    /// landed: the page still shows what Readium names, so the running head and the end check stay there).
    /// `leaving`: the place a reflow owes, written as he leaves (`keepOwedPlace`), past a close and a reflow
    /// still under way.
    /// `locator` is the start of the file his newest jump is bound for, with the jump's place further in and
    /// its move not yet kept: the first of a two-step jump's reports (gatefold#450).
    private func isJumpsFileStart(_ locator: Locator) -> Bool {
        // A fixed-layout page is whole on screen: its start is where a jump inside it lands.
        guard isReflowable, let jump = jumpOnItsWay, jump.move == moves, recordedMoves != moves,
              ContentsIndex.sameResource(locator.href.string, jump.target.href.string), (locator.locations.progression ?? 1) == 0,
              (jump.target.locations.progression ?? 0) > 0 else { return false }
        return true
    }

    /// A link he followed to a place inside a file, until its move is kept or another is made (#1561). Kept apart from
    /// `jumpOnItsWay`: its target is worked out from the file's text, good enough for a reopen but never to send the page to.
    /// So is a Contents entry picked in Scroll (#1604, #1653).
    private struct LinkInsideFile {
        let move: Int
        var isEntry = false
        let href: String
        let from: Locator?
        /// Where in the file it goes, once read.
        var target: Locator?
        /// The jump is back: its page is on the screen, or its file is still loading.
        var isBack = false
        /// Its page is to be kept once the jump is back, whatever has been reported by then (`leaveLinksPageToBeKept`).
        var isToBeKept = false
    }
    @ObservationIgnored private var linkInsideFile: LinkInsideFile?
    /// A turn or a swipe since a link was back took him to a page of his own, which has its own write (`keepTurnNow`,
    /// `keepSwipeNow`, `swipeBeingSaved`).
    private var isOffTheLinksPage: Bool {
        guard let link = linkInsideFile, link.move == moves, link.isBack else { return false }
        return turnFalling || (beneathOpen && page?.isTurning == true) || moveUnkept?.move == moves
            || swipeBeingSaved.map { $0.move == moves && $0.drags == drags } == true
    }
    /// Where the newest jump is going, to keep should he leave before it arrives.
    private var targetOnItsWay: (target: Locator, move: Int, from: Locator?)? {
        guard let link = linkInsideFile, link.move == moves else {
            if let jump = jumpOnItsWay, jump.move == moves { return jump }
            return pageOfAJumpNotReported ?? jumpOnItsWay
        }
        if isOffTheLinksPage { return nil }
        if link.isEntry, let shown = pageOfAJumpNotReported { return shown }
        // Its page is up, its own report still to come: that page, not where the file's text puts it. A page named at its
        // file's start may yet be a step on the way, so the text's place stands until the page is kept.
        if link.isBack, page?.isLoadingChapter != true, let named = page?.currentLocation {
            // His hand on it: the page it set off from or has come to, never the one beneath a leaf or one between two pages.
            let isHeld = page?.isUnderHisHand == true
            let unnamed = isHeld ? pageUnderHisHand(naming: named) : placeAsShown(naming: named)
            // The screen he lifted a leaf from is the page he tapped the link on.
            if keeper.reflowing == nil, let lifted = page?.leafUp?.screen, let from = link.from, placeAsShown(on: lifted, naming: from) == nil { return nil }
            // The spot was on the page he tapped: nothing moved, and the place saved for that page stands. Not when the
            // screen shows another page of the file: Readium has yet to name it.
            if unnamed == nil, let from = link.from, ContentsIndex.sameResource(from.href.string, link.href), Self.samePage(from, named) { return nil }
            if let shown = unnamed ?? ((isHeld && keeper.reflowing == nil) || screenShows(named) ? named : nil),
               ContentsIndex.sameResource(shown.href.string, link.href) && (shown.locations.progression ?? 0) > 0 || isHeld && unnamed != nil {
                let words = anchorLocator.flatMap { Self.samePage($0, shown) && $0.text.highlight != nil ? $0 : nil }
                return (words ?? shown, link.move, link.from)
            }
        }
        // With no such spot in the file's text, its start once Readium has named it: the page before the link was kept (#1655).
        // Not a start already named as he tapped, the page he is on: his own place there stands.
        let start = lastReported.flatMap { start in isLinksFileStart(start) && link.from.map { Self.samePage($0, start) } != true ? start : nil }
        return (link.target ?? start).map { ($0, link.move, link.from) }
    }

    /// His newest jump is back with no place known for it, and its page is still to be kept (`keepPageOnceShown`): the page on
    /// the screen. Leaving kept the page of the jump before it, the last one reported (anyhoo#1573). Not once he has turned or
    /// swiped, which has its own write. The file's start counts: the entry can be there, and the wait would keep it too.
    private var pageOfAJumpNotReported: (target: Locator, move: Int, from: Locator?)? {
        guard let jump = awaitedJump, jump.isBack, sharesItsFileUnplaced, let href = jump.href, recordedMoves != moves || leaveWriteMove == moves,
              page?.isLoadingChapter != true, !turnFalling, !(beneathOpen && page?.isTurning == true), moveUnkept?.move != moves,
              swipeBeingSaved?.move != moves, let named = page?.currentLocation,
              let shown = (page?.isUnderHisHand == true ? pageUnderHisHand(naming: named) : placeAsShown(naming: named)) ?? (screenShows(named) ? named : nil),
              ContentsIndex.sameResource(shown.href.string, href) else { return nil }
        let words = anchorLocator.flatMap { Self.samePage($0, shown) && $0.text.highlight != nil ? $0 : nil }
        return (words ?? shown, jump.move, jump.from)
    }

    /// The start of the file a followed link goes partway into, named on the way as for any jump (`isJumpsFileStart`).
    private func isLinksFileStart(_ locator: Locator) -> Bool {
        guard let link = linkInsideFile, link.move == moves, recordedMoves != moves || leaveWriteMove == moves else { return false }
        return ContentsIndex.sameResource(locator.href.string, link.href) && (locator.locations.progression ?? 1) == 0
    }

    /// A reflow ended after he went inactive with a link's page not yet kept: the leave wrote where the file's text puts the
    /// spot, good enough for a reopen but not his place now that its page is here to be read.
    private func leaveLinksPageToBeKept() {
        guard let link = linkInsideFile, link.move == moves, recordedMoves != moves || leaveWriteMove == moves,
              owedJumpTarget?.1 == moves else { return }
        owedJumpTarget = nil
        placeOwed = false
        linkInsideFile?.isToBeKept = true
        if link.isBack { Task { await keepLinksPageOnceShown() } }
    }

    /// How long `keepLinksPageOnceShown` waits for the spot's own report. Tests that report it themselves wait without end,
    /// so a slow runner can't have the file's start kept first.
    @ObservationIgnored var linksPlaceGraceLooks = ReaderModel.placeReportGraceLooks

    /// A followed link's file named only at its start: once the page has loaded, and the link's own place has had its
    /// chance to be reported, the page shown is where the link went. It may well be the file's first page.
    private func keepLinksPageOnceShown() async {
        guard let link = linkInsideFile, link.isBack else { return }
        await keepPageOnceShown(move: link.move, href: link.href)
    }

    /// The move whose page is being waited for (`keepPageOnceShown`).
    @ObservationIgnored private var pageWaitedFor: Int?

    /// His jump for `move`, into `href`, is back, and no report says which page is its own: the page on screen once it
    /// stands is kept.
    private func keepPageOnceShown(move: Int, href: String) async {
        guard pageWaitedFor != move else { return }
        pageWaitedFor = move
        defer { if pageWaitedFor == move { pageWaitedFor = nil } }
        // A leave writing the link's spot hands the move back once it has (`keepOwedPlace`).
        func over() -> Bool { moves != move || (recordedMoves == moves && leaveWriteMove != moves) || isClosed }
        var looks = 0, settled = false, touches = touchesSinceLocation
        while !over() {
            try? await Task.sleep(for: .milliseconds(50))
            // A reflow, or a load past its allowance, leaves the move still to keep: the wait starts again after it.
            if keeper.reflowing != nil { looks = 0; settled = false; continue }
            // A touch that moves the page brings a report, which keeps it. One that doesn't leaves the page to be kept here.
            if touches != touchesSinceLocation || page?.isUnderHisHand == true || leaveWriteMove == moves {
                touches = touchesSinceLocation
                looks = 0
                continue
            }
            if !settled {
                await host?.waitWhileLoading()
                if page?.isLoadingChapter == true { continue }
                await host?.waitForSettledPage(why: "a jump's place never reported")
                settled = true
                continue
            }
            if page?.isLoadingChapter == true { looks = 0; settled = false; continue }
            looks += 1
            guard looks >= linksPlaceGraceLooks else { continue }
            await captureAnchor()
            if over() { return }
            if keeper.reflowing != nil || touches != touchesSinceLocation || leaveWriteMove == moves { continue }
            guard let named = page?.currentLocation else { return }
            let here = placeAsShown(naming: named) ?? named
            // A scrub still at its file's start is sent on to its place, and that page is reported anew.
            if isJumpsFileStart(here) {
                pageWaitedFor = nil
                return await keepPlaceNeverReported()
            }
            guard ContentsIndex.sameResource(here.href.string, href) else { return }
            if linkInsideFile?.move == move { linkInsideFile = nil }
            // A reflow since the link leaves reports to the layout, but this move was never kept.
            layoutOnly = false
            readerLog.notice("place: a jump back with no report known for its page; the page shown kept at \(Self.placeTag(here), privacy: .public)")
            let words = anchorLocator.flatMap { $0.text.highlight != nil && screenShows($0) ? $0 : nil }
            return await locationDidChange(words ?? here, hisMove: true)
        }
    }

    /// `keepPlaceNeverReported` for a file's start named after its jump was back: once the page has loaded and
    /// painted, and the place's own report, which on a slow load comes a second or so behind the start's
    /// (gatefold#450), has had `placeReportGraceLooks` more to come and keep the move itself. A touch or a
    /// reflow since the start leaves the place to him or to the reflow: the veil is down by now, so a keep or a
    /// resend could take a swipe's place or pull the page from under him.
    private func keepPlaceNeverReportedOnceLoaded() async {
        let start = lastReported
        func his() -> Bool { touchedSinceLocation || keeper.reflowing != nil || isClosed || recordedMoves == moves || lastReported != start }
        await host?.waitWhileLoading()
        await host?.waitForSettledPage(why: "a place never reported")
        var looks = 0
        while !his(), looks < Self.placeReportGraceLooks {
            looks += 1
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard !his() else { return }
        await keepPlaceNeverReported()
    }
    /// How many looks (50 ms each) a jump's place, its file's start named after the jump was back, is given to
    /// be reported before it is kept without that report: 2 s, past gatefold#450's 1.4 s.
    static let placeReportGraceLooks = 40

    /// A two-step jump back with only its first step reported: Readium named the file's start, dropped as a step
    /// on the way, and never the place, though the page shows it. Waiting for that report kept nothing, ever: on
    /// CI's starved iPad the saved place, the page number and the words on screen stayed on the page he had left
    /// for 42 minutes (run 44110357660). Its target on the page shown is his place, as a leave would keep it.
    /// A page left on the file's start, the place in it never taken, is sent to the place again, once, and where
    /// that lands is kept: waiting kept nothing there either, and the page stayed on the chapter file's first
    /// words for 30 minutes (run 44820376573).
    private func keepPlaceNeverReported() async {
        guard let jump = jumpOnItsWay, let reported = lastReported, isJumpsFileStart(reported) else { return }
        let target = ReadingAnchor(href: jump.target.href.string, progression: jump.target.locations.progression ?? 0, text: nil)
        let shown = await page?.pageRange()
        guard jumpOnItsWay?.move == jump.move, jump.move == moves, recordedMoves != moves, !isClosed,
              lastReported.map({ Self.samePage($0, reported) }) == true else { return }
        if shown?.contains(target) == true {
            readerLog.notice("place: a jump back with only its file's start reported; its place on screen kept at \(Self.placeTag(jump.target), privacy: .public)")
            await locationDidChange(jump.target, hisMove: true)
        } else if resentTargetForMove != jump.move, host?.isTurning != true {
            resentTargetForMove = jump.move
            readerLog.notice("place: a jump back with only its file's start reported, its place not on screen (\(shown.map { "\($0.href) \(String(format: "%.5f", $0.start))-\(String(format: "%.5f", $0.end))" } ?? "unmeasured", privacy: .public)); sent again to \(Self.placeTag(jump.target), privacy: .public)")
            await putBack(to: jump.target, forMove: jump.move)
        }
    }

    /// The page of a move a reflow owes: where an unreached jump was bound, or else the page on screen.
    private func owedPageNow() -> Locator? {
        owedJumpTarget.flatMap { $0.1 == moves && !touchedSinceLocation ? $0.0 : nil }
            ?? page?.currentLocation.map { placeAsShown(naming: $0) ?? $0 }
    }

    /// His moves, and the words kept for him, as the last reflow settled.
    @ObservationIgnored private var movesAsReflowSettled = 0
    @ObservationIgnored private var wordsAsReflowSettled: String?
    /// He moved just after a reflow, while reports are still the restore's: once the words kept for him are off the screen,
    /// the page on it is his and its words are kept. Kept, the old ones had the next fold put back the page he had left
    /// (#1472: an open Duo folded and unfolded on the book's cover, a jump into Chapter XVIII having landed 1.1 s after a
    /// rotation). Beside the report, which waits for none of this and saves his place as ever.
    /// `turnedOrJumped`: a page whose words can't be read (a picture) is his too, as it is at any other time; after a drag
    /// it may not have moved.
    /// `given`: a place given to be kept (`asGiven`) stands as it is, with its own words when it has them.
    /// `reached`: the page a turn or jump took him to, put back should the layout change again before its words are read.
    private func takeWordsOfThePageHeMovedTo(turnedOrJumped: Bool, given: Locator?, reached: Locator?, recheck: Bool) {
        let movesNow = moves, reflow = reflowCount, swipesNow = swipesSeen, swipes = swipesReported
        let reading = reached.map { beginReading($0) }
        Task { [weak self] in
            defer { self?.endReading(reading) }
            let dragsReachedIt = self?.page?.hisPlaceIsBeingRead()
            guard let self, let shown = await self.page?.visibleRange(), self.moves == movesNow, self.reflowCount == reflow,
                  self.swipesSeen == swipesNow,
                  !self.isClosed, self.keeper.reflowing == nil, let kept = self.keeper.anchor else { return }
            // Looked for in the text itself: Readium can name the next chapter with his words still on screen.
            let looked = shown.verdict(for: ReadingAnchor(href: shown.href, progression: kept.progression, text: kept.text))
            // A jump made under the reflow whose words were read since: they are his, and the layout moved the page off them.
            let jumpsWords = turnedOrJumped && !self.draggedSinceReflow && movesNow == self.movesAsReflowSettled
                && kept.text != self.wordsAsReflowSettled
            guard !jumpsWords, looked == .lost || looked == .wordless || (looked == .unread && turnedOrJumped) else {
                // They are on the page he moved to.
                if looked == .visible {
                    self.wordsRead(move: movesNow, swipes: swipes)
                    dragsReachedIt?(false)
                }
                // Never after a touch: the old words would be put back over the page he is swiping to.
                if recheck { self.recheckLanding(afterRestore: self.restoredMove == movesNow) }
                return
            }
            if let given, let text = given.text.highlight {
                self.keeper.userSettled(on: ReadingAnchor(href: given.href.string, progression: given.locations.progression ?? 0,
                                                          text: ReaderJS.normalize(text)))
                self.anchorLocator = given
                self.wordsRead(move: movesNow, swipes: swipes)
                dragsReachedIt?(true)
            } else {
                guard await self.captureAnchor(ifStill: { self.swipesSeen == swipesNow }) != nil, self.moves == movesNow else { return }
            }
            // One drag, one page: the next report is the layout's, unless he drags again or his scroll is coasting.
            if !self.touchedSinceLocation, self.pageTurn != .scroll { self.draggedSinceReflow = false }
            guard let words = given ?? self.anchorLocator else { return }
            self.location = words
            readerLog.notice("location after reflow; he moved, the words of his new page taken at \(Self.placeTag(words), privacy: .public)")
        }
    }

    /// He dragged just after a reflow, and Readium names another page (`locator`) than the last (`before`): his swipe's, or
    /// one the layout named. In a book not moved in yet, or once the layout's own late report has spent the drag's touch,
    /// the report alone saves nothing, and his swipe's page was lost (anyhoo#1498). It is saved here once the page itself
    /// shows he swiped: the words kept as he dragged are off the screen, the page on it holds the place named, his hand
    /// is off it, and he has done nothing since. Otherwise the drag's page is still to come. One drag, one page.
    private func lookForThePageHisDragBrought(_ locator: Locator, from before: Locator?) {
        guard dragOwesItsPage, !isWarming, !recordingOwed, !placeOwed, let before, Self.pageMoved(before, locator),
              isJustAfterAReflow || draggedAsItSettled,
              jumpOnItsWay?.move != moves || recordedMoves == moves, hisNewestJump?.isBack != false,
              goingBack == nil, strayBack == nil, strayJump == nil else { return }
        // Its touch still pending in a book moved in: the report saves its page, as at any other time. The page can be the
        // layout's all the same, so the drag is spent only once the screen shows he swiped. So does the report of a touch in any
        // book once the reflow is no longer recent.
        let savedByItsReport = touchedSinceLocation && (hasMoved || !isJustAfterAReflow)
        let movesNow = moves, reflow = reflowCount, dragsNow = drags, kept = wordsAsHeDragged
        Task { [weak self] in
            var looks = 0
            while true {
                guard let self, self.dragOwesItsPage, self.moves == movesNow, self.reflowCount == reflow, self.drags == dragsNow,
                      !self.isClosed, !self.placeOwed, self.keeper.reflowing == nil else { return }
                // Readium can name the page while it still coasts, and names it only once: looked at again as it rests. A page
                // it names after this one doesn't end the look: that can be the layout's, and only the screen tells.
                if self.page?.isUnderHisHand != true {
                    if await self.showsHeSwiped(to: locator, from: before, kept: kept) { break }
                    looks += 1
                    guard looks < 10 else { return }
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard let self, self.dragOwesItsPage, self.moves == movesNow, self.reflowCount == reflow, self.drags == dragsNow,
                  !self.isClosed, !self.placeOwed, self.keeper.reflowing == nil, self.page?.isUnderHisHand != true else { return }
            self.dragOwesItsPage = false
            // The words of this page are his, whichever were taken on the way to it, and the next report is the layout's.
            self.swipesSeen += 1
            self.letGoOfThePagePutBack()
            self.page?.hisSwipeIsSaved()
            let swipe = self.swipesSeen
            self.swipeBeingSaved = (swipe, movesNow, dragsNow, savedByItsReport ? nil : locator, false)
            defer { if self.swipeBeingSaved?.swipe == swipe { self.swipeBeingSaved = nil } }
            let taken = await self.captureAnchor(ifStill: {
                self.moves == movesNow && self.reflowCount == reflow && self.drags == dragsNow && !self.isClosed
            })
            guard self.moves == movesNow, self.reflowCount == reflow, self.drags == dragsNow, !self.isClosed else { return }
            if self.pageTurn != .scroll { self.draggedSinceReflow = false }
            guard !savedByItsReport else {
                if taken != nil, let words = self.anchorLocator { self.location = words }
                return
            }
            readerLog.notice("location after reflow; his swipe's page, saved (reported \(Self.placeTag(locator), privacy: .public))")
            self.hasMoved = true
            self.layoutOnly = false
            // Reading on, and a move of the page, as a swipe reported at any other time is.
            self.readOnAfterJump()
            self.hisSteps += 1
            self.landed(self.takeStep(), at: locator)
            await self.locationDidChange(locator, hisMove: true, asGiven: false)
        }
    }

    /// Whether the screen shows he swiped to `locator`: his words (`kept`) off it, the page on it holds that place, and his
    /// hand brought it: a layout can put a page there that he let spring back from.
    private func showsHeSwiped(to locator: Locator, from before: Locator, kept: ReadingAnchor?) async -> Bool {
        // Measured before and after its text is read: a page the layout moves between the two reads would answer for two pages.
        let place = ReadingAnchor(href: locator.href.string, progression: locator.locations.progression ?? 0, text: nil)
        guard await page?.pageRange()?.contains(place) == true, let shown = await page?.visibleRange(),
              await page?.pageRange()?.contains(place) == true, page?.hisDragsSprangBack != true else { return false }
        // Looked for in the text itself: Readium can name the next chapter with his words still on screen. With no words
        // to look for (a cover, a picture), only another file tells: the layout moves a page within its own.
        switch kept.map({ shown.verdict(for: ReadingAnchor(href: shown.href, progression: $0.progression, text: $0.text)) }) ?? .wordless {
        case .lost: return true
        case .wordless, .unread: return locator.href != before.href
        default: return false
        }
    }

    /// In slide, that a page was named while his hand still had it, as a chapter loading beside it has Readium do, and the last
    /// such page taken as his. That report spends his swipe's touch, so the page his hand then leaves was the layout's, and was
    /// never saved (anyhoo#1677): `dragRested` counts it.
    @ObservationIgnored private var namedUnderHisHand: (report: Int, move: Int, reflow: Int, his: (place: Locator, report: Int)?)?
    /// How many pages `dragRested` has saved.
    @ObservationIgnored private var pagesHisHandLeft = 0

    /// The page his hand left, until `dragRested` has saved it. A drag begun meanwhile that springs back leaves it his.
    @ObservationIgnored private var pageHisHandLeft: PageHisHandLeft?
    private struct PageHisHandLeft {
        let end: DragEnd, mark: DragMark, report: Int
        var restedAt: Date
        var length: Double
        var taken: Locator?
        var drags: Int, touches: Int
        /// The page named as he dragged, when nothing has been kept of it (`waitsForHisHand`): this is all that saves it.
        var held: Locator?
        /// The page with the words read on it, while its chapter is still being laid out.
        var words: Locator?
        /// His only if it is in a chapter before the one he had.
        var onlyIfBack = false
        /// Saved already, as last seen: a chapter that grows then brings other words to it, and the place he had stands.
        var isSaved = false
    }

    /// In slide, the page rests after a drag begun at `mark`. One he turned to is his, unless it was already taken as his. One
    /// that sprang back is saved only over a place taken on the way, between two pages. `length` is the chapter's as the page
    /// came to rest: one that grows before the screen can be read may have other words there, and the place he had stands.
    /// A swipe back into the chapter before is watched whatever was named: Readium first names a slow one at its start, then takes
    /// him to its end, with his touch spent on the start (gatefold#128). `grewMeanwhile`: that chapter was still being laid out.
    func dragRested(_ end: DragEnd, since mark: DragMark, length: Double, grewMeanwhile: Bool = false, restedAt: Date = Date(), held: Locator? = nil) {
        // A page the layout moved in the same chapter is nobody's, unless he had just swiped back to it.
        if end == .sprangBack, grewMeanwhile, pageHisHandLeft?.drags != mark.drags { return }
        let before = pageHisHandLeft, named = namedUnderHisHand
        letGoOfThePageNamedMidDrag()
        pageHisHandLeft = nil
        namedUnderHisHand = nil
        let taken = named?.his.flatMap { $0.report > mark.report ? $0.place : nil }
        if end == .sprangBack, var before, before.drags == mark.drags {
            // One he swiped back to is the page on screen as his hand leaves it again, however long its chapter has grown.
            let isSwipedBackTo = before.end == .turned && before.mark.reported.map { from in
                (wholePageOnScreen() ?? page?.currentLocation).map { isEarlierChapter($0, than: from) } == true
            } == true
            if before.held != nil || abs(before.length - length) < 1 || (isSwipedBackTo && !before.isSaved) {
                before.length = length
                (before.drags, before.touches) = (drags, touchesMade)
                before.taken = taken ?? before.taken
                return keepPageHisHandLeft(before)
            }
            if swipeUnkept?.report == before.report { swipeUnkept = nil }
        }
        if end == .turned, moves == mark.move, reflowCount == mark.reflow, let from = mark.reported,
           let now = wholePageOnScreen() ?? page?.currentLocation, isEarlierChapter(now, than: from) {
            return keepPageHisHandLeft(PageHisHandLeft(end: end, mark: mark, report: locationReports, restedAt: restedAt, length: length, taken: taken,
                                                       drags: drags, touches: touchesMade, held: held, onlyIfBack: true))
        }
        guard !grewMeanwhile, let named, named.report > mark.report, named.move == mark.move, named.reflow == mark.reflow,
              end == .turned || taken != nil else { return }
        keepPageHisHandLeft(PageHisHandLeft(end: end, mark: mark, report: named.report, restedAt: restedAt, length: length, taken: taken,
                                            drags: drags, touches: touchesMade, held: held))
    }

    /// Longer than this between two looks of that watch, iOS had Gatefold suspended: he may have read on elsewhere since.
    @ObservationIgnored var awayTime: TimeInterval = 10

    private func keepPageHisHandLeft(_ left: PageHisHandLeft) {
        pageHisHandLeft = left
        let mark = left.mark
        Task { [weak self] in
            var left = left
            var lookedAt = Date(), wasAway = false
            // The screen can't be read until a chapter just loaded has its length.
            for look in 0..<50 {
                if look > 0 { try? await Task.sleep(for: .milliseconds(100)) }
                guard let self, self.isStillLeft(left) else { return }
                let away = Date().timeIntervalSince(lookedAt)
                if away > self.awayTime {
                    wasAway = true
                    // The page slid no further while he was away, and nothing else brings a held one to the reader.
                    if left.held != nil {
                        left.restedAt += away
                        self.pageHisHandLeft?.restedAt = left.restedAt
                    }
                }
                lookedAt = Date()
                guard let now = self.wholePageOnScreen(), let screen = self.page?.screenNow() else {
                    // Text that runs down the page is never read.
                    if left.held != nil, look >= 10, self.page?.showsLoadingSign != true { break }
                    continue
                }
                // Written as he left, and never again with the date he came back.
                if wasAway, self.keptPlace.map({ Self.samePage($0, now) }) == true { return await self.leavePageHisHandLeftAsKept(left, at: now) }
                let isBack = left.end == .turned && mark.reported.map { self.isEarlierChapter(now, than: $0) } == true
                let isStillGoingBack = isBack && Date().timeIntervalSince(left.restedAt) < 4.5
                if left.held != nil {
                    // He left as the chapter slid in, and the one he swiped from is still on the screen.
                    if left.onlyIfBack, !isBack {
                        if Date().timeIntervalSince(left.restedAt) < 4.5 { continue }
                        return self.dropPageHisHandLeft(left)
                    }
                    // Nothing else saves a page held till now, however its chapter has grown.
                    left.length = screen.scrollWidth
                    self.pageHisHandLeft?.length = screen.scrollWidth
                }
                // Written in haste as he left the app and came back, it is still to be saved with its words and exact position.
                let isTaken = (isBack && left.held == nil ? self.keptPlace : left.taken).map { Self.samePage($0, now) } == true
                    && !(isBack && self.savedInHaste.map { Self.samePage($0, now) } == true)
                self.pageHisHandLeft?.isSaved = isTaken
                // A swipe back ends on the chapter's last page, however long the chapter has grown.
                let isHis = !isTaken && (isBack || !left.onlyIfBack) && (abs(screen.scrollWidth - left.length) < 1
                    || (isBack && abs(screen.scrollLeft) + screen.viewportWidth >= screen.scrollWidth - 1))
                if !isHis, self.swipeUnkept?.report == left.report { self.swipeUnkept = nil }
                // Readium takes a swipe back to the chapter's end, and there again for up to 4 s as more of it is laid out.
                if isStillGoingBack {
                    // Should he leave meanwhile.
                    if isHis, (self.swipeUnkept?.report ?? 0) <= left.report { self.swipeUnkept = (now, mark.move, left.report) }
                    // Or the layout change.
                    if left.held != nil, let words = await self.page?.wordsOnPage(), self.isStillLeft(left), self.pageHisHandLeft?.report == left.report,
                       words.text.highlight?.isEmpty == false, Self.samePage(words, now) {
                        self.pageHisHandLeft?.words = words
                    }
                    continue
                }
                guard isHis else { return self.dropPageHisHandLeft(left) }
                return await self.savePageHisHandLeft(left, at: now, readOnCounted: isBack && self.swipesReported > mark.swipes)
            }
            guard let self, let held = left.held, self.isStillLeft(left) else { return }
            let place = self.wholePageOnScreen() ?? self.page?.currentLocation ?? held
            // The chapter he swiped from never left the screen.
            if left.onlyIfBack, mark.reported.map({ self.isEarlierChapter(place, than: $0) }) != true { return self.dropPageHisHandLeft(left) }
            if wasAway, self.keptPlace.map({ Self.samePage($0, place) }) == true { return await self.leavePageHisHandLeftAsKept(left, at: place) }
            await self.savePageHisHandLeft(left, at: place)
        }
    }

    /// Kept as he left the app, and not written again. No report of a held page has reached the reader, which takes it now: it
    /// was still on the page he swiped from, and a turn of the iPad took him back there.
    private func leavePageHisHandLeftAsKept(_ left: PageHisHandLeft, at page: Locator) async {
        dropPageHisHandLeft(left)
        guard left.held != nil else { return }
        let words = left.words.flatMap { Self.samePage($0, page) ? $0.text : nil }
        let laterDrags = max(0, drags - left.drags)
        touchesSinceLocation = laterTouches(than: left.touches)
        dragsSinceLocation = min(dragsSinceLocation, laterDrags)
        guard lastReported.map({ Self.samePage($0, page) }) != true else { return }
        takeAsHisPlace(words.map { words in page.copy(text: { $0 = words }) } ?? page)
        layoutOnly = true
        recordedMoves = moves
        refreshAheadTab()
        Task { await refreshScreenNumbers() }
        guard words == nil else { return }
        let move = moves, reflow = reflowCount, drags = self.drags
        await captureAnchor { self.moves == move && self.reflowCount == reflow && self.drags == drags && !self.isClosed }
    }

    private func dropPageHisHandLeft(_ left: PageHisHandLeft) {
        pageHisHandLeft = nil
        if swipeUnkept?.report == left.report { swipeUnkept = nil }
    }

    /// Nothing of his and no layout change since the page came to rest.
    private func isStillLeft(_ left: PageHisHandLeft) -> Bool {
        !isClosed && pageTurn == .slide && keeper.reflowing == nil && drags == left.drags && moves == left.mark.move && reflowCount == left.mark.reflow
    }

    private func savePageHisHandLeft(_ left: PageHisHandLeft, at page: Locator, readOnCounted: Bool = false) async {
        dropPageHisHandLeft(left)
        savedInHaste = nil
        pagesHisHandLeft += 1
        self.page?.hisSwipeIsSaved()
        // A touch or a drag made since the page came to rest is his next swipe's.
        var touches = left.touches
        if touchesSinceLocation <= laterTouches(than: touches) {
            touchesSinceLocation += 1
            touches += 1
        }
        dragsSinceLocation = max(dragsSinceLocation, 1)
        readerLog.notice("place: the page his hand left is his; another was named under his hand (\(Self.placeTag(page), privacy: .public))")
        let length = self.page?.screenAsItIs()?.scrollWidth
        await locationDidChange(page, leavesTouchesSince: touches, atRest: true, readOnCounted: readOnCounted)
        if let length { await saveTheWords(of: page, left, length: length) }
    }

    /// The page his hand left (`now`) was saved without its words: a slow web page still answered from where it was a moment
    /// before, between two pages. Once it sees itself on the page, its words are read and saved with it, unless he moves on.
    /// Until then half-right words would pass (`withItsWords`): the page before's. Nor are they read once the chapter is laid
    /// out at another `length`: the words on screen may be others by then, and his are the ones to put back.
    private func saveTheWords(of now: Locator, _ left: PageHisHandLeft, length: Double) async {
        let write = placeWrites, savedAt = Date()
        func isStillOwed() -> Bool {
            isStillLeft(left) && placeWrites == write && Date().timeIntervalSince(savedAt) < awayTime
                && page?.screenAsItIs().map { abs($0.scrollWidth - length) < 1 } == true
                && keptPlace.map { Self.samePage($0, now) && $0.text.highlight == nil } == true
        }
        for _ in 0..<20 {
            guard isStillOwed() else { return }
            if await page?.seesItselfOnScreen() == true, isStillOwed(), await captureAnchor(ifStill: isStillOwed) != nil,
               let page = withItsWords(now), let json = try? page.jsonString() {
                let exact = await mapper?.position(for: BookLocation(page), at: Date())
                guard isStillOwed() else { return }
                return writeAtOnce(page, json, position: exact, as: "the words of the page his hand left")
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    private func isEarlierChapter(_ place: Locator, than other: Locator) -> Bool {
        func index(_ place: Locator) -> Int? {
            publication.readingOrder.firstIndex { ContentsIndex.sameResource($0.url().removingFragment().string, place.href.string) }
        }
        guard let here = index(place), let there = index(other) else { return false }
        return here < there
    }

    /// `page` with the words just read on it: nil if it has moved, or they are another page's. Readium can place them a few points
    /// off the page, which had it saved without them (anyhoo#1677).
    private func withItsWords(_ page: Locator) -> Locator? {
        guard let words = anchorLocator, words.href == page.href, words.text.highlight != nil, let at = page.locations.progression,
              self.page?.isUnderHisHand != true, let screen = self.page?.screenNow(), screen.down == nil,
              abs(at * screen.scrollWidth - abs(screen.scrollLeft)) < 1, placeAsShown(on: screen, naming: words) == nil else { return nil }
        return page.copy(text: { $0 = words.text })
    }

    /// The whole page nearest the screen, in the file on screen; nil down a chapter, and when the screen can't be read.
    /// `movedBy`: the one that far along from it.
    private func wholePageOnScreen(movedBy points: Double = 0) -> Locator? {
        guard let screen = page?.screenNow(), screen.down == nil, screen.viewportWidth > 0, screen.scrollWidth > 0,
              let shown = placeAsShown(on: screen, naming: nil) else { return nil }
        let left = (abs(screen.scrollLeft + points) / screen.viewportWidth).rounded() * screen.viewportWidth
        return shownLocator(shown, at: min(max(left / screen.scrollWidth, 0), 1))
    }

    /// `leavesTouchesSince`: a count of `touchesMade`; the touches made after it are the next report's. `leavesTouches`: all of them are.
    /// `atRest`: the page is read off the screen as it rests (`dragRested`), and Readium can still name it from midway through the drag.
    /// `readOnCounted`: the swipe that ends on this page was counted as reading on when its chapter's start was named.
    /// `writtenAs`: what the place write's log line calls the place, in place of "his move" (a place he never moved to).
    func locationDidChange(_ locator: Locator, duringTurn: Bool = false, hisMove: Bool = false, placeOnly: Bool = false,
                           leaving: Bool = false, writtenAs: String? = nil, asGiven: Bool? = nil, leavesOpenAfter pageMove: Int? = nil,
                           leavesTouchesSince touchesBefore: Int? = nil, leavesTouches: Bool = false, atRest: Bool = false, readOnCounted: Bool = false) async {
        let pagesHisHandLeft = self.pagesHisHandLeft
        let ownTouches = touchesSinceLocation - laterTouches(than: touchesBefore), ownDrags = dragsSinceLocation
        locationReports += 1
        let report = locationReports
        guard !isClosed || leaving else { return }
        if leaving, isTargetNeverReached(locator) { return }
        // Before anything below asks whether he touched the page.
        if pageTurn == .slide, !hisMove { page?.judgeADragAtRest() }
        if let drag = dragOffAFailedPage, !hisMove, !duringTurn, !leaving, !placeOnly,
           Self.pageMoved(lastReported, locator) || keeper.reflowing == nil {
            dragOffAFailedPage = nil
            let named = ReaderHostController.fileName(locator.href.string)
            if drag.move == moves, drag.file != named.removingPercentEncoding ?? named { countDrag(underThisReflow: drag.reflow == reflowCount) }
        }
        // A page kept by any other way than his drag's own report leaves nothing of that drag to count in the next one.
        let keptAnotherWay = hisMove || duringTurn || placeOnly || atRest || moves != movesAtLastReport
        if keptAnotherWay, !leaving, keeper.reflowing == nil { page?.hisPlaceStandsHere() }
        let isLayoutsUnderHisHand = !keptAnotherWay && !leaving && isLayoutsPageUnderHisHand(locator)
        if isLayoutsUnderHisHand, namedMidDrag != nil, page?.isUnderHisHand != true, let reached = takeThePageHeReached() { return putBackThePageHeReached(reached) }
        let swipedOnFromTheSign = !hisMove && !duringTurn && keeper.reflowing == nil && swipedFromTheSign(to: locator)
        if !hisMove, !duringTurn, keeper.reflowing == nil, !swipedOnFromTheSign {
            if !leaving { letGoOfATouchAsHisWordsArePlaced() }
            if touchedAsItSettled { letGoOfATap("just after it") }
        }
        if !hisMove, !duringTurn, leafLaidBack?.move == moves { letGoOfATap("since a leaf laid back") }
        // Down a chapter, a place on the screen as it is reported stays his, however far he scrolls while its words are read.
        let shownDownAsReported = page?.screenNow()?.down != nil && screenShows(locator)
        if !hisMove, !duringTurn, !leaving, !placeOnly, !atRest, asGiven == nil, pageMove == nil, waitsForHisHand(locator, report: report) { return }
        // Readium's own report of the page just reported as it stands, coming in late (`reportedAsItStands`): taken in
        // full, but its landing check is not counted.
        // Nor is a layout's page's under his finger: however often it is named, his words are looked for once he lets go.
        var landingCheckCounts = !(isLayoutsUnderHisHand && page?.hisHandHoldsThePage == true)
        if let stood = reportedAsItStands {
            reportedAsItStands = nil
            if !hisMove, !duringTurn, !leaving, !touchedSinceLocation, stood.reflow == reflowCount, keeper.reflowing == nil,
               stood.moves == moves, moves == movesAtLastReport, Self.samePage(stood.page, locator) {
                lateReportsOfThePageAsItStands += 1
                landingCheckCounts = false
                readerLog.notice("place: Readium's late report of the page reported as it stands (\(Self.placeTag(locator), privacy: .public)); its landing check not counted")
            }
        }
        // A late report of the page a jump left, once the page has moved on and before the jump's move is
        // kept, is that page's, not a move of his: kept, it took the jump's move and his place was saved
        // as the page he had left; the jump's own report then found it kept (gatefold#174, CI's iPad: the
        // book's first file written 36 ms after a jump landed at 0.309).
        if !hisMove, !duringTurn, !leaving, !touchedSinceLocation, isLateReportOfThePageLeft(locator) {
            readerLog.notice("place: a late report of the page a jump left (\(Self.placeTag(locator), privacy: .public)); not his move, nothing kept")
            return
        }
        let ofAnEarlierMove = asGiven != true && isReportOfAnEarlierMove(locator)
        // Before the check below, which keeps nothing: a swipe's page is found again by its words, whatever the layout does.
        if pageReady, !hisMove, !duringTurn, !leaving, !touchedSinceLocation, isOfThePageHisJumpLeaves(locator),
           !isLateLandingReport(locator) {
            // His swipe from just before the jump, or the page his last jump landed on, reported only now: his place again
            // should this jump never go.
            let touched = touchedBeforeJump?.jump == hisSteps
            // With a layout change since the jump, his last jump's page or the page before both, laid out anew.
            let laidOutAnew = awaitedJump.map { $0.move == moves && isRelaid(since: $0) && !isWhereAnEarlierMoveWent(locator, before: $0) } == true
            if touched || (landedUnreportedBefore == hisSteps && !laidOutAnew), Self.pageMoved(lastReported, locator) {
                swipeUnkept = (locator, moves - 1, report)
                swipeReportedInJump = SwipeInJump(place: locator, jump: hisSteps, touched: touched)
                awaitedJump?.turnedSwipeAway = true
                Task { await takeWordsOfTheSwipeInHisJump() }
            } else if ofAnEarlierMove {
                awaitedJump?.turnedOneAway = true
            }
            readerLog.notice("place: a report of the page his jump is leaving (\(Self.placeTag(locator), privacy: .public)); not his move, nothing kept")
            return
        }
        if !hisMove, !duringTurn, !leaving, !touchedSinceLocation, ofAnEarlierMove {
            awaitedJump?.turnedOneAway = true
            readerLog.notice("place: a report of an earlier move's page, with his newest jump not kept yet (\(Self.placeTag(locator), privacy: .public)); not that jump's, nothing kept")
            if let jump = awaitedJump, jump.isBack, sharesItsFileUnplaced, let href = jump.href {
                // Back before its page was up, the jump left the words of the page before it as his: a layout change before
                // this page is kept would put that one back.
                let move = moves
                Task { await captureAnchor { self.moves == move } }
                Task { await keepPageOnceShown(move: move, href: href) }
            }
            return
        }
        if !hisMove, !duringTurn, !leaving, !touchedSinceLocation, isLateLandingReport(locator) {
            readerLog.notice("place: a late report of a page an overtaken jump landed on (\(Self.placeTag(locator), privacy: .public)); not his move, nothing kept")
            return
        }
        if pageReady, !hisMove, !duringTurn, !leaving, !recordingOwed, !touchedSinceLocation, isOfAFileHisJumpLeftUnderAReflow(locator) {
            readerLog.notice("place: a reflow's report of a page his jump left (\(Self.placeTag(locator), privacy: .public)); not his move, nothing kept")
            return
        }
        let reportedBefore = lastReported
        lastReported = locator
        if LaunchOptions.isUITest { shownPlaceProbe = Self.probeTag(locator) }
        if !placeOnly {
            location = locator
            // The reader turning on: the other device's line has done its job.
            if !landing, duringTurn || touchedSinceLocation { host?.clearUnderline() }
            refreshAheadTab()
            // The navigator opens on the saved place, so its first report is a page worth showing: don't
            // keep the cover up while the rest of the book is indexed.
            if !pageReady, launchGoTo == nil { markReady() }
            Task { await refreshScreenNumbers() }
            if !duringTurn, hasMoved, isPastStory(locator) { reachedEnd() }
        }
        // A jump of his to a place inside a file (the scrubber, a bookmark, a highlight) goes in two steps
        // when the file isn't loaded: Readium names the file's start, then the place. The start is a step on
        // the way, not his move: kept, it claimed the move, the place's own report a beat later was dropped,
        // and the reopen showed the file's start (gatefold#450: on CI's starved iPad the start came 7 s
        // after the jump and the place 1.4 s after that, the start's write long done). Left unkept, the
        // place's report keeps the move, and a leave before it keeps the jump's target.
        let namesAJumpsFileStart = !hisMove && !duringTurn && !leaving && isJumpsFileStart(locator)
        // Nor did a tap, or a finger resting on the page as it loads, take him there.
        if namesAJumpsFileStart || (!hisMove && !duringTurn && !leaving && isLinksFileStart(locator)) { letGoOfATap("as a jump's file loads") }
        if namesAJumpsFileStart, !touchedSinceLocation {
            readerLog.notice("place: the file's start on a jump's way to \(Self.placeTag(self.jumpOnItsWay!.target), privacy: .public); not his move, nothing kept")
            // Named only after the jump is back, its check for a place never reported long since run and passed (the
            // veil let go mid-load, 5 s on CI's starved Duo, and the start came 0.3 s later): checked again once the
            // page has loaded and painted, or nothing is ever kept (SingleColumnUITests:126, run 46367440000).
            if placeCheckedForMove == jumpOnItsWay?.move { Task { await keepPlaceNeverReportedOnceLoaded() } }
            // Should Back stop here, short of his page, this is the page he is on (`awaitedJumpEnded`).
            if moves == backMove, awaitedJump?.move == moves { awaitedJump?.turnedOneAway = true }
            return
        }
        // A jump that hung has landed, named before its go returns: his place from here on, never the layout's, which would
        // look for the words he left and take the page back to them. A link's too, at the start of the chapter he is in:
        // only a chapter still loading names its start on the way.
        if !hisMove, !duringTurn, !leaving, !touchedSinceLocation, isAHungJumpLanding(locator), let jump = hisNewestJump {
            readerLog.notice("place: a jump that hung landed after all, at \(Self.placeTag(locator), privacy: .public)")
            layoutOnly = false
            hisJumpIsBack(jump.count, went: true)
        } else if !hisMove, !duringTurn, !leaving, !touchedSinceLocation, isLinksFileStart(locator) {
            // The page is kept by the wait below. Should his next jump end that wait and then never go, he is on it still.
            if awaitedJump?.move == moves { awaitedJump?.turnedOneAway = true }
            readerLog.notice("place: the file's start on a link's way into \(locator.href.string, privacy: .public); not his move, nothing kept")
            // Back before its file was up, the link left the words of the page he tapped as his: a layout change before the
            // page is kept would put that page back.
            if linkInsideFile?.isBack == true {
                let move = moves
                Task { await captureAnchor { self.moves == move && self.lastReported == locator } }
            }
            Task { await keepLinksPageOnceShown() }
            return
        }
        // A landing records its place once it has settled; the steps on the way are not places. So does a
        // test's launch jump: a report on its way (its file's first page) could finish after the landing and
        // be kept as his move, and Back then went there (gatefold#83). `load()` reports where it ended.
        // But a landing past its veil has let the page go to him: a swipe of his then is his move, not a
        // step of the landing, and the landing gives way to it (gatefold#173: dropped here, his swipe
        // never counted and the late catch-up was kept over his page).
        // A swipe moves the page: the same page named again after a touch is no move of his (gatefold#180).
        // Only this landing's own veil (an older jump still out names `strayJump` too, and a touch under
        // the new veil still counts), and never a report of the page it is bound for: a touch that went
        // nowhere makes the landing's own report look touched (gatefold#173 re-review).
        let swipePastVeil = landing && touchedSinceLocation && (strayJump.map { $0.jump >= landingStep } ?? false)
            && Self.pageMoved(reportedBefore, locator) && !isLandingsOwnPage(locator, after: reportedBefore)
        // Nor does a landing that hangs keep back the page he took the offer from (`keepTheWordsAHungJumpLeft`).
        guard !landing || swipePastVeil || pageMove != nil, !launchJumpInFlight, fragmentJumpMove != moves || leaving else { return }
        // Mid-turn the navigator has moved under the overlay; the turn records the place when it lands.
        // A move reported mid-reflow (a turn or a jump while an iPad's first layout is still settling)
        // is owed: the reflow's end records it, or the place he went to is never kept (build 17 reopened
        // a book jumped to during that reflow at its start, then landed on the Cloud's older place).
        // A reader warmed behind the shelf has no place of his to owe.
        // A scroll or swipe of his while the reflow lays out (a touch, and the page moved since the last
        // report) is his move too: the restore gives way to it and his page is owed, never put back under
        // him (gatefold#171: switching to Scroll on a slow iPad, six swipes, then the restore brought the
        // words from before the switch back).
        // Only a touch made after the reflow began counts (one from before it, such as holding the iPad as
        // it turns, would hand the restore's place to the layout's page boundary), and each touch once.
        if keeper.reflowing != nil, !leaving, !duringTurn, !isWarming, reflowTouches > 0, Self.pageMoved(reportedBefore, locator) {
            reflowTouches = 0
            hisMoves += 1
            hasMoved = true
            moves += 1
            // A move of the page, as a swipe's is: a late Back after it puts the page back here.
            landed(takeStep(), at: locator)
            // Reading on after a jump, as a turn is (the report's own step sees this move as overtaken).
            readOnAfterJump()
            readerLog.notice("reflow: a scroll of his while it lays out; the restore gives way (reported \(Self.placeTag(locator), privacy: .public))")
        }
        if keeper.reflowing != nil, !leaving, hasMoved, moves != recordedMoves, !duringTurn, !isWarming {
            if !placeOwed { readerLog.notice("place: owed by a reflow, at \(locator.locations.totalProgression ?? -1, privacy: .public) moves \(self.moves, privacy: .public) recorded \(self.recordedMoves, privacy: .public)") }
            placeOwed = true
        }
        // A touch that brought a report under the reflow was a slide or scroll, his own move: his page is
        // the place now, not an unreached jump's target. The report is dropped below and its touch stays
        // pending, so a tap for the controls before the reflow ends would otherwise bring the target back.
        // A layout report between a tap's touch-down and its recognition looks the same and drops the
        // target too: the rule outside reflows ("a report after a touch is his") errs the same way.
        if keeper.reflowing != nil, !leaving, touchedSinceLocation { owedJumpTarget = nil }
        guard keeper.reflowing == nil || leaving, !duringTurn else { return }
        // Judged beside this report, which waits for none of it.
        let hisDragsPageStillToCome = dragOutlastsTheReflow
        if hisMove { if !leavesTouches { dragOwesItsPage = false } } else if !leaving, !placeOnly, !isLayoutsUnderHisHand { lookForThePageHisDragBrought(locator, from: reportedBefore) }
        let owedByAReflow = placeOwed
        // A reader still open keeps the debt for its reflow's end (`keepOwedPlace`).
        if !leaving || isClosed { placeOwed = false }
        // Only he moves the place: a turn, a jump or a touch since the last report. A report after a
        // reflow, with none of them since, is the layout (a rotation, an unfold, a late report from the new spread), and it never
        // re-anchors or rewrites the saved place: a spread that slips a verso before his page starts a
        // page early, and saving its start reopened him a page early (build 17's rotation miss).
        // One move, one place: once a move is kept, a further report with no turn, jump or touch since
        // is the layout's too (build 20's real unfold: the web view finishing its load had Readium name
        // the chapter's first page after a kept jump, and saving it lost his words on the next unfold).
        // The first report of a move owns its write, from the moment it arrives: another report of the
        // same move while that one is still reading his words (Readium's boundary a beat after the jump)
        // is the layout's. Judged only after the reads, the later report could finish first and keep the
        // boundary (#82, on a busy runner).
        let claimedByEarlier = claimedMove == moves && !hisMove && !touchedSinceLocation
        // A report dropped for a claim may be the real place (a two-step jump names its file's start,
        // then the place): the claimant then keeps whichever of the two the page on screen holds.
        if claimedByEarlier {
            contestingReport = locator
            reportsHeldByAClaim += 1
            readerLog.notice("place: a report of move \(self.moves, privacy: .public) while its claimed write reads his words (\(Self.placeTag(locator), privacy: .public)); not written over it")
        }
        // A leave still writing a jump's target (gatefold#279) hasn't kept the move: the jump's own report,
        // arriving during that write's waits, is his page with its words, and it writes. Only a page that
        // moved: a re-report of the page before the jump (the layout, the app going inactive) is not it.
        let leaveWriting = leaveWriteMove == moves && !leaving && Self.pageMoved(linkInsideFile?.move == moves ? linkInsideFile?.from : jumpOnItsWay?.from, locator)
        let alreadyKept = (moves == recordedMoves && !hisMove && !leaveWriting) || claimedByEarlier
        let touchedAtReport = touchesSinceLocation > laterTouches(than: touchesBefore) && !leavesTouches
        // No move counts a swipe or a scroll, so its page's words are known to be unread by this.
        let swipeReported = touchedAtReport && dragsSinceLocation > 0 && dragMovesThePage && !hisMove && Self.pageMoved(reportedBefore, locator)
        if swipeReported { swipesReported += 1 }
        let readerMoved = (!layoutOnly && !alreadyKept) || touchedAtReport
        // The move this report was judged for. Its reads below can outlast a jump (a report of the book's
        // start, read before a launch jump, waited for the web view and resumed after the jump landed).
        let judgedMove = moves
        // Whether a turn or jump of ours came since the last report, as this report arrived: another report of the same
        // move, finishing during this one's reads, would have it look like the layout's and keep nothing (main run
        // 51177000277: the launch jump's place was never written, and the reopen opened at the book's start).
        let noMoveOfOursOnArrival = moves == movesAtLastReport
        let claim = readerMoved && !hisMove && !touchedAtReport && hasMoved && !isWarming ? moves : nil
        if let claim { claimedMove = claim; contestingReport = nil }
        if touchedAtReport, !leaving, !isWarming, let reportedBefore, Self.pageMoved(reportedBefore, locator) {
            let restoring = reflowSettledAt.map { Date().timeIntervalSince($0) < reflowReportWindow } == true
            let shown = restoring || shownDownAsReported ? nil
                : page?.isUnderHisHand == true ? pageUnderHisHand(naming: locator) : placeAsShown(naming: locator)
            swipeUnkept = (shown ?? locator, moves, report)
        }
        if pageTurn == .slide, !hisMove, !leaving, !placeOnly, !isWarming, page?.isUnderHisHand == true, page?.isTurning != true {
            let earlier = namedUnderHisHand.flatMap { $0.move == moves && $0.reflow == reflowCount ? $0.his : nil }
            let shown = swipeUnkept.flatMap { $0.report == report ? $0.place : nil } ?? locator
            namedUnderHisHand = (report, moves, reflowCount, touchedAtReport && dragsSinceLocation > 0 ? (shown, report) : earlier)
        }
        // A claim that ends without a write leaves the move to the next report.
        defer { if let claim, claimedMove == claim, recordedMoves != claim { claimedMove = nil } }
        // A touch that brought a report is his gesture (a slide or a scroll, which Readium owns and
        // `moves` never sees): the rest of its reports are his too. A tap that only shows the controls
        // brings none, so it never opens the place to a late report from the layout.
        if touchedSinceLocation { layoutOnly = false }
        // His turn or jump, not saved yet (one the reflow still owes is saved at its end, a landing of ours by the landing), or
        // the second look of a turn made since the reflow settled.
        let turnedOrJumped = (hasMoved && !isWarming && moves != recordedMoves && !owedByAReflow)
            || (hisMove && moves != movesAsReflowSettled)
        // Readium can name the page before a turn's until the next chapter has loaded.
        let pageOfHisMove = turnUnkept.flatMap { $0.move == moves ? $0.place : nil } ?? locator
        var readAtRest: Locator?
        // A location that arrives as a reflow lands is the restore, not the reader moving: keep the
        // anchor, or repeated reflows would walk it backward a page at a time.
        if recordingOwed, !swipeReported {
            readerLog.notice("location of a move a reflow held; anchor just taken (reported \(Self.placeTag(locator), privacy: .public))")
        } else if isJustAfterAReflow || hisDragsPageStillToCome {
            // A reflow that ended with no words held (it gave up waiting for a book still loading) left nothing to
            // keep: the words on screen are his, or nothing takes any until he moves, and a change of posture then
            // has no place to keep (main's run 46206398808: 3 minutes on, still "no-anchor 1").
            if keeper.anchor == nil {
                await host?.notePageAgainstReport("location after reflow, no anchor")
                let taken = await captureAnchor()
                readerLog.notice("location after reflow; no anchor to keep, \(taken == nil ? "none taken" : "his words taken", privacy: .public) (reported \(Self.placeTag(locator), privacy: .public))")
                recheckLanding(afterRestore: isLayoutAfterRestore(hisMove: hisMove, duringTurn: duringTurn), counts: landingCheckCounts)
            } else if !hisMove, !touchedAtReport, swipeBeingSaved != nil {
                readerLog.notice("location after reflow, as his swipe's page is saved; its words stand (reported \(Self.placeTag(locator), privacy: .public))")
            } else if !placeOnly, turnedOrJumped || swipedOnFromTheSign || (draggedSinceReflow && !isLayoutsUnderHisHand && Self.pageMoved(reportedBefore, locator)) {
                if swipedOnFromTheSign { hasMoved = true }
                takeWordsOfThePageHeMovedTo(turnedOrJumped: turnedOrJumped, given: asGiven ?? hisMove ? locator : nil,
                                            reached: turnedOrJumped && !hisMove && !swipeReported ? pageOfHisMove : nil,
                                            recheck: !touchedAtReport)
            } else {
                readerLog.notice("location after reflow; anchor kept (reported \(Self.placeTag(locator), privacy: .public))")
                recheckLanding(afterRestore: isLayoutAfterRestore(hisMove: hisMove, duringTurn: duringTurn), counts: landingCheckCounts)
            }
        } else if !readerMoved, keeper.anchor != nil {
            let afterRestore = isLayoutAfterRestore(hisMove: hisMove, duringTurn: duringTurn)
            // Words read before this page's start were read on a page he has left (gatefold#143: a slow
            // launch landing read them on the chapter's first page). Kept, a reflow's restore or the
            // landing check would take the page back to them, so they are read again from his page.
            // Not after a restore that put them on screen: then the layout moved the page off them, and
            // reading them again from the page took the layout's page as his (gatefold#482).
            // His anchor is never read again from a page laid out differently from the one his words were read on: the
            // layout moved the page off them, and they are put back the way a restore places them.
            // A reflow whose check lost his words left the page where it is: his words stay his and are put back the
            // way a restore places them (gatefold#1079).
            let afterLostReflow = !afterRestore && isLayoutAfterLostReflow(hisMove: hisMove, duringTurn: duringTurn)
            let relaid = !afterRestore && !afterLostReflow && laidOutSinceWordsRead
            if afterRestore {
                readerLog.notice("location without a move, after a restore put his words on screen; anchor kept, his words looked for again (reported \(Self.placeTag(locator), privacy: .public))")
            } else if afterLostReflow {
                readerLog.notice("location without a move, after a reflow's check lost his words; anchor kept, his words put back (reported \(Self.placeTag(locator), privacy: .public))")
            } else if relaid {
                // Where his words are in the new layout, for a jump of his before they are put back (Back lands by
                // progression, and theirs from the old layout names another spread in this one).
                if let words = anchorLocator, let text = keeper.anchor?.text, let at = await page?.progression(of: text) {
                    wordsInNewLayout = words.copy(locations: { $0.progression = at; $0.position = nil })
                }
                readerLog.notice("location without a move, the page laid out again since his words were read; anchor kept, his words put back (reported \(Self.placeTag(locator), privacy: .public))")
            } else if keeper.reflowing == nil, !openSettling, let words = anchorLocator, Self.lies(words, before: locator) {
                await captureAnchor()
                let taken = anchorLocator.map { !Self.lies($0, before: locator) } == true
                readerLog.notice("location without a move; his words were before this page, \(taken ? "anchor taken again" : "anchor read failed, kept", privacy: .public) at \(self.anchorLocator.map(Self.placeTag) ?? "none", privacy: .public) (reported \(Self.placeTag(locator), privacy: .public))")
            } else {
                readerLog.notice("location without a move; anchor and place kept, anchor at \(self.anchorLocator.map(Self.placeTag) ?? "none", privacy: .public) (reported \(Self.placeTag(locator), privacy: .public))")
            }
            recheckLanding(afterRestore: afterRestore || afterLostReflow || relaid, counts: landingCheckCounts)
        } else {
            let held = keeper.anchor, heldLocator = anchorLocator
            let dragsBefore = drags
            var reading: Int?
            if swipeReported {
                if !leaving, page?.isUnderHisHand != true {
                    reading = beginReading(swipeUnkept.flatMap { $0.report == report ? $0.place : nil } ?? locator)
                }
            } else if !leaving, claim != nil || (turnedOrJumped && !hisMove) {
                // A turn by hand brings its touch with it, so it makes no claim.
                reading = beginReading(pageOfHisMove)
            }
            defer { endReading(reading) }
            if await captureAnchor() != nil, atRest, drags == dragsBefore { readAtRest = withItsWords(locator) }
            // Overtaken while reading (below): not the layout's either, so it neither puts back older words
            // nor marks the newer move's report as the layout's.
            guard moves == judgedMove else { return noteOvertaken(locator) }
            // No turn, no jump and no swipe since the last report, and his words are still the first on
            // screen: the layout moved Readium's page boundary (page numbers coming on, a number taking
            // the "Counting pages…" slot), not the reader. His page, its words and its place stay.
            if !hisMove, !touchedSinceLocation, noMoveOfOursOnArrival, let held, held.text != nil,
               keeper.anchor?.text == held.text {
                keeper.userSettled(on: held)
                anchorLocator = heldLocator
                layoutReport = true
                readerLog.notice("location from the layout; his words still on screen, anchor and place kept")
            }
            if touchedSinceLocation, !hasMoved {
                if let opened = openedLocation {
                    if opened.href != locator.href || opened.locations.progression != locator.locations.progression { hasMoved = true }
                } else {
                    openedLocation = locator
                }
            }
            if openedLocation == nil { openedLocation = locator }
        }
        // A move made during those reads owns the place and its bookkeeping: this report names where the
        // page was before it. Kept, it took that move's write (gatefold#201: the book's start, reported
        // before a launch jump, was written as the jump's move after it landed, and every reopen opened on
        // the cover); left to note this report, the move's own report read as the layout's and kept nothing.
        guard moves == judgedMove else { return noteOvertaken(locator) }
        if leaving, isTargetNeverReached(locator) { return }
        // No turn or jump of ours since the last report: a page move his touch brought is Readium's own
        // swipe or scroll (a turn counts itself in `userTurnedPage`).
        let noMoveOfOurs = moves == movesAtLastReport
        // A page of ours saved with his next swipe already begun: that swipe's own report, perhaps during this save, needs it.
        if atRest {
            dragsSinceLocation = max(0, dragsSinceLocation - ownDrags)
            touchesSinceLocation = max(0, touchesSinceLocation - ownTouches)
        } else if !leavesTouches {
            touchesSinceLocation = laterTouches(than: touchesBefore)
        }
        touchedBeforeJump = nil
        movesAtLastReport = moves
        // A report that isn't his move leaves "where he is" on his words: the running head, the
        // Cloud's "here" and the scrubber read `location`, so it names the page on screen, not
        // Readium's boundary (build 19: the head said the next chapter while his words stayed put).
        let justReflowed = !recordingOwed && isJustAfterAReflow
        let notHisMove = layoutReport || !readerMoved || justReflowed
        // Not words read before the page on screen, though (gatefold#143: after a slow launch landing
        // his words were read on the chapter's start and his page came up with no move of his; the head,
        // the scrubber and the Cloud's "here" all named the start). Mid-reflow or while the open settles,
        // Readium's place is a guess, and from the layout his words were just seen first on screen (their
        // place is the old layout's): his words stand. So do words read on a page since laid out again: the two
        // progressions are places in two layouts.
        if notHisMove, !placeOnly, let words = anchorLocator, keeper.anchor?.text != nil,
           layoutReport || keeper.reflowing != nil || openSettling || laidOutSinceWordsRead || !Self.lies(words, before: locator) { location = words }
        // From the screen, never from his words: the test compares this with the place saved from them (#1790).
        if LaunchOptions.isUITest, notHisMove, !placeOnly, !justReflowed, page?.isUnderHisHand != true,
           let shown = placeAsShown(naming: locator) { shownPlaceProbe = Self.probeTag(shown) }
        let fromLayout = layoutReport
        layoutReport = false
        // A swipe or a scroll of his that moved the page is reading on, as a turn is (slide and scroll
        // never call `userTurnedPage`). A jump's own landing brings no touch, nor does a tap that only
        // shows the controls.
        let swiped = touchedAtReport && readerMoved && !fromLayout && Self.pageMoved(reportedBefore, locator)
        // With Back still out, nothing need have been reported since its move: a drag that moved the page is a swipe all the same.
        let swipedDuringBack = swipeReported && goingBack != nil && moves == backMove
        if swiped, noMoveOfOurs || swipedDuringBack, !readOnCounted { readOnAfterJump() }
        // A stale tap can make the start of Back's own chapter look swiped to. A drag there from further in that chapter is his.
        let draggedInItsFile = swipeReported && reportedBefore.map { ContentsIndex.sameResource($0.href.string, locator.href.string) } == true
        let isBacksOwnStart = moves == backMove && !draggedInItsFile && (locator.locations.progression ?? 0) == 0
            && jumpOnItsWay.map { ContentsIndex.sameResource($0.target.href.string, locator.href.string) } == true
        if swiped, !isBacksOwnStart { swipedInMove = moves }
        // A swipe is a move of the page too (a late Back after it puts the page back here). A Back freed
        // by its count never reported its move, so with one out a swipe counts without a report since;
        // but not one on that trip's own page, which may be it landing (Readium reports before the jump
        // returns). Whatever such a report kept, the trip's return writes his place again (`goBack`),
        // unless a newer move still on its way does.
        if swiped && (noMoveOfOurs || (swipedDuringBack && !isBacksOwnStart) || strayBack != nil || strayJump != nil),
           !mayBeStrayLanding(locator, after: reportedBefore) {
            hisSteps += 1
            landed(takeStep(), at: locator)
        }
        // Only the reader moves the place. Readium reopening a page boundary off from the saved one is
        // not a move, so opening a book never overwrites a further-ahead place on the InkPad.
        // A book warmed behind the shelf has had no move of his yet: nothing it reports is his place.
        // Asked again here, after the waits above: a second report that arrived while this one captured
        // its words found the move not yet kept, and both wrote (build 20's loop saved two places for one
        // jump, 0.3 s apart, from one reader).
        // So did a page named under his hand, once the page his hand left has been named: that one is his place.
        let keptMeanwhile = (moves == recordedMoves && !hisMove && !touchedAtReport && !leaveWriting) || pagesHisHandLeft != self.pagesHisHandLeft
        // Not a later swipe's, whose own words are still being read.
        if let swipe = swipeUnkept, swipe.report == report || (swipe.report < report && hasMoved && readerMoved) { swipeUnkept = nil }
        guard hasMoved, readerMoved, !keptMeanwhile, !fromLayout, !isWarming else {
            // No write: the move is the next report's to keep, from now, not after the wait below.
            if let claim, claimedMove == claim { claimedMove = nil }
            return refreshBookmarkState(await page?.visibleRange())
        }
        // The first words on screen make the place exact; Readium's progression is a page boundary.
        // Only words captured on this very page count; a capture a reflow cut short leaves the last page's.
        let fresh = anchorLocator.flatMap { a in
            a.href == locator.href && a.locations.progression == locator.locations.progression ? a : nil
        } ?? readAtRest
        // A place given to be kept (`asGiven`; unless told, a move of his whose page the caller names) stands as it is.
        let asGiven = asGiven ?? hisMove
        // Kept as of now, before any further wait.
        recordedMoves = moves
        // The page a hung jump was asked from: that jump's move is still to be kept, and it can land before this is written.
        if let pageMove {
            recordedMoves = pageMove
            recordingOwedMove = nil
            layoutOnly = true
        }
        lateLandings = []
        if leaveWriting { reportWroteInLeave = true }
        // A leave's write of the target of a jump still on its way hasn't kept that jump: an earlier page can still be named.
        if !(leaving && leaveWriteMove == moves) { placesLeftBehind() }
        let keeping = moves
        newestWrittenMove = max(newestWrittenMove, keeping)
        // Numbered here, before any wait: a write parked in the contest below must not start later than
        // the newest jump's keep and win over it.
        placeWrites += 1
        let write = placeWrites
        if hisMove, let place = swipeBeingSaved?.place, !Self.pageMoved(place, locator) { swipeBeingSaved?.writes = true }
        // A contested claim keeps the report the page on screen holds: by the page's own range, never
        // by which report came first (the boundary after a jump, or a jump's file start before its place).
        var reported = locator
        var here = fresh ?? locator
        // The page's own geometry (`pageRange`), not `visibleRange`, which starts at Readium's latest
        // report; a page that can't be measured keeps the claimant. Read after the wait, so a report
        // that came during it counts.
        if !asGiven, claim != nil, contestingReport != nil, let range = await page?.pageRange(), let other = contestingReport {
            func shown(_ l: Locator) -> Bool {
                range.contains(ReadingAnchor(href: l.href.string, progression: l.locations.progression ?? 0, text: nil))
            }
            if !shown(locator), shown(other) {
                reported = other
                here = anchorLocator.flatMap { a in
                    a.href == other.href && a.locations.progression == other.locations.progression ? a : nil
                } ?? other
            }
        }
        // Readium can still name another page as this move is kept: a file it has just reloaded, at its start, while the
        // screen shows the page he turned back to, and a touch that moves nothing brings that name again. The page shown
        // is his place, with the words read on it (gatefold#152, #128). Under his hand the screen is a page on its way, so
        // the whole page nearest it is; down a chapter in Scroll, the screen itself. Not just after a reflow, when the
        // scroll view can still be on the old layout's spread (up to 0.75 s after an unfold).
        let handled = page?.isUnderHisHand == true
        if fresh == nil, !asGiven, !leaving, !placeOnly, !justReflowed, !shownDownAsReported, moves == judgedMove,
           let shown = handled ? pageUnderHisHand(naming: reported) : placeAsShown(naming: reported) {
            reported = shown
            here = anchorLocator.flatMap { !handled && $0.text.highlight != nil && screenShows($0) ? $0 : nil } ?? shown
            // The running head, the scrubber and the Cloud's "here" read it too.
            location = here
            if LaunchOptions.isUITest { shownPlaceProbe = Self.probeTag(shown) }
            readerLog.notice("place: Readium names a page that isn't on the screen (\(Self.placeTag(locator), privacy: .public)); the page shown is kept (\(Self.placeTag(here), privacy: .public))")
        }
        keptPage = reported
        if let json = try? here.jsonString() {
            let now = Date()
            let recordsBefore = placeRecords
            // His turn's place, for a leave before this write lands (`keepTurnNow`).
            if lastTurnMove == keeping { turnPlaceOnItsWay = (keeping, here) }
            if !leaving { writeOnItsWay = (here, keeping, write) }
            defer { if writeOnItsWay?.write == write { writeOnItsWay = nil } }
            await placeWriteWait()
            // UI tests: a turn's write never lands, as on a device that ends Gatefold first (gatefold#301).
            if LaunchOptions.holdTurnWrites, lastTurnMove == keeping {
                readerLog.notice("place write [r\(self.readerNumber, privacy: .public)]: move \(keeping, privacy: .public), a turn's, held for good (test)")
                while true { try? await Task.sleep(for: .seconds(3600)) }
            }
            // UI tests: the leave's own write never lands, as when the page it reads holds it (gatefold#309).
            if LaunchOptions.holdLeaveWrites, leaving {
                readerLog.notice("place write [r\(self.readerNumber, privacy: .public)]: move \(keeping, privacy: .public), the leave's, held for good (test)")
                while true { try? await Task.sleep(for: .seconds(3600)) }
            }
            // Mapping the place reads its chapter, which a slow or stalled load can hold for as long as it lasts: past a
            // moment his place is kept without the exact position, which goes over it once it comes (anyhoo#240). An app
            // ended meanwhile, or a swipe that no leave covers, had lost his page.
            let keptUnmapped = Task { [weak self, unmappedPlaceWait] in
                try? await Task.sleep(for: unmappedPlaceWait)
                guard let self, !Task.isCancelled, self.newestWrittenMove == keeping, self.placeWrites == write,
                      self.placeRecords == recordsBefore else { return }
                readerLog.notice("place write [r\(self.readerNumber, privacy: .public)]: move \(keeping, privacy: .public) kept before its position is mapped: its chapter is slow to read")
                self.keepingPicked(with: here, json) {
                    self.app.library.recordPlace(bookID: self.bookID, locatorJSON: json, totalProgression: reported.locations.totalProgression ?? 0,
                                                 progression: reported.locations.progression ?? 0, at: now)
                }
                self.placeKeptUnmappedFor = max(self.placeKeptUnmappedFor, keeping)
            }
            await mappingWait()
            let exact = await mapper?.position(for: BookLocation(here), at: now)
            keptUnmapped.cancel()
            // The jump's target written as he left gives way to the jump's own report, written meanwhile:
            // that one is his page, with its words (gatefold#279).
            if leaving, leaveWriteMove == keeping, placeRecords != recordsBefore {
                readerLog.notice("place write [r\(self.readerNumber, privacy: .public)]: the jump's own report was written while its target was; target not written")
                return refreshBookmarkState(await page?.visibleRange())
            }
            // A newer move kept during those waits owns the place: this write, resumed after it, would land
            // over it (#46 at c4c3b6a: the Contents jump's write landed after Back's and kept the jump's page).
            // So does a newer write for this same move: the newest jump back past its veil keeps its
            // page over a late report's write still on its way (gatefold#173 re-review).
            guard newestWrittenMove == keeping, placeWrites == write else {
                readerLog.notice("place write [r\(self.readerNumber, privacy: .public)]: move \(keeping, privacy: .public) overtaken by move \(self.newestWrittenMove, privacy: .public)'s write, not written")
                return refreshBookmarkState(await page?.visibleRange())
            }
            if LaunchOptions.isUITest {
                savedWordsProbe = here.text.highlight.map(ReaderJS.normalize) ?? ""
                savedPlaceProbe = Self.probeTag(here)
            }
            readerLog.notice("place write [r\(self.readerNumber, privacy: .public)]: \(writtenAs ?? "his move", privacy: .public) (\(here.text.highlight != nil ? "his first words" : "Readium's boundary", privacy: .public)) \(Self.placeTag(here), privacy: .public); reported \(Self.placeTag(locator), privacy: .public); move \(self.moves, privacy: .public), touched \(self.touchedSinceLocation, privacy: .public), layoutOnly \(self.layoutOnly, privacy: .public)")
            placeRecords += 1
            placeWrittenFor = max(placeWrittenFor, keeping)
            keepingPicked(with: here, json) {
                app.library.recordPlace(
                    bookID: bookID,
                    locatorJSON: json,
                    totalProgression: reported.locations.totalProgression ?? 0,
                    progression: reported.locations.progression ?? 0,
                    position: exact.map { var p = $0; p.totalProgression = reported.locations.totalProgression ?? p.totalProgression; return p },
                    at: now
                )
            }
        }
        refreshBookmarkState(await page?.visibleRange())
        // Not while Back's trip lands on it: that one's way back replaces it when the jump is done.
        // (A trip slower than its reads is freed first, and its way back briefly clears here until
        // `publishBack` puts the new one up.)
        // A page read off the screen has its place in the book worked out another way than Readium's, so it is known by its page.
        if goingBack == nil, let back = backLocator, Self.samePage(back, reported)
            || abs((back.locations.totalProgression ?? 0) - (reported.locations.totalProgression ?? totalProgression)) < 0.0001 {
            readerLog.notice("back: on its own place, cleared")
            backLocator = nil
        }
    }

    /// A touch on the page. If the next location (outside a reflow) differs from where the book
    /// opened, it was a swipe in slide or scroll mode and the place is the reader's own. A tap that
    /// only shows the controls changes no location, so it moves nothing.
    func noteInteraction() {
        // A finger that catches a scroll still coasting goes on with it.
        if handWatch == nil { scrollStart = page?.isMovingUnderHisHand == true ? nil : whereAScrollStarts() }
        touchesSinceLocation += 1
        touchedSinceOpen = true
        touchLetGo = false
        touchedAsItSettled = isJustAfterAReflow
        if host?.veilIsUp != true { unveiledInputs += 1 }
    }
    /// He has touched the page, answered or unfolded an offer, or brought up the controls since the book opened (`landsOnItsCover`); never cleared.
    @ObservationIgnored private var touchedSinceOpen = false
    /// He opened Contents: a jump still on its way with no veil over it gives way to him (gatefold#254).
    func contentsOpened() {
        if host?.veilIsUp != true { unveiledInputs += 1 }
    }
    /// His touches on the page, and his openings of Contents, made with no jump's veil over the page.
    @ObservationIgnored private var unveiledInputs = 0
    /// A finger that travelled on the page: a scroll or swipe, never a tap. Only one made while a reflow
    /// lays out can be a move of his under it (gatefold#171); a finger already moving when the reflow
    /// began brings no new drag, so it never counts.
    /// In curl and fade the page moves only by a turn (`userTurnedPage`), never under the finger, so a
    /// drag there (one that springs back, or runs up the page) is no scroll.
    func noteDrag() {
        // One reached in a hold that is over.
        if namedMidDrag == nil { _ = takeThePageHeReached() }
        drags += 1
        // Nor under Readium's loading sign, where the page has nothing to scroll: the load's first report, the chapter's start, was
        // taken for where his swipe went (gatefold#345).
        guard dragMovesThePage else { return }
        guard page?.showsLoadingSign != true else { return draggedOnTheSign = (moves, reflowCount) }
        dragOffAFailedPage = page?.fileThatDidntLoad.map { ($0, moves, reflowCount) }
        guard dragOffAFailedPage == nil else { return }
        // The layout changed under his resting finger: he scrolls from where it left him, give or take what it took to tell a drag.
        if handWatch == nil, let start = scrollStart, start.reflow != reflowCount {
            scrollStart = whereAScrollStarts()
            scrollStart?.slack = 24
        }
        // Nor does the page the layout named under it have to be where his finger went down.
        if namedUnderAFingerAtRest, !isHeldPageDragged {
            scrollStartAfterTheLayout = whereAScrollStarts()
            scrollStartAfterTheLayout?.slack = 24
        }
        countDrag(underThisReflow: true)
        if pageTurn == .scroll, page?.isUnderHisHand == true { watchHisHand() }
    }
    /// His moves and the reflow as he last dragged on the loading sign: it scrolls no chapter, but can swipe to the next one.
    @ObservationIgnored private var draggedOnTheSign: (move: Int, reflow: Int)?
    /// Dragged on the loading sign as his words wait for the load, with another chapter named since.
    private func swipedFromTheSign(to named: Locator) -> Bool {
        guard let drag = draggedOnTheSign, drag.move == moves, drag.reflow == reflowCount, hisWordsAreBeingPlaced, touchedSinceLocation, let anchor = keeper.anchor else { return false }
        return !ScreenPageGeometry.document(named.href.removingFragment().string, isChapter: anchor.href)
    }
    /// His last drag was on a page that said it didn't load: its file, his moves and the reflow then. Nothing there scrolls, so
    /// it counts only if the next report names another file (under a reflow, the next of another place); the same file's is the chapter loading at last (anyhoo#345).
    @ObservationIgnored private var dragOffAFailedPage: (file: String, move: Int, reflow: Int)?
    /// A drag taken back as the iPad turned under it has turned a page since (`ReaderHostController.watchTheDragHeldThroughTheTurn`).
    func countADragHeldThroughATurn() {
        drags += 1
        countDrag(underThisReflow: false)
    }
    /// Readium names another page than the last, with no move of ours since. A layout can bring it under a finger that moved
    /// the page too little to: it isn't his, and his drag is still to bring its own (#1727, #1728). A finger that never left
    /// the glass can bring a second page once the first has been named: that drag counts anew (#1726).
    private func isLayoutsPageUnderHisHand(_ locator: Locator) -> Bool {
        guard dragMovesThePage, keeper.reflowing == nil, !isWarming, !isClosed, Self.pageMoved(lastReported, locator),
              let page else { return false }
        let unreported = dragsNotReported > 0
        switch page.whoBroughtThePage(hisDragIsUnreported: unreported) {
        case .layout:
            // Its later reports aren't his either, till his drag brings a page of its own (`countDrag`).
            draggedSinceReflow = false
            if unreported {
                // Already named, a page of his is still being saved (`lookForThePageHisDragBrought`).
                dragOwesItsPage = false
                readerLog.notice("place: a page the layout brought under his hand (\(Self.placeTag(locator), privacy: .public)); not his")
                touchesSinceLocation = 0
            }
            return true
        case .hisHand:
            noteThePageHeReached()
            // No longer a drag from before the reflow (`scrollUnreported`).
            dragsAtReflow = min(dragsAtReflow, drags - 1)
            guard !unreported, !page.showsLoadingSign, dragOffAFailedPage == nil else { return false }
            readerLog.notice("touch: his hand took the page on since the last was named")
            touchLetGo = false
            if touchesSinceLocation == 0 { touchesSinceLocation = 1 }
            countDrag(underThisReflow: false)
            return false
        case .unknown: return false
        }
    }
    private func countDrag(underThisReflow: Bool) {
        dragsSinceLocation += 1
        dragsCounted += 1
        draggedSinceReflow = true
        dragOwesItsPage = true
        draggedAt = Date()
        wordsAsHeDragged = keeper.anchor
        // The finger let go of as a tap's (`letGoOfATap`), travelling only now: his swipe after all.
        if touchLetGo {
            touchLetGo = false
            touchesSinceLocation += 1
        }
        guard keeper.reflowing != nil, underThisReflow else { return }
        reflowTouches += 1
    }
    /// In scroll mode, a scroll of his that Readium hasn't reported yet: still coasting, or stopped less than Readium's
    /// 0.3 s ago (`ReaderHostController.readScrollUnderTurn`, gatefold#650). Only a drag made since the last reflow
    /// began: after a restore his words can stand a line down a column (a spread's left page), and reading the top
    /// of the screen again on every turn would walk his place back a line at a time.
    var scrollUnreported: Bool {
        pageTurn == .scroll && touchedSinceLocation && drags > dragsAtReflow && keeper.reflowing == nil && !isClosed
            && page?.screenNow().map(isWhereTheScrollBegan) != true
    }
    /// Every drag on the page, and their count when the last reflow began (`scrollUnreported`).
    @ObservationIgnored private(set) var drags = 0
    @ObservationIgnored private var dragsAtReflow = 0
    /// A drag since the last reflow began and his last move could have moved the page, and the words of the page it brought
    /// aren't taken yet (`takeWordsOfThePageHeMovedTo`).
    @ObservationIgnored private var draggedSinceReflow = false
    /// A drag since the last reflow ended and his last move could have moved the page, and no report has named the page it
    /// brought yet (`locationDidChange`).
    @ObservationIgnored private var dragOwesItsPage = false
    /// When that drag began.
    @ObservationIgnored var draggedAt: Date?
    /// The last reflow's end is recent enough that a report can be its layout's.
    private var isJustAfterAReflow: Bool { reflowSettledAt.map { Date().timeIntervalSince($0) < reflowReportWindow } == true }
    /// He began a drag just after a reflow, the layout's own report has spent its touch, and its page can still come, though
    /// the reflow is no longer recent: that page is his, and his words from before it are not put back over it.
    private var dragOutlastsTheReflow: Bool { dragOwesItsPage && !touchedSinceLocation && !isJustAfterAReflow && draggedAsItSettled }
    /// His last drag began just after a reflow, so recently that its page can still come.
    private var draggedAsItSettled: Bool {
        guard let settled = reflowSettledAt, let draggedAt else { return false }
        return draggedAt.timeIntervalSince(settled) < reflowReportWindow && Date().timeIntervalSince(draggedAt) < reflowReportWindow
    }
    /// His swipe's page, from the look that saw it on the screen until it is saved (`lookForThePageHisDragBrought`): leaving
    /// keeps `place` (nil when its own report saves it), and the layout takes no words meanwhile. `writes`: its own write, with
    /// its words, has its number (`placeWrites`).
    @ObservationIgnored private var swipeBeingSaved: (swipe: Int, move: Int, drags: Int, place: Locator?, writes: Bool)?
    /// How many swipes a look has seen on the screen: a read of the words begun before the latest was of another page.
    @ObservationIgnored private var swipesSeen = 0
    /// The words kept for him as that drag began: a page passed on its way can have its own taken before the last is named.
    @ObservationIgnored private var wordsAsHeDragged: ReadingAnchor?

    /// His scroll's words, read as the device turned before Readium reported it: the place the turn's restore puts
    /// back, as a turn's page is (`takeTurnUnderReflow`), not the place from before the scroll.
    /// `jumpsBack`: `hisJumpsBack` as the read began. A jump that came back since is newer: the words are the page he left.
    func takeScrollUnderTurn(_ words: Locator, jumpsBack: Int) {
        guard !isClosed, let text = words.text.highlight else { return }
        guard jumpsBack == hisJumpsBack else {
            readerLog.notice("reflow: his jump came back as his scroll was read; the scroll was on the page he left, not his place")
            return
        }
        // A scroll since his jump came back is his newer place, though not yet counted as a step of his.
        if hisJump?.isBack == true { hisJump = nil }
        let anchor = ReadingAnchor(href: words.href.string, progression: words.locations.progression ?? 0,
                                   text: ReaderJS.normalize(text))
        // He may still be scrolling, back to where he began: then his place is the one before (`hisHandLetGo`).
        if handWatch != nil, wordsBeforeTheTurn == nil { wordsBeforeTheTurn = (keeper.anchor, anchorLocator, anchorReflow) }
        if keeper.reflowing != nil { keeper.turnUnderReflow(anchor) } else { keeper.userSettled(on: anchor) }
        anchorLocator = words.copy(locations: { $0.totalProgression = self.totalProgression(of: words) ?? $0.totalProgression })
        wordsRead(move: moves, swipes: swipesReported)
        readerLog.notice("reflow: his scroll, not yet reported as the device turned, is the place the restore puts back (at \(words.locations.progression ?? -1, privacy: .public))")
    }

    /// A curl that sprang back turned nothing: no drag of it is left to count, and its touch is a tap's.
    func dragDidNotTurn() {
        reflowTouches = 0
        dragsSinceLocation = 0
        leafLaidBack = (keeper.anchor, anchorLocator, anchorReflow, moves)
        letGoOfATap("whose leaf laid back")
    }

    /// The words kept for him, with their place and layout, as a leaf laid back, and his moves then. Until his next move no
    /// touch is one: he can take hold of the page again before Readium names the page put back (anyhoo#1698).
    @ObservationIgnored private var leafLaidBack: (words: ReadingAnchor?, place: Locator?, reflow: Int, move: Int)?

    /// The page a leaf laid back on is on the screen again. His words on it stay his, wherever down it they are: its first
    /// words can lie on the page before once the Duo opens (anyhoo#1698). Off it, or with none, the page's first are taken.
    func takeWordsLaidBackOn() async {
        // A layout had moved the page off his words, and they are still to be put back: the words on this page aren't his.
        if keeper.anchor?.text != nil, !holdsWordsThatMayNotBeHis, hisWordsAreBeingPlaced || reflowLostHisWords == moves { return }
        if let laid = leafLaidBack, laid.move == moves, let words = laid.words, let shown = await page?.visibleRange(),
           shown.verdict(for: words) == .visible {
            guard laid.move == moves, keeper.reflowing == nil, keeper.anchor != words else { return }
            keeper.userSettled(on: words)
            anchorLocator = laid.place
            anchorReflow = laid.reflow
            return
        }
        await captureAnchor()
    }

    /// What was counted before a drag of the page in slide, for `dragsSprangBack` to go back to.
    struct DragMark {
        let drags: Int
        fileprivate let touches: Int, reflow: Int, move: Int, report: Int, swipes: Int
        fileprivate let reported: Locator?
        fileprivate let sinceReflow: Bool, owesItsPage: Bool, at: Date?, words: ReadingAnchor?
        fileprivate let offAFailedPage: (file: String, move: Int, reflow: Int)?
        /// The page his last swipe reached isn't saved with its words yet.
        fileprivate let owesASwipe: Bool
    }
    enum DragEnd { case turned, sprangBack }
    func markBeforeADrag() -> DragMark {
        DragMark(drags: drags, touches: touchesMade, reflow: reflowCount, move: moves, report: locationReports, swipes: swipesReported, reported: lastReported, sinceReflow: draggedSinceReflow,
                 owesItsPage: dragOwesItsPage, at: draggedAt, words: wordsAsHeDragged, offAFailedPage: dragOffAFailedPage, owesASwipe: owesASwipe)
    }
    private var owesASwipe: Bool { dragsSinceLocation > 0 || moveUnkept != nil || pageHisHandLeft != nil || swipeBeingSaved != nil }

    /// The page Readium last named while his finger dragged the page. It may be one the layout brought, or one on the way to the
    /// page he stops at, so nothing is kept of it until the page rests with his hand off it (anyhoo#1702).
    @ObservationIgnored private(set) var namedMidDrag: Locator?
    /// Where the screen was as he began a scroll, with every scroll before it saved.
    @ObservationIgnored private var scrollStart: (screen: ScreenNow, reflow: Int?, sinceReflow: Bool, slack: Double)?
    @ObservationIgnored private var scrollStartAfterTheLayout: (screen: ScreenNow, reflow: Int?, sinceReflow: Bool, slack: Double)?
    @ObservationIgnored private var handWatch: Task<Void, Never>?
    /// His moves as that watch began.
    @ObservationIgnored private var handWatchMove = 0
    /// `namedMidDrag` was first named under a finger that had only rested: the layout's page.
    @ObservationIgnored private var namedUnderAFingerAtRest = false
    /// The drags that moved the page, never cleared, and how many of them were over and saved as the hold began. A save of an
    /// earlier page clears `dragsSinceLocation` under his finger.
    @ObservationIgnored private var dragsCounted = 0
    @ObservationIgnored private var dragsBeforeTheHold = 0
    /// Readium named a page under his finger, and it hasn't been seen at rest with his hand off it since: whose it is isn't settled.
    var holdsANamedPage: Bool { namedMidDrag != nil && handWatchMove == moves }
    private var isHeldPageDragged: Bool { dragsCounted > dragsBeforeTheHold }
    /// His words before those of a scroll still under his finger were taken, as the iPad turned (`takeScrollUnderTurn`).
    @ObservationIgnored private var wordsBeforeTheTurn: (words: ReadingAnchor?, place: Locator?, reflow: Int)?

    private func whereAScrollStarts() -> (screen: ScreenNow, reflow: Int?, sinceReflow: Bool, slack: Double)? {
        guard pageTurn == .scroll, !owesASwipe, let screen = page?.screenNow(), screen.down != nil else { return nil }
        return (screen, keeper.reflowing == nil ? reflowCount : nil, draggedSinceReflow, 1)
    }

    /// Under a finger that has moved nothing, only a page the layout brings: his last swipe would have left its drag to be named.
    private func waitsForHisHand(_ locator: Locator, report: Int) -> Bool {
        let isHeld = handWatch != nil && handWatchMove == moves && (pageTurn == .scroll || namedMidDrag != nil)
        guard dragMovesThePage, touchedSinceLocation || isHeld, pageReady, !landing, !isClosed, !isWarming, keeper.reflowing == nil,
              !recordingOwed, !placeOwed, !hasMoved || recordedMoves == moves || claimedMove == moves || moveUnkept?.move == moves, page?.isTurning != true else { return false }
        let isDragged = dragsSinceLocation > 0 && page?.isMovingUnderHisHand == true
        let isUnderAFingerAtRest = dragsSinceLocation == 0 && page?.isUnderHisHand == true
        guard isDragged || isUnderAFingerAtRest || isHeld else { return false }
        // One from before a move of his since.
        if handWatch != nil, !isHeld { letGoOfThePageNamedMidDrag() }
        if isUnderAFingerAtRest, !isHeld { namedUnderAFingerAtRest = true }
        namedMidDrag = locator
        scrollWasBackAsHeTurned = false
        if pageTurn == .slide { namedUnderHisHand = (report, moves, reflowCount, nil) }
        watchHisHand()
        return true
    }

    /// The words of the last page his finger brought, from a report of it until he lets go: a layout can take the page off
    /// them meanwhile, and then they are his place.
    @ObservationIgnored private(set) var pageHeReached: (words: Locator, move: Int, reflow: Int)?
    @ObservationIgnored private var pagesHeReached = 0
    private func noteThePageHeReached() {
        pageHeReached = nil
        pagesHeReached += 1
        guard let page, page.isUnderHisHand, !page.isBetweenPages, let screen = page.screenAsItIs() else { return }
        let number = pagesHeReached, move = moves, reflow = reflowCount
        Task { [weak self] in
            guard await page.seesItselfOnScreen(), let words = await page.wordsOnPage(), words.text.highlight?.isEmpty == false,
                  let self, self.pagesHeReached == number, self.moves == move, self.reflowCount == reflow, self.keeper.reflowing == nil,
                  page.screenAsItIs() == screen else { return }
            self.pageHeReached = (words.copy(locations: { $0.totalProgression = self.totalProgression(of: words) ?? $0.totalProgression }), move, reflow)
        }
    }
    private func takeThePageHeReached() -> Locator? {
        defer {
            pageHeReached = nil
            pagesHeReached += 1
        }
        return pageHeReached.flatMap { $0.move == moves && $0.reflow == reflowCount ? $0.words : nil }
    }
    /// His hand is off a page the layout brought after the one he reached: that one is saved, and put back.
    private func putBackThePageHeReached(_ words: Locator) {
        readerLog.notice("place: the layout took the page off the one his hand had reached; that one is his (\(Self.placeTag(words), privacy: .public))")
        letGoOfThePageNamedMidDrag()
        pageHisHandLeft = nil
        namedUnderHisHand = nil
        touchesSinceLocation = 0
        dragOwesItsPage = false
        draggedSinceReflow = false
        takeAsHisPlace(words)
        swipeUnkept = (words, moves, locationReports)
        keepSwipeNow()
        // Until they are seen again, a report of the page is the layout's.
        reflowLostHisWords = moves
        letGoWatch?.task.cancel()
        letGoWatch = nil
        recheckLanding(afterRestore: true, owed: true)
    }

    /// Until the page rests with his hand off it. In slide the reader's own watch judges the drag (`dragCameToRest`), and this one
    /// only a drag that watch never saw.
    private func watchHisHand() {
        guard handWatch == nil else { return }
        let move = moves, reflow = reflowCount
        handWatchMove = move
        dragsBeforeTheHold = dragsCounted - dragsSinceLocation
        handWatch = Task { [weak self] in
            var last: ScreenNow?
            var rested = 0, unread = 0, heldAfterTheLayout = false
            while true {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, !Task.isCancelled else { return }
                guard !self.isClosed, self.moves == move, self.dragMovesThePage, self.pageTurn == .scroll || self.namedMidDrag != nil else { break }
                if self.keeper.reflowing == nil, self.reflowCount != reflow, self.page?.isUnderHisHand == true { heldAfterTheLayout = true }
                guard self.keeper.reflowing == nil, self.page?.isUnderHisHand != true else { (last, rested, unread) = (nil, 0, 0); continue }
                let now = self.page?.screenNow()
                if now == nil {
                    // A chapter still loading has its page to name. Text that runs down the page is never read.
                    unread += 1
                    if unread < (self.page?.showsLoadingSign == true ? 600 : 20) { continue }
                } else {
                    guard now == last else { (last, rested) = (now, 0); continue }
                    rested += 1
                    if self.pageTurn == .slide, rested < 4 { continue }
                    // Readium names where a scroll stopped within 0.3 s.
                    if let named = self.namedMidDrag, let down = now?.down, !Self.isAtTheTop(named, of: down), rested < 10 { continue }
                }
                // The layout changed during the scroll, and where it began is no longer a place on this screen.
                var shows = WordsShown.others
                if self.pageTurn == .scroll, self.reflowCount != reflow, let words = self.keeper.anchor, words.text != nil {
                    let shown = await self.page?.visibleRange()
                    guard !Task.isCancelled else { return }
                    func isShown(_ words: ReadingAnchor?) -> Bool { words.map { $0.text != nil && shown?.verdict(for: $0) == .visible } == true }
                    if let before = self.wordsBeforeTheTurn {
                        shows = heldAfterTheLayout && isShown(before.words) ? .his : isShown(words) ? .ofTheScroll : .others
                    } else if isShown(words) {
                        shows = .his
                    }
                    guard self.moves == move, self.keeper.reflowing == nil, self.page?.isUnderHisHand != true, self.page?.screenNow() == now else { continue }
                }
                self.handWatch = nil
                return self.hisHandLetGo(at: now, shows: shows)
            }
            self?.letGoOfThePageNamedMidDrag()
        }
    }
    private func letGoOfThePageNamedMidDrag() {
        handWatch?.cancel()
        handWatch = nil
        namedMidDrag = nil
        swipeEndsAsHeTurns = nil
        namedUnderAFingerAtRest = false
        scrollStartAfterTheLayout = nil
        wordsBeforeTheTurn = nil
    }

    private static func isAtTheTop(_ named: Locator, of down: ScreenPageGeometry.Down) -> Bool {
        named.locations.progression.map { abs($0 * down.length - down.top) < 2 } == true
    }

    /// The same words at the top of the screen, with the chapter grown below them, above them or not at all.
    private static func isSameSpot(_ a: ScreenPageGeometry.Down, _ b: ScreenPageGeometry.Down, slack: Double) -> Bool {
        let moved = b.top - a.top, grew = b.length - a.length
        return abs(moved) < slack || (abs(grew) >= 1 && abs(moved - grew) < slack)
    }
    /// As the layout changed under this scroll, which leaves nothing on the screen to tell it by. Readium has named no page since.
    @ObservationIgnored private var scrollWasBackAsHeTurned = false
    private func isWhereTheScrollBegan(_ screen: ScreenNow) -> Bool {
        guard let now = screen.down else { return false }
        return [scrollStart, scrollStartAfterTheLayout].contains { start in
            guard let start, start.reflow == reflowCount, start.screen.path == screen.path, let from = start.screen.down else { return false }
            return Self.isSameSpot(from, now, slack: start.slack)
        }
    }

    /// What the screen shows as he lets go of a scroll the layout changed under: the words kept for him from before it, those
    /// taken of it as the iPad turned, or others.
    private enum WordsShown { case his, ofTheScroll, others }

    /// The page he stopped at is his, though saving an earlier one has cleared the touch that brought him.
    private func countTheHeldDrag() {
        if touchesSinceLocation == 0 { touchesSinceLocation = 1 }
        dragsSinceLocation = max(dragsSinceLocation, 1)
    }

    private func hisHandLetGo(at screen: ScreenNow?, shows: WordsShown) {
        let isTheLayouts = page?.aLayoutBroughtThePage == true, reached = takeThePageHeReached()
        if isTheLayouts, let reached { return putBackThePageHeReached(reached) }
        let named = namedMidDrag, before = wordsBeforeTheTurn, dragged = isHeldPageDragged
        let isBack = screen.map(isWhereTheScrollBegan) == true, namedAtRest = namedUnderAFingerAtRest
        letGoOfThePageNamedMidDrag()
        // Shown by the layout, and not by a scroll back of his, they aren't where he let go.
        let way = page?.wayHisHandTookThePage ?? 0
        let cameDown = before?.place.flatMap { from in anchorLocator.map { isEarlierChapter(from, than: $0) || Self.lies(from, before: $0) } } ?? true
        let scrolledBack = !isTheLayouts || (cameDown ? way < 0 : way > 0)
        if let before, shows == .his, scrolledBack {
            if let words = before.words { keeper.userSettled(on: words) }
            anchorLocator = before.place
            anchorReflow = before.reflow
            return dragMovedNothing(named: nil)
        }
        if before != nil, shows != .ofTheScroll, dragged, !isBack, isTheLayouts, let words = anchorLocator, words.text.highlight != nil {
            return putBackThePageHeReached(words)
        }
        if before != nil, shows == .ofTheScroll, let words = anchorLocator {
            touchesSinceLocation = 0
            dragOwesItsPage = false
            readOnAfterJump()
            hisSteps += 1
            landed(takeStep(), at: words)
            Task { [weak self] in await self?.keepAsHisPlace(words) }
            return
        }
        if before != nil { draggedSinceReflow = true }
        if !dragged || (shows == .his && !owesASwipeFromBefore) || isBack { return dragMovedNothing(named: named, atRest: namedAtRest) }
        countTheHeldDrag()
        // Readium names it yet.
        guard let named else { return }
        let place: Locator
        if let screen, screen.down != nil {
            place = whereHeScrolledTo(on: screen, naming: named)
        } else {
            place = wholePageOnScreen() ?? page?.currentLocation ?? named
            if !owesASwipeFromBefore, !Self.pageMoved(lastReported, place) || lastReported.map({ Self.samePage($0, place) }) == true {
                return dragMovedNothing(named: named, atRest: namedAtRest)
            }
        }
        Task { [weak self] in await self?.locationDidChange(place) }
    }
    /// Readium can have moved on from the place it last reported, which is within a screen of where he stopped.
    private func whereHeScrolledTo(on screen: ScreenNow, naming named: Locator) -> Locator {
        let latest = page?.currentLocation ?? named
        return placeAsShown(on: screen, naming: latest) ?? latest
    }
    /// A page of his is still to be saved, so the last one named isn't known to be his place.
    private var owesASwipeFromBefore: Bool { moveUnkept != nil || pageHisHandLeft != nil || swipeBeingSaved != nil || dragsSinceLocation > 1 }

    /// No move of his: the page named meanwhile was the layout's, or one on the way. His touch is let go of, and the words of
    /// his place are put back if a layout moved the page off them.
    private func dragMovedNothing(named: Locator?, atRest: Bool = false) {
        page?.hisDragCameToNothing()
        if touchedSinceLocation { touchesSinceLocation = 0 }
        reflowTouches = 0
        dragOwesItsPage = false
        if let start = scrollStart { draggedSinceReflow = draggedSinceReflow && start.sinceReflow }
        readerLog.notice("touch: a drag that moved no page is no move of his; his place stands")
        if let named { leaveToTheLayout(named, atRest: atRest) }
    }

    /// The page named under his hand was the layout's: his words are put back if it moved the page off them. `atRest`: named
    /// before he dragged, so it can be the page he is left on, and is taken in as any other of the layout's.
    private func leaveToTheLayout(_ named: Locator, atRest: Bool) {
        if laidOutSinceWordsRead {
            recheckLanding(afterRestore: true, owed: true)
        } else if atRest, !touchedSinceLocation {
            Task { [weak self] in await self?.locationDidChange(self?.page?.currentLocation ?? named) }
        }
    }

    /// In slide, the drag begun at `mark` is over. `end`: nil when the page it ended on, or the words there, are the layout's.
    func dragCameToRest(turned: Bool, end: DragEnd?, since mark: DragMark, length: Double, inAnotherChapter: Bool = false) {
        let reached = takeThePageHeReached()
        guard let named = namedMidDrag else {
            return dragRested(end ?? (inAnotherChapter ? .turned : .sprangBack), since: mark, length: length, grewMeanwhile: end == nil)
        }
        let namedAtRest = namedUnderAFingerAtRest
        letGoOfThePageNamedMidDrag()
        if moves == mark.move, page?.aLayoutBroughtThePage == true, let reached { return putBackThePageHeReached(reached) }
        let turned = turned && end != .sprangBack
        // A layout change since has kept the swipe owed then (`keepSwipeUnderReflow`).
        let owes = mark.owesASwipe && (reflowCount == mark.reflow || owesASwipeFromBefore)
        guard turned || owes, moves == mark.move else {
            namedUnderHisHand = nil
            page?.hisDragCameToNothing()
            return leaveToTheLayout(named, atRest: namedAtRest)
        }
        // Sprung back with his last swipe's page not saved: that is the page he is back on. The wait for a chapter Readium is
        // still laying out goes on from that swipe.
        let restedAt = turned ? nil : pageHisHandLeft?.restedAt
        if !turned || end != nil || inAnotherChapter, reflowCount == mark.reflow, namedUnderHisHand?.reflow == mark.reflow {
            let owed = turned ? nil : pageHisHandLeft?.held ?? swipeUnkept?.place
            dragRested(.turned, since: mark, length: length, grewMeanwhile: turned && end == nil, restedAt: restedAt ?? Date(), held: owed ?? page?.currentLocation ?? named)
            if let left = pageHisHandLeft {
                // Should he leave before it is saved.
                let place = wholePageOnScreen() ?? owed ?? page?.currentLocation ?? named
                swipeUnkept = (place, moves, left.report)
                return
            }
        }
        namedUnderHisHand = nil
        countTheHeldDrag()
        Task { [weak self] in await self?.locationDidChange(self?.page?.currentLocation ?? named) }
    }
    /// The iPad turns, or he leaves, before a drag that turns no page has come to rest. True when the page named meanwhile is of
    /// his swipe before it, not saved yet: he is back on that page (`swipeEndsNowAsHeTurns`).
    func dragSprangBackAsHeTurns(since mark: DragMark, afterALayout: Bool) -> Bool {
        let owes = namedTheSwipeBefore(mark)
        dragsSprangBack(since: mark, afterALayout: afterALayout)
        if !owes {
            letGoOfThePageNamedMidDrag()
            namedUnderHisHand = nil
        }
        return owes
    }

    /// The page named in the drag begun at `mark` is the one his swipe before it reached, not saved yet.
    func namedTheSwipeBefore(_ mark: DragMark) -> Bool {
        holdsASwipe && mark.owesASwipe && moves == mark.move && reflowCount == mark.reflow && pageHisHandLeft?.held == nil
    }

    /// The page a drag has brought him to, named and not kept yet; nil when the drag has moved nothing.
    private func pageNamedMidDragNow() -> Locator? {
        guard let named = namedMidDrag, isHeldPageDragged else { return nil }
        if page?.aLayoutBroughtThePage == true, let reached = pageHeReached, reached.move == moves, reached.reflow == reflowCount { return reached.words }
        let screen = page?.screenNow()
        guard screen.map(isWhereTheScrollBegan) != true else { return nil }
        let place = screen.flatMap { $0.down == nil ? nil : whereHeScrolledTo(on: $0, naming: named) } ?? wholePageOnScreen() ?? named
        guard Self.pageMoved(lastReported, place), lastReported.map({ Self.samePage($0, place) }) != true else { return nil }
        return place
    }

    /// A page still sliding is brought to rest: while a chapter slides in, the screen can still show the one before it.
    private func pageHisDragEndsOnNow() -> Locator? {
        page?.comeToRestNow()
        if let end = swipeEndsAsHeTurns, end.move == moves, end.reflow == reflowCount { return end.place }
        return pageNamedMidDragNow()
    }

    /// He leaves with a drag's page named and not kept: the page he leaves is his, as any swipe's not yet written is.
    private func takePageNamedMidDragAsHeLeaves() {
        guard namedMidDrag != nil else { return }
        let place = pageHisDragEndsOnNow()
        letGoOfThePageNamedMidDrag()
        if let place { swipeUnkept = (place, moves, locationReports) }
    }

    /// The app is in the background, where iOS may end it, and his finger is off the page: the page comes to rest now, and is his
    /// place if it is another than he set off from. Its words follow, as any swipe's do.
    func hisHandLeavesWithTheApp() {
        guard !isClosed, !isWarming else { return }
        guard keeper.reflowing == nil else { return keepScrollUnderReflow() }
        guard namedMidDrag != nil, handWatchMove == moves else { return keepSwipeSinceInactive() }
        let place = pageHisDragEndsOnNow()
        letGoOfThePageNamedMidDrag()
        guard let place else {
            // A slide's drag that sprang back is taken back by the reader (`dragsSprangBack`).
            if pageTurn == .scroll { dragMovedNothing(named: nil) }
            return keepSwipeSinceInactive()
        }
        namedUnderHisHand = nil
        countTheHeldDrag()
        let from = lastReported
        swipeUnkept = (place, moves, locationReports)
        keepSwipeNow()
        if pageTurn == .slide, let from, isEarlierChapter(place, than: from), let screen = page?.screenNow() {
            // Readium still takes him to that chapter's end as more of it is laid out.
            return keepPageHisHandLeft(PageHisHandLeft(end: .turned, mark: markBeforeADrag(), report: locationReports, restedAt: Date(),
                                                       length: screen.scrollWidth, taken: nil, drags: drags, touches: touchesMade, held: place, onlyIfBack: true))
        }
        Task { [weak self] in await self?.locationDidChange(place) }
    }

    /// He leaves as his scroll coasts with the iPad just turned: what it reached as the iPad turned is written now. The scroll is
    /// still held, and saved once the layout ends if the app lives on.
    /// One that was back where it began has reached nothing.
    private func keepScrollUnderReflow() {
        guard pageTurn == .scroll, handWatchMove == moves, isHeldPageDragged, !scrollWasBackAsHeTurned, let named = namedMidDrag,
              let place = wordsBeforeTheTurn == nil ? named : anchorLocator, Self.pageMoved(lastReported, place) else { return }
        swipeUnkept = (place, moves, locationReports)
        keepSwipeNow()
    }

    /// The app went inactive before his swipe's page was known, so `owedPlaceOnLeaving` had nothing to write.
    private func keepSwipeSinceInactive() {
        guard !placeOwed, targetOnItsWay?.move != moves, moveUnkept.map({ $0.move == moves }) != false else { return }
        keepSwipeNow()
    }

    /// In slide, the page rests again where it did at `mark`: the drags since moved nothing, so they and their touches are taken back.
    /// Counted until a report that never comes, one had the next turn of the iPad saved as his move (anyhoo#1609). A drag
    /// from before `mark` still counts. So do these if Readium has named another page meanwhile (he swiped on and back, and
    /// the way back is still to be named), or if a reflow or a move of his came between. `afterALayout`: the page was seen to be
    /// moved by the layout and not by him, so a page named meanwhile is the layout's (anyhoo#1688).
    func dragsSprangBack(since mark: DragMark, afterALayout: Bool = false) {
        page?.hisDragCameToNothing()
        let sprang = drags - mark.drags
        guard !isClosed, pageTurn == .slide, sprang > 0, reflowCount == mark.reflow, moves == mark.move,
              afterALayout || lastReported.map({ Self.pageMoved(mark.reported, $0) }) != true else { return }
        dragsSinceLocation = max(0, dragsSinceLocation - sprang)
        reflowTouches = max(0, reflowTouches - sprang)
        draggedSinceReflow = draggedSinceReflow && mark.sinceReflow
        dragOwesItsPage = dragOwesItsPage && mark.owesItsPage
        draggedAt = mark.at
        wordsAsHeDragged = mark.words
        dragOffAFailedPage = mark.offAFailedPage
        // Its touches too. A finger already down again, whose drag is still to come, counts its own then.
        let touches = laterTouches(than: mark.touches)
        if touches > 0 {
            touchesSinceLocation -= touches
            touchLetGo = true
        }
        readerLog.notice("touch: a drag that sprang back moved no page")
        // Not over the page of a swipe since, whose own words may still be being read.
        guard let owed = wordsOwed, owed.words == keeper.anchor, owed.move == moves, owed.swipes == swipesReported, owed.reflow == reflowCount else { return }
        recheckLanding(afterRestore: owed.afterRestore, owed: true)
    }
    /// Touches on the page since the last location report; a tap that only shows or hides the controls
    /// clears them.
    @ObservationIgnored private var touchesSinceLocation = 0 {
        didSet {
            if touchesSinceLocation == 0 { dragsSinceLocation = 0 }
            touchesMade += max(0, touchesSinceLocation - oldValue)
        }
    }
    /// Every touch counted above, never cleared.
    @ObservationIgnored private var touchesMade = 0
    /// Those not reported yet that he made once `touchesMade` was `count`; none without one.
    private func laterTouches(than count: Int?) -> Int { count.map { min(touchesSinceLocation, touchesMade - $0) } ?? 0 }
    /// Drags on the page since the last location report: a touch without one is a tap.
    @ObservationIgnored private var dragsSinceLocation = 0
    /// A touch was let go of as a reflow began or ended, for it had moved no page (`letGoOfATap`).
    @ObservationIgnored private var touchLetGo = false
    /// His last touch came just after a reflow settled, while its reports still come: judged by when he touched, for the
    /// report it meets can be later than that (anyhoo#1376).
    @ObservationIgnored private var touchedAsItSettled = false
    /// Drags on the page since the reflow under way began and not yet counted as a move of his
    /// (gatefold#171); a tap that only shows or hides the controls, a turn and a jump clear them.
    @ObservationIgnored private var reflowTouches = 0
    /// The page moved between two reports (no report before counts as a move).
    private static func pageMoved(_ before: Locator?, _ now: Locator) -> Bool {
        before.map { $0.href != now.href || $0.locations.progression != now.locations.progression } ?? true
    }
    var touchedSinceLocation: Bool { touchesSinceLocation > 0 }
    /// His drags since the page was last reported. A reflow's restore puts back the page he had reached by then.
    var dragsNotReported: Int { touchedSinceLocation && keeper.reflowing == nil ? dragsSinceLocation : 0 }
    /// A turn landed under the reflow, and the words held are its page's, read in the layout he turned in.
    private var holdsHisTurnsWords: Bool {
        turnTakenByReflow?.turn == beneathTurns && turnLandedUnderReflow == moves && reflowTouches == 0
            && anchorLocator?.text.highlight != nil
    }
    /// `moves` at the last location report: a report with none since is no turn or jump of his.
    @ObservationIgnored private var movesAtLastReport = 0
    /// This report came from the layout (see `locationDidChange`).
    @ObservationIgnored private var layoutReport = false
    private var openedLocation: Locator?
    /// The navigator's last report, to tell a swipe that moved the page from a touch that didn't.
    @ObservationIgnored private var lastReported: Locator? { didSet { reportReflow = keeper.reflowing == nil ? reflowCount : nil } }
    /// `reflowCount` as it was reported; nil while a layout ran.
    @ObservationIgnored private var reportReflow: Int?
    /// The place Readium last reported, as the reader holds it (`locationDidChange`).
    var lastReport: Locator? { lastReported }

    /// A brush's leaf laid back on `locator`'s page, and Readium's report of that page never came: the reader takes it
    /// as the page shown, as that report would have, and writes nothing (a brush is no move, and the saved place never
    /// left this page).
    func pageLaidBack(on locator: Locator) async {
        await locationDidChange(locator, duringTurn: true)
    }

    /// A turn landed or sprang back: take the place from where the navigator is now.
    func userTurnedPage() {
        // Counted already, as his jump began with the leaf still falling (`countTurnStillFalling`).
        guard !fallingTurnCounted else { return fallingTurnCounted = false }
        host?.pairTurned()
        if LaunchOptions.lateLayout != nil || LaunchOptions.lateParagraphs != nil { BookOpener.lateLayoutArmed.withLock { $0 = true } }
        // The turn counts itself; its tap or swipe is no second move under a reflow.
        reflowTouches = 0
        hisMoves += 1
        foldSlip()
        readOnAfterJump()
        hasMoved = true
        moves += 1
        // Landed under the reflow it was under way as it began (`reflowMove`): the turn its restore puts back, not a
        // move since; once taken, its words are the anchor already.
        let underThis = beneathOpen && keeper.reflowing != nil
        let pending = underThis && turnUnderReflow.map { $0.turn == beneathTurns && $0.reflow == reflowSerial } == true
        let taken = underThis && turnTakenByReflow.map { $0.turn == beneathTurns && $0.reflow == reflowSerial } == true
        if pending || taken {
            keeper.turnUnderReflowLanded()
            turnUnderReflowLanded = pending
        }
        turnLandedUnderReflow = pending || taken ? moves : nil
        // Landed after a reflow already put its page back: its words are the place, not the restored page's first
        // words, which can start a line or two before them.
        // No move of his since the restore took it, but this landing: a jump meanwhile is his place, not this turn.
        let putBack = beneathOpen && keeper.reflowing == nil && turnTakenByReflow?.turn == beneathTurns
            && turnTakenByReflow.map { $0.hisMoves + 1 == hisMoves } == true
            ? anchorLocator.flatMap { $0.text.highlight != nil ? $0 : nil } : nil
        if taken || putBack != nil { wordsRead(move: moves, swipes: swipesReported) }
        // Landed with no reflow under way: the page's first words, read on the page beneath once the turn moved, are his
        // anchor now, not once this landing's own read has come back. A turn of the iPad straight after the landing
        // begins its reflow at once, and its restore put back the page he turned from while that read waited on a busy
        // main thread (build 47's driver, a tap then on its side at 0.73). Not the words read before the turn moved:
        // they stand in only for a reflow under way, and as his lasting anchor one was lost turning upright.
        if beneathOpen, keeper.reflowing == nil, putBack == nil, let words = beneathWordsRead, let text = words.text.highlight {
            keeper.userSettled(on: ReadingAnchor(href: words.href.string, progression: words.locations.progression ?? 0,
                                                 text: ReaderJS.normalize(text)))
            wordsRead(move: moves, swipes: swipesReported)
        }
        beneathOpen = false
        turnFalling = false
        lastTurnMove = moves
        turnUnkept = keeper.reflowing == nil ? (putBack ?? page?.currentLocation.map { placeAsShown(naming: $0) ?? $0 }).map { ($0, moves) } : nil
        let step = steps
        let movesAtTurn = moves
        turnLook = Task {
            guard let first = page?.currentLocation else { return }
            // A turn is a move too: a Back that comes back late after it puts the page back here.
            landed(step, at: first)
            if let putBack {
                // Landed after a reflow put its page back: its words are his anchor and his place, never the restored
                // page's first words, which can start a line or two before them (gatefold#534).
                readerLog.notice("turn: landed after a reflow put its page back; its words are the place")
                await locationDidChange(putBack, asGiven: true)
                guard moves == movesAtTurn, !isClosed else { return }
                keeper.userSettled(on: ReadingAnchor(href: putBack.href.string, progression: putBack.locations.progression ?? 0,
                                                     text: putBack.text.highlight.map(ReaderJS.normalize)))
                anchorLocator = putBack
                return
            }
            await locationDidChange(first)
            // Turning into the next resource, Readium can name the old one until the new one has
            // loaded, and its update arrives mid-turn when it's ignored. Look again once it has.
            try? await Task.sleep(for: .milliseconds(700))
            // Not once he has moved again: the page Readium names is that move's, or a step on its way (anyhoo#1500).
            guard moves == movesAtTurn else { return }
            // Not a freed Back's own page while it is out: that may be the trip landing, not this turn.
            if let later = page?.currentLocation, mayBeStrayLanding(later, after: first) {
                readerLog.notice("turn: second look found a freed Back's own page, skipped")
                return
            }
            // Not a turn that landed under a reflow that puts its page back: Readium's location now is the restore's,
            // and its page can open a line or two before his turn's words, which the reflow's owed place keeps
            // (gatefold#534).
            if self.turnLandedUnderReflow == movesAtTurn {
                readerLog.notice("turn: second look skipped, the turn landed under a reflow that puts its page back")
                return
            }
            // Nor one whose page a reflow put back before its words were read: a spread names its left page, which can be
            // the page before.
            if let back = self.pagePutBackUnread, back.move == movesAtTurn {
                readerLog.notice("turn: second look skipped, a reflow put its page back")
                return
            }
            // Nor under his next drag, when Readium's name is pages from the screen: the first look kept this turn's page.
            if let later = page?.currentLocation, page?.isUnderHisHand == true, pageTurn != .scroll, pageUnderHisHand(naming: later) != nil {
                readerLog.notice("turn: second look skipped, his hand is on the page and Readium names one far from it")
                return
            }
            if let later = page?.currentLocation, later.href != first.href
                || later.locations.progression != first.locations.progression {
                landed(step, at: later)
                // His turn's own report, corrected: never taken for the layout's (same words, no move since). Readium's
                // place all the same, and it can be a reloaded file's start (gatefold#128).
                await locationDidChange(later, hisMove: true, asGiven: false)
            }
        }
    }

    /// His jump begins with a turn's leaf still falling: the turn is the older move, so it is counted now, before the jump's.
    /// Counted as its leaf landed, it passed for a newer move than the jump, and leaving kept its page (anyhoo#1546).
    private func countTurnStillFalling() {
        guard !fallingTurnCounted, turnFalling || (beneathOpen && page?.isTurning == true) else { return }
        userTurnedPage()
        fallingTurnCounted = true
    }
    /// The turn whose leaf is falling is counted, and its landing counts nothing more.
    @ObservationIgnored private var fallingTurnCounted = false

    /// His turn has let go and will land (a tap's turn, or a drag let go past the turn): Readium is already
    /// on the page beneath while the leaf falls, and the turn counts only when it lands (`userTurnedPage`).
    /// His first words on that page are read while the leaf falls, for a leave before it lands.
    func turnCommitted() {
        // A tap's turn commits as it starts and again as its leaf lets go: once is the read.
        guard !turnFalling, !fallingTurnCounted else { return }
        turnFalling = true
        fallingWords = nil
        turnCommits += 1
        let commit = turnCommits
        fallingRead = Task { [weak self] in
            guard let read = await self?.page?.wordsOnPage(), let self, self.turnCommits == commit,
                  read.text.highlight != nil else { return }
            self.fallingWords = read
        }
    }
    /// A tap's turn has moved Readium onto the page beneath (`ReaderHostController.prepareTurn`): it can't spring
    /// back, and lands once its leaf has fallen. That page's first words are read at once, in the layout he turned in,
    /// before the page beneath is pictured: a turn of the iPad straight after the tap begins a reflow before the turn
    /// lands, and they are the page its restore puts back (gatefold#534). A read a reflow began during may mix the
    /// two layouts: it counts as no words read.
    ///
    /// `reaching`: that page as read before the turn moved, in the same layout (`ReaderHostController.pageTurnedTo`):
    /// its first words, or the next chapter's start. It holds when the read after the move can't be made: build 47's
    /// review turned the iPad as the next chapter still loaded, and on a slow runner the reflow began 170 ms after the
    /// turn moved, before the page beneath answered. With no words the restore gave way to a landing Readium
    /// reported on the page he turned from, or left a page half laid out.
    func turnMovedBeneath(reaching: Locator? = nil) {
        beneathTurns += 1
        beneathOpen = true
        beneathWords = reaching.map { page in page.copy(locations: { $0.totalProgression = self.totalProgression(of: page) }) }
        beneathWordsRead = nil
        let turn = beneathTurns, reflow = reflowSerial
        let chapters = readingOrderHrefs
        // A turn begun while a reflow lays out reads a page still changing under it: no words. Its page read before it
        // moved is under this reflow all the same, as the reflow began before the turn moved: that page is put back.
        guard keeper.reflowing == nil else {
            beneathRead = nil
            if beneathWords != nil {
                turnUnderReflow = (turn: turn, reflow: reflow)
                takeTurnUnderReflow()
            }
            return
        }
        beneathRead = Task { [weak self] in
            guard let read = await self?.page?.wordsBeneath(chapters: chapters), let self, self.beneathTurns == turn,
                  self.reflowSerial == reflow, read.text.highlight != nil else { return }
            // Words from the chapter he left, its page still on screen as the next one loads, are not that page's.
            if let reaching, read.href.string != reaching.href.string { return }
            self.beneathWords = read.copy(locations: { $0.totalProgression = self.totalProgression(of: read) ?? $0.totalProgression })
            self.beneathWordsRead = self.beneathWords
        }
    }

    /// A reflow begins (`AnchorKeeper.reflowWillBegin`): the count of his moves its restore is for. A tap's turn of
    /// his that has moved and not landed is noted: its landing is the turn he made before the reflow, not a move
    /// since (`userTurnedPage`), and the restore puts back its page (`takeTurnUnderReflow`). Build 46 took its
    /// landing as a move since: the restore had put back the page before the turn, or gave way to a page the
    /// unfinished layout showed, and that page was kept (gatefold#534).
    func reflowMove() -> Int {
        // A turn that landed under the reflow before this one, its page not yet put back: this reflow puts it back
        // (an iPad's rotation begins two reflows in a row). Its landing is in his moves already.
        let carried = turnUnderReflow.flatMap { $0.turn == beneathTurns && turnLandedUnderReflow == moves ? $0.turn : nil }
        reflowSerial += 1
        turnUnderReflowLanded = false
        if beneathOpen {
            turnUnderReflow = (turn: beneathTurns, reflow: reflowSerial)
        } else if let carried {
            // Its landing is in his moves already: with no words read, this reflow's restore gives way to it.
            turnUnderReflow = (turn: carried, reflow: reflowSerial)
            turnUnderReflowLanded = true
        } else {
            turnUnderReflow = nil
        }
        return hisMoves
    }

    /// Before a reflow's restore reads the anchor: his turn under way as it began makes its page's first words, read
    /// as the turn moved, in the layout he turned in, the anchor. Without them (the read hadn't ended as the reflow
    /// began, so it was let go) the turn's landing is a move the restore gives way to, as before.
    /// A jump of his asked for before the reflow comes first (`takeJumpUnderReflow`).
    func takeTurnUnderReflow() {
        if takePlaceOpenedOn() || takeJumpUnderReflow() { turnUnderReflow = nil; return }
        takePlaceOnSpread()
        guard let under = turnUnderReflow, under.reflow == reflowSerial, keeper.reflowing != nil, !isClosed else { return }
        turnUnderReflow = nil
        // Its words, or the start of the chapter it opens (`turnMovedBeneath`), which needs none.
        guard under.turn == beneathTurns, let words = beneathWords else {
            if turnUnderReflowLanded { keeper.turnUnderReflowUnread() }
            readerLog.notice("reflow: his turn under way has no words read; the restore gives way to its landing")
            return
        }
        keeper.turnUnderReflow(ReadingAnchor(href: words.href.string, progression: words.locations.progression ?? 0,
                                             text: words.text.highlight.map(ReaderJS.normalize)))
        anchorLocator = words
        if turnLandedUnderReflow == moves { wordsRead(move: moves, swipes: swipesReported) }
        turnTakenByReflow = (turn: under.turn, reflow: under.reflow, hisMoves: hisMoves)
        readerLog.notice("reflow: his turn under way; the restore puts back its page at \(Self.placeTag(words), privacy: .public)")
    }

    /// A layout change's restore never puts back the page he asked to leave, whenever his jump lands (anyhoo#1476:
    /// he picked a chapter, turned the iPad while it loaded, and the page before came back over it and was kept). His
    /// words are still that page's until the jump is back and its own are taken, so a restore starting meanwhile, the
    /// first time or again, never uses them. A jump that is back is put back where he sent it. One still out, or back
    /// with no known place in its file (never the file's start in its stead, gatefold#281), has the restore give way:
    /// it lands on the page as laid out now. True when a jump decided it.
    private func takeJumpUnderReflow() -> Bool {
        takeJumpOnSpread()
        if let jump = hisNewestJump, jump.hangs, !jump.isBack, leftAPageUnread(jump), jump.turns == beneathTurns, !isClosed,
           keeper.restoreMayMove(move: hisMoves) {
            keeper.turnUnderReflowUnread()
            readerLog.notice("reflow: the page he turned to before a jump that hangs has no words read; the restore gives way to it")
            return true
        }
        guard let jump = hisNewestJump, jump.isBack || !jump.hangs, jump.turns == beneathTurns, !isClosed,
              keeper.restoreMayMove(move: hisMoves) else { return false }
        guard jump.isBack, let place = jump.place, let progression = place.locations.progression else {
            if !jump.isBack { hisJump?.restoreGaveWay = true }
            if restoreGaveWayToJump?.count != jump.count { restoreGaveWayToJump = (jump.count, ContinuousClock.now + lateHeadingLimit) }
            keeper.turnUnderReflowUnread()
            readerLog.notice("reflow: his jump is \(jump.isBack ? "back with no place known in its file" : "still on its way", privacy: .public); the restore gives way to it")
            return true
        }
        keeper.turnUnderReflow(ReadingAnchor(href: place.href.string, progression: progression, text: nil))
        anchorLocator = place
        readerLog.notice("reflow: his jump came back and its words aren't taken yet; the restore puts back its place at \(Self.placeTag(place), privacy: .public)")
        return true
    }

    /// His saved place and the one he picked on its spread, when the book opened with both (`PickedOnSpread`).
    @ObservationIgnored private var openedBeside: (saved: Locator, picked: Locator)?

    /// Until he moves, a book opened with a place he picked shows it on one page, and his saved place, the left page's
    /// words, on two: a spread that began with the picked place would have moved on by a page (anyhoo#1565).
    private func placeOpenedOn() -> Locator? {
        guard let opened = openedBeside, hisSteps == 0, hisMoves == 0, moves == 0, !hasMoved, beneathTurns == 0,
              !touchedSinceLocation, !isClosed else { return nil }
        return page?.showsTwoPages == true ? opened.saved : opened.picked
    }

    private func takePlaceOpenedOn() -> Bool {
        guard let place = placeOpenedOn(), keeper.restoreMayMove(move: hisMoves) else { return false }
        keeper.turnUnderReflow(ReadingAnchor(href: place.href.string, progression: place.locations.progression ?? 0,
                                             text: place.text.highlight.map(ReaderJS.normalize)))
        anchorLocator = place
        readerLog.notice("reflow: not moved since the open; the restore puts back \(Self.placeTag(place), privacy: .public)")
        return true
    }

    /// Two pages become one: the words kept are the left page's, and the place he picked can be on the right one, so they
    /// brought back the page before it (anyhoo#1535). Until he moves on, that place is what one page shows.
    private func takeJumpOnSpread() {
        guard hisNewestJump == nil, let jump = jumpOnSpread, page?.showsTwoPages == false, pageTurn != .scroll,
              !isClosed, keeper.restoreMayMove(move: hisMoves) else { return }
        jumpOnSpread = nil
        guard jump.count == hisSteps, jump.turns == beneathTurns else { return }
        hisJump = jump
        hisJump?.fromSpread = true
        readerLog.notice("reflow: two pages become one; the place he picked is what it shows")
    }

    /// The place of his jump that a restore puts back (`takeJumpUnderReflow`), measured again in the page as laid out now:
    /// it was measured before the turn, and the same number in a spread can be the spread before (build 146's log: 0.77419
    /// upright was 0.7778 on its side). A read counts unless the page answers that it isn't in its new columns yet; one that
    /// doesn't answer that is read as it is. The place is taken once two reads in a row agree. A jump to words (Back, a
    /// bookmark, a highlight, a search result) is measured by them (anyhoo#1503). One with neither an element nor words, a
    /// percent from the scrubber, keeps its number, as the same jump made after the turn would; so does one not measured
    /// within `measureLimit`: a page that stops answering never answers its reads, and the restore goes on without them.
    func measureJumpAgain(stillWanted: @escaping @MainActor () -> Bool) async {
        guard let jump = hisNewestJump, jump.isBack, let place = jump.place, element(of: jump) != nil || jump.pickedWords != nil || jump.words != nil else { return }
        let measuring = Measuring(), deadline = ContinuousClock.now + measureLimit
        let reads = Task { [weak self] in
            await self?.measure(jump, at: place) { !measuring.over && stillWanted() }
            measuring.over = true
        }
        while !measuring.over, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        guard !measuring.over else { return }
        measuring.over = true
        reads.cancel()
        readerLog.notice("reflow: his jump's place couldn't be measured again in time; the restore goes on with \(place.locations.progression ?? -1, privacy: .public)")
    }
    /// Its reads are over, or no longer waited for: a late answer changes nothing.
    @MainActor private final class Measuring { var over = false }
    /// How long a restore waits for its jump's place to be measured again: the reads' own 4 s, and their answers.
    @ObservationIgnored var measureLimit: Duration = .seconds(6)

    /// The element to measure a jump by. Scrolled, a chapter taller than the screen never says where one is
    /// (`progressionOfId`), and asking would only hold the restore.
    private func element(of jump: HisJump) -> String? { pageTurn == .scroll ? nil : jump.fragment }

    private func measure(_ jump: HisJump, at place: Locator, stillWanted: @MainActor () -> Bool) async {
        // Another jump, or his words taken since: this place is no longer the one put back.
        func current() -> Bool {
            stillWanted() && !isClosed && hisNewestJump?.count == jump.count && keeper.reflowing != nil && keeper.anchor?.text == nil
                && keeper.anchor?.href == place.href.string
        }
        var last: Double?
        for _ in 0..<Self.columnReads {
            guard current(), let here = page?.currentLocation, ContentsIndex.sameResource(here.href.string, place.href.string) else { return }
            let laidOut = await page?.inItsColumns() != false
            var found: Double?
            if laidOut, let fragment = element(of: jump) {
                found = await page?.progression(ofFragment: fragment)
            } else if laidOut, let picked = jump.pickedWords {
                found = await measured(.words(picked), near: place.locations.progression ?? 0)
            } else if laidOut, let words = jump.words, let was = place.locations.progression,
                      let shown = await page?.pageRange(), let all = await page?.progressions(of: words) {
                // Far from his place they are the same words elsewhere, and of two near it neither is surely his: the
                // number stands.
                let near = all.filter { abs($0 - was) <= Self.wordsDrift * max(0, shown.end - shown.start) }
                guard near.count == 1 else { return }
                found = near[0]
            }
            guard current() else { return }
            if let found, found < 0 { return }
            if let found, let last, abs(found - last) < 0.001 {
                let again = place.copy(locations: { $0.progression = found; $0.position = nil })
                hisJump?.place = again
                keeper.turnUnderReflow(ReadingAnchor(href: place.href.string, progression: found, text: nil))
                anchorLocator = again
                readerLog.notice("reflow: his jump's place measured again in this layout, \(found, privacy: .public) (it was \(place.locations.progression ?? -1, privacy: .public))")
                return
            }
            last = found
            try? await Task.sleep(for: .milliseconds(160))
        }
    }
    /// Where what he picked is in the page as laid out now, below 0 when its file doesn't show it.
    private func measured(_ picked: PickedWhat, near: Double) async -> Double? {
        if case let .element(id) = picked { return await page?.progression(ofFragment: id) }
        return await page?.place(of: picked, near: near)?.p
    }

    /// How many pages (or spreads) a place can be off by from one layout to another, for the words found to be its own.
    private static let wordsDrift = 3.0

    /// The words at a place he jumps to, from the place on, to find it by in another layout; nil when it has too few to
    /// tell it from the rest of the chapter.
    private static func words(at place: Locator?) -> String? {
        guard let text = place?.text, let highlight = text.highlight, !highlight.isEmpty else { return nil }
        return words(highlight + String((text.after ?? "").prefix(40)))
    }
    private static func words(_ text: String?) -> String? {
        text.map(ReaderJS.normalize).flatMap { $0.split(separator: " ").count >= 4 ? $0 : nil }
    }

    /// The pages his latest jumps left, with their words, newest last: Back's own place is often a bare number.
    @ObservationIgnored private var wordsLeft: [Locator] = []
    private func noteWordsLeft(at place: Locator?) {
        guard let place, let words = [place, anchorLocator].compactMap({ $0 }).first(where: {
            $0.text.highlight != nil && $0.href == place.href && $0.locations.progression == place.locations.progression }) else { return }
        wordsLeft = wordsLeft.suffix(3) + [words]
    }

    /// How many reads, 160 ms apart, a place measured again waits for the page to take its new columns.
    private static let columnReads = 25

    /// His newest jump, from when he asks for it until the words on its page are taken as his anchor.
    private struct HisJump {
        /// `hisSteps` with this jump counted: any later move of his, a swipe too, leaves it behind.
        let count: Int
        /// `beneathTurns` as he asked: a tap's turn begun since is newer, before it lands and is counted.
        let turns: Int
        /// The file he asked from.
        let from: String?
        /// The file it goes to, when known.
        var toward: String?
        /// It has been sent to the page. Before that, no report can be its own.
        var sent = false
        /// Its go has returned: the page is the jump's.
        var isBack = false
        /// Where he sent it, with no words; nil when that isn't known.
        var place: Locator?
        /// The Contents entry's element that place was measured at, to find it by in another layout.
        var fragment: String?
        /// Not waited for any more, though its go may still return (`hisJumpHangs`): then it counts all the same.
        var hangs = false
        /// An offer's go has returned, its landing still settling (`offerArrived`).
        var arrived = false
        /// The move of his that brought him to the page he asked from.
        var pageMove: Int?
        /// That move, when its place wasn't kept yet as he asked for the jump.
        var unkept: Int?
        /// `moves` with this jump counted.
        var move = 0
        /// He took the page he asked from back before it got there: its go returning is no landing.
        var gaveWay = false
        /// `swipesReported` as he asked, and one more for a swipe not reported by then (`hisJumpHangs`).
        var swipes = 0
        /// The page was already off his words as he asked (`pageIsOffHisWords`), and `reflowCount` then.
        var offHisWords = false
        var reflows = 0
        /// The page he asked from as Readium named it then, reported or not.
        var askedOn: Locator?
        /// The words at that place, to find it by when it has no such element.
        var words: String?
        /// The words he picked, found on a spread (`findPicked`), to find that place by in another layout.
        var pickedWords: Locator.Text?
        /// What finds the place he picked again: its element, or its words.
        var picked: PickedWhat? { fragment.map(PickedWhat.element) ?? pickedWords.map(PickedWhat.words) }
        /// A reflow's restore gave way to it while it was out.
        var restoreGaveWay = false
        /// A reflow ended before its place was kept, its own report still to come.
        var reflowEnded = false
        /// Put back as two pages became one (`takeJumpOnSpread`), its place kept already as the left page's words.
        var fromSpread = false
    }
    @ObservationIgnored private var hisJump: HisJump?
    /// The latest jump refused, or given up, with him still on the page he asked from: its move, and the move of his that
    /// brought him to that page.
    @ObservationIgnored private var jumpThatStayed: (move: Int, pageMove: Int?)?
    /// The move of the latest jump the page refused.
    @ObservationIgnored private var moveOfAJumpRefused: Int?
    /// His last jump to a heading, a search result or a highlight, once the words of the left page it landed him on are
    /// his anchor.
    @ObservationIgnored private var jumpOnSpread: HisJump? {
        didSet { if jumpOnSpread != nil { Task { [weak self] in await self?.keepPicked() } } }
    }

    /// Keeps the place he picked with his own, for a reopen on one page (`PickedOnSpread`). Only with words to find it by:
    /// its number is a spread's, and on one page can be the page before.
    private func keepPicked() async {
        guard let jump = jumpOnSpread, let picked = jump.picked, let place = jump.place, let left = anchorLocator,
              let words = left.text.highlight.map(ReaderJS.normalize), !words.isEmpty,
              let found = await page?.place(of: picked, near: place.locations.progression ?? 0), let first = found.words,
              jumpOnSpread?.count == jump.count, jump.count == hisSteps, jump.turns == beneathTurns,
              page?.showsTwoPages == true, !isClosed, anchorLocator?.href.string == left.href.string,
              anchorLocator?.text.highlight.map(ReaderJS.normalize) == words else { return }
        let at = place.copy(locations: { $0.totalProgression = self.totalProgression(of: place) }, text: { $0 = Locator.Text(highlight: first) })
        guard let json = try? at.jsonString() else { return }
        app.library.keepPicked(PickedOnSpread(href: left.href.string, words: words, progression: left.locations.progression ?? 0,
                                              locatorJSON: json), bookID: bookID)
    }
    /// He moved on from the place he picked. The words of his next place can't tell: a file's first page and its first spread
    /// begin with the same ones.
    private func leavePicked() {
        guard !isClosed else { return }
        pickedWithoutWords = nil
        app.library.keepPicked(nil, bookID: bookID)
    }
    /// What he picked, dropped by a place written with no words, such as a jump's target as he leaves: that can't be told
    /// to be beside it (`recordPlace`).
    @ObservationIgnored private var pickedWithoutWords: PickedOnSpread?
    /// `record` writes `place`. What he picked, dropped by a write with no words, goes back with the first that has them,
    /// unless they are another page's.
    private func keepingPicked(with place: Locator, _ json: String, _ record: () -> Void) {
        let picked = app.library.book(bookID)?.picked
        record()
        guard app.library.book(bookID)?.picked == nil else { return }
        if place.text.highlight == nil {
            if let picked { pickedWithoutWords = picked }
        } else if let dropped = pickedWithoutWords {
            pickedWithoutWords = nil
            if dropped.isBeside(json) { app.library.keepPicked(dropped, bookID: bookID) }
        }
    }
    /// How many of his jumps have come back.
    @ObservationIgnored private(set) var hisJumpsBack = 0
    /// `hisJump`, unless a later move of his has left it behind.
    private var hisNewestJump: HisJump? { hisJump.flatMap { $0.count == hisSteps ? $0 : nil } }
    /// His newest jump is on its way: not back, and not given up.
    private var hisJumpIsOut: Bool { hisNewestJump.map { !$0.isBack && !$0.hangs } ?? false }
    /// The words of his newest jump's page aren't taken yet, so the scroll view may still show the page he left: the jump
    /// may land long after (`hangs`), and one that is back can be ahead of the scroll view.
    var hisJumpIsUnsettled: Bool { hisNewestJump != nil }

    /// His newest jump is on its way or back, its page's words not yet taken, and he hasn't been told it didn't go.
    var hisJumpStands: Bool { hisNewestJump != nil && !backGaveUp }

    /// He has gone to another page since the reflow under way began. Its words can't be taken until the reflow ends, so
    /// the anchor is still an earlier page's.
    var movedUnderTheReflow: Bool {
        keeper.reflowing != nil && !keeper.restoreMayMove(move: hisMoves) && moveOfAJumpNeverLanded != moves
    }

    /// He asks for a jump, just counted in `hisSteps` and `moves`: the first count, which names the jump below.
    /// `counted`: false for one that counts its move only once it lands.
    private func hisJumpBegins(toward: String?, counted: Bool = true) -> Int {
        if counted { noteJumpFiles(toward: toward) }
        // A page of his still held as he asks is the one he asks from, reported only now.
        let before = counted ? moves - 1 : moves
        let isHeld = namedMidDrag != nil
        var held = pageNamedMidDragNow()
        if isHeld { namedUnderHisHand = nil }
        letGoOfThePageNamedMidDrag()
        if isHeld, held == nil { touchesSinceLocation = 0 }
        // So is the page a finished swipe left him on, not saved yet: this jump ends the wait for it (`isStillLeft`).
        if let left = pageHisHandLeft, left.mark.move == before {
            held = held ?? left.words ?? swipeUnkept.flatMap { $0.report == left.report ? $0.place : nil } ?? left.held
            pageHisHandLeft = nil
        }
        // A jump of his still out, which this one takes the place of: a swipe from before it is still owed its page.
        let replaced = hisJump.flatMap { !$0.isBack && $0.count == hisSteps - 1 ? $0.count : nil }
        let landedUnreported = lastJumpBack == hisSteps - 1 && recordedMoves < moves - 1
        landedUnreportedBefore = counted && (landedUnreported || (replaced != nil && landedUnreportedBefore == replaced)) ? hisSteps : nil
        // An offer's landing waits for the page to open, whose reports are taken in as ever.
        hisJump = HisJump(count: hisSteps, turns: beneathTurns, from: (page?.currentLocation ?? lastReported)?.href.string, toward: toward,
                          sent: !counted)
        // A jump before it that never left his page left the move before that one as his page's.
        let his = (jumpThatStayed?.move == before ? jumpThatStayed?.pageMove : before) ?? 0
        let swipeUnread = anchorSwipes < swipesReported
        if his > 0 || swipeUnread {
            hisJump?.pageMove = his
            if recordedMoves < his || swipeUnread { hisJump?.unkept = his }
        }
        hisJump?.move = before + 1
        hisJump?.swipes = swipesReported
        hisJump?.offHisWords = pageIsOffHisWords
        hisJump?.reflows = reflowCount
        hisJump?.askedOn = page?.currentLocation
        // A swipe from before the jump is no touch made during it, though its page is still being read: counted as one, it
        // made the page he is leaving his, and closing the book kept that instead of where he asked to go (anyhoo#1546).
        let owed = touchedBeforeJump.flatMap { $0.jump == replaced ? $0 : nil }
        let touches = touchesSinceLocation + (owed?.touches ?? 0), drags = dragsSinceLocation + (owed?.drags ?? 0)
        touchedBeforeJump = touches > 0 ? (hisSteps, touches, drags) : nil
        swipeReportedInJump = swipeReportedInJump.flatMap { $0.jump == replaced ? SwipeInJump(place: $0.place, jump: hisSteps, touched: $0.touched, words: $0.words) : nil }
        touchesSinceLocation = 0
        if let held {
            swipeUnkept = (held, before, locationReports)
            swipeReportedInJump = SwipeInJump(place: page?.currentLocation ?? held, jump: hisSteps, touched: true)
            // A jump that lands on that very page gets no report of its own. Some jumps are awaited only after this.
            heldPageTakenByJump = before + 1
            if awaitedJump?.move == moves { awaitedJump?.turnedSwipeAway = true }
            Task { await takeWordsOfTheSwipeInHisJump() }
        }
        return hisSteps
    }
    /// The jump (its move) asked for with a page of his held or not yet saved (`hisJumpBegins`).
    @ObservationIgnored private var heldPageTakenByJump: Int?
    /// The jump (its `hisSteps`) begun with touches of his not yet reported, and how many of them were drags.
    @ObservationIgnored private var touchedBeforeJump: (jump: Int, touches: Int, drags: Int)?
    /// The jump (its `hisSteps`) begun with the one before it landed and its page not yet reported.
    @ObservationIgnored private var landedUnreportedBefore: Int?
    /// The last jump (its `hisSteps`) to come back on its page; `hisJump` goes once that page's words are read.
    @ObservationIgnored private var lastJumpBack: Int?
    /// The page he was on as he asked for the jump (its `hisSteps`), reported while that was out, and the first words on it
    /// once read. `touched`: a swipe of his brought it, not the jump before.
    private struct SwipeInJump {
        let place: Locator
        let jump: Int
        let touched: Bool
        var words: Locator?
    }
    @ObservationIgnored private var swipeReportedInJump: SwipeInJump?

    /// Read while the page still shows them: should the layout change with the jump out, and the jump never go, only his
    /// words find that page again (anyhoo#1552).
    private func takeWordsOfTheSwipeInHisJump() async {
        func stillThere(_ swipe: SwipeInJump) -> Bool {
            keeper.reflowing == nil && !isClosed && hisNewestJump.map { $0.count == swipe.jump && !$0.isBack && !$0.restoreGaveWay } == true
                && page?.currentLocation.map { Self.samePage($0, swipe.place) } == true
        }
        guard let swipe = swipeReportedInJump, stillThere(swipe), let words = await page?.wordsOnPage(),
              words.text.highlight?.isEmpty == false, stillThere(swipe), swipeReportedInJump?.jump == swipe.jump,
              Self.samePage(words, swipe.place) else { return }
        swipeReportedInJump?.words = words
    }

    /// His newest jump is sent to the page now: from here a report can be its own.
    private func hisJumpGoes(_ count: Int) {
        if hisJump?.count == count { hisJump?.sent = true }
    }

    /// The jump's go returned. `place`: where it was sent, when the caller knows better than `jumpOnItsWay`.
    /// `fragment`: the element that place was measured at. Back already with no place known in its file (a page swapped in
    /// for it, `landedBySwap`), it takes the place found since.
    private func hisJumpIsBack(_ count: Int, went: Bool, at place: Locator? = nil, fragment: String? = nil) {
        guard let jump = hisJump, jump.count == count else { return }
        let place = place ?? jumpOnItsWay.flatMap { $0.move == moves ? $0.target : nil }
        guard !jump.isBack || (jump.place?.locations.progression == nil && place?.locations.progression != nil) else {
            // Its place is known, but not the element to find it by in another layout, found only since (anyhoo#1503).
            if went, jump.fragment == nil, let fragment { hisJump?.fragment = fragment }
            return
        }
        guard went else {
            // Refused as the page he asked from was still being read: that page is saved as the jump's veil ends.
            if !(jump.hangs && (jump.unkept != nil || leftAPageUnread(jump))) { moveOfAJumpRefused = jump.move }
            return hisJumpEnds(count)
        }
        if !jump.isBack { hisJumpsBack += 1 }
        if !jump.gaveWay {
            if jumpThatStayed?.move == jump.move { jumpThatStayed = nil }
            if moveOfAJumpNeverLanded == jump.move { moveOfAJumpNeverLanded = nil }
        }
        lastJumpBack = count
        // Late, but there: its place is his after all (`jumpNeverWent`).
        if targetNeverReached?.move == moves { targetNeverReached = nil }
        hisJump?.isBack = true
        hisJump?.place = place?.copy(text: { $0 = Locator.Text() })
        hisJump?.fragment = fragment
        jumpBackForTest?(hisJump?.place)
    }
    /// Tests only: runs as a Contents jump's place is measured in its file, before the page is sent there.
    @ObservationIgnored var jumpMeasuredForTest: (@MainActor (Double?) -> Void)?
    /// Tests only: runs as a jump of his comes back, before its words are taken, so the page can turn just then.
    @ObservationIgnored var jumpBackForTest: (@MainActor (Locator?) -> Void)?
    /// Tests only: the element his newest jump is found by in another layout.
    var jumpElementForTest: String? { hisNewestJump?.fragment }

    /// The jump is over. One still out isn't on his page: it was refused, or it is a Back that stopped short of his page,
    /// perhaps in its chapter. His words are still those of the page he asked from. A reflow that ended meanwhile left the
    /// next report to the jump; now it is the layout's, and never his place. A restore that gave way to the jump is made
    /// up for, if the page is still in the file he asked from.
    private func hisJumpEnds(_ count: Int) {
        guard let jump = hisJump, jump.count == count, !jump.isBack else { return }
        hisJump = nil
        if count == hisSteps, !isClosed {
            moveOfAJumpNeverLanded = moves
            if let swipe = swipeReportedInJump, swipe.jump == count, let words = swipe.words, let text = words.text.highlight,
               keeper.reflowing != nil || jump.restoreGaveWay {
                swipeReportedInJump = nil
                // The layout has changed since, so the page he swiped to is known by its words alone: his anchor from now,
                // which the restore still to come, or the look below, puts back.
                let anchor = ReadingAnchor(href: words.href.string, progression: words.locations.progression ?? 0, text: text)
                if keeper.reflowing != nil { keeper.turnUnderReflow(anchor) } else { keeper.userSettled(on: anchor) }
                anchorLocator = words
                wordsRead(move: jump.pageMove ?? 0, swipes: swipesReported)
                keepSwipeNow()
            } else if let swipe = swipeReportedInJump, swipe.jump == count {
                swipeReportedInJump = nil
                // He is still on the page he swiped to: its report is taken in now, words and all, as it was before the jump.
                Task { [weak self] in
                    guard let self, self.hisSteps == count, !self.isClosed,
                          self.page?.currentLocation.map({ Self.samePage($0, swipe.place) }) == true else { return }
                    if swipe.touched { self.touchesSinceLocation += 1 }
                    await self.locationDidChange(swipe.place)
                }
            } else if let before = touchedBeforeJump, before.jump == count {
                // Its page isn't reported yet: that report is his swipe's, as it was before the jump.
                touchesSinceLocation += before.touches
                dragsSinceLocation += before.drags
            }
            touchedBeforeJump = nil
        }
        hisWordsStand(after: jump)
    }

    /// The jump may never come back (anyhoo#1504): Back gave up, or one inside his chapter outlived its veil. He is still on
    /// the page he asked from, so a layout change puts his words back as ever, and nothing waits for the jump. It is kept
    /// all the same: landing late, it is his place from then on (`hisJumpIsBack`).
    private func hisJumpHangs(_ count: Int) {
        guard var jump = hisJump, jump.count == count, !jump.isBack, !jump.arrived, !jump.hangs else { return }
        readerLog.notice("reflow: his jump may never come back; no restore gives way to it any more")
        hisJump?.hangs = true
        hisJump?.restoreGaveWay = false
        hisJump?.reflowEnded = false
        // A swipe from before he asked, not reported as he did: the page he is on is his, and its words are still to be read.
        // Its touch isn't given back as a refused jump's is, or it would pass for a move newer than the jump.
        if let before = touchedBeforeJump, before.jump == count, before.drags > 0, dragMovesThePage,
           anchorSwipes == swipesReported, jump.offHisWords || (jump.reflows == reflowCount && pageIsOffHisWords) {
            swipesReported += 1
            jump.swipes = swipesReported
            jump.pageMove = jump.pageMove ?? 0
            hisJump?.swipes = jump.swipes
            hisJump?.pageMove = jump.pageMove
            hisJump?.unkept = jump.pageMove
            // Readium may have named that page only since he asked: its late report is no landing either.
            hisJump?.askedOn = page?.currentLocation
        }
        touchedBeforeJump = nil
        swipeReportedInJump = nil
        hisWordsStand(after: jump)
        Task { [weak self] in await self?.keepTheWordsAHungJumpLeft() }
    }

    /// The offer he took has moved the page, though it is back only once it has settled (`acceptSuggestion`). It hangs no
    /// longer, and can't from here: a layout change meanwhile gives way to it, as to any jump on its way (anyhoo#1558).
    private func offerArrived(_ count: Int) {
        guard let jump = hisJump, jump.count == count, !jump.isBack else { return }
        hisJump?.arrived = true
        guard jump.hangs else { return }
        hisJump?.hangs = false
        layoutOnly = false
        if jumpThatStayed?.move == jump.move { jumpThatStayed = nil }
        if moveOfAJumpNeverLanded == moves { moveOfAJumpNeverLanded = nil }
        // A restore begun while it hung would still put back the page he asked from. If he has moved on since, or a turn of his
        // is under way, it is for his newer page, and goes ahead.
        if hisNewestJump?.count == count, jump.turns == beneathTurns, keeper.restoreMayMove(move: hisMoves) { keeper.turnUnderReflowUnread() }
    }

    /// The page isn't the one his words were read on, or, laid out again since, the one last reported. A layout change moves
    /// the page's boundary by itself, so with neither from the layout as it is now, nothing tells and his words stand.
    private var pageIsOffHisWords: Bool {
        guard keeper.reflowing == nil, let here = page?.currentLocation,
              let before = anchorReflow == reflowCount ? anchorLocator : reportReflow == reflowCount ? lastReported : nil else { return false }
        return Self.pageMoved(before, here)
    }

    /// He turned the page and asked for a jump before that page was kept, and the jump hangs: nothing else would keep the
    /// page he is on, so its words are kept now. The jump's own move stays open, for its place if it lands after all.
    private func keepTheWordsAHungJumpLeft() async {
        func hung() -> HisJump? { hisNewestJump.flatMap { $0.hangs && !$0.isBack ? $0 : nil } }
        // Just after a layout change its place was kept at once, and its words are still to be read.
        guard let jump = hung(), let pageMove = jump.pageMove, jump.unkept != nil || leftAPageUnread(jump), !isClosed, !isWarming, !placeOwed, keeper.reflowing == nil, !touchedSinceLocation else { return }
        // Asked straight after the turn, the jump can hang before the turned-to page's words are read.
        if leftAPageUnread(jump) || anchorLocator?.locations.progression != keeper.anchor?.progression
            || anchorLocator?.href.string != keeper.anchor?.href {
            await captureAnchor(ifStill: { hung()?.count == jump.count })
        }
        guard hung()?.count == jump.count, hung()?.unkept == jump.unkept, !leftAPageUnread(jump), !isClosed, !placeOwed, keeper.reflowing == nil, !touchedSinceLocation, let words = anchorLocator else { return }
        hisJump?.unkept = nil
        let move = moves
        readerLog.notice("place: the page he was on as he asked for a jump that hangs is kept, at \(Self.placeTag(words), privacy: .public)")
        layoutOnly = false
        recordingOwedMove = move
        await locationDidChange(words, hisMove: true, placeOnly: true, leavesOpenAfter: pageMove)
        recordingOwedMove = nil
        if moves == move, hung() != nil, !touchedSinceLocation { layoutOnly = true }
    }

    /// A report naming the place a hung jump was sent to, before its go returns: it has landed.
    private func isAHungJumpLanding(_ l: Locator) -> Bool {
        // A link's spot goes by where the text puts it, near enough to tell its page from the one he left (#1561).
        let link = linkInsideFile.flatMap { link in link.target.map { (target: $0, move: link.move, from: link.from) } }
        guard let jump = hisNewestJump, jump.hangs, !jump.isBack, recordedMoves < moves,
              // Back settles its own reports (`goBack`): its chapter's start is a step on the way.
              let (target, move, from) = link?.move == moves ? link : jumpOnItsWay, move == moves, move != backMove,
              ContentsIndex.sameResource(l.href.string, target.href.string),
              let at = l.locations.progression, let to = target.locations.progression else { return false }
        // The page last reported can be the one before the page he asked from: that one's own late report is no landing.
        return [from, jump.askedOn].compactMap { $0 }.allSatisfy { page in
            guard ContentsIndex.sameResource(page.href.string, target.href.string), let left = page.locations.progression else { return true }
            return abs(at - to) < abs(at - left)
        }
    }

    /// Back's page is on screen, though its go is still out: the scroll view shows its place, or Readium names it. Asked of
    /// neither the page's script, which a hung load holds, nor how near the page is, which a step on the way there can be.
    private func backsPageIsHere(_ back: Locator) -> Bool {
        screenShows(back) || page?.currentLocation.map { Self.samePage($0, back) } == true
    }

    /// The page he asked for the jump from is one he had just turned or swiped to, and its words were never read: the words kept
    /// are the page before's, which no layout change may put back.
    private func leftAPageUnread(_ jump: HisJump) -> Bool {
        anchorSwipes < jump.swipes || jump.pageMove.map { anchorMove < $0 } ?? false
    }

    /// The jump didn't leave his page, or hasn't.
    private func hisWordsStand(after jump: HisJump) {
        jumpThatStayed = (jump.move, jump.pageMove)
        guard jump.count == hisSteps, !isClosed else { return }
        moveOfAJumpNeverLanded = moves
        if jump.reflowEnded, !placeOwed, !touchedSinceLocation { layoutOnly = true }
        guard jump.restoreGaveWay, !leftAPageUnread(jump), let from = jump.from, let here = page?.currentLocation,
              ContentsIndex.sameResource(here.href.string, from) else { return }
        readerLog.notice("reflow: the jump a restore gave way to didn't land; his words are looked for again")
        Task { [weak self] in await self?.lookAgainInNewColumns() }
    }

    /// The move of his newest jump that ended without landing, or hangs (`hisWordsStand`): he is still in the file he asked from.
    @ObservationIgnored private var moveOfAJumpNeverLanded: Int?

    /// `l` is in the file his jump, still out, goes away from: the layout naming the page he is leaving. Kept, it took
    /// the jump's move, and the jump's own report was then dropped. Within one file, only while the jump can't have moved the
    /// page: not sent yet, or held for Readium. After that the report may be the jump's own.
    private func isOfThePageHisJumpLeaves(_ l: Locator) -> Bool {
        guard let jump = hisNewestJump, !jump.isBack, let from = jump.from, ContentsIndex.sameResource(l.href.string, from) else { return false }
        if !jump.sent || page?.holdsHisJump == true { return true }
        guard let toward = jump.toward else { return false }
        return !ContentsIndex.sameResource(from, toward)
    }

    /// The files his newest jump goes away from, and the one it goes to: nil until its place in the book is found, and
    /// nothing is sent before that. Kept past `hisJump`, which ends once
    /// words are taken, and set for every jump of his, Back and a link into a chapter included (anyhoo#1525).
    private struct JumpFiles {
        let move: Int
        var left: [String]
        var toward: String?
    }
    @ObservationIgnored private var jumpFiles: JumpFiles?

    /// The files his jump, now asked for, goes away from: the one on the page, the one last reported, and, when his jump
    /// before it isn't kept yet, that one's too, since either page can still be reported.
    private func noteJumpFiles(toward: String?) {
        var left = [page?.currentLocation, lastReported].compactMap { $0?.href.string }
        if let before = jumpFiles, recordedMoves < before.move { left += before.left + [before.toward].compactMap { $0 } }
        jumpFiles = JumpFiles(move: moves, left: left, toward: toward)
    }

    /// `l` is in a file his jump went away from, a reflow runs or has ended since he asked, and the jump's page isn't
    /// reported yet: the layout's page, while Readium still names that file, and never his. The jump's go can be back by
    /// then, so neither rule above drops it. By file, since the reflow moves the boundaries of the page he left.
    private func isOfAFileHisJumpLeftUnderAReflow(_ l: Locator) -> Bool {
        guard let jump = jumpFiles, jump.move == moves, recordedMoves != moves,
              keeper.reflowing != nil || movesAsReflowSettled == moves, moveOfAJumpNeverLanded != moves,
              jump.toward.map({ ContentsIndex.sameResource(l.href.string, $0) }) != true else { return false }
        return jump.left.contains { ContentsIndex.sameResource(l.href.string, $0) }
    }

    /// Where a place in a chapter is in the book, from the chapters' starts; nil when its chapter isn't listed.
    private func totalProgression(of place: Locator) -> Double? {
        let href = place.href.string
        guard let p = place.locations.progression,
              let i = readingOrderHrefs.firstIndex(of: href) ?? readingOrderHrefs.firstIndex(where: { href.hasPrefix($0) }),
              i < resourceStarts.count else { return nil }
        let start = resourceStarts[i]
        let end = i + 1 < resourceStarts.count ? resourceStarts[i + 1] : 1
        return start + p * (end - start)
    }

    /// Reflows begun (`reflowMove`), so a turn's state is tied to the reflow it was under.
    @ObservationIgnored private(set) var reflowSerial = 0
    /// Tap turns that moved Readium onto the page beneath (`turnMovedBeneath`), and whether the latest is still to land.
    @ObservationIgnored private var beneathTurns = 0 { didSet { leavePicked() } }
    @ObservationIgnored private var beneathOpen = false
    /// The first words on the page beneath his latest tap's turn, read as it moved, and that read.
    @ObservationIgnored private(set) var beneathWords: Locator?
    /// `beneathWords` when read on the page beneath after the turn moved, not before it.
    @ObservationIgnored private var beneathWordsRead: Locator?
    @ObservationIgnored private(set) var beneathRead: Task<Void, Never>?
    /// The tap turn under way when the latest reflow began (`reflowMove`), until its restore takes it or not, and
    /// whether it has landed under that reflow meanwhile.
    @ObservationIgnored private var turnUnderReflow: (turn: Int, reflow: Int)?
    @ObservationIgnored private var turnUnderReflowLanded = false
    /// The tap turn whose page a reflow's restore put back (`takeTurnUnderReflow`), and his moves as it did.
    @ObservationIgnored private var turnTakenByReflow: (turn: Int, reflow: Int, hisMoves: Int)?
    /// The move his turn counted as it landed under a reflow that puts its page back: the reflow owes its place,
    /// and its words are the anchor already, never read again from the page the layout shows.
    @ObservationIgnored private var turnLandedUnderReflow: Int?

    /// His latest landed turn's own work (its report, its write, its second look), for tests to wait on
    /// its end: the event, never a count of scheduler turns (gatefold#350).
    @ObservationIgnored private(set) var turnLook: Task<Void, Never>?
    /// The read of his first words beneath his latest committed turn (`turnCommitted`), for tests to wait on.
    @ObservationIgnored private(set) var fallingRead: Task<Void, Never>?
    /// A turn of his between letting go and landing (`turnCommitted`).
    @ObservationIgnored private var turnFalling = false
    @ObservationIgnored private var turnCommits = 0
    /// The first words on the page beneath his latest committed turn, read while it fell (`turnCommitted`).
    @ObservationIgnored private(set) var fallingWords: Locator?
    /// The move of his latest landed turn.
    @ObservationIgnored private var lastTurnMove: Int?
    /// The place his latest landed turn's write is carrying, set before that write's waits.
    @ObservationIgnored private var turnPlaceOnItsWay: (move: Int, place: Locator)?
    /// The newest move a place write has landed for (an older move's write landing late doesn't count for a newer one).
    @ObservationIgnored private var placeWrittenFor = -1
    /// The newest move whose place was kept before its position was mapped, its write still under way (anyhoo#240).
    @ObservationIgnored private var placeKeptUnmappedFor = -1

    /// Leaving (the app going inactive) with his last turn not yet written: the turn's page is written now,
    /// in the caller's own turn, before any wait (gatefold#301): the page beneath a leaf still falling, else
    /// the place the turn's own write is carrying, else (its report not yet read, no drag since) the page shown. The turn's write waits for the leaf to
    /// land, then for his words and the mapped position, and iOS may end Gatefold a moment after he leaves:
    /// the reopen came back where the last write had landed, pages before him. Only a turn of his: a turn
    /// still falling, or one landed whose write hasn't, and nothing else owed (a reflow's debt, a jump on its
    /// way, a stalled restore's page each keep their own leave write). Never the layout's report once his
    /// turn is written (build 17: a boundary saved after a rotation reopened him a page early).
    /// With his first words when they have been read for that very page (the turn's own read, or the one made
    /// while the leaf fell): a bare progression reopens wherever Readium's first layout puts it, which can be
    /// the chapter's start. Readium's bare place otherwise; the write under way, if the app lives on, adds them.
    func keepTurnNow() {
        guard !isClosed, !isWarming, !placeOwed, leavingOnShownPage == nil, keeper.reflowing == nil,
              goingBack == nil, endLeaf == nil else { return }
        let unwritten = lastTurnMove == moves && placeWrittenFor < moves
        // His tap's turn has moved Readium onto the page beneath and its leaf has yet to fall (the page beneath still
        // painting): the turn is his from the move (`ReaderHostController.prepareTurn`), as a falling leaf's is. Left
        // then, nothing was written and the reopen came back on the page before (CI App run 46719097486).
        let movedBeneath = beneathOpen && !turnFalling && page?.isTurning == true
        guard turnFalling || movedBeneath || unwritten else { return }
        func words(_ l: Locator?, on here: Locator) -> Locator? {
            l.flatMap { $0.href == here.href && $0.locations.progression == here.locations.progression && $0.text.highlight != nil ? $0 : nil }
        }
        var place: Locator, bare: Locator, move: Int
        if turnFalling || movedBeneath, let here = page?.currentLocation {
            // The leaf has let go, or his tap moved the page beneath: Readium is on it, the turn's page. It counts when
            // it lands.
            (place, bare, move) = (words(anchorLocator, on: here) ?? words(fallingWords, on: here) ?? here, here, moves + 1)
        } else if let onItsWay = turnPlaceOnItsWay, onItsWay.move == moves {
            // His landed turn's own write, still on its way: its place, not the page now under a drag of his.
            (place, bare, move) = (onItsWay.place, onItsWay.place, moves)
        } else if page?.isTurning != true, let here = page?.currentLocation {
            // Landed, its report not yet read, and no drag since: the page on screen is the turn's.
            (place, bare, move) = (words(anchorLocator, on: here) ?? here, here, moves)
        } else {
            return
        }
        leavePicked()
        // Readium naming a page the screen doesn't show (gatefold#866: its report after his last turn named the page before,
        // and the turn's write and this one both took it): the screen's own place, the page his turn shows. Not under a
        // drag of his, whose screen is a page on its way.
        if turnFalling || movedBeneath || page?.isTurning != true, let shown = placeAsShown(naming: bare) {
            readerLog.notice("place: Readium names \(Self.placeTag(bare), privacy: .public) as he leaves, off the screen; the screen's \(Self.placeTag(shown), privacy: .public) is kept")
            (place, bare) = (shown, shown)
        }
        if let kept = keptPlace, kept.href == bare.href, kept.locations.progression == bare.locations.progression { return }
        guard let json = try? place.jsonString() else { return }
        placeRecords += 1
        // An older turn's write still on its way gives way to this one (`newestWrittenMove`); the turn's own
        // write, with his words and the mapped position, still lands over it if the app lives on. Not
        // `placeWrittenFor`: that write is still owed.
        newestWrittenMove = max(newestWrittenMove, move)
        if LaunchOptions.isUITest {
            savedPlaceProbe = Self.probeTag(bare)
            savedWordsProbe = place.text.highlight.map(ReaderJS.normalize) ?? ""
        }
        readerLog.notice("place write [r\(self.readerNumber, privacy: .public)]: his turn, on leaving, at once (\(self.turnFalling ? "the leaf still falling" : movedBeneath ? "moved beneath, the leaf yet to fall" : "its write still on its way", privacy: .public), \(place.text.highlight == nil ? "Readium's boundary" : "his first words", privacy: .public)) \(Self.placeTag(bare), privacy: .public); move \(move, privacy: .public)")
        app.library.recordPlace(bookID: bookID, locatorJSON: json, totalProgression: bare.locations.totalProgression ?? 0,
                                progression: bare.locations.progression ?? 0, at: Date())
    }

    /// Takes the first words on screen as the reader's place, unless a reflow is moving the page, or the cover is
    /// putting the open's place with no words back (`bareStillOwed`): then it is taken once the cover lifts.
    /// `ifStill`: asked once the page has answered; a read that is no longer wanted takes nothing.
    /// Returns the anchor taken, nil when none was.
    @discardableResult
    func captureAnchor(ifStill: () -> Bool = { true }) async -> ReadingAnchor? {
        guard keeper.reflowing == nil, !deferAnchorWhileBareOwed() else { return nil }
        let move = moves, swipes = swipesReported, lateHeadings = lateHeadingsShown
        let dragsReachedIt = page?.hisPlaceIsBeingRead(), betweenPages = page?.isBetweenPages == true, screen = page?.screenAsItIs()
        guard let (anchor, anchorLoc) = await page?.currentAnchor(), keeper.reflowing == nil,
              !deferAnchorWhileBareOwed() else { return nil }
        // Kept, the words of the page his jump left would pass for the jump's own, and the next layout change put them back.
        // Not once he touches that page: a swipe on it, the jump never arrived, is his page, with its words.
        if !touchedSinceLocation, isOfAFileHisJumpLeftUnderAReflow(anchorLoc) {
            readerLog.notice("anchor: the page is still one his jump left (\(Self.placeTag(anchorLoc), privacy: .public)); its words not taken")
            return nil
        }
        if await readOffThePlaceTheGuardHolds(anchor) { return nil }
        guard ifStill() else { return nil }
        // Slow to be read, they can come after the words of a page he has gone to since (anyhoo#1558).
        guard move >= anchorMove, swipes >= anchorSwipes, lateHeadings == lateHeadingsShown else {
            readerLog.notice("anchor: words of an earlier page, read late; not taken")
            return nil
        }
        readerLog.notice("anchor \(anchor.text ?? "nil", privacy: .private)")
        keeper.userSettled(on: anchor)
        if keeper.anchor == anchor {
            anchorLocator = anchorLoc
            anchorReflow = reflowCount
            // He can start to drag while the page answers.
            wordsReadBetweenPages = (betweenPages || page?.isBetweenPages == true) && Self.isOneLayout(screen, page?.screenAsItIs())
                ? (anchor, reflowCount, screen) : nil
            wordsRead(move: move, swipes: swipes)
            anchorsTaken += 1
            dragsReachedIt?(true)
            if let jump = hisJump, jump.isBack {
                let measured = jump.picked != nil && jump.place?.locations.progression != nil
                jumpOnSpread = measured && page?.showsTwoPages == true ? jump : nil
                hisJump = nil
            }
            if let pickedJump, isInFile(of: pickedJump, anchorLoc) { Task { [weak self] in await self?.findPicked() } }
        }
        // The first place taken says "ready", whether or not a reflow (an unfolded Duo's first layout)
        // came before it.
        if !anchorReady, anchor.text != nil {
            anchorReady = true
            anchorCheck = "ready \(reflowCount)"
        }
        return anchor
    }

    /// The open's place with no words, while the landing guard holds it (still to run, or running) and he hasn't moved: the
    /// same "he hasn't moved" as the guard's own (`guardLanding`).
    private var placeTheGuardHolds: Locator? {
        guard hisSteps == 0, !hasMoved, !touchedSinceLocation, page?.isTurning != true else { return nil }
        return landingGuardPlace ?? guardingPlace
    }

    /// While the landing guard holds the open's place, words are his only if they were read on it. A page off it is the
    /// guard's to put back, and nothing reported of it takes words: not the stand-in (`reportPageAsShown`), and not
    /// Readium's own late report, whose read of the words can run on after the guard's put-back has begun (PR #929's proof
    /// run 46904087176, round 3: the report found no anchor, and its read came after the put-back's start). The page is
    /// read as it shows after the words: it must hold his place and still hold the words, or they were read on a page
    /// that has since moved. A page that doesn't answer is judged by nothing, and the words are taken as before.
    private func readOffThePlaceTheGuardHolds(_ words: ReadingAnchor) async -> Bool {
        guard let guarded = placeTheGuardHolds, let shown = await page?.pageRange() else { return false }
        let place = ReadingAnchor(href: guarded.href.string, progression: guarded.locations.progression ?? 0, text: nil)
        guard !shown.contains(place) || !shown.contains(words) else { return false }
        readerLog.notice("anchor: words read off the open's place the landing guard holds (\(Self.placeTag(guarded), privacy: .public)); the page shows \(shown.href, privacy: .public) \(shown.start, privacy: .public)..\(shown.end, privacy: .public)\(shown.contains(place) ? ", the words no longer on it" : "", privacy: .public); not taken, the guard puts it back")
        return true
    }

    /// Reads taken as `anchorLocator`, so a landing knows its read is its own, not one from before its move.
    @ObservationIgnored private var anchorsTaken = 0
    /// The newest move whose page his words (`anchorLocator`) were read on: an older one than his last turn means they are
    /// still the words of the page he turned from.
    @ObservationIgnored private var anchorMove = 0
    /// The swipes and scrolls of his reported so far, and how many had been as those words were read.
    @ObservationIgnored private var swipesReported = 0
    @ObservationIgnored private var anchorSwipes = 0
    /// `reflowCount` as those words were last read off the page: `anchorLocator` is a place in that layout.
    @ObservationIgnored private var anchorReflow = 0

    private func wordsRead(move: Int, swipes: Int) {
        anchorMove = max(anchorMove, move)
        anchorSwipes = max(anchorSwipes, swipes)
    }

    /// The cover is putting the open's place with no words back (`putBackBarePlaceUnderCover`) and he hasn't moved:
    /// the page beneath is where Readium first put it, the chapter's start on CI's starved iPad, not his place.
    /// Taken as his anchor, its first words ended that put-back (`openPlaceToReapply` holds off once an anchor is
    /// held), and the reopen showed the chapter's start (gatefold#447: the open's capture and the put-back both
    /// waited on the page's scripts, and the capture read first when they answered after 23 s; every QuickLeave
    /// failure since 7b7024b).
    private var bareStillOwed: Bool {
        barePutBackGoing && openedOnBarePlace != nil && !pageReady && hisMoves == 0 && !touchedSinceLocation && !isClosed
    }
    /// A capture put off while `bareStillOwed`, taken when the page shows (`showPage`).
    @ObservationIgnored private var anchorPutOff = false
    private func deferAnchorWhileBareOwed() -> Bool {
        guard bareStillOwed else { return false }
        if !anchorPutOff { readerLog.notice("anchor: put off while the open's place (no words) is still owed under the cover") }
        anchorPutOff = true
        return true
    }

    // MARK: The end

    struct EndLeaf: Equatable {
        var line: String
        var cloud: Bool
        var markedOnCloud = false
    }

    /// The page is in the back matter (a Project Gutenberg licence that has a file of its own). A book
    /// without one ends when a forward turn finds no next page.
    func isPastStory(_ locator: Locator) -> Bool {
        guard let end = storyEnd, end.fragment == nil else { return false }
        return ContentsIndex.sameResource(locator.href.string, end.href)
    }

    /// The reader turned past the last page of the story: the end leaf, once.
    func reachedEnd() {
        guard endLeaf == nil, !isClosed else { return }
        let now = Date()
        app.library.markFinished(bookID, at: now)
        let book = app.library.book(bookID)
        let line = FinishLine.text(started: book?.started, finished: book?.finished ?? now, sessions: book?.sessions ?? 1)
        setChrome(false)
        withAnimation(reduceMotion ? .easeOut(duration: 0.25) : .spring(duration: 0.6, bounce: 0.15)) {
            endLeaf = EndLeaf(line: line, cloud: book?.cloud != nil)
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    /// "Mark Finished on Your E-reader": 100 % and read in the Cloud.
    func markFinishedOnCloud() async {
        guard endLeaf?.markedOnCloud == false else { return }
        withAnimation(.snappy) { endLeaf?.markedOnCloud = true }
        await app.library.markFinishedInCloud(bookID)
        UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.6)
    }

    /// Back from the end leaf to the last page of the story.
    func leaveEndLeaf() {
        withAnimation(.easeOut(duration: 0.25)) { endLeaf = nil }
    }

    // MARK: Chrome

    func setChrome(_ visible: Bool) {
        if visible { touchedSinceOpen = true }
        withAnimation(Motion.chrome) { chromeVisible = visible }
    }

    /// A tap on the page that showed or hid the controls, and did nothing else.
    /// The touch that began it is not a swipe, so the next location report (the layout settling under
    /// the controls, page numbers coming on) is not his move.
    func controlsTapped(visible: Bool) {
        // Every touch since the last report, not only this tap's: a counter that took off one touch per
        // tap kept a tap Readium never passed on (one whose touch began but whose tap went nowhere) as
        // a move of his, and the next layout report moved his place (2 in 20 reopens). A swipe that a
        // tap follows before Readium reports it is the rarer case and is left to that report. A swipe
        // reported under a reflow has already dropped the jump's target (`locationDidChange`).
        touchesSinceLocation = 0
        dragOwesItsPage = false
        reflowTouches = 0
        dragOffAFailedPage = nil
        readerLog.notice("controls: \(visible ? "up" : "down", privacy: .public) by a tap")
        setChrome(visible)
    }

    /// Without the animation: the controls go down before the page is pictured for a reopen.
    func setChromeNow(_ visible: Bool) {
        chromeVisible = visible
    }

    // MARK: Jumps

    /// `his`: false for a landing's own percent step (the Cloud's place), which is not a move of his.
    /// True when it has no way back: a move of his ended it quietly while it was past its veil (`endedQuietly`), or it
    /// never went (`RefusedJumps`). `again`: what the pill's try again sends, if not this jump (a bookmark's own).
    /// `arrived`: runs as our own landing's go returns, before its words are read.
    /// `unless`: our own landing's (`his: false`) check that a move of his hasn't overtaken it, asked once the place is found.
    @discardableResult
    func go(toProgression progression: Double, rememberBack: Bool, his: Bool = true, path: RefusedJumpCounts.Path = .scrubber,
            words: String? = nil, again: (() async -> Void)? = nil, arrived: (@MainActor () -> Void)? = nil,
            unless overtaken: () -> Bool = { false }) async -> Bool {
        if his { countTurnStillFalling() }
        reflowTouches = 0
        if his { hisMoves += 1 }
        hasMoved = true
        moves += 1
        let asked = his ? hisJumpBegins(toward: nil) : nil
        if his { hisJump?.words = words }
        defer { if let asked { hisJumpEnds(asked) } }
        if his, LaunchOptions.isUITest { hisJumpsMadeForTest += 1 }
        let move = moves
        if his { awaitJump(to: nil) }
        let back = rememberBack ? rememberPlace() : nil
        defer { publishBack(back) }
        defer { if his, LaunchOptions.isUITest { noteHisJumpForProbe(nil) } }
        if let locator = await publication.locate(progression: progression) {
            if his, LaunchOptions.isUITest { noteHisJumpForProbe(locator) }
            // A newer move began while this one found its place in the book: it is that move's page now, and this
            // one is never sent after it (`HisJumpWinsTests`).
            guard moves == move, !overtaken() else {
                if his { host?.probeEnded(path, "overtaken") }
                return true
            }
            // His own jumps only: a Cloud landing (`his: false`) records its place once it has settled.
            if his {
                jumpOnItsWay = (locator, move, lastReported ?? page?.currentLocation)
                awaitJump(to: locator.href.string)
                hisJump?.toward = locator.href.string
                jumpFiles?.toward = locator.href.string
            }
            isJumpingToPlace = his
            var outcome = RefusedJumps.Outcome.taken
            let jump = await veiled(toward: locator.href, from: his ? .init(path) : .other) {
                // A newer move began while the veil pictured the page he left: its go went first, and this one stays.
                guard self.moves == move else {
                    if his { self.host?.probeEnded(path, "overtaken") }
                    return
                }
                if let asked { self.hisJumpGoes(asked) }
                if his { outcome = await self.page?.go(his: locator, path: path, limit: self.refusedJumpLimit) ?? .taken } else {
                    _ = await self.page?.go(to: locator)
                    arrived?()
                }
                if !outcome.went { self.jumpNeverWent(move) }
                if let asked { self.hisJumpIsBack(asked, went: outcome.went) }
            }
            isJumpingToPlace = false
            if endedQuietly(jump, back: back) { return true }
            guard moves == move else { return true }
            guard outcome.went else {
                jumpDidNotGo(outcome, path: path, back: back, again: again ?? { [weak self] in
                    _ = await self?.go(toProgression: progression, rememberBack: rememberBack, path: path)
                })
                if his { await awaitedJumpEnded(move, went: false) }
                return true
            }
            if his { await awaitedJumpEnded(move) }
            if his {
                hisJumpWent()
                placeCheckedForMove = move
            }
            await keepPlaceNeverReported()
            await captureAnchor()
            // Behind the cover nothing hides a chapter still loading, so keep the cover up until the
            // words are there.
            for _ in 0..<25 where !pageReady && keeper.anchor?.text == nil && !isClosed {
                try? await Task.sleep(for: .milliseconds(200))
                await captureAnchor()
            }
        } else if his {
            if let asked { hisJumpEnds(asked) }
            await awaitedJumpEnded(move, went: false)
        }
        return false
    }

    /// VoiceOver's adjust on the scrubber: a swipe jumps a hundredth of the book, a jump like any other
    /// that isn't a turn, so one tap on Back undoes it.
    func adjustScrubber(forward: Bool) async {
        let target = totalProgression + (forward ? 0.01 : -0.01)
        await go(toProgression: min(1, max(0, target)), rememberBack: true)
    }

    func go(to entry: TOCEntry) async {
        countTurnStillFalling()
        reflowTouches = 0
        hisMoves += 1
        hasMoved = true
        moves += 1
        let move = moves, his = hisSteps
        let back = rememberPlace()
        defer { publishBack(back) }
        let toward = AnyURL(url: entry.link.url().removingFragment().url)
        awaitJump(to: entry.link.url().removingFragment().string)
        let asked = hisJumpBegins(toward: entry.link.url().removingFragment().string)
        defer { hisJumpEnds(asked) }
        // Scrolled, Readium's own fragment scroll finds the chapter: only columns lose it.
        // A fixed-layout page is whole on screen, so an entry inside it is the page: there is no place in it to look for.
        if pageTurn != .scroll, isReflowable, let fragment = entry.link.url().fragment?.removingPercentEncoding, !fragment.isEmpty {
            let step = takeStep()
            var outcome = RefusedJumps.Outcome.taken
            let jump = await veiled(step: step, toward: toward, from: .contents) {
                guard self.moves == move else { return }
                outcome = await self.land(on: entry.link, inside: fragment, placed: entry.placedInFile ? entry.progression : nil, move: move, jump: step)
                if !outcome.went { self.jumpNeverWent(move) }
                self.hisJumpIsBack(asked, went: outcome.went)
            }
            if endedQuietly(jump, back: back) { return }
            guard outcome.went else {
                jumpDidNotGo(outcome, path: .contents, back: back) { [weak self] in await self?.go(to: entry) }
                return await awaitedJumpEnded(move, went: false)
            }
        } else {
            let placed = entry.placedInFile ? entry.progression : nil
            if isReflowable, entry.link.url().fragment?.isEmpty == false {
                placeFollowedLink(entry.link, move: move, isEntry: true, placed: placed)
            } else {
                noteLinkOnItsWay(entry.link, placed: placed, move: move)
            }
            var outcome = RefusedJumps.Outcome.taken
            let jump = await veiled(toward: toward, from: .contents) {
                guard self.moves == move else { return }
                self.hisJumpGoes(asked)
                outcome = await self.page?.go(his: entry.link, path: .contents, limit: self.refusedJumpLimit) ?? .taken
                if !outcome.went { self.jumpNeverWent(move) }
                self.hisJumpIsBack(asked, went: outcome.went)
            }
            if endedQuietly(jump, back: back) { return }
            guard outcome.went else {
                jumpDidNotGo(outcome, path: .contents, back: back) { [weak self] in await self?.go(to: entry) }
                return await awaitedJumpEnded(move, went: false)
            }
            linkIsBack(move)
        }
        hisJumpWent()
        await awaitedJumpEnded(move)
        if moves == move, hisSteps == his { tappedTOCEntryID = entry.id }
        await captureAnchor()
    }

    /// A contents entry that starts partway through its file lands on its own page, kept once.
    ///
    /// Readium places a link's fragment with the file's script as the file loads. On a web view still
    /// laying out, that opens the file's first page and reports it, and the fragment is lost or comes late
    /// (gatefold#166: "Chapter XL", 0.80 into its file, was kept at the file's start, an earlier chapter).
    /// Where a fragment's page is exists only once the file is laid out in the page's own columns, so it
    /// can't be known before the jump: the jump goes to the file, the fragment's place is read there once
    /// the layout is done, and the page is sent to it (`JumpLanding`). All of it runs under the jump's veil,
    /// which lifts on the landed page: he sees one move, to the chapter he chose. Readium's reports on the
    /// way are not places; the place is written once, where the jump ends.
    /// How its first send ended (`RefusedJumps`): one Readium refused and never took is not landed, and nothing is read.
    private func land(on link: ReadiumShared.Link, inside fragment: String, placed: Double?, move: Int, jump: Int) async -> RefusedJumps.Outcome {
        fragmentJumpMove = move
        entrySearchForTest?()
        let href = link.url().removingFragment().string
        // His page from the moment he takes it: a turn (a new move), or, with no veil over the page (one
        // that let go, or a jump that ran unveiled), a touch or Contents. The chapter's place arriving
        // after that moves nothing (gatefold#254: a page that jumps once he's reading is the spazz).
        let inputsAtStart = unveiledInputs
        // Where he is going, should he leave before it lands (gatefold#259): the Contents entry's place,
        // then the chapter's own once the file has named it.
        contentsJumpOnItsWay = ContentsJumpOnItsWay(move: move, link: link, href: href, placed: placed, inFile: nil, inputsAtStart: inputsAtStart)
        if placed == nil { placeChosenEntry(link, fragment: fragment, move: move) }
        // Every exit spends the leave's gate, also one with no page to write (gatefold#259 review).
        defer {
            if contentsJumpOnItsWay?.move == move { contentsJumpOnItsWay = nil }
            if contentsLeftMove == move { contentsLeftMove = nil }
        }
        // Noted before the send: a turn while the chapter loads is one too.
        var layout = reflowSerial, turned = false, columnWaits = 0
        hisJumpGoes(hisSteps)
        let sent = await page?.go(his: link, path: .contents, limit: refusedJumpLimit) ?? .taken
        // Replaced, dropped or given up while held, it never lands. Refused with Readium idle, the reads below send it
        // again, as they do a send a load lost, and it lands as before.
        guard sent.went || sent == .refused else { return sent }
        let went: RefusedJumps.Outcome = sent == .refused ? .taken : sent
        let heTookOver = { [weak self] in self.map { $0.unveiledInputs != inputsAtStart } ?? false }
        let wanted = { [weak self] in self.map { $0.moves == move && !$0.isClosed && !heTookOver() } ?? false }
        var target: Double?, lastRead: Double?
        var absent = false
        // Reads while the chapter is still loading come from their own, larger count, as Back's do (gatefold#170,
        // #254: a load past the flat 30 s ended the jump on the file's first page and kept it). The veil lets
        // go at its old limit while the reads go on: from then his touch, turn or Contents ends the trip.
        let loading = { [weak self] in self?.page?.isLoadingChapter == true }
        var budget = JumpLanding.Budget(), read = 0, letGo = false
        let limit = veilLimit()
        var landed = false
        // Landed by the screen while Readium's report is behind it: the place kept is the page on screen.
        var byScreen: Locator?
        // Landed by the screen, but its words couldn't be read there: nothing is written from it.
        var byScreenUnread = false
        // Turned, folded or resized under it, its place is another in the new layout: it is measured there and gone to again.
        repeat {
            if layout != reflowSerial {
                readerLog.notice("contents: the page was laid out again under the jump to \(fragment, privacy: .public); its place (\(target ?? -1, privacy: .public)) is measured again")
                layout = reflowSerial
                turned = true
                (target, lastRead, landed, byScreen, byScreenUnread) = (nil, nil, false, nil, false)
            }
            while target == nil, !absent, wanted(), budget.take(loading: loading()) {
                read += 1
                // Looked at every read, so its look before (`VeilLimit.letGo`) is the read before.
                let reached = limit.reached(beats: read - 1)
                if !letGo, budget.waited > 0 || limit.byTap, reached, veilMayLetGo(limit) {
                    letGo = true
                    readerLog.notice("contents: the jump to \(fragment, privacy: .public) still on its way after \(read - 1, privacy: .public) reads (\(limit.heldSeconds, privacy: .public) s\(limit.byTap ? ", his tap" : "", privacy: .public)); the veil lets go, the jump goes on")
                    host?.abandonVeil(jump: jump, after: limit.letGo)
                }
                if let here = page?.currentLocation, ContentsIndex.sameResource(here.href.string, href) {
                    // -1: laid out, and no such element (a broken anchor): Readium's landing stands. A place is
                    // taken once two reads agree: a layout still settling (its columns not final) can read
                    // another (CI run 42852464361 took 0 for a place 0.79 into its file).
                    // Turned since, it can still be in its old columns.
                    var laidOut = true
                    if turned, columnWaits < Self.columnReads, await page?.inItsColumns() == false { laidOut = false; columnWaits += 1 }
                    if laidOut, let p = await page?.progression(ofFragment: fragment) {
                        if p < 0 { absent = true } else if let last = lastRead, abs(last - p) < 0.001 {
                            target = p
                            if contentsJumpOnItsWay?.move == move { contentsJumpOnItsWay?.inFile = p }
                            jumpMeasuredForTest?(p)
                        } else { lastRead = p }
                    } else { lastRead = nil }
                } else if read % JumpLanding.resendEvery == 0 {
                    // Refused while a web view loaded (the page never reached the file): asked again, unless a newer move
                    // of his overtook it.
                    if moves == move { await page?.go(to: link) } else {
                        readerLog.notice("go: a Contents resend for move \(move, privacy: .public) dropped, never sent: his move \(self.moves, privacy: .public) overtook it")
                    }
                }
                if target == nil, !absent { await jumpBeat() }
            }
            if let target, wanted(), let at = page?.currentLocation {
                let place = ReadingAnchor(href: at.href.string, progression: target, text: nil)
                let locator = at.copy(locations: { $0.fragments = []; $0.progression = target }, text: { $0 = Locator.Text() })
                // On its page already, as Readium placed the fragment while the file loaded, once Readium's report names
                // that page too: the place written is the report, and a report still naming the file's start kept the
                // file's start under the chapter he saw (main run 46178410452, 2 of 112 such landings in five runs).
                // A report that never comes is sent for, as a page short of the fragment is.
                func reportShows(_ shown: VisibleRange) -> Bool {
                    guard let now = page?.currentLocation else { return false }
                    return shown.contains(ReadingAnchor(href: now.href.string, progression: now.locations.progression ?? -1, text: nil))
                }
                var onPage = false
                if let shown = await page?.pageRange(), shown.contains(place) {
                    if readiumBehindScreen(locator) {
                        // On its page and on the screen, with Readium's report behind: landed, nothing sent, no wait.
                        onPage = true
                        byScreen = await screensWords(locator)
                        byScreenUnread = byScreen == nil
                        readerLog.notice("contents: the jump to \(fragment, privacy: .public) was on its page and the screen shows it; Readium's report (\(self.page?.currentLocation.map(Self.placeTag) ?? "none", privacy: .public)) is behind, so nothing is sent")
                    } else {
                        var reads = 0
                        while !reportShows(shown), reads < JumpLanding.reportReads, wanted() {
                            await jumpBeat()
                            reads += 1
                        }
                        onPage = reportShows(shown)
                        if reads > 0 {
                            readerLog.notice("contents: the jump to \(fragment, privacy: .public) was on its page; its report \(onPage ? "named it after \(reads) reads" : "never did, so the jump is sent there", privacy: .public)")
                        }
                    }
                }
                if onPage {
                    landed = true
                } else {
                    landed = await JumpLanding.land(
                        target: place,
                        // This jump's own chapter at its measured place: a correction, not a newer jump of his.
                        // Asked again here, on the main actor as it sends: a newer jump of his that came in since
                        // `land`'s own check never gets this one's correction sent to its navigator.
                        go: { [weak self] in wanted() ? await self?.page?.go(correcting: locator) == true : false },
                        visible: { [weak self] in await self?.page?.pageRange() },
                        reported: { [weak self] in self?.reportOrScreen(locator) },
                        stillWanted: { [weak self] in wanted() && self?.reflowSerial == layout },
                        loading: loading,
                        beat: jumpBeat)
                    if landed, readiumBehindScreen(locator) {
                        byScreen = await screensWords(locator)
                        byScreenUnread = byScreen == nil
                    }
                }
            }
        } while !absent && wanted() && layout != reflowSerial
        if heTookOver(), moves == move {
            // Still in another file, the page he took is the one he asked from, and its reports count.
            if page?.currentLocation.map({ ContentsIndex.sameResource($0.href.string, href) }) == false {
                moveOfAJumpNeverLanded = move
                if hisJump?.move == move { hisJump?.gaveWay = true }
            }
            readerLog.notice("contents: the jump to \(fragment, privacy: .public) inside its file gave way to his touch or Contents; the page stays at \(self.page?.currentLocation.map(Self.placeTag) ?? "none", privacy: .public)\(target.map { String(format: " (the chapter was at %.5f)", $0) } ?? "", privacy: .public)")
        } else if moves != move {
            readerLog.notice("contents: the jump to \(fragment, privacy: .public) inside its file gave way to his move \(self.moves, privacy: .public); the page stays at \(self.page?.currentLocation.map(Self.placeTag) ?? "none", privacy: .public)")
        }
        readerLog.notice("contents: the jump to \(fragment, privacy: .public) inside its file \(landed ? "landed" : absent ? "has no such place" : target == nil ? "found no place for it" : "ran out of reads", privacy: .public) at \(self.page?.currentLocation.map(Self.placeTag) ?? "none", privacy: .public)")
        if fragmentJumpMove == move { fragmentJumpMove = nil }
        // Back at the chapter's own place, before its write below reads the page: a restore starting meanwhile puts back that.
        if let target, moves == move, !heTookOver(), let file = AnyURL(string: href) {
            hisJumpIsBack(hisSteps, went: true, at: Locator(href: file, mediaType: link.mediaType ?? .xhtml, locations: .init(progression: target)),
                          fragment: fragment)
        }
        // One move, one place: kept where the jump ended. Overtaken (another move of his, or the close),
        // it writes nothing: reports were held only while this jump was the newest move, so the newer one
        // keeps its own place.
        guard moves == move, !isClosed else { return went }
        // Left on its way (the app gone inactive), its target was written as he left: the landing is his
        // move all the same, never "already kept" by that write, and writes over it.
        let leftOnItsWay = contentsLeftMove == move
        if byScreenUnread {
            contentsPlaceUnread = move
            // A place write carries the screen's words or doesn't write: Readium's report (behind) isn't his page, and
            // the page on screen with no words would reopen as a bare place. His next report or move writes it.
            readerLog.notice("contents: the jump to \(fragment, privacy: .public) is on the screen, but its words couldn't be read there; no place written from it")
            if leftOnItsWay {
                if owedJumpTarget?.1 == move { owedJumpTarget = nil }
                contentsLeftMove = nil
            }
            return went
        }
        // The chapter he chose stands even while the page he left is still the one shown.
        let named = page?.currentLocation.map { ContentsIndex.sameResource($0.href.string, href) } == true
        if !named { contentsEndedOffReport = move }
        guard let here = byScreen ?? placeAtEnd(ofJumpInto: href, tookOver: heTookOver()) else {
            // Its file never came up and nothing says where it was going: the page he left is no place for this move
            // (gatefold#827), and what he does next writes his own.
            readerLog.notice("contents: the jump to \(fragment, privacy: .public) never reached its file; no place written from it")
            if moves == move { moveOfAJumpNeverLanded = move }
            if leftOnItsWay {
                if owedJumpTarget?.1 == move { owedJumpTarget = nil }
                contentsLeftMove = nil
            }
            return went
        }
        if !named { self.landed(steps, at: here) }
        layoutOnly = false
        if leftOnItsWay {
            if owedJumpTarget?.1 == move { owedJumpTarget = nil }
            // A landed page, checked on screen, still claims its write, as a report's would (#82): another
            // report of the same move while this one reads his words (Readium's boundary a beat after) is not
            // written over it. A jump that ended unlanded leaves its page to the usual contest.
            if landed {
                claimedMove = move
                contestingReport = nil
            }
            beforeLandingWrite?()
        }
        if landed, awaitedJump?.move == move { awaitedJump?.namesItsPage = true }
        await locationDidChange(here, hisMove: leftOnItsWay, asGiven: leftOnItsWay || !named)
        if leftOnItsWay {
            if landed, claimedMove == move { claimedMove = nil }
            // One leave, one landing: the gate is spent.
            contentsLeftMove = nil
        }
        return went
    }
    /// The move of a contents jump that ended with Readium still naming another file: the jump judged the place itself, so
    /// its veil, let go before the end, never takes Readium's page for its landing or writes it over the place kept
    /// (gatefold#827).
    @ObservationIgnored private var contentsEndedOffReport: Int?
    /// The move of a contents jump on the screen whose words couldn't be read there: it writes no place, nor does its veil.
    /// Where it landed is still known (`jumpOnScreen`).
    @ObservationIgnored private var contentsPlaceUnread: Int?
    /// Where a contents jump into `href` ended: the page Readium names there, or the page shown when Readium names another.
    /// Readium can still name the page he left once the reads run out (gatefold#827); with that page still shown, the place
    /// the jump was going to. Once he has taken the page over (`tookOver`), only the page he is on: with Readium naming the file he
    /// left and the screen unread, nothing says which that is, and the place saved stands.
    private func placeAtEnd(ofJumpInto href: String, tookOver: Bool) -> Locator? {
        let named = page?.currentLocation
        // The page shown, with the words read on it, when Readium doesn't name it: its own file's start included.
        if let shown = placeAsShown(naming: named), tookOver || ContentsIndex.sameResource(shown.href.string, href) {
            return anchorLocator.flatMap { $0.text.highlight != nil && screenShows($0) ? $0 : nil } ?? shown
        }
        if let named, ContentsIndex.sameResource(named.href.string, href) { return named }
        // Named and shown alike, the page he left is the one he took.
        if tookOver { return named.flatMap { screenShows($0) ? $0 : nil } }
        return contentsJumpOnItsWay.flatMap(contentsJumpTarget)
    }
    /// A contents jump inside its file still on its way: while it is the newest move, its reports are not
    /// places (`land(on:inside:move:)`).
    @ObservationIgnored private var fragmentJumpMove: Int?

    /// Where a contents jump still on its way is going: the entry's placed total progression, and the
    /// chapter's place in its file once two reads have agreed on it (`land(on:inside:placed:move:jump:)`).
    struct ContentsJumpOnItsWay {
        let move: Int
        let link: ReadiumShared.Link
        let href: String
        var placed: Double?
        var inFile: Double?
        let inputsAtStart: Int
    }
    @ObservationIgnored private var contentsJumpOnItsWay: ContentsJumpOnItsWay?
    /// The contents jump whose target was written as he left.
    @ObservationIgnored private var contentsLeftMove: Int?
    /// Tests only: runs as a Contents jump starts to look for its entry's place inside the file (the reads, and the waits
    /// for the page's columns, are all in that search).
    @ObservationIgnored var entrySearchForTest: (@MainActor () -> Void)?
    /// Tests only: runs once the leave's write has returned, so a landing can be made to come inside it.
    @ObservationIgnored var afterLeaveWrite: (@MainActor () async -> Void)?
    /// Tests only: runs as a landing left on its way starts its write, so another report can come during it.
    @ObservationIgnored var beforeLandingWrite: (@MainActor () -> Void)?

    /// An entry he picked before the open had placed it (`placeFragments` reads every file in turn) is placed by itself,
    /// from its own file: leaving while its chapter loads then keeps the chapter he chose, not the page before
    /// (gatefold#296). The file is read from the book, with no page to wait for.
    private func placeChosenEntry(_ link: ReadiumShared.Link, fragment: String, move: Int) {
        chosenEntryRead = Task { [weak self] in
            guard let placed = await self?.placeInBook(of: link, fragment: fragment)?.at, let self, contentsJumpOnItsWay?.move == move else { return }
            contentsJumpOnItsWay?.placed = placed
            readerLog.notice("contents: the chapter he chose placed inside its file as the jump goes")
        }
    }
    /// Where `fragment` is in the book, read from its own file, and whether it is an element's `id` there.
    private func placeInBook(of link: ReadiumShared.Link, fragment: String) async -> (at: Double, isID: Bool)? {
        let file = link.url().removingFragment()
        guard let i = readingOrderHrefs.firstIndex(where: { ContentsIndex.sameResource($0, file.string) }), i < resourceStarts.count else { return nil }
        let start = resourceStarts[i], end = i + 1 < resourceStarts.count ? resourceStarts[i + 1] : 1
        guard end > start,
              let data = try? await BookOpener.appReading.withValue(true, operation: { try await publication.get(file)?.read().get() }),
              let fraction = FragmentPlace.fraction(of: fragment, in: data) else { return nil }
        return (FragmentPlace.progression(fileStart: start, fileEnd: end, fraction: fraction), FragmentPlace.isID(fragment, in: data))
    }
    /// The latest such read, for tests to wait on.
    @ObservationIgnored private(set) var chosenEntryRead: Task<Void, Never>?

    /// The place a contents jump on its way is going to, as a place with no words: the chapter's own place
    /// in its file if it is known, otherwise the entry's placed total progression. None for an entry not
    /// yet placed inside its file (its place would be the file's first page, which he never chose), until
    /// `placeChosenEntry` has read it.
    static func contentsJumpPlace(_ jump: ContentsJumpOnItsWay, fileStart start: Double, fileEnd end: Double) -> Locator? {
        guard end > start else { return nil }
        let inFile: Double
        if let known = jump.inFile {
            inFile = known
        } else {
            guard let placed = jump.placed, placed >= start, placed < end else { return nil }
            inFile = (placed - start) / (end - start)
        }
        let progression = min(1, max(0, inFile))
        return Locator(href: jump.link.url().removingFragment(), mediaType: jump.link.mediaType ?? .xhtml,
                       locations: .init(progression: progression, totalProgression: start + progression * (end - start)))
    }

    /// The contents jump on its way as he leaves, while it is still his newest move and nothing of his has
    /// taken the page from it: its target (gatefold#259).
    private func contentsJumpTargetOnLeaving() -> Locator? {
        guard let jump = contentsJumpOnItsWay, jump.move == moves, fragmentJumpMove == moves,
              unveiledInputs == jump.inputsAtStart, !touchedSinceLocation else { return nil }
        return contentsJumpTarget(jump)
    }

    private func contentsJumpTarget(_ jump: ContentsJumpOnItsWay) -> Locator? {
        guard let i = readingOrderHrefs.firstIndex(where: { ContentsIndex.sameResource($0, jump.href) }), i < resourceStarts.count
        else { return nil }
        let end = i + 1 < resourceStarts.count ? resourceStarts[i + 1] : 1
        return Self.contentsJumpPlace(jump, fileStart: resourceStarts[i], fileEnd: end)
    }

    func follow(_ link: ReadiumShared.Link) async {
        countTurnStillFalling()
        reflowTouches = 0
        hisMoves += 1
        hasMoved = true
        moves += 1
        awaitJump(to: link.url().removingFragment().string)
        var back: Int? = rememberPlace()
        defer { publishBack(back) }
        // The tap that followed the link is no swipe, as a tap for the controls isn't (`controlsTapped`): counted as one,
        // it made the page still on screen his, and leaving while the file loaded kept nothing (gatefold#284).
        touchesSinceLocation = 0
        dragOwesItsPage = false
        var outcome = RefusedJumps.Outcome.taken
        let move = moves, inputs = unveiledInputs
        noteLinkOnItsWay(link, placed: nil, move: move)
        if isReflowable { placeFollowedLink(link, move: move) } else { linkInsideFile = nil }
        let asked = hisJumpBegins(toward: link.url().removingFragment().string), turns = beneathTurns
        defer { hisJumpEnds(asked) }
        let jump = await veiled(toward: AnyURL(url: link.url().removingFragment().url), from: .link) {
            guard self.moves == move else { return }
            self.hisJumpGoes(asked)
            outcome = await self.page?.go(his: link, path: .link, limit: self.refusedJumpLimit) ?? .taken
            if !outcome.went { self.jumpNeverWent(move) }
            self.hisJumpIsBack(asked, went: outcome.went)
        }
        if endedQuietly(jump, back: back) { return }
        guard outcome.went else {
            jumpDidNotGo(outcome, path: .link, back: back) { [weak self] in await self?.follow(link) }
            return await awaitedJumpEnded(move, went: false)
        }
        linkIsBack(move)
        // Landed: the way back doesn't wait for the link's place.
        publishBack(back)
        back = nil
        await awaitedJumpEnded(move)
        let placed = await placeLink(link, jump: asked)
        func lookForHeading() {
            // A newer link's heading is the one to find.
            guard hisSteps == asked, moves == move else { return }
            guard let fragment = link.url().fragment?.removingPercentEncoding, !fragment.isEmpty else { return pickedJump = nil }
            pickedJump = PickedJump(what: .element(fragment), href: link.url().removingFragment().string, asked: asked, move: move, turns: turns, inputs: inputs)
            Task { [weak self] in await self?.findPicked() }
        }
        // A restore gave way to it: the page may have to go on to the heading, before words that can be slow to be read.
        let gaveWay = restoreGaveWayToJump?.count == asked
        if gaveWay { lookForHeading() }
        // He can go Back meanwhile, before this read or during it: the page is Back's by then.
        if moves == move { await captureAnchor(ifStill: { self.moves == move }) }
        if !gaveWay, !placed || restoreGaveWayToJump?.count == asked { lookForHeading() }
    }

    /// A link's heading, a search result or a highlight, still to be found in its file (`findPicked`).
    private struct PickedJump {
        let what: PickedWhat
        let href: String
        let asked: Int
        let move: Int
        let turns: Int
        /// `unveiledInputs` as he followed the link: unlike `touchedSinceLocation`, no report or tap for the controls clears it.
        var inputs: Int?
    }
    @ObservationIgnored private var pickedJump: PickedJump?
    @ObservationIgnored private var findingPicked = false
    /// The newest jump a restore gave way to with no place known in its file (`takeJumpUnderReflow`): the page the layout
    /// leaves him on can be another than its link's heading. Until `until` the page may go on to it: later he is reading.
    @ObservationIgnored private var restoreGaveWayToJump: (count: Int, until: ContinuousClock.Instant)?
    @ObservationIgnored var lateHeadingLimit: Duration = .seconds(4)
    /// Pages sent on to a heading found late, once shown: words whose read began before are the page before's.
    @ObservationIgnored private var lateHeadingsShown = 0
    /// Asked to look while already looking: the reads start over.
    @ObservationIgnored private var lookAgainForPicked = false

    /// With two pages showing, finds where the heading (or note) his link named, or the words he jumped to, are, to keep as
    /// `jumpOnSpread`. A link's jump can be back before its file has loaded, or been laid out, so this runs as the jump
    /// comes back and again as words in that file are taken (`captureAnchor`), until it is found, isn't there, or he moves
    /// on. With the jump's words still to come (a layout runs, perhaps to one page), the jump itself takes a heading's
    /// place. Words count only where they are on the spread: the same ones can come more than once.
    /// A heading found only after a layout change left him where it could is gone to, until he touches the page (anyhoo#1543).
    private func findPicked() async {
        guard !findingPicked else { return lookAgainForPicked = true }
        findingPicked = true
        defer { (findingPicked, lookAgainForPicked) = (false, false) }
        var reads = Self.columnReads, last: Double?
        while reads > 0 || lookAgainForPicked {
            if lookAgainForPicked { (lookAgainForPicked, reads, last) = (false, Self.columnReads, nil) }
            reads -= 1
            guard let wanted = pickedJump else { return }
            let layout = reflowCount
            var gaveWay: Bool { restoreGaveWayToJump?.count == wanted.asked }
            var isOwed: Bool {
                restoreGaveWayToJump.map { $0.count == wanted.asked && ContinuousClock.now < $0.until } == true && isUntouched(since: wanted)
            }
            func current() -> Bool {
                hisSteps == wanted.asked && moves == wanted.move && beneathTurns == wanted.turns && !isClosed
                    && (page?.showsTwoPages == true || hisNewestJump != nil || isOwed)
            }
            guard current() else { return pickedJump = nil }
            guard let here = page?.currentLocation, isInFile(of: wanted, here) else { return }
            var found: Double?
            if case .words = wanted.what {
                if keeper.reflowing == nil, hisNewestJump == nil, let range = await page?.pageRange() {
                    found = await measured(wanted.what, near: (range.start + range.end) / 2)
                    if let at = found, at >= 0, !range.contains(ReadingAnchor(href: range.href, progression: at, text: nil)) { found = nil }
                }
            } else {
                // Readium can name the link's file with the one before still answering, and an element of the same name in it.
                if gaveWay, await page?.pageRange() == nil {
                    last = nil
                    try? await Task.sleep(for: .milliseconds(160))
                    continue
                }
                found = await measured(wanted.what, near: 0)
            }
            guard pickedJump?.asked == wanted.asked else { continue }
            guard current() else { return pickedJump = nil }
            if let found, found < 0 { return pickedJump = nil }
            // Under a layout change with his words already taken, it is read again once that is over.
            if let found, keeper.reflowing == nil || hisNewestJump != nil {
                let heading = Locator(href: here.href, mediaType: here.mediaType, locations: .init(progression: found))
                if case let .element(fragment) = wanted.what, gaveWay {
                    // Not yet shown, it is never the restore's to go to; and its place is only this layout's.
                    guard keeper.reflowing == nil, reflowCount == layout else {
                        last = nil
                        try? await Task.sleep(for: .milliseconds(160))
                        continue
                    }
                    // Just laid out again, the page can still be settling: two reads agree before it moves.
                    let laidOut = await page?.inItsColumns() != false, agrees = last.map { abs($0 - found) < 0.001 } == true
                    last = laidOut ? found : nil
                    guard laidOut, agrees else {
                        try? await Task.sleep(for: .milliseconds(160))
                        continue
                    }
                    let onScreen = await page?.pageRange()
                    var isThere = onScreen?.contains(ReadingAnchor(href: here.href.string, progression: found, text: nil)) == true
                    guard onScreen.map({ ContentsIndex.sameResource($0.href, wanted.href) }) == true, pickedJump?.asked == wanted.asked,
                          keeper.reflowing == nil, reflowCount == layout else { last = nil; continue }
                    guard current() else { return pickedJump = nil }
                    if !isThere, isOwed {
                        isThere = await goToHeadingFoundLate(heading, fragment: fragment, wanted)
                        // A layout change that began meanwhile looks for it again.
                        guard pickedJump?.asked == wanted.asked, keeper.reflowing == nil, reflowCount == layout else { last = nil; continue }
                    }
                    // Off his screen, it is kept neither for one page nor for the next layout change.
                    guard isThere, current(), page?.showsTwoPages == true || hisNewestJump != nil else { return pickedJump = nil }
                }
                if hisNewestJump != nil, case let .element(fragment) = wanted.what {
                    pickedJump = nil
                    return hisJumpIsBack(wanted.asked, went: true, at: heading, fragment: fragment)
                }
                pickedJump = nil
                var jump = HisJump(count: wanted.asked, turns: wanted.turns, from: nil, toward: nil)
                (jump.isBack, jump.place) = (true, heading)
                switch wanted.what {
                case let .element(id): jump.fragment = id
                case let .words(text): jump.pickedWords = text
                }
                jumpOnSpread = jump
                return
            }
            try? await Task.sleep(for: .milliseconds(160))
        }
    }

    private func linkIsBack(_ move: Int) {
        guard linkInsideFile?.move == move else { return }
        linkInsideFile?.isBack = true
        if linkInsideFile?.isToBeKept == true || [lastReported, page?.currentLocation].contains(where: { $0.map(isLinksFileStart) == true }) { Task { await keepLinksPageOnceShown() } }
    }

    /// He hasn't touched the page, opened Contents or brought up the controls since he followed the link.
    private func isUntouched(since picked: PickedJump) -> Bool {
        picked.inputs == unveiledInputs && !touchedSinceLocation && !chromeVisible && pageTurn != .scroll
    }

    /// The same jump, sent on to its heading, and its page kept with its words. Readium can name the page he left a moment
    /// longer, so the place is the page's own. The screen is read, never moved, once it is there: a swipe of his can come
    /// before any report of it. True once the page has shown it.
    private func goToHeadingFoundLate(_ heading: Locator, fragment: String, _ picked: PickedJump) async -> Bool {
        guard let until = restoreGaveWayToJump?.until, let inFile = heading.locations.progression else { return false }
        let layout = reflowCount
        func current() -> Bool { moves == picked.move && hisSteps == picked.asked && !isClosed && keeper.reflowing == nil && reflowCount == layout }
        readerLog.notice("reflow: the heading his link named is found once the layout is over; gone to at \(Self.placeTag(heading), privacy: .public)")
        let target = ReadingAnchor(href: heading.href.string, progression: inFile, text: nil)
        let landed = await JumpLanding.land(
            target: target,
            go: { [weak self] in await self?.page?.go(correcting: heading) == true },
            visible: { [weak self] in await self?.page?.pageRange() },
            reported: { [weak self] in self?.reportOrScreen(heading) },
            stillWanted: { [weak self] in current() && self?.isUntouched(since: picked) == true && ContinuousClock.now < until },
            loading: { [weak self] in self?.page?.isLoadingChapter == true },
            beat: jumpBeat)
        // Touched or late since, the page may have gone all the same: then it is where he is.
        if !landed, await page?.pageRange()?.contains(target) != true { return false }
        guard current() else { return false }
        // Until its words are read, a layout change puts back this page, not the one he was sent on from.
        lateHeadingsShown += 1
        keeper.userSettled(on: target)
        anchorLocator = heading
        hisJumpIsBack(picked.asked, went: true, at: heading, fragment: fragment)
        let takenBefore = anchorsTaken
        await captureAnchor(ifStill: current)
        guard current() else { return true }
        // With no words read, the heading's place needs its place in the book: saved without, the book is at its start.
        var here = landingRead(since: takenBefore, readium: shownLocator(heading, at: inFile))
        // Once he touches it, it is kept only while the screen shows the heading: swiped off, the page he goes to is saved by
        // its own report, and no fold brings the heading back. One that springs back has no report, so it is waited for.
        let ends = ContinuousClock.now + .seconds(2)
        while !isUntouched(since: picked), !screenShows(heading) {
            // At once: he can fold during the wait. Sprung back, `findPicked` keeps it again.
            if hisJump?.count == picked.asked { hisJump = nil }
            if jumpOnSpread?.count == picked.asked { jumpOnSpread = nil }
            guard ContinuousClock.now < ends else { return false }
            try? await Task.sleep(for: .milliseconds(50))
            guard current() else { return true }
        }
        if !isUntouched(since: picked), !screenShows(here) {
            // Its words were read on the page beside it, before the swipe sprang back.
            here = shownLocator(heading, at: inFile)
            keeper.userSettled(on: target)
            anchorLocator = heading
        } else if isUntouched(since: picked), let shown = placeAsShown(naming: here) {
            here = shown
            keeper.userSettled(on: ReadingAnchor(href: shown.href.string, progression: shown.locations.progression ?? 0, text: nil))
            anchorLocator = nil
        }
        layoutOnly = false
        recordingOwedMove = picked.move
        await locationDidChange(here, hisMove: true, leavesTouches: true)
        recordingOwedMove = nil
        if current(), !touchedSinceLocation { layoutOnly = true }
        return true
    }

    private func isInFile(of picked: PickedJump, _ l: Locator) -> Bool {
        ContentsIndex.sameResource(l.href.string, picked.href)
    }

    /// A link to a place inside a file is placed from that file as it goes, as a chosen entry is: leaving while it loads
    /// keeps the place he asked for, and the file's start named on the way isn't taken for it (#1561).
    private func placeFollowedLink(_ link: ReadiumShared.Link, move: Int, isEntry: Bool = false, placed: Double? = nil) {
        guard let raw = link.url().fragment, !raw.isEmpty else { return linkInsideFile = nil }
        let fragment = raw.removingPercentEncoding ?? raw
        let file = link.url().removingFragment()
        linkInsideFile = LinkInsideFile(move: move, isEntry: isEntry, href: file.string, from: lastReported ?? page?.currentLocation)
        guard let i = readingOrderHrefs.firstIndex(where: { ContentsIndex.sameResource($0, file.string) }), i < resourceStarts.count else { return }
        let start = resourceStarts[i], end = i + 1 < resourceStarts.count ? resourceStarts[i + 1] : 1
        func place(at: Double, isID: Bool) -> Locator {
            Locator(href: file, mediaType: publication.readingOrder[i].mediaType ?? .xhtml,
                    // The text puts it a page off at times: a reopen goes by the spot's `id`. With
                    // an old-style `name` Readium would stay at the file's start, so only by the text.
                    locations: .init(fragments: isID ? [fragment] : [], progression: (at - start) / (end - start), totalProgression: at))
        }
        // Where the open put it, until the read below names its `id`.
        if let placed, placed >= start, placed < end { linkInsideFile?.target = place(at: placed, isID: false) }
        chosenEntryRead = Task { [weak self] in
            guard let found = await self?.placeInBook(of: link, fragment: fragment), let self, linkInsideFile?.move == move else { return }
            linkInsideFile?.target = place(at: found.at, isID: found.isID)
        }
    }

    /// Where a link to an element landed, by the element, to find it again in another layout (anyhoo#1503). Readium's own
    /// location still names the page he left as its go returns, and the link's chapter may not have loaded yet: it is asked
    /// until it has, for `linkPlaceLimit` at most. With no place found (false), a restore gives way to the jump,
    /// and on a spread `findPicked` goes on looking.
    private func placeLink(_ link: ReadiumShared.Link, jump count: Int) async -> Bool {
        guard isReflowable, pageTurn != .scroll, let fragment = link.url().fragment?.removingPercentEncoding, !fragment.isEmpty else { return false }
        let file = link.url().removingFragment()
        func current() -> Bool { !isClosed && keeper.reflowing == nil && hisNewestJump?.count == count }
        let ends = ContinuousClock.now + Self.linkPlaceLimit
        var waited = false, last: Double?
        while current() {
            // The page he left can have an element of the same name, and Readium can name the new file with the old one still
            // answering. With no screen to tell by, the page's range names the file that answers.
            var there = false
            if let screen = page?.screenNow() {
                there = ScreenPageGeometry.document(screen.path, isChapter: file.string)
            } else if let range = await page?.pageRange() {
                there = ContentsIndex.sameResource(range.href, file.string)
            }
            var found: Double?
            let layout = reflowCount
            if there, await page?.inItsColumns() != false { found = await page?.progression(ofFragment: fragment) }
            guard current() else { return false }
            // Laid out, with no such element drawn.
            if let found, found < 0 { return false }
            // A chapter only just loaded can still be settling: two reads agree.
            if let found, !waited || last.map({ abs($0 - found) < 0.001 }) == true {
                let place = Locator(href: file, mediaType: link.mediaType ?? .xhtml, locations: .init(progression: found))
                // After a restore gave way to it the page can be another than its heading's (`findPicked` goes on to it).
                if restoreGaveWayToJump?.count == count {
                    let isThere = await page?.pageRange()?.contains(ReadingAnchor(href: file.string, progression: found, text: nil)) == true
                    guard isThere, current(), reflowCount == layout else { return true }
                }
                hisJumpIsBack(count, went: true, at: place, fragment: fragment)
                return true
            }
            guard ContinuousClock.now < ends else { return false }
            (waited, last) = (true, found)
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }
    private static let linkPlaceLimit: Duration = .seconds(4)

    /// A link to a whole file is a jump to its start, and leaving while it loads keeps that, as leaving a scrubber jump
    /// keeps its target (gatefold#284). A link to a place inside a file is noted only when that place is known (`placed`, a
    /// Contents entry's place in the book): the file's start is a place he never chose (gatefold#254). A fixed-layout page is
    /// whole on screen, so a place inside it is that page (anyhoo#1659).
    private func noteLinkOnItsWay(_ link: ReadiumShared.Link, placed: Double?, move: Int) {
        guard !resourceStarts.isEmpty else { return }
        let href = link.url().removingFragment()
        guard let i = readingOrderHrefs.firstIndex(where: { ContentsIndex.sameResource($0, href.string) }), i < resourceStarts.count else { return }
        let start = resourceStarts[i], end = i + 1 < resourceStarts.count ? resourceStarts[i + 1] : 1
        var inFile = 0.0
        if isReflowable, !(link.url().fragment ?? "").isEmpty {
            guard let placed, placed >= start, placed < end else { return }
            inFile = (placed - start) / (end - start)
        }
        let target = Locator(href: href, mediaType: publication.readingOrder[i].mediaType ?? .xhtml,
                             locations: .init(progression: inFile, totalProgression: start + inFile * (end - start)))
        jumpOnItsWay = (target, move, lastReported ?? page?.currentLocation)
    }

    /// A highlight's exact place: Readium finds its words, so the page is the one they are on.
    /// `markingTheMatch`: a search result's match is underlined where it landed, as the other device's place is, so
    /// his eye finds it (review panel 2026-11-22: the hit had no mark on the page).
    func go(to locator: Locator, rememberBack: Bool, markingTheMatch: Bool = false) async {
        countTurnStillFalling()
        reflowTouches = 0
        hisMoves += 1
        hasMoved = true
        moves += 1
        let back = rememberBack ? rememberPlace() : nil
        var backUp = false
        defer { if !backUp { publishBack(back) } }
        // He picked the words he wants to read: the controls go with the sheet, so neither the bar nor the way
        // back standing on it covers them (gatefold#652).
        if markingTheMatch {
            setChrome(false)
            if LaunchOptions.isUITest { matchProbe = "" }
        }
        awaitJump(to: locator.href.string)
        jumpOnItsWay = (locator, moves, lastReported ?? page?.currentLocation)
        let asked = hisJumpBegins(toward: locator.href.string), turns = beneathTurns
        hisJump?.words = Self.words(at: locator)
        defer { hisJumpEnds(asked) }
        let move = moves
        // If he turns or swipes after the veil has let go (a starved load), the settle stops and his page stands.
        let hisAtStart = hisSteps
        if markingTheMatch, LaunchOptions.isUITest { jumpLandingProbe = "" }
        let match = Self.matchInContext(locator)
        // Found under the veil, the match can still slip off before it lifts: on the folded Duo the page moved on by one
        // between the settle and the veil's picture of it (jank run 46061730708), so it is looked for again there.
        let recheck: (() async -> Bool)? = markingTheMatch ? { [weak self] in
            await self?.goBackToSlippedMatch(match, move: move, his: hisAtStart) ?? false
        } : nil
        // Within the document on screen the page is already laid out: the jump scrolls it, with no veil to picture
        // (`JumpLanding.veils`; probe run 46685892098: 1.0 to 1.5 s of veil for no reflow).
        let shown = (lastReported ?? page?.currentLocation)?.href.string
        let unveiled = !JumpLanding.veils(from: shown, to: locator.href.string)
        let path: RefusedJumpCounts.Path = markingTheMatch ? .search : .highlight
        var outcome = RefusedJumps.Outcome.taken
        let jump = await veiled(toward: locator.href, from: .init(path), recheck: recheck, unveiled: unveiled) {
            guard self.moves == move else { return }
            self.hisJumpGoes(asked)
            outcome = await self.page?.go(his: locator, path: path, limit: self.refusedJumpLimit) ?? .taken
            if !outcome.went { self.jumpNeverWent(move) }
            self.hisJumpIsBack(asked, went: outcome.went)
            // A jump that never went has no match on its page to settle on.
            guard outcome.went else { return }
            // Into another chapter, Readium places the page by progression before the chapter has laid out, so the
            // match can be pages on; once it has, its words are found and gone to, as a landing's are (CI App run
            // 45096599422: a search jump into the preface showed the page before the match, its mark off screen).
            // Under the veil, so it lifts onto the match's page: found after the lift, the page Readium guessed showed
            // first, faded in over the old one, and then the page jumped again (gatefold#653).
            if markingTheMatch { await self.settle(on: match, move: move, his: hisAtStart) }
        }
        if endedQuietly(jump, back: back) { return }
        guard outcome.went else {
            backUp = true
            jumpDidNotGo(outcome, path: path, back: back) { [weak self] in
                await self?.go(to: locator, rememberBack: rememberBack, markingTheMatch: markingTheMatch)
            }
            return await awaitedJumpEnded(move, went: false)
        }
        hisJumpWent()
        await awaitedJumpEnded(move)
        if markingTheMatch { host?.searchJumpDone() }
        // Its veil let go before its page was pictured (his tap, or its limit: every search on CI's Duo took 5.4 to 12 s
        // to arrive), the look for a match that slipped off its page is still owed. On the folded Duo the page moves on
        // by one once the jump is back, as the chapter finishes its layout; looked for at once, the look raced that slip
        // (#682's run 46214445306: three searches lost their match, the mark off screen).
        let owed = markingTheMatch && searchRecheckOwed == jump
        if searchRecheckOwed == jump { searchRecheckOwed = nil }
        // UI tests: the words in view as the veil lifted, to tell a landing that moved after it (`jumpLandingProbe`).
        // With no veil left to lift, the words on the page he was left on, once it stood still.
        var lifted = markingTheMatch && LaunchOptions.isUITest && !owed ? await page?.visibleRange()?.text : nil
        // UI tests: with its veil gone, a move back to a match that slipped off its page is a move he saw.
        var wentBack = false
        if markingTheMatch {
            guard moves == move, !isClosed else { return }
            host?.underline(locator, color: theme.palette.accent, fades: false)
            watchUnderline()
            await matchIsMarked()
        }
        if owed {
            // The way back comes up as the jump lands, as for every jump whose veil let go (#704); the look for the
            // match waits for the page to stand still, so a slip at any point before then is gone back from. Gone back,
            // the page is let stand still and looked at again: the layout can still be moving under the move back
            // (probe 46224913087: the page moved on again after one, the mark off screen 10 s later).
            publishBack(back)
            backUp = true
            for _ in 0..<Self.slippedMatchLooks {
                if let wait = landedPageStandsStill { await wait() } else { _ = await host?.waitForStillPage() }
                guard moves == move, !isClosed else { return }
                guard await goBackToSlippedMatch(match, move: move, his: hisAtStart) else { break }
                wentBack = true
                await matchIsMarked()
            }
            if LaunchOptions.isUITest { lifted = await page?.visibleRange()?.text }
        }
        await captureAnchor()
        if hisSteps == asked, moves == move {
            pickedJump = nil
            if locator.text.highlight?.contains(where: { !$0.isWhitespace }) == true {
                pickedJump = PickedJump(what: .words(locator.text), href: locator.href.string, asked: asked, move: move, turns: turns)
                Task { [weak self] in await self?.findPicked() }
            }
        }
        // UI tests: the words in view half a second after the landing, against those as the veil lifted.
        let movedBack = wentBack
        if let lifted {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, self.moves == move, !self.isClosed else { return }
                let now = await self.page?.visibleRange()?.text
                let onMatch = Self.settleProbe(Self.matchInContext(locator)).map { ReaderJS.normalize(lifted).contains($0) } ?? true
                self.jumpLandingProbe = "search: " + (!onMatch ? "lifted off its match"
                    : lifted == now && !movedBack ? "lifted on its page" : "moved after the veil lifted")
            }
        }
    }

    /// Once a search's page is pictured under the veil: if its match is no longer on screen, the page goes back to it,
    /// still under the veil, and this says it moved (gatefold#653). Not once he has moved or the book has closed.
    private func goBackToSlippedMatch(_ match: Locator, move: Int, his: Int) async -> Bool {
        guard let probe = Self.settleProbe(match), moves == move, hisSteps == his, !isClosed else { return false }
        let onScreen = await page?.visibleRange()?.text.map(ReaderJS.normalize) ?? ""
        guard moves == move, hisSteps == his, !isClosed, !onScreen.contains(probe) else { return false }
        readerLog.notice("settle: the match slipped off its page before the veil lifted; going back to it")
        await settle(on: match, move: move, his: his, loaded: true)
        return true
    }

    /// How many times a search whose veil let go looks for its match on a page that has stood still (`go(to:)`), going
    /// back to it each time it slipped off: the hard limit on the moves back.
    static let slippedMatchLooks = 3

    /// For UI tests: where the search match's mark stands, "x,y,w,h" in window points.
    private(set) var matchProbe = ""
    /// Waits for Readium to draw the match's mark (a frame or two after `underline`), which can lay its chapter out again:
    /// the place is kept after it.
    private func matchIsMarked() async {
        for _ in 0..<16 {
            if let frame = await host?.matchFrame() {
                guard LaunchOptions.isUITest else { return }
                matchProbe = [frame.minX, frame.minY, frame.width, frame.height].map { String(Int($0.rounded())) }.joined(separator: ",")
                return
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// A search match with the words either side of it: the match alone is often one word, too short for `settle`
    /// to find on the page, and the words around it say which of its places it is.
    static func matchInContext(_ locator: Locator) -> Locator {
        let before = String((locator.text.before ?? "").suffix(20)), after = String((locator.text.after ?? "").prefix(20))
        return locator.copy(text: { $0 = Locator.Text(highlight: before + (locator.text.highlight ?? "") + after) })
    }

    func go(to bookmark: Bookmark) async {
        let back = rememberPlace()
        defer { publishBack(back) }
        // Ended quietly by a move of his, or never went: no way back for it, as for any other jump.
        if await go(toProgression: bookmark.totalProgression, rememberBack: false, path: .bookmark,
                       words: Self.words(bookmark.anchor.text), again: { [weak self] in await self?.go(to: bookmark) }),
           pendingBack?.jump == back { pendingBack = nil }
    }

    /// Back is a jump too: the page it leaves gets its own way back, so a stray tap on it is undone
    /// with one more.
    func goBack() async {
        guard let back = backLocator, goingBack == nil else { return }
        backGaveUp = false
        countTurnStillFalling()
        reflowTouches = 0
        // Back is his newest move: a jump of his still held for Readium never goes after it. Back's is the only move
        // that can come while one is held: Readium takes no touch on the page while it is busy (its pagination view's
        // `blocksTouches`), and a newer jump of his replaces the held one itself.
        page?.dropHeldJump(.hisMove)
        hisMoves += 1
        hasMoved = true
        moves += 1
        let move = moves
        awaitJump(to: back.href.string, progression: back.locations.progression)
        let asked = hisJumpBegins(toward: back.href.string)
        hisJump?.words = Self.words(at: back) ?? Self.words(at: wordsLeft.last { $0.href == back.href && $0.locations.progression == back.locations.progression })
        defer { hisJumpEnds(asked) }
        backMove = move
        jumpOnItsWay = (back, move, lastReported ?? page?.currentLocation)
        backTrips += 1
        let trip = backTrips
        goingBack = trip
        backTripWaited = 0
        // Released on every way out, and by the count if the jump never comes back (a load that hangs
        // must not leave Back dead for the rest of the session).
        defer { if goingBack == trip { goingBack = nil } }
        // Its own step, apart from the move's: a newer step of any kind means another move came since.
        let jump = takeStep()
        // Reads while the chapter is still loading come from their own, larger count: a slow load is waited
        // for (gatefold#170), and only one that has died gives the trip up. The veil isn't: at its old
        // limit (`JumpLanding.veilLimit`, 5 s on the clock, or his tap) it lets go and the chapter shows its own loading,
        // never a screen frozen for minutes, while the trip goes on and lands when the load comes in.
        // A move of his meanwhile (a turn, a swipe, a jump) ends the trip quietly: his new page stands.
        let limit = veilLimit()
        Task { [weak self] in
            var budget = JumpLanding.Budget(), beats = 0, letGo = false
            while let self, self.goingBack == trip, !self.isClosed {
                guard self.moves == move, self.steps == jump else {
                    // No jump of it out (none sent yet, or one between re-sends): the landing sees the move
                    // and sends nothing more. Still watched, so a jump already on its way that hangs is
                    // ended here, never left holding Back.
                    guard self.backGoOut == trip else { await self.backBeat(); continue }
                    readerLog.notice("back: trip \(trip, privacy: .public) overtaken by a move of his after \(beats, privacy: .public) beats; ended quietly")
                    self.goingBack = nil
                    self.strayBack = (jump, back)
                    self.host?.abandonVeil(jump: jump)
                    return
                }
                guard budget.take(loading: self.page?.isLoadingChapter == true) else { break }
                self.backTripWaited = budget.waited
                await self.backBeat()
                beats += 1
                // Only while the trip still has reads left (to wait on the load, or plain ones): one about to give
                // up says so instead. On the clock as well as in beats (`JumpLanding.VeilLimit`): a beat stretches
                // under load, so 30 s can come with plain reads still to go.
                if !letGo, budget.waited > 0 || budget.spent < JumpLanding.reads, self.goingBack == trip,
                   limit.reached(beats: beats), self.veilMayLetGo(limit) {
                    letGo = true
                    readerLog.notice("back: trip \(trip, privacy: .public) still on its way after \(beats, privacy: .public) beats (\(limit.heldSeconds, privacy: .public) s\(limit.byTap ? ", his tap" : "", privacy: .public)); the veil lets go, the trip goes on")
                    self.tripsPastTheVeil += 1
                    self.host?.abandonVeil(jump: jump, after: limit.letGo)
                }
            }
            guard let self, self.goingBack == trip, !self.isClosed, self.moves == move, self.steps == jump else { return }
            readerLog.notice("back: trip \(trip, privacy: .public) ran out of reads (\(budget.spent, privacy: .public) read, \(budget.waited, privacy: .public) waiting on the load); Back is free again and says so")
            self.goingBack = nil
            self.strayBack = (jump, back)
            // Its page can be here with only its go still out: then that is his place, and stays kept.
            if !self.backsPageIsHere(back) { self.jumpNeverWent(move) }
            self.hisJumpHangs(asked)
            // Only this trip's own veil, or the one it was about to put up.
            self.host?.abandonVeil(jump: jump)
            // He sees that it didn't go, and one more tap tries again: the pill stays, its way back kept.
            withAnimation(Motion.chrome) {
                self.backGaveUp = true
                self.showJumpBack = self.backLocator != nil
            }
        }
        // The page on screen now: a Back tapped right after a jump comes before Readium's report of it.
        // The pill stays up through the jump and turns into this one's way back when it lands, never
        // taken down under his finger mid-tap (on the Duo a Back taken down and put up again never
        // showed, and going back could not be undone).
        let undo = rememberPlace(at: page?.currentLocation, keepingTheWayBack: true)
        // Not when the trip gave up: the pill keeps pointing at his page (gatefold#170).
        var keepsUndo = true
        // The trip's own way back is the same pill, and it stays where it stood (gatefold#652).
        defer { if keepsUndo { publishBack(undo) } }
        // Sent again until his page is on screen: a web view still loading takes the jump at its file's
        // first page and drops the place inside it (CI's iPad at 8c5f294: Back came back to the chapter's
        // start). Never once he has moved on or the trip was given up.
        // A swipe under the veil (slide mode) is a step of his, not a move: that also ends the re-sends.
        var sends = 0, backLanded = false, backByScreen = false, refused = false
        await veiled(step: jump, from: .back, keepsItsOwnWatch: true) {
            guard let inFile = back.locations.progression, inFile > 0 else {
                // Not over a move of his made while the old page was pictured.
                guard self.goingBack == trip, self.moves == move, self.steps == jump, !self.isClosed else { return }
                self.backGoOut = trip
                self.hisJumpGoes(asked)
                let went = await self.page?.go(to: back) == true
                if self.backGoOut == trip { self.backGoOut = nil }
                refused = !went
                let neverReached = self.targetNeverReached
                self.hisJumpIsBack(asked, went: true, at: back)
                // Refused, a leave's write of it still under way stays called off.
                if !went { self.targetNeverReached = neverReached }
                // Refused, he is still in the file he asked from, and its reports count.
                if !went, self.moves == move { self.moveOfAJumpNeverLanded = move }
                if !went { self.jumpNeverWent(move) }
                return
            }
            backLanded = await JumpLanding.land(
                target: ReadingAnchor(href: back.href.string, progression: inFile, text: nil),
                go: { [weak self] in
                    sends += 1
                    self?.backGoOut = trip
                    self?.hisJumpGoes(asked)
                    let went = await self?.page?.go(to: back) == true
                    if self?.backGoOut == trip { self?.backGoOut = nil }
                    return went
                },
                visible: { [weak self] in await self?.page?.pageRange() },
                reported: { [weak self] in self?.reportOrScreen(back) },
                stillWanted: { [weak self] in self.map { $0.goingBack == trip && $0.moves == move && $0.steps == jump && !$0.isClosed } ?? false },
                loading: { [weak self] in self?.page?.isLoadingChapter == true },
                beat: { [weak self] in await self?.backBeat() })
            // Short of his page it isn't back: Back says so below, and the way back stays.
            if backLanded { self.hisJumpIsBack(asked, went: true, at: back) }
            backByScreen = backLanded && self.readiumBehindScreen(back)
        }
        // Freed by its count: whatever its reports did meanwhile (Readium can report before the jump
        // returns), the place is settled here, once, from what the page shows.
        // Its mark stays until that is done: its report can come while the page is being put back.
        let freed = strayBack?.jump == jump
        defer { if freed, strayBack?.jump == jump { strayBack = nil } }
        // A touch during the hang brought no report: a tap, not a swipe of the page it lands on. And
        // whatever the layout did meanwhile, the place written here is his.
        // Nothing may suspend between the jump coming back and this reset (`JumpLanding.land` returns an
        // overtaken landing with no beat): the late jump's own report would run first, with the swallowed
        // tap still counted, and be kept as a swipe of his (run 42614139141).
        if freed {
            touchesSinceLocation = 0
            dragOwesItsPage = false
            layoutOnly = false
        }
        // His swipe (a step, not a move) came just before Back did, and the watch hasn't seen it: Back's jump took the page
        // off the one he swiped to, so it goes back there (anyhoo#1699).
        if !freed, moves == move, steps != jump, swipedInMove == move, let newest = await swipedPageBackCovers(back),
           moves == move, newestHasLanded, !isClosed, let still = lastLanded, Self.samePage(still, newest) {
            readerLog.notice("back: trip \(trip, privacy: .public) came in just after a swipe of his; page put back")
            keepsUndo = false
            if pendingBack?.jump == undo { pendingBack = nil }
            if goingBack == trip { goingBack = nil }
            return await putBack(to: newest, forMove: move)
        }
        // Overtaken by another move, a Back takes no words: the page is that move's now. One that came
        // back in time is overtaken only by a jump or turn of his (`moves`), or by the swipe above, and simply stops there. A
        // freed one, back after its reads ran out, is overtaken by any newer step or move (a swipe, a turn) and the
        // page is put back where that move left it.
        guard freed ? steps == jump && moves == move : moves == move else {
            guard freed else { return }
            // Readium has moved the page to this trip's place by now. With the newest move landed (one
            // still on its way, a jump or a turn, lands after and wins), the page goes back to where it
            // left it, and that place is kept again: a report meanwhile may have kept this trip's.
            readerLog.notice("back: trip \(trip, privacy: .public) came back after another move; page put back, its words not taken")
            // Nor its pill: the way back stays the one he had (a page he left two moves ago is no way back).
            keepsUndo = false
            if pendingBack?.jump == undo { pendingBack = nil }
            guard newestHasLanded, host?.isTurning != true, !isClosed, let newest = lastLanded else { return }
            return await putBack(to: newest, forMove: moves)
        }
        // Given up (freed by its count) or out of reads, and his page isn't what the page shows: Back didn't
        // go. The pill keeps its way back and says so, and nothing here is taken as his (gatefold#170: the
        // watchdog and the landing count the same reads, so a jump that came back short is freed too).
        let gaveUp = (freed || (!backLanded && (back.locations.progression ?? 0) > 0 && steps == jump))
        if gaveUp, !(await pageShows(back, stillWanted: { [weak self] in self.map { $0.steps == jump && !$0.isClosed } ?? false })) {
            // Read again after the wait: a move of his meanwhile has its own pill, never this trip's words.
            guard steps == jump, freed || moves == move, !isClosed else { return }
            keepsUndo = false
            if pendingBack?.jump == undo { pendingBack = nil }
            jumpNeverWent(move)
            readerLog.notice("back: trip \(trip, privacy: .public) never showed his page; the pill keeps it and says so")
            withAnimation(Motion.chrome) {
                backGaveUp = true
                showJumpBack = backLocator != nil
            }
            // Over before the look at his page: still out, it would turn that page away.
            hisJumpEnds(asked)
            return await awaitedJumpEnded(move, went: false)
        }
        // Short by its reads, or late, but the page shows it: it is back.
        hisJumpIsBack(asked, went: true, at: back)
        // Refused, the page he asked from is his place, and may not be kept yet: a link's first page (#1561).
        if refused { await awaitedJumpEnded(move, went: false) }
        await captureAnchor()
        // The page shows Back's place: Readium still naming its chapter's start is behind, and that start is never his (#1503).
        func placeReached(_ here: Locator) -> Locator {
            let isStart = isReflowable && ContentsIndex.sameResource(here.href.string, back.href.string)
                && (here.locations.progression ?? 1) == 0 && (back.locations.progression ?? 0) > 0
            return isStart ? back : here
        }
        // No move since: it is his Back, late, and its place is kept now (its report may have come first).
        if freed, steps == jump, !isClosed, let here = page?.currentLocation.map(placeReached) {
            // Late, but there: the pill no longer says it didn't go.
            backGaveUp = false
            await locationDidChange(here, hisMove: true)
        }
        // Landed by the screen while Readium's report is still the page he left: his page, as he sees it, is kept here.
        else if !freed, backLanded, backByScreen, steps == jump, !isClosed {
            readerLog.notice("back: trip \(trip, privacy: .public) is on the screen at \(Self.placeTag(back), privacy: .public); Readium's report (\(self.page?.currentLocation.map(Self.placeTag) ?? "none", privacy: .public)) is behind")
            // The words just read on it, when the place he left had none: a place with no words is lost to a new layout.
            let words = back.text.highlight == nil
                ? anchorLocator.flatMap { $0.href == back.href && $0.text.highlight != nil && screenShows($0) ? $0.text : nil } : nil
            await locationDidChange(words.map { text in back.copy(text: { $0 = text }) } ?? back, hisMove: true)
        }
        // Sent more than once: a dropped try's report can have claimed Back's move and been kept, and the landing's own
        // report then read as layout. His page is kept here, once.
        else if !freed, backLanded, sends > 1, steps == jump, !isClosed, let here = page?.currentLocation.map(placeReached) {
            await locationDidChange(here, hisMove: true)
        }
        // Back with only its chapter's start named: checked now, and again should that start be named only later.
        else if !freed, backLanded, steps == jump, !isClosed {
            placeCheckedForMove = move
            if keeper.reflowing == nil { await keepPlaceNeverReported() }
        }
        await awaitedJumpEnded(move)
    }
    /// The page he swiped to, when Back's own page is up over it. Readium names the start of the page it stands on, so the
    /// page is Back's when it holds `back`, or is that chapter's start, named on the way. Any other page is a further swipe
    /// of his, still to be reported.
    private func swipedPageBackCovers(_ back: Locator) async -> Locator? {
        func isBacksStart(_ l: Locator) -> Bool {
            ContentsIndex.sameResource(l.href.string, back.href.string) && (l.locations.progression ?? 0) == 0
        }
        func holds(_ range: VisibleRange, _ l: Locator) -> Bool {
            range.contains(ReadingAnchor(href: l.href.string, progression: l.locations.progression ?? 0, text: nil))
        }
        guard newestHasLanded, let newest = lastLanded, let here = page?.currentLocation, !Self.samePage(here, newest) else { return nil }
        guard let range = await page?.pageRange() else { return Self.samePage(here, back) || isBacksStart(here) ? newest : nil }
        return !holds(range, newest) && (holds(range, back) || isBacksStart(here)) ? newest : nil
    }
    /// The Back trip whose jump is out now (sent, not come back): only such a trip is ended by a move of his.
    @ObservationIgnored private var backGoOut: Int?
    /// Back trips whose veil let go at its limit while the trip went on (tests read it; gatefold#170).
    @ObservationIgnored private(set) var tripsPastTheVeil = 0
    /// Jumps (not Back's trips) whose veil let go at its limit while they were still on their way
    /// (gatefold#173).
    @ObservationIgnored private(set) var jumpsPastTheVeil = 0
    /// Veils let go (his tap, or their limit) after their jump was back, while its page was still being pictured.
    @ObservationIgnored private(set) var veilsLetGoWithTheirJumpBack = 0
    /// Tests: the host's picture of a jump's landed page under its veil (`veiledJump` waits on a chapter still
    /// loading before the veil lifts), which runs after the jump is back; there is no host in a test.
    @ObservationIgnored var landedPageBeingPictured: () async -> Void = {}
    /// Tests: in place of the host's wait for the landed page to stand still (`waitForStillPage`), which a test holds.
    @ObservationIgnored var landedPageStandsStill: (() async -> Void)?
    /// The last Back trip gave up (its chapter never came): the pill says so until he taps it again,
    /// jumps somewhere else, or reads on until the pill goes.
    private(set) var backGaveUp = false
    /// The Back trip under way: a second tap meanwhile is not a second jump.
    @ObservationIgnored private var goingBack: Int?
    @ObservationIgnored private var backTrips = 0
    /// A Back trip freed by its count whose jump hasn't come back yet: its step and its place.
    @ObservationIgnored private var strayBack: (jump: Int, to: Locator)?
    /// That trip's own page, give or take one, or its chapter's start may be the trip landing: no swipe or turn takes it
    /// as where it went. Any other page of the chapter is his (gatefold#63: a swipe there during the hang was undone by
    /// the late Back). `before` is the page he was on. Another jump out past its veil still claims its whole chapter.
    private func mayBeStrayLanding(_ l: Locator, after before: Locator?) -> Bool {
        if let to = strayBack?.to {
            guard to.href == l.href else { return false }
            // Its chapter's start, wherever he was: a late landing names it before the page itself.
            if (l.locations.progression ?? 0) == 0 { return true }
            guard let aim = to.locations.totalProgression else { return true }
            return isOwnPage(l, of: aim, file: to.href.string, after: before, slack: 1)
        }
        return strayJump.map { $0.href == l.href } ?? false
    }
    var isGoingBack: Bool { goingBack != nil }
    /// Reads the Back trip under way (or the last one) has spent waiting on its chapter's load, for a test's
    /// held load to know when the trip has waited past what it may without one.
    @ObservationIgnored private(set) var backTripWaited = 0
    /// One beat of the wait for Back's jump (a sleep, counted as `JumpLanding` counts its reads):
    /// `JumpLanding.reads` of them free Back again.
    @ObservationIgnored var backBeat: () async -> Void = { try? await Task.sleep(for: .milliseconds(200)) }
    /// The clock a veil's limit is read on (`JumpLanding.veilLimit`); tests stretch its beats on their own.
    @ObservationIgnored var veilClock: () -> ContinuousClock.Instant = { .now }
    /// His taps on a jump's veil (`ReaderHostController`): a veil whose watch began before one lets go at once.
    @ObservationIgnored private var veilTaps = 0
    /// A tap of his on a jump's veil: it lets go within a beat onto words or the spinner (over a bare page it holds, and
    /// the host brings up the controls), and the jump goes on behind it.
    func veilTapped() {
        veilTaps += 1
        readerLog.notice("veil: tapped; it lets go onto words or the spinner, the jump goes on")
    }
    /// A veil's limit from now: `JumpLanding.veilLimit` on `veilClock`, or his tap. A UI test's own limit
    /// (`-GatefoldVeilLimitSeconds`) is on the clock only, never reached by a count of beats however slow the runner.
    private func veilLimit() -> JumpLanding.VeilLimit {
        let taps = veilTaps
        let seconds = LaunchOptions.isUITest ? LaunchOptions.veilLimitSeconds : nil
        return JumpLanding.VeilLimit(now: veilClock, limit: seconds.map { .seconds($0) } ?? JumpLanding.veilLimit,
                                     reads: seconds == nil ? JumpLanding.reads : .max,
                                     tapped: { [weak self] in (self?.veilTaps ?? taps) > taps })
    }
    /// Tests: a wait inside a place write, before it maps its position (a busy runner's slow mapper), so
    /// a newer move can be kept while an older one's write is still on its way.
    @ObservationIgnored var placeWriteWait: () async -> Void = {}
    /// Tests: a chapter slow to be read for a place write's position.
    @ObservationIgnored var mappingWait: () async -> Void = {}
    /// How long a place write waits for its position to be mapped before the place is kept without it (anyhoo#240): a
    /// chapter already read maps well within it, so an ordinary turn is still written once.
    @ObservationIgnored var unmappedPlaceWait: Duration = .milliseconds(400)
    /// Tests: a wait inside a landing's record, before it maps its position, so a turn of his can come while
    /// the landing's write is still on its way.
    @ObservationIgnored var landingWriteWait: () async -> Void = {}

    /// `place` is earlier in the chapter of `page` than the page's start: his words are the first on a
    /// page, never before its start, so words there were read on a page he has since left.
    static func lies(_ place: Locator, before page: Locator) -> Bool {
        guard place.href == page.href, let at = place.locations.progression,
              let start = page.locations.progression else { return false }
        return at < start - 0.000_1
    }

    /// The page on screen, when "where he is" names an earlier place in its chapter: a `location` before
    /// the page's start is a place the page has since moved past. A report keeps `location` off such
    /// words (`locationDidChange`), but the page can move before its report comes in, and Back must not
    /// take him to the place he left (gatefold#143: Back took him to his chapter's first page). A page
    /// on screen before `location` (Readium naming a chapter still loading at its start) is the one that
    /// lags, and `location` stands.
    private func lagsBehindThePage() -> Locator? {
        // Mid-reflow or while the open settles, Readium's place is a guess and his held words stand.
        guard keeper.reflowing == nil, !openSettling,
              let location, let shown = page?.currentLocation, Self.lies(location, before: shown),
              let start = shown.locations.progression else { return nil }
        // His words, when the anchor was read on this page: they carry the words, the page's start doesn't.
        if let words = anchorLocator, words.href == shown.href, let w = words.locations.progression, abs(w - start) < 0.000_1 { return words }
        return shown
    }

    /// The place a jump leaves, held until the jump has moved the page: "Back to page" offered while
    /// the old page was still up (3.6 to 8.8 s on a cold Contents jump in build 19) read as a jump that
    /// had already happened. An earlier jump's way back goes down meanwhile; it isn't this jump's.
    private func rememberPlace(at here: Locator? = nil, keepingTheWayBack: Bool = false) -> Int {
        backJumps += 1
        // A page laid out again since his words were read (late columns, before they are put back): his words, never
        // the page the new layout left on screen. Their progression and the page's are places in two layouts, so
        // neither check below can judge them.
        let relaid = here == nil && laidOutSinceWordsRead && keeper.anchor?.text != nil ? (wordsInNewLayout ?? anchorLocator) : nil
        let stale = here == nil && relaid == nil ? lagsBehindThePage() : nil
        // Readium naming a place the screen doesn't show (gatefold#867: an open's move it never heard of left it on the
        // file's start, and Back took him there): the screen's own place.
        let screen = here == nil && relaid == nil && stale == nil ? placeAsShown(naming: location) : nil
        let remembered = here ?? relaid ?? stale ?? screen ?? location
        // No page number: the counted one can still be the page before a jump within the chapter, and
        // Readium's positions aren't his pages. The pill says where it goes in words.
        pendingBack = (backJumps, remembered)
        noteWordsLeft(at: remembered)
        // Where each way back starts, beside the page on screen and the place kept (gatefold#143: a Back
        // saved its chapter's start because the place it remembered was already that start). Tags only.
        let tag: (Locator?) -> String = { $0.map(Self.placeTag) ?? "none" }
        readerLog.notice("back: jump \(self.backJumps, privacy: .public) remembers \(tag(remembered), privacy: .public) (from \(here != nil ? "the page on screen" : relaid != nil ? "his words; the page was laid out again since they were read" : stale != nil ? "the page on screen; where he is lagged at \(tag(self.location))" : screen != nil ? "the screen; Readium named \(tag(self.location))" : "where he is", privacy: .public)); on screen \(tag(self.page?.currentLocation), privacy: .public); kept \(tag(self.app.library.book(self.bookID)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }), privacy: .public)")
        if !keepingTheWayBack { backLocator = nil; backGaveUp = false }
        return backJumps
    }
    @ObservationIgnored private var backJumps = 0
    @ObservationIgnored private var pendingBack: (jump: Int, locator: Locator?)? {
        didSet { if backOnItsWay != (pendingBack != nil) { backOnItsWay = pendingBack != nil } }
    }
    /// A jump of his is on its way to offering the way back (`pendingBack`), so the bar keeps the pill's place.
    private(set) var backOnItsWay = false

    /// The page on screen holds `place`: in its file, and (mid-file) in the page's range. Read a few
    /// times: a jump that has only just come back may not have painted yet.
    private func pageShows(_ place: Locator, reads: Int = JumpLanding.resendEvery, stillWanted: () -> Bool) async -> Bool {
        for _ in 0..<reads {
            if let inFile = place.locations.progression, inFile > 0 {
                if let range = await page?.pageRange(), range.contains(ReadingAnchor(href: place.href.string, progression: inFile, text: nil)) { return true }
            } else if page?.currentLocation?.href == place.href { return true }
            guard stillWanted() else { return false }
            await backBeat()
        }
        return false
    }

    /// Offers the way back once its jump has landed (a veiled jump returns once the new page has
    /// painted), and only for the newest jump: one overtaken by another offers nothing.
    private func publishBack(_ jump: Int?) {
        guard let jump, let pending = pendingBack, pending.jump == jump else {
            if let jump { readerLog.notice("back: jump \(jump, privacy: .public) superseded by \(self.pendingBack?.jump ?? -1, privacy: .public)") }
            return
        }
        pendingBack = nil
        backLocator = pending.locator
        holdJumpBack()
    }

    // MARK: His jumps Readium refuses

    /// How long his jump waits on a Readium that refuses it while busy (`RefusedJumps`): the veil's limit, or a UI test's
    /// own (`-GatefoldVeilLimitSeconds`).
    private var refusedJumpLimit: Duration {
        (LaunchOptions.isUITest ? LaunchOptions.veilLimitSeconds : nil).map { .seconds($0) } ?? JumpLanding.veilLimit
    }

    /// His jump never went: Readium still refused it at its limit, or refused it while idle, or a newer jump of his or
    /// Back took its place. He never left his page, so it puts up no way back. One Readium refused is never a silent
    /// flash: the pill says so, as Back's does when its trip gives up, and one more tap sends it again (`again`).
    private func jumpDidNotGo(_ outcome: RefusedJumps.Outcome, path: RefusedJumpCounts.Path, back: Int?,
                              again: @escaping () async -> Void) {
        if let back, pendingBack?.jump == back { pendingBack = nil }
        guard outcome == .gaveUp || outcome == .refused, !isClosed else { return }
        let why = outcome == .gaveUp ? "still refused at its limit" : "refused with Readium idle"
        readerLog.notice("jump: his \(path.rawValue, privacy: .public) jump never went (\(why, privacy: .public)); the pill says so over a page of words, and a tap tries again")
        // Over a page of words only: given up on while an earlier jump's chapter still loads, the pill said it gave up
        // over a bare page whose spinner said it was still trying (after7, run 47337595533). A move of his first, or the
        // close, means it is no longer the jump he wants, and no pill comes.
        let steps = hisSteps
        let say: @MainActor () -> Void = { [weak self] in
            guard let self, !self.isClosed, self.hisSteps == steps else {
                readerLog.notice("jump: his jump that never went is no longer the one he wants by the time the page settled; no pill")
                return
            }
            self.jumpAgain = again
            withAnimation(Motion.chrome) { self.jumpGaveUp = true }
        }
        guard let page else { return say() }
        page.whenSettled(say)
    }

    /// The pill's tap while it says his jump didn't go: the jump, sent again.
    func tryTheJumpAgain() async {
        guard let again = jumpAgain else { return }
        clearJumpRetry()
        await again()
    }

    private func clearJumpRetry() {
        jumpAgain = nil
        withAnimation(Motion.chrome) { jumpGaveUp = false }
    }

    /// His last jump never went (`jumpDidNotGo`): the pill says so until he taps it or moves.
    private(set) var jumpGaveUp = false
    @ObservationIgnored private var jumpAgain: (() async -> Void)?

    /// The pill is up with the controls down: the way back after a jump, or a jump that didn't go. It waits for an open
    /// slip to go or fold: "landed" stands in the pill's place, and "ahead" slides the page's foot down over it.
    var pillUp: Bool { (slip == nil || slipFolded) && (jumpGaveUp || (showJumpBack && backLocator != nil)) }
    /// The pill has something to say: a way back, or a jump that didn't go.
    var hasPill: Bool { jumpGaveUp || backLocator != nil }
    /// The pill's place in the bar is kept from his jump's start until the pill goes, so the scrubber beside it holds
    /// still: the pill came in once the jump landed, and the scrubber slid out from under a finger already on it, which
    /// read as the book's start (anyhoo probe run 51282489509, a scrub 39 ms after the pill came).
    var backPlaceKept: Bool { hasPill || backOnItsWay }

    /// The pill's tap: his jump that didn't go, sent again, or the way back.
    func pillTapped() async {
        if jumpGaveUp { await tryTheJumpAgain() } else { await goBack() }
    }

    /// UI tests: the refused-jumps probe (`LaunchOptions.probeJumps`), once it is done: "done; target <file>; ends
    /// <path>:<end> ..." with the file its last jump goes to and how each jump of his ended at the host.
    private(set) var jumpProbe = ""
    @ObservationIgnored private var jumpProbeRan = false
    /// UI tests: his scrubber jumps so far, made by the probe or by his finger: "targets <file> ...; ends <path>:<end>
    /// ...", with each jump's file as it was made and how each jump of his (and each turn that waited) ended at the host.
    private(set) var hisJumpsProbe = ""
    @ObservationIgnored private var hisJumpTargets: [String] = []
    /// UI tests: his jumps by place made so far, counted as each begins, sent or not (`LaunchOptions.readiumBusyForJump`).
    @ObservationIgnored private(set) var hisJumpsMadeForTest = 0

    /// UI tests: a move of his ended at the host (`probeEnds`): the probe says so. A turn's end can come after the last
    /// jump of his is back (run 47470525502: the deferred swipe's turn went 1 ms after its scrub came back), and only a
    /// jump made or back refreshed the probe, so the test never read that end.
    func hisMoveEndedForProbe() { noteHisJumpForProbe(nil) }

    /// A jump of his made (`target`), or back (`nil`): the probe says so.
    /// Each target as "<file>@<progression in the file>", so a test tells two jumps into one chapter apart.
    private func noteHisJumpForProbe(_ target: Locator?) {
        if let target {
            let file = target.href.string.split(separator: "/").last.map(String.init) ?? target.href.string
            hisJumpTargets.append(String(format: "%@@%.5f", file, target.locations.progression ?? 0))
        }
        hisJumpsProbe = "targets \(hisJumpTargets.joined(separator: " ")); ends \(host?.probeEnds.joined(separator: " ") ?? "")"
    }

    /// UI tests: makes the probe's steps once the opened page shows, each at its time from now and without waiting for
    /// the one before, with chapters served late from now on (`LaunchOptions.slowChapterSeconds`).
    private func runJumpProbe() {
        // "<what>@<seconds>", or "<what>@held": sent once the jump before it has its own chapter served late, so
        // Readium is busy loading it (`-GatefoldSlowChapterSeconds`), whatever the runner's speed (App run 47455350788:
        // the third of "@0,@1.0,@1.6" met an idle Readium, and the arm that needs it refused had nothing to give up).
        let steps = (LaunchOptions.probeJumps ?? "").split(separator: ",").compactMap { step -> (what: String, at: Double?)? in
            let parts = step.split(separator: "@")
            guard parts.count == 2 else { return nil }
            if parts[1] == "held" { return (String(parts[0]), nil) }
            guard let at = Double(parts[1]) else { return nil }
            return (String(parts[0]), at)
        }
        Task { [weak self] in
            // The open's kept chapter, asked for as the cover lifts, launches before the first step: a new web view
            // asked for just before the jump's takes the page process WebKit keeps warm, and the jump's page waited 6 s
            // on CI for a cold one, past the turn's limit (gatefold#1280: all 5 gave-ups had the ask 18 to 80 ms before
            // the jump).
            let launching = ContinuousClock.now
            while let self, !self.isClosed, !self.coverLifted || self.host?.keptChapterLaunching == true,
                  ContinuousClock.now - launching < .seconds(30) {
                try? await Task.sleep(for: .milliseconds(20))
            }
            readerLog.notice("probe: the kept chapter's launch waited \(Self.ms(since: launching), privacy: .public) ms")
            let began = ContinuousClock.now
            var made: [Task<Void, Never>] = []
            var target: String?
            var heldBeforeLast = BookOpener.slowChaptersHeld
            for step in steps {
                if let at = step.at {
                    try? await Task.sleep(until: began + .milliseconds(Int(at * 1000)))
                } else {
                    let waited = ContinuousClock.now
                    // Its jump's own chapter: the open's kept one, held a few ms after its launch, isn't it (gatefold#1308).
                    let held = await BookOpener.slowChapterHeld(after: heldBeforeLast, of: target, limit: .seconds(30))
                    readerLog.notice("probe: \(held ? "a chapter held" : "no chapter held within 30 s", privacy: .public) (\(target ?? "any", privacy: .public)), \(Self.ms(since: waited), privacy: .public) ms on")
                }
                guard let self, !self.isClosed else { return }
                heldBeforeLast = BookOpener.slowChaptersHeld
                if step.what == "turn" {
                    target = nil
                    readerLog.notice("probe: a turn forward at \(Self.ms(since: began), privacy: .public) ms")
                    self.host?.turn(forward: true)
                } else if let to = Double(step.what) {
                    target = await self.publication.locate(progression: to)?.href.string
                    readerLog.notice("probe: a scrubber jump to \(to, privacy: .public) at \(Self.ms(since: began), privacy: .public) ms, into \(target ?? "nothing", privacy: .public)")
                    made.append(Task { [weak self] in
                        let sent = ContinuousClock.now
                        await self?.go(toProgression: to, rememberBack: true)
                        readerLog.notice("probe: the jump to \(to, privacy: .public) is back after \(Self.ms(since: sent), privacy: .public) ms")
                    })
                }
            }
            for jump in made { await jump.value }
            guard let self else { return }
            self.jumpProbe = "done; target \(target ?? "none"); ends \(self.host?.probeEnds.joined(separator: " ") ?? ""); by reload \(self.host?.jumpedByReloadForTest ?? "none")"
        }
    }

    // MARK: Bookmarks

    func toggleBookmark() async {
        guard let page, let (anchor, _) = await page.currentAnchor(), let visible = await page.visibleRange() else { return }
        // His page from the screen, not from Readium's place when it names another (gatefold#1177): Readium can name the
        // chapter's start under his page until his next move, and a range from there held every bookmark before his
        // page, so his tap removed them, unseen, and marked nothing. The same rule as the stand-in's (`placeAsShown`).
        var onHisPage: ClosedRange<Double>? = visible.start ... max(visible.start, anchor.progression + 0.0001)
        // A fixed-layout page is its whole file, and a pair's web view holds neither page's file by name.
        if isReflowable, let screen = page.screenNow() {
            let inFile = ScreenPageGeometry.document(screen.path, isChapter: visible.href), end = anchor.progression + 0.0001
            if let down = screen.down {
                onHisPage = down.rangeShown(named: visible.start, end: end, inShownFile: inFile)
            } else {
                onHisPage = ScreenPageGeometry.rangeShown(
                    named: visible.start, end: end, inShownFile: inFile,
                    scrollWidth: screen.scrollWidth, scrollLeft: screen.scrollLeft, viewportWidth: screen.viewportWidth,
                    runsDown: pageTurn == .scroll)
            }
        }
        guard let onHisPage else {
            readerLog.notice("bookmark: the screen shows another file than Readium names; nothing marked or removed")
            return
        }
        let change = bookmarks.toggle(
            at: anchor,
            // Without the other page of a pair: its bookmark lights no ribbon here, so his tap would remove it unseen.
            visible: VisibleRange(href: visible.href, start: onHisPage.lowerBound, end: onHisPage.upperBound, text: visible.text),
            title: chapterTitle ?? title,
            totalProgression: totalProgression
        )
        saveBookmarks()
        withAnimation(.spring(duration: 0.3, bounce: 0.35)) { isBookmarked = change == .added }
    }

    func removeBookmark(_ id: UUID) {
        bookmarks.remove(id)
        saveBookmarks()
        Task { refreshBookmarkState(await page?.visibleRange()) }
    }

    private func saveBookmarks() {
        let list = bookmarks
        app.library.update(bookID) { $0.bookmarks = list }
    }

    /// For UI tests: the words on screen, as of the last settled page. While the reopen picture covers
    /// the page the screen shows the picture, not the web view laying out under it, so nothing is
    /// reported until the live page takes its place (CI's reviewer check hashed the page under a
    /// picture that stayed up 24 s on a slow runner, and called a correct reopen a miss). The opening cover is
    /// the same: the page beneath reports its words while the cover still hides them, so none are reported
    /// until the page is ready and the cover lifting (gatefold#374: a test read words held under a cover kept up
    /// for its launch jump, judged them settled, and tapped the cover's edge, which brings up the controls).
    var visibleTextProbe: String { pageReady ? pageWordsProbe : "" }
    /// The words of the page beneath, whether or not the opening cover still hides them.
    private var pageWordsProbe = ""
    /// How many characters of words the page beneath has reported, cover or not, so a test can show the words were
    /// there to leak while the cover stayed up (gatefold#374). A count, never the words.
    var wordsBeneathProbe: String { pageWordsProbe.isEmpty ? "" : String(pageWordsProbe.count) }
    /// The words of a page shown before its location is reported (a restore that left it unsettled).
    func probeShownPage(_ text: String) {
        guard LaunchOptions.isUITest, reopenPicture == nil, !isClosed else { return }
        // A bare page shows no words, whatever a read begun before it went bare brings (`ReaderHostController.updateSign`).
        pageWordsProbe = host?.showsBarePage == true ? "" : String(text.prefix(2400))
    }

    /// For UI tests: the words of the place his last move saved, so a test can tell a word's tail the
    /// place skipped (`ReaderJS.anchor`) from a page that skipped his place (`ReopenMatch`).
    private(set) var savedWordsProbe = ""
    /// UI tests: the file and the progression in it of the place last written by a move of his (no words), or
    /// the place the reader opened on until one is.
    private(set) var savedPlaceProbe = ""
    /// UI tests: the same for the page Readium last reported, written or not, or the page shown when it named another.
    private(set) var shownPlaceProbe = ""
    /// UI tests: "counted" once an ahead slip is up showing counted screen pages (gatefold#314).
    var aheadCountProbe: String { slipKind == .ahead && slip != nil && aheadSlipParts != nil ? (aheadPagesCounted ? "counted" : "estimated") : "" }
    private static func probeTag(_ l: Locator) -> String {
        (l.href.string.split(separator: "/").last.map(String.init) ?? "") + String(format: "@%.5f", l.locations.progression ?? -1)
    }

    /// UI tests: the web view's count of the columns on screen, measured with each new look at the page
    /// (`ReaderJS.columns`), with the layout's own count after it.
    private(set) var columnsProbe = ""
    /// Each measure's turn: only the newest look writes the probe, so an older one finishing late never
    /// overwrites it.
    private var columnsLook = 0

    /// The page on screen read again with no report of it: its words, and whether a bookmark marks it (a brush's
    /// laid-back page, `ReaderHostController.remeasureLaidBack`).
    func remeasureShownPage() async {
        guard !isClosed else { return }
        refreshBookmarkState(await page?.visibleRange())
    }

    private func refreshBookmarkState(_ visible: VisibleRange?) {
        if let text = visible?.text { probeShownPage(text) }
        if LaunchOptions.columnsProbe, reopenPicture == nil, visible != nil {
            columnsLook += 1
            let look = columnsLook
            Task { [weak self] in
                guard let self else { return }
                let measure = await self.page?.columnMeasure()
                guard look == self.columnsLook else { return }
                // No measure is no answer: the probe empties rather than keep an older page's count.
                self.columnsProbe = measure.map { "\($0) layout \(self.layout.columns == .two ? 2 : 1)" } ?? ""
            }
        }
        guard let location else { return }
        let here = location.href.string
        let p = location.locations.progression ?? 0
        // A bookmark marks this page when its anchor sits between this page's start and the next's.
        let marked = bookmarks.items.contains { mark in
            mark.anchor.href == here && abs(mark.anchor.progression - p) < 0.0005
                || (visible?.text.map { text in mark.anchor.text.map { text.contains($0) } ?? false } ?? false)
        }
        if marked != isBookmarked {
            withAnimation(.spring(duration: 0.3, bounce: 0.35)) { isBookmarked = marked }
        }
    }

    // MARK: Preferences

    func setPreferences(_ change: (inout ReaderPreferences) -> Void) {
        let before = preferences
        app.preferences.update(bookID, change)
        let after = preferences
        let reflows = before.font != after.font || before.fontScale != after.fontScale
            || before.lineSpacing != after.lineSpacing || before.margins != after.margins
            || before.justify != after.justify || (before.pageTurn == .scroll) != (after.pageTurn == .scroll)
        if reflows { pendingReflowReason = .typography }
        // Page furniture is drawn over the page, not in it: the web view never hears of it.
        var bare = after
        bare.showsPageNumbers = before.showsPageNumbers
        bare.showsPositionLabel = before.showsPositionLabel
        bare.showsPagesLeft = before.showsPagesLeft
        guard bare != before else { return }
        applyPreferences(reflow: reflows)
    }

    func useAsDefault() {
        app.preferences.useAsDefault(from: bookID)
    }

    func applyPreferences(reflow: Bool) {
        let prefs = preferences
        var epub = Self.epubPreferences(prefs, theme: theme, columns: layout.columns, viewWidth: layout.pageFrame.width,
                                        language: Self.hyphenationLanguage(publication), fixedLayout: publication.metadata.layout == .fixed)
        let band = Self.marginBand(columns: layout.columns, viewWidth: layout.pageFrame.width)
        let basis = MarginsBasis(choice: prefs.margins, columns: layout.columns, band: band)
        epub.pageMargins = Self.pageMargins(fresh: epub.pageMargins, applied: appliedPageMargins, laidFor: marginsBasis, now: basis)
        if let host {
            host.apply(epub, columns: layout.columns == .two ? 2 : 1, reflow: reflow)
            marginsLaidFor = band
            appliedPageMargins = epub.pageMargins
            marginsBasis = basis
        }
        host?.disablePanningIfNeeded()
    }

    /// Tabletop's half-height page keeps no more than the Normal side margins.
    /// WebKit hyphenates only text that says its language, and many Gutenberg chapters don't: the
    /// book's own language, or English, goes on the page so justified lines break words, not gaps.
    static func hyphenationLanguage(_ publication: Publication) -> Language {
        publication.metadata.language ?? Language(code: .bcp47("en"))
    }

    static func epubPreferences(_ prefs: ReaderPreferences, theme: ReaderTheme, columns: GatefoldCore.ColumnCount, viewWidth: CGFloat, language: Language? = nil, fixedLayout: Bool = false) -> EPUBPreferences {
        // Each choice keeps a share of the page's width (Classic Apple Books' measure on an iPad page),
        // a spread's pages included.
        let choice: PageMargins = prefs.margins
        let view = Double(viewWidth)
        let page: Double = columns == .two ? view / 2 : view
        let margins: Double = choice.readiumFactor(pageWidth: page, viewWidth: view)
        return EPUBPreferences(
            backgroundColor: ReadiumNavigator.Color(hex: ThemePalette.hexString(theme.palette.background)),
            columnCount: columns == .two ? .two : .one,
            fontFamily: prefs.font.cssFamily.map { FontFamily(rawValue: $0) },
            fontSize: prefs.fontScale,
            // Gutenberg justifies its own text; without hyphenation the narrow page opens rivers.
            // ReadiumCSS applies hyphens only in its advanced mode, which on its own changes nothing
            // else (every other user setting stays nil unless chosen).
            hyphens: true,
            language: language,
            lineHeight: prefs.lineHeight,
            // Facing pages give their width to the line, not the margins (the spine is margin enough),
            // so each page keeps a book's measure.
            pageMargins: margins,
            publisherStyles: false,
            scroll: prefs.pageTurn == .scroll,
            // Gatefold lays a reflowable book's spread out itself, in one page's columns. Readium's own spread
            // (`.auto`, its default) pairs only fixed-layout pages, yet flipping it on a turn of the iPad threw
            // the page away and loaded the chapter again: 6 s and more behind a frozen leaf, a right page blank,
            // and on the way back the chapter's first page before his (gatefold#302). Never, so the page lays
            // itself out again in place.
            spread: fixedLayout ? nil : .never,
            // Off is ragged, never the book's own: a Gutenberg book justifies itself, so Off showed a justified page.
            textAlign: prefs.justify ? .justify : .start,
            textColor: ReadiumNavigator.Color(hex: ThemePalette.hexString(theme.palette.text)),
            theme: theme.palette.isDark ? .dark : .light
        )
    }
}
