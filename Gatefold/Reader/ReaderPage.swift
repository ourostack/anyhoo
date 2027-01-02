import CoreGraphics
import GatefoldCore
import ReadiumShared

/// Who took the page to the one Readium now names (`whoBroughtThePage`).
enum PageBringer { case hisHand, layout, unknown }

/// How a late look for his words ended.
enum LateLookEnd: Equatable {
    case judged
    /// His hand had the page before his words were known to be on the screen; his drags after `since` say whose page it is.
    case leftToHisHand(since: Int)
    /// The chapter was still loading, and a page under a load shows nothing of its screen.
    case chapterLoading
    /// The page never answered.
    case unanswered
}

/// What the reader model asks of the page on screen. `ReaderHostController` is the real one;
/// unit tests drive the model's landing, settling and sync bookkeeping through a scripted one.
@MainActor
protocol ReaderPage: AnyObject {
    /// Where the navigator is (the page boundary Readium reports).
    var currentLocation: Locator? { get }
    /// The files of the page in view: two for facing pages of a fixed layout, which `currentLocation` names by the first.
    var filesInView: [String] { get }
    /// A page turn is animating: he chose it, though it hasn't landed yet.
    var isTurning: Bool { get }
    @discardableResult func go(to locator: Locator) async -> Bool
    /// The jump on its way, sent again to a corrected place (a Contents jump's chapter, at the place it was measured
    /// at): the same jump, not a newer one of his.
    @discardableResult func go(correcting locator: Locator) async -> Bool
    /// His hand moves the page now: a drag, a turn, or a slide's swipe and its coasting. The screen is then a page on its
    /// way, never his place.
    var isUnderHisHand: Bool { get }
    /// His finger has left with the app: a scroll still coasting stops where it is, and a slide's page is put where it was going.
    func comeToRestNow()
    /// As `isUnderHisHand`, but not for a finger that only rests on the page.
    var isMovingUnderHisHand: Bool { get }
    /// A page is about to be named: a slide's drag that has sprung back by now is told to the model first.
    func judgeADragAtRest()
    /// As `isUnderHisHand`, and for a finger resting on a page he can see, in every page style.
    var hisHandHoldsThePage: Bool { get }
    /// How the last `wordsOnScreen` ended.
    var lookEnd: LateLookEnd { get }
    /// False in vertical text, whose words can be on the screen and not be read there (#1709): such a page is neither his
    /// words lost nor a picture.
    var canReadItsWords: Bool { get }
    /// Where pages turn, the scroll view stands part way from one to the next: the words read first are at its left edge,
    /// and can be half way through the page he is leaving.
    var isBetweenPages: Bool { get }
    /// The number of his last drag in slide or Scroll, to ask `hisHandMovedThePage` about those after it.
    var dragMark: Int { get }
    /// `dragMark` for a look that starts now: a drag still under way counts as one after it.
    var dragMarkForALook: Int { get }
    /// The page's words are about to be read as his place: called once they are, it counts his drags from there.
    /// `newWords`: false when the words he already had are still on it.
    func hisPlaceIsBeingRead() -> (@MainActor (_ newWords: Bool) -> Void)?
    /// His drags left the page where his hand found it: a page elsewhere on the screen is a layout's.
    var hisDragsSprangBack: Bool { get }
    /// The page he swiped to is his place from here: `hisDragsSprangBack` asks of his drags since.
    func hisSwipeIsSaved()
    /// Readium names another page than the last: whether his hand took the page there since one of his was last named, or a
    /// layout did. `hisDragIsUnreported`: a drag of his has had no page named since.
    func whoBroughtThePage(hisDragIsUnreported: Bool) -> PageBringer
    /// His place is the page on the screen, however it came to be: `whoBroughtThePage` asks of his hand from here on.
    func hisPlaceStandsHere()
    /// A reflow has ended: what moved the page while it ran was the layout, but for a drag of his begun meanwhile
    /// (`hisDragIsUnreported`), whose page is still to be named. `hisWordsAreOnIt`: false when his hand had the page before
    /// his words were known to be on it: where it stands, but for his own way, is then the layout's.
    func reflowPlacedThePage(hisDragIsUnreported: Bool, hisWordsAreOnIt: Bool)
    /// The page on the screen is one a layout brought since a page of his was last named, and his hand has gone nowhere since.
    var aLayoutBroughtThePage: Bool { get }
    /// How far his hand has moved the page since then, back being less than nothing; 0 when too little to bring another place.
    var wayHisHandTookThePage: Double { get }
    /// His drag left him where it began, though a page can have been named on its way: what moves the page next isn't its rest.
    func hisDragCameToNothing()
    /// Waits until his hand is off the page and it rests: whether a drag of his since `mark` left it elsewhere.
    func hisHandMovedThePage(since mark: Int, stillWanted: @escaping @MainActor () -> Bool) async -> Bool
    /// A leaf of his is up, or laid back with the page beneath it still in the web view: the page he lifted it from. The
    /// web view then shows the page beneath, which is not his until the turn lands.
    var leafUp: LeafUp? { get }
    /// The chapter on its way is still loading (Readium's spinner up, or a web view still loading): a jump
    /// there is waited for, not given up on.
    var isLoadingChapter: Bool { get }
    /// Readium's loading sign is up in place of the page: there are no words yet to scroll.
    var showsLoadingSign: Bool { get }
    /// The name of the page's file while it says it didn't load, with no words to scroll.
    var fileThatDidntLoad: String? { get }
    func go(to link: ReadiumShared.Link) async
    /// A jump of his (`ReaderHostController.go(his:)`): sent, and if Readium refuses it while its navigator is busy, held
    /// and sent again once it is idle, within `limit`. How it ended.
    func go(his locator: Locator, path: RefusedJumpCounts.Path, limit: Duration) async -> RefusedJumps.Outcome
    func go(his link: ReadiumShared.Link, path: RefusedJumpCounts.Path, limit: Duration) async -> RefusedJumps.Outcome
    /// A jump of his is held for Readium, which has refused it so far: the page hasn't moved for it.
    var holdsHisJump: Bool { get }
    /// A move of his, or the book closing: a jump of his still held is dropped, never sent after it.
    func dropHeldJump(_ why: RefusedJumps.Drop)
    /// Calls `then` once the page shows words with no veil, no loading sign and no jump on its way: at once if it does
    /// now. A jump that gave up says so only then (`ReaderModel.jumpDidNotGo`).
    func whenSettled(_ then: @escaping @MainActor () -> Void)
    /// The screen the web view shows, read off its own scroll view at once, with no script (gatefold#866, #867): the
    /// file's path and where the screen sits in it. Nil while nothing can be read so (no web view in view, a load or a
    /// reflow under way, a right-to-left book).
    func screenNow() -> ScreenNow?
    /// Whether the page's own script sees itself where the screen shows it, given half a second to: WebKit can tell it of a
    /// move late, and the words it reads until then can be the page before's.
    func seesItselfOnScreen() async -> Bool
    /// `screenNow` once the web view's scroll view has its document's length, waited for within a limit: a handed-on or
    /// reused web view's scroll view can keep the size of the page it held before (gatefold#1097). Nil as `screenNow` is.
    func screenWhenSized(within limit: Duration?) async -> ScreenNow?
    /// The scroll view as it is now, whether or not it has been found to have its document's length: only to tell that
    /// a screen read on this document before has changed since (`ReaderModel.laidOutSinceWordsRead`), never as his place.
    func screenAsItIs() -> ScreenNow?
    /// Puts the web view's scroll view on the spread `place` is on, and waits on the scroll view's own offset (KVO), not
    /// the page's script or Readium, until it shows it (gatefold#793: after a catch-up landing the script, Readium and the
    /// place all named the settle's spread while the scroll view stayed a spread back). True once it does, at once when it
    /// already did; false at its deadline. Down a chapter with `from`, how far down it was when `place` was read, it is left
    /// alone, and the answer is false, once it has moved from there: he has scrolled since.
    func bringScreen(to place: Locator, from: Double?) async -> Bool
    /// An open's cover has lifted with no restore under it, the open having put the page on its place itself: Readium's
    /// place is checked against the page as shown, and the page stands in and is asked to report again when Readium names
    /// another (#860's stand-in, as at a restore's lift).
    func checkReadiumAtOpenLift() async
    /// What's on screen now: the resource, its progression range and the visible text.
    func visibleRange() async -> VisibleRange?
    /// Waits until Readium has shown the spread in view (`SpreadLoadEvent.shown`), which it does only after its own
    /// move to the place the spread opens at, at most `limit`; whether it did.
    func untilSpreadShown(within limit: Duration) async -> Bool
    /// The page on screen, start and end from one live read, in the document it names (a jump's landing).
    func pageRange() async -> VisibleRange?
    /// Where `quote` is in the resource on screen, as a progression; nil when it isn't there.
    func progression(of quote: String) async -> Double?
    /// Every place `quote` starts at in the resource on screen, in order; nil when the page doesn't answer or is loading.
    func progressions(of quote: String) async -> [Double]?
    /// Where the element `id` starts in the resource on screen, as a progression, once the resource is
    /// laid out; nil when it isn't there or the layout isn't done.
    func progression(ofFragment id: String) async -> Double?
    /// Where a place he picked is in the page as laid out now, of several the one nearest `near`; nil when it can't be read yet.
    func place(of picked: PickedWhat, near: Double) async -> PickedFound?
    /// Whether the page on screen is laid out in the reader's columns, at its width; nil when it doesn't answer.
    func inItsColumns() async -> Bool?
    /// The layout is two pages side by side.
    var showsTwoPages: Bool { get }
    /// The first words on the page the reader is on.
    func currentAnchor() async -> (ReadingAnchor, Locator)?
    /// The same words, read only: nothing on screen (the running head) takes them up.
    func wordsOnPage() async -> Locator?
    /// The page on screen has loaded, and its document has a picture and no words: a book's cover.
    func pageIsWordless() async -> Bool
    /// The page is up: the reader makes sure a key reaches it (`ReaderHostController.keepKeys`).
    func keepKeys()
    /// The first words on the page beneath a turn that has just moved, at that page's own start (`ReaderHostController`).
    func wordsBeneath(chapters: [String]) async -> Locator?
    /// Starts loading `locator`'s page out of sight, so a jump there later is quick.
    func prepareStandby(at locator: Locator)
    func dropStandby()
    /// Shows the page `prepareStandby` loaded for `locator`; false when there is none.
    func promoteStandby(for locator: Locator) async -> Bool
    /// As `promoteStandby(for:)`, dropping the page unswapped once loaded if `stillWanted` says a newer move took over.
    func promoteStandby(for locator: Locator, stillWanted: @escaping () -> Bool) async -> Bool
    /// The chapter on screen and where the screen is in its columns, for page numbers.
    func screenGeometry() async -> (href: String, geometry: ScreenPageGeometry)?
    /// True once the page in view has what its layout is laid out from: its load, its stylesheets and its fonts
    /// (`ReaderJS.layoutSettled`); false at `limit`, or when it can't be asked.
    func layoutSettled(within limit: Duration) async -> Bool
    /// Lays `hrefs` out out of sight, one by one, at the page's layout, and hands back each one's columns;
    /// `finished` once the count has ended by itself (not when stopped).
    func countPages(_ hrefs: [String], record: @escaping @MainActor (String, Int) -> Void, finished: @escaping @MainActor () -> Void)
    func stopCounting()
    /// Puts `anchor`'s words back on his page if a late layout moved them: a spread's left page, or the one page
    /// on screen; `stillWanted` turns false once the reader has moved or the page is gone. `placing`: the layout a
    /// restore placed his words in has only now landed, so the look may do the restore's placing (a column break at
    /// his words) the way a reopen at this size would. Returns the page on screen after a move, nil when nothing moved.
    func keepWordsOnPage(_ anchor: ReadingAnchor, placing: Bool, stillWanted: @escaping @MainActor () -> Bool) async -> VisibleRange?
    /// After moves judged from the page's script: `anchor`'s words on the spread the web view's scroll view shows. Put
    /// back in the page as it is laid out now when the script finds them gone, then the scroll view brought to them
    /// (`bringScreen`), at once when it already shows them. The page as read then: it holds his words, or the put-back
    /// failed and the caller decides how long to try again. Nil from a page with no screen of its own to bring.
    func wordsOnScreen(_ anchor: ReadingAnchor, stillWanted: @escaping @MainActor () -> Bool) async -> VisibleRange?
    /// A jump's landing put on the spread a restore of its place would show (`SpreadSettler`, `.restore`). True when
    /// its moves put the words at the top of the left page (a column break at them), so the page's first words begin
    /// with them from then on (gatefold#562).
    @discardableResult
    func settleLanding(_ anchor: ReadingAnchor, stillWanted: @escaping @MainActor () -> Bool) async -> Bool
    /// A standby swap retired the page an open reflow was laying out: that reflow's cover, retries and
    /// generation end with it (the model ends its own side, `keeper` and the reflow's notes).
    func endReflowForSwap()
    /// UI tests: the web view's own count of the text columns on screen (`ReaderJS.columns`).
    func columnMeasure() async -> String?
    /// The span of `named`'s chapter on screen, read natively (the web view's scroll position), so it
    /// answers while the page's scripts wait on a stalled restore; nil when it can't be read (gatefold#346).
    func spanOnScreenNow(of named: Locator) -> ClosedRange<Double>?
    /// The landing guard's move (gatefold#780): a picture of the page as it is goes over it, so putting him back is one
    /// change. False when none could be held (the move is then seen).
    func holdLandingPicture() -> Bool
    /// The landing guard's picture goes: faded onto the page once it has painted if `landed`, at once otherwise.
    func releaseLandingPicture(landed: Bool, current: @escaping @MainActor () -> Bool) async
}

extension ReaderPage {
    @discardableResult func go(correcting locator: Locator) async -> Bool { await go(to: locator) }
    func go(his locator: Locator, path: RefusedJumpCounts.Path, limit: Duration) async -> RefusedJumps.Outcome {
        await go(to: locator) ? .taken : .refused
    }
    func go(his link: ReadiumShared.Link, path: RefusedJumpCounts.Path, limit: Duration) async -> RefusedJumps.Outcome {
        await go(to: link)
        return .taken
    }
    var holdsHisJump: Bool { false }
    var canReadItsWords: Bool { true }
    var isBetweenPages: Bool { false }
    func dropHeldJump(_ why: RefusedJumps.Drop) {}
    func whenSettled(_ then: @escaping @MainActor () -> Void) { then() }
    func keepKeys() {}
    func pageIsWordless() async -> Bool { false }
    func keepWordsOnPage(_ anchor: ReadingAnchor, placing: Bool, stillWanted: @escaping @MainActor () -> Bool) async -> VisibleRange? { nil }
    func wordsOnScreen(_ anchor: ReadingAnchor, stillWanted: @escaping @MainActor () -> Bool) async -> VisibleRange? { nil }
    func settleLanding(_ anchor: ReadingAnchor, stillWanted: @escaping @MainActor () -> Bool) async -> Bool { false }
    var isLoadingChapter: Bool { false }
    var isUnderHisHand: Bool { false }
    func comeToRestNow() {}
    var isMovingUnderHisHand: Bool { false }
    func judgeADragAtRest() {}
    var hisHandHoldsThePage: Bool { isUnderHisHand }
    var lookEnd: LateLookEnd { .judged }
    var dragMark: Int { 0 }
    var dragMarkForALook: Int { dragMark }
    func hisPlaceIsBeingRead() -> (@MainActor (_ newWords: Bool) -> Void)? { nil }
    var hisDragsSprangBack: Bool { false }
    func hisSwipeIsSaved() {}
    func whoBroughtThePage(hisDragIsUnreported: Bool) -> PageBringer { .unknown }
    func hisPlaceStandsHere() {}
    func reflowPlacedThePage(hisDragIsUnreported: Bool, hisWordsAreOnIt: Bool) {}
    var aLayoutBroughtThePage: Bool { false }
    var wayHisHandTookThePage: Double { 0 }
    func hisDragCameToNothing() {}
    func hisHandMovedThePage(since mark: Int, stillWanted: @escaping @MainActor () -> Bool) async -> Bool { true }
    var leafUp: LeafUp? { nil }
    var showsLoadingSign: Bool { false }
    var fileThatDidntLoad: String? { nil }
    var isTurning: Bool { false }
    var filesInView: [String] { currentLocation.map { [$0.href.string] } ?? [] }
    func wordsOnPage() async -> Locator? { await currentAnchor()?.1 }
    func wordsBeneath(chapters: [String]) async -> Locator? { await currentAnchor()?.1 }
    func prepareStandby(at locator: Locator) {}
    func dropStandby() {}
    func promoteStandby(for locator: Locator) async -> Bool { false }
    func promoteStandby(for locator: Locator, stillWanted: @escaping () -> Bool) async -> Bool {
        guard stillWanted() else { return false }
        return await promoteStandby(for: locator)
    }
    func screenGeometry() async -> (href: String, geometry: ScreenPageGeometry)? { nil }
    func layoutSettled(within limit: Duration) async -> Bool { true }
    func screenNow() -> ScreenNow? { nil }
    func screenWhenSized(within limit: Duration?) async -> ScreenNow? { screenNow() }
    func screenAsItIs() -> ScreenNow? { screenNow() }
    func seesItselfOnScreen() async -> Bool { true }
    func bringScreen(to place: Locator, from: Double?) async -> Bool { true }
    func bringScreen(to place: Locator) async -> Bool { await bringScreen(to: place, from: nil) }
    func checkReadiumAtOpenLift() async {}
    func pageRange() async -> VisibleRange? { await visibleRange() }
    func progression(ofFragment id: String) async -> Double? { nil }
    func place(of picked: PickedWhat, near: Double) async -> PickedFound? { nil }
    func progressions(of quote: String) async -> [Double]? { nil }
    func inItsColumns() async -> Bool? { nil }
    var showsTwoPages: Bool { false }
    func untilSpreadShown(within limit: Duration) async -> Bool { true }
    func countPages(_ hrefs: [String], record: @escaping @MainActor (String, Int) -> Void, finished: @escaping @MainActor () -> Void) {}
    func stopCounting() {}
    func endReflowForSwap() {}
    func columnMeasure() async -> String? { nil }
    func spanOnScreenNow(of named: Locator) -> ClosedRange<Double>? { nil }
    func holdLandingPicture() -> Bool { false }
    func releaseLandingPicture(landed: Bool, current: @escaping @MainActor () -> Bool) async {}
}

/// A leaf of his that is up (`ReaderPage.leafUp`).
struct LeafUp: Equatable {
    /// The screen as he lifted the leaf; nil when it couldn't be read, and once the leaf is laid back.
    var screen: ScreenNow?
}

/// The leaf his hand lifted, from its lift until its turn lands or, laid back, until the web view is on its page again.
/// Until then the web view can show the page beneath, so nothing may be read off the screen as his page.
struct LeafLift {
    private(set) var up: LeafUp?
    /// Where the web view's scroll view was as the leaf was lifted: where a laid-back page comes back to.
    private(set) var scrollX: CGFloat?
    private var layingBack = false
    private var liftedWhileLayingBack = false

    /// He lifts a leaf. While the one before is laying back, the screen may still be the page beneath that one: it isn't
    /// read, and the page to come back to is still the first leaf's.
    mutating func begin(screen: @autoclosure () -> ScreenNow?, scrollX x: @autoclosure () -> CGFloat?) {
        if !layingBack {
            up = LeafUp(screen: screen())
            scrollX = x()
        }
        liftedWhileLayingBack = layingBack
        layingBack = false
    }

    /// The turn was refused (no page there), and nothing moved. True when the leaf before was still laying back: its
    /// page has to be waited for again.
    mutating func refused() -> Bool {
        if liftedWhileLayingBack { layingBack = true }
        return layingBack
    }

    /// The leaf fell back: his page is on its way, and the screen isn't to be read until it is there.
    mutating func laidBack() {
        up = LeafUp(screen: nil)
        layingBack = true
    }

    /// A turn is over, a jump's leaves included.
    mutating func turnEnded() {
        if !layingBack { up = nil }
    }

    /// The laid-back page is on screen again. `turning`: a jump's leaves are up, whose end lets this one go.
    mutating func pageIsBack(turning: Bool) {
        layingBack = false
        if !turning { up = nil }
    }
}

/// The screen as the web view's scroll view has it (`ReaderPage.screenNow`): its file's path as the web view loaded it,
/// and the screen's left edge, the chapter's width and the screen's width, in points.
struct ScreenNow: Equatable {
    var path: String
    var scrollLeft: Double
    var scrollWidth: Double
    var viewportWidth: Double
    /// Where the screen is down the chapter, when its pages run down (Scroll): nothing moves sideways to tell a place by.
    var down: ScreenPageGeometry.Down?
}
