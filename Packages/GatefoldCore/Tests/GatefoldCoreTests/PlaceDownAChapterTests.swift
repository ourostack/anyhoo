import Testing
@testable import GatefoldCore

/// In Scroll a chapter runs down, so its place on screen is how far down it the screen's top is (gatefold#152).
struct PlaceDownAChapterTests {
    private func down(_ top: Double, length: Double = 20_000) -> ScreenPageGeometry.Down {
        ScreenPageGeometry.Down(length: length, top: top, viewport: 800)
    }

    @Test func readiumOnTheScreenStands() {
        #expect(down(10_000).placeAsShown(named: 0.5, inShownFile: true) == nil)
        // Its report a little behind a scroll still names this screen.
        #expect(down(10_300).placeAsShown(named: 0.5, inShownFile: true) == nil)
    }

    @Test func aPlaceOffTheScreenGivesTheScreen() {
        #expect(down(10_000).placeAsShown(named: 0, inShownFile: true) == 0.5)
        #expect(down(10_000).placeAsShown(named: 0.9, inShownFile: true) == 0.5)
        #expect(down(10_000).placeAsShown(named: 0.5, inShownFile: false) == 0.5)
        #expect(down(10_000).placeAsShown(named: nil, inShownFile: true) == 0.5)
    }

    /// The chapter's last words can't come up to the top of the screen: the end of the chapter shows them.
    @Test func aPlaceInTheLastScreenIsShownAtTheEnd() {
        #expect(down(19_200).shows(0.999))
        #expect(!down(18_000).shows(0.999))
    }

    /// Pulled past an end, the screen is at that end.
    @Test func aPullPastAnEndIsThatEnd() {
        #expect(down(-120).placeAsShown(named: 0.5, inShownFile: true) == 0)
        #expect(down(19_400).placeAsShown(named: 0.5, inShownFile: true) == 0.96)
    }

    @Test func aChapterShorterThanTheScreenIsAllShown() {
        #expect(down(0, length: 500).placeAsShown(named: 0.7, inShownFile: true) == nil)
    }

    @Test func aScreenNotLaidOutLeavesReadiumsPlace() {
        #expect(down(0, length: 0).placeAsShown(named: 0.3, inShownFile: true) == nil)
        #expect(!down(0, length: 0).shows(0))
    }

    /// The ribbon: with Readium naming the chapter's start, only what is on his screen, never all before it.
    @Test func theRibbonsRangeIsHisScreen() {
        #expect(down(10_000).rangeShown(named: 0, end: 0.5001, inShownFile: true) == 0.5 ... 0.5001)
        #expect(down(10_000).rangeShown(named: 0.5, end: 0.53, inShownFile: true) == 0.5 ... 0.53)
        #expect(down(10_000).rangeShown(named: 0, end: 0.5, inShownFile: false) == nil)
    }
}
