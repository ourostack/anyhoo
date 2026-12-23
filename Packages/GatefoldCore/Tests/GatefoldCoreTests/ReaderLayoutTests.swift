#if canImport(CoreGraphics)
import CoreGraphics
#else
import Foundation
#endif
import Testing
@testable import GatefoldCore

/// Sizes measured on the iPhone Duo (27.1) simulator and from Readium #903.
private let duoInnerWide = CGSize(width: 951, height: 545)
private let duoInnerTall = CGSize(width: 545, height: 951)
private let duoOuter = CGSize(width: 466, height: 678)

@Suite("Reader layout per posture")
struct ReaderLayoutTests {
    @Test func closedOuterScreenIsOnePage() {
        let layout = ReaderLayoutResolver.resolve(.init(containerSize: duoOuter))
        #expect(layout.posture == .single)
        #expect(layout.pageFrame == CGRect(origin: .zero, size: duoOuter))
        #expect(layout.gutter == nil)
        #expect(layout.columns == .one)
    }

    @Test func openFlatWideIsASpreadWithTheGutterOnTheInactiveFold() {
        let fold = FoldRegion(frame: CGRect(x: 475.5, y: 0, width: 0, height: 545), isActive: false)
        let layout = ReaderLayoutResolver.resolve(.init(containerSize: duoInnerWide, division: fold, hinge: .fullyOpen))
        #expect(layout.posture == .spread)
        #expect(layout.columns == .two)
        let gutter = try! #require(layout.gutter)
        #expect(gutter.midX == 475.5)
        #expect(gutter.width >= ReaderLayoutResolver.minimumGutter)
        #expect(layout.spineShadow == 0)
    }

    @Test func aSpreadWidensTheGutterAroundAnActiveFoldAndShadesTheSpine() {
        let fold = FoldRegion(frame: CGRect(x: 450, y: 0, width: 51, height: 545), isActive: true)
        let layout = ReaderLayoutResolver.resolve(.init(containerSize: duoInnerWide, division: fold, hinge: .partiallyOpen(angleDegrees: 120), forced: .spread))
        #expect(layout.posture == .spread)
        let gutter = try! #require(layout.gutter)
        #expect(gutter.minX <= 450)
        #expect(gutter.maxX >= 501)
        #expect(layout.spineShadow > 0.5)
    }

    /// gatefold#646. Measured on the Duo with DeviceHub's "Partially Open" and no turn: the fold stays vertical and
    /// reads inactive, and only the hinge says the device is bent. Bent with the spine upright is the book posture:
    /// a page each side of the fold, as a paper book sits, never one column running across the hinge with the
    /// controls across the other half (the hunt at 617eeb37: about 6 lines readable).
    @Test func halfOpenWithTheSpineUprightIsASpreadWithTheGutterOnTheFold() {
        let size = CGSize(width: 951, height: 669)
        let fold = FoldRegion(frame: CGRect(x: 455.5, y: 0, width: 40, height: 669), isActive: false)
        let layout = ReaderLayoutResolver.resolve(.init(containerSize: size, division: fold, hinge: .partiallyOpen(angleDegrees: 127.8)))
        #expect(layout.posture == .spread)
        #expect(layout.columns == .two)
        #expect(layout.pageFrame == CGRect(origin: .zero, size: size))
        let gutter = try! #require(layout.gutter)
        #expect(gutter.midX == fold.frame.midX)
        #expect(layout.spineShadow > 0.5)
        // Nearly flat, and flat again, the same fold is the same spread: opening it moves nothing (gatefold#647).
        #expect(ReaderLayoutResolver.resolve(.init(containerSize: size, division: fold, hinge: .partiallyOpen(angleDegrees: 172.7))).posture == .spread)
        #expect(ReaderLayoutResolver.resolve(.init(containerSize: size, division: fold, hinge: .fullyOpen)).posture == .spread)
        #expect(ReaderLayoutResolver.resolve(.init(containerSize: size, division: fold)).posture == .spread)
    }

    /// Turned on its side first, the Duo's fold runs across the screen, and bent it stands on a table: tabletop, not a
    /// spread (the hunt at 617eeb37: window 669 x 951, page 669 x 439.7, posture tabletop).
    @Test func halfOpenWithTheFoldAcrossIsTabletop() {
        let size = CGSize(width: 669, height: 951)
        let fold = FoldRegion(frame: CGRect(x: 0, y: 455.5, width: 669, height: 40), isActive: false)
        let layout = ReaderLayoutResolver.resolve(.init(containerSize: size, division: fold, hinge: .partiallyOpen(angleDegrees: 110)))
        #expect(layout.posture == .tabletop)
        // The page fills the screen as it does flat, and the controls float over its lower half only while they are
        // up: an opaque deck under the fold that never went away cut the text off mid-line (Ari, 2026-11-27).
        #expect(layout.columns == .one)
        #expect(layout.gutter == nil)
        #expect(layout.pageFrame == CGRect(origin: .zero, size: size))
    }

    /// Real unfold at bc72d70 (job 132947504798), 2f5fd1d and c60ef7e: folded shut from tabletop, the hinge read
    /// "closed" while the app was still on the wide inner screen, and the reader laid out a spread there (an unfold, with
    /// its rising leaf) for the second before the app moved to the cover. That spread's restore and the cover's ran over
    /// each other, and the cover's was judged on a page still laid out for the spread: "a posture change lost the
    /// reader's words". A shut inner screen shows nothing, so it keeps the layout it had until the app moves.
    @Test func aShutInnerScreenKeepsItsLayoutUntilTheAppMoves() {
        let inner = CGSize(width: 951, height: 669)
        let fold = FoldRegion(frame: CGRect(x: 455.5, y: 0, width: 40, height: 669), isActive: false)
        let shut = ReaderLayoutResolver.resolve(.init(containerSize: inner, division: fold, hinge: .closed, shown: .tabletop))
        #expect(shut.posture == .tabletop, "a shut screen laid out \(shut.posture)")
        #expect(shut == ReaderLayoutResolver.resolve(.init(containerSize: inner, division: fold, forced: .tabletop)))
        // Folded straight from flat, with no tabletop on the way, the spread it had stays.
        #expect(ReaderLayoutResolver.resolve(.init(containerSize: inner, division: fold, hinge: .closed, shown: .spread)).posture == .spread)
        // Arriving from the cover, a frame on the inner screen whose hinge still reads closed is a spread, as before.
        #expect(ReaderLayoutResolver.resolve(.init(containerSize: inner, division: fold, hinge: .closed, shown: .single)).posture == .spread)
        // On the cover (the fold as the Duo still reports it in the first frame there), one page, whatever was shown.
        let coverFold = FoldRegion(frame: CGRect(x: 455.5, y: 0, width: 40, height: 669), isActive: false)
        #expect(ReaderLayoutResolver.resolve(.init(containerSize: duoOuter, division: coverFold, hinge: .closed, shown: .spread)).posture == .single)
        #expect(ReaderLayoutResolver.resolve(.init(containerSize: duoOuter, division: coverFold, hinge: .closed, shown: .tabletop)).posture == .single)
        // Opened again, the hinge decides.
        #expect(ReaderLayoutResolver.resolve(.init(containerSize: inner, division: fold, hinge: .fullyOpen, shown: .tabletop)).posture == .spread)
    }

    @Test func aBentHingeWithoutAFoldOnThisScreenChangesNothing() {
        // The folded Duo's cover screen has no fold in it, whatever the hinge says.
        #expect(ReaderLayoutResolver.resolve(.init(containerSize: duoOuter, hinge: .partiallyOpen(angleDegrees: 90))).posture == .single)
    }

    /// Half open, the page is the one it is flat: the same frame and columns, so bending the hinge re-lays out nothing.
    @Test func tabletopIsThePageItIsFlat() {
        let fold = FoldRegion(frame: CGRect(x: 0, y: 460, width: 545, height: 30), isActive: true)
        let layout = ReaderLayoutResolver.resolve(.init(containerSize: duoInnerTall, division: fold, hinge: .partiallyOpen(angleDegrees: 100)))
        #expect(layout.posture == .tabletop)
        let flatFold = FoldRegion(frame: fold.frame, isActive: false)
        let flat = ReaderLayoutResolver.resolve(.init(containerSize: duoInnerTall, division: flatFold, hinge: .fullyOpen))
        #expect(flat.posture == .single)
        #expect(layout.pageFrame == flat.pageFrame)
        #expect(layout.columns == flat.columns)
        let midline = ReaderLayoutResolver.resolve(.init(containerSize: duoInnerTall, forced: .tabletop))
        #expect(midline.pageFrame == CGRect(origin: .zero, size: duoInnerTall))
    }

    @Test func openFlatTallIsOneTallPageEvenThoughTheFoldIsHorizontal() {
        let fold = FoldRegion(frame: CGRect(x: 0, y: 475.5, width: 545, height: 0), isActive: false)
        let layout = ReaderLayoutResolver.resolve(.init(containerSize: duoInnerTall, division: fold, hinge: .fullyOpen))
        #expect(layout.posture == .single)
    }

    @Test func iPadLandscapeWithoutAFoldIsASpreadSplitDownTheMiddle() {
        let size = CGSize(width: 1376, height: 1032)
        let layout = ReaderLayoutResolver.resolve(.init(containerSize: size))
        #expect(layout.posture == .spread)
        #expect(layout.gutter?.midX == 688)
    }

    @Test func phoneLandscapeAndNarrowSplitViewStayOnOnePage() {
        #expect(ReaderLayoutResolver.resolve(.init(containerSize: CGSize(width: 874, height: 402))).posture == .single)
        let fold = FoldRegion(frame: CGRect(x: 230, y: 0, width: 0, height: 545), isActive: false)
        #expect(ReaderLayoutResolver.resolve(.init(containerSize: CGSize(width: 470, height: 545), division: fold)).posture == .single)
    }

    @Test func aForcedPostureWinsForTestsAndScreenshots() {
        let layout = ReaderLayoutResolver.resolve(.init(containerSize: duoInnerTall, forced: .tabletop))
        #expect(layout.posture == .tabletop)
        #expect(layout.pageFrame == CGRect(origin: .zero, size: duoInnerTall))
        let spread = ReaderLayoutResolver.resolve(.init(containerSize: duoInnerWide, forced: .spread))
        #expect(spread.gutter?.midX == duoInnerWide.width / 2)
    }

    /// A screen that can't hold a spread is one page even when a spread is forced (gatefold#303: the UI
    /// tests' hidden posture switch, tapped by a review driver's top-centre tap, laid the Duo's 466 pt cover
    /// screen and a 1032 x 1376 portrait iPad out as two cramped columns until the book was closed).
    @Test(arguments: [
        ("Duo cover screen", duoOuter),
        ("Duo cover screen, status bar up", CGSize(width: 466, height: 616)),
        ("Duo inner screen, upright", duoInnerTall),
        ("iPad portrait", CGSize(width: 1032, height: 1376)),
        ("iPad 11-inch portrait", CGSize(width: 834, height: 1194)),
        ("phone landscape", CGSize(width: 600, height: 402)),
    ])
    func aForcedSpreadOnAOnePageScreenIsOnePage(name: String, size: CGSize) {
        let layout = ReaderLayoutResolver.resolve(.init(containerSize: size, forced: .spread))
        #expect(layout.posture == .single, "\(name)")
        #expect(layout.columns == .one, "\(name)")
        #expect(layout.gutter == nil, "\(name)")
    }

    @Test func aForcedSpreadStillWinsWhereASpreadFits() {
        for size in [duoInnerWide, CGSize(width: 951, height: 669), CGSize(width: 1376, height: 1032), CGSize(width: 1180, height: 820)] {
            let layout = ReaderLayoutResolver.resolve(.init(containerSize: size, forced: .spread))
            #expect(layout.posture == .spread, "\(size)")
            #expect(layout.columns == .two, "\(size)")
        }
    }

    @Test func aFoldOutsideTheContainerIsIgnored() {
        let fold = FoldRegion(frame: CGRect(x: 2000, y: 0, width: 0, height: 545), isActive: false)
        let layout = ReaderLayoutResolver.resolve(.init(containerSize: duoOuter, division: fold))
        #expect(layout.posture == .single)
    }
}

@Suite struct PageSafeAreaTests {
    func layout(_ frame: CGRect) -> ReaderLayout {
        ReaderLayout(posture: .single, pageFrame: frame, gutter: nil, columns: .one, spineShadow: 0)
    }

    @Test func theFirstLineClearsTheCamera() {
        let out = PageSafeArea.clearingTop(layout(CGRect(x: 0, y: 0, width: 600, height: 800)), safeTop: 20,
                                           occlusions: [CGRect(x: 280, y: 12, width: 40, height: 40)])
        #expect(out.pageFrame.minY + PageSafeArea.textTopInset == 52 + PageSafeArea.gap)
        #expect(out.pageFrame.maxY == 800, "the page keeps its foot")
    }

    @Test func aCameraOutsideThePageChangesNothing() {
        let l = layout(CGRect(x: 0, y: 0, width: 600, height: 800))
        #expect(PageSafeArea.clearingTop(l, safeTop: 10, occlusions: [CGRect(x: 700, y: 10, width: 40, height: 40)]) == l)
    }

    // Paging, the page moves down to clear the camera; scrolling, it stays at the screen's top so the text runs
    // there, and carries the same clearance inside it, so a chapter's first line still rests below the camera.
    @Test func aScrollingPageKeepsItsTopAndCarriesTheClearance() {
        let l = layout(CGRect(x: 0, y: 0, width: 466, height: 678))
        let paged = PageSafeArea.placing(l, shift: 38, scrolling: false)
        #expect(paged.pageFrame == CGRect(x: 0, y: 38, width: 466, height: 640))
        #expect(paged.textTopClearance == 0)
        let scrolled = PageSafeArea.placing(l, shift: 38, scrolling: true)
        #expect(scrolled.pageFrame == l.pageFrame)
        #expect(scrolled.textTopClearance == 38)
        #expect(scrolled.pageFrame.minY + PageSafeArea.textTopInset + scrolled.textTopClearance
                == paged.pageFrame.minY + PageSafeArea.textTopInset, "the first line rests where it would on a page")
        #expect(PageSafeArea.placing(l, shift: -20, scrolling: true) == l, "no clearance to carry")
    }

    @Test func onlyAnIPhoneOnItsSideIsASidewaysPhone() {
        #expect(PageSafeArea.isSidewaysPhone(CGSize(width: 956, height: 440)))
        #expect(PageSafeArea.isSidewaysPhone(CGSize(width: 667, height: 375)))
        #expect(PageSafeArea.isSidewaysPhone(CGSize(width: 678, height: 466)), "a Duo shut")
        #expect(!PageSafeArea.isSidewaysPhone(CGSize(width: 951, height: 669)), "a Duo open")
        #expect(!PageSafeArea.isSidewaysPhone(CGSize(width: 440, height: 956)), "upright")
        #expect(!PageSafeArea.isSidewaysPhone(CGSize(width: 1133, height: 744)), "an iPad mini")
    }

    // An iPhone on its side: no status bar, and a button in each top corner down to 52 pt. The words started at 28,
    // behind them on the two-page phones; one page's wide margins hold the buttons.
    @Test func theFirstLineStartsBelowTheControlsWhereItReachesThem() {
        let controls = CGSize(width: 128, height: 52)
        let spread = ReaderLayoutResolver.resolve(LayoutInput(containerSize: CGSize(width: 912, height: 420)))
        #expect(spread.columns == .two)
        func shift(_ layout: ReaderLayout, from shift: CGFloat = -20, on width: CGFloat, _ margins: PageMargins = .normal, controls: CGSize = controls) -> CGFloat {
            PageSafeArea.clearingControls(layout, shift: shift, controls: controls, margins: margins, screenWidth: width)
        }
        let out = PageSafeArea.shifted(spread, by: shift(spread, on: 912))
        #expect(out.pageFrame.minY + PageSafeArea.textTopInset == 52)
        #expect(shift(spread, from: 38, on: 912) == 38, "a page already clear of them stays")

        // iPhone 17e, run 51361186319: a page 680 wide, its words 148 from each side of the screen.
        let single = layout(CGRect(x: 82, y: 0, width: 680, height: 390))
        #expect(shift(single, on: 844) == -20, "the margins hold the buttons")
        #expect(shift(single, on: 844, .narrow) == 24, "Slim margins let the words reach them")
        // iPhone SE, run 51381984657: no camera at the side, but iOS still insets it 20, so Close ends 80 from it, over words
        // that start at 64.
        let se = layout(CGRect(x: 0, y: 0, width: 667, height: 375))
        #expect(shift(se, on: 667, controls: CGSize(width: 80, height: 52)) == 24)
    }

    // An upright iPhone: the camera's band across the top, then the buttons 8 below it and 44 tall. Bands as four phones
    // reported them, and where their buttons stood (run 51361186319).
    @Test(arguments: [(390, 844, 47, 99), (402, 874, 54, 106), (440, 956, 54, 106), (375, 667, 20, 72)] as [(CGFloat, CGFloat, CGFloat, CGFloat)])
    func anUprightPhonesFirstLineStartsAtTheButtonsFoot(width: CGFloat, height: CGFloat, band: CGFloat, foot: CGFloat) throws {
        let size = CGSize(width: width, height: height)
        let page = layout(CGRect(origin: .zero, size: size))
        let shift = try #require(PageSafeArea.uprightShift(page, size: size, occlusions: [CGRect(x: 0, y: 0, width: width, height: band)]))
        let out = PageSafeArea.shifted(page, by: shift)
        #expect(out.pageFrame.minY + PageSafeArea.uprightBand == foot)
        #expect(out.pageFrame.maxY == height, "the page keeps its foot")
    }

    @Test func onlyAnUprightPhoneStartsAtItsButtons() {
        let duo = CGSize(width: 466, height: 678)
        #expect(PageSafeArea.uprightShift(layout(CGRect(origin: .zero, size: duo)), size: duo, occlusions: [CGRect(x: 0, y: 0, width: 466, height: 40)]) == nil, "a Duo shut")
        let phone = CGSize(width: 402, height: 874)
        #expect(PageSafeArea.uprightShift(layout(CGRect(origin: .zero, size: phone)), size: phone, occlusions: []) == nil, "nothing reported yet")
        #expect(!PageSafeArea.isUprightPhone(CGSize(width: 874, height: 402)))
        #expect(!PageSafeArea.isUprightPhone(CGSize(width: 744, height: 1133)), "an iPad mini")
    }

    @Test func theStatusBarAlsoPushes() {
        let out = PageSafeArea.clearingTop(layout(CGRect(x: 0, y: 0, width: 600, height: 800)), safeTop: 44, occlusions: [])
        #expect(out.pageFrame.minY == 44 + PageSafeArea.gap - PageSafeArea.textTopInset)
    }
}
