import OuroHX
import SwiftUI
import Testing
@testable import Gatefold

/// The way back fits the band every page keeps clear for it, at every text size (gatefold#1225): the page's words are
/// laid out above that band, so a pill that never outgrows it never reaches a line.
@MainActor @Suite(.serialized, .oneHostAtATime) struct BackPillTests {
    @Test(arguments: DynamicTypeSize.allCases) func itFitsItsBandAndTheNarrowestPhone(_ size: DynamicTypeSize) {
        for label in ["Back to where you were", "Back to the start", "Couldn't go back. Try again", "Couldn't get there. Try again"] {
            let pill = UIHostingController(rootView: BackPill(label: label) {}.dynamicTypeSize(size))
                .sizeThatFits(in: CGSize(width: 1000, height: 1000))
            #expect(pill.height == BackPill.height, "\(label) at \(size)")
            #expect(pill.width <= 375 - 2 * 16, "\(label) at \(size) is \(pill.width) pt wide")
        }
    }

    /// With the controls up on a phone it stands between Close and Bookmark, at a size of its own that fits (gatefold#1230).
    @Test func itFitsBetweenTheTopButtonsOfTheNarrowestPhone() throws {
        let room = 375 - 2 * OuroImmersiveControlsMetrics.sideGap - 2 * GlassIconButton.side - 2 * ReaderChrome.topGap
        let smallest = try #require(BackPill.sizes.last)
        for label in ["Back to where you were", "Back to the start", "Couldn't go back. Try again", "Couldn't get there. Try again"] {
            let width = UIHostingController(rootView: BackPill(label: label) {}.dynamicTypeSize(smallest))
                .sizeThatFits(in: CGSize(width: 1000, height: 1000)).width
            #expect(width <= room, "\(label) is \(width) pt wide")
        }
    }

    /// A fixed page on a phone's side, a shut Duo or an iPad fills the pill's band (gatefold#1230).
    @Test func itFloatsOnlyWhereThePageLeavesItRoom() {
        let upright = CGSize(width: 402, height: 874), others = [CGSize(width: 874, height: 402), CGSize(width: 466, height: 678), CGSize(width: 834, height: 1194)]
        #expect(ReaderChrome.pillHasRoom(reflowable: false, screen: upright, jumpFailed: false))
        for screen in others {
            #expect(!ReaderChrome.pillHasRoom(reflowable: false, screen: screen, jumpFailed: false))
            #expect(ReaderChrome.pillHasRoom(reflowable: true, screen: screen, jumpFailed: false))
            #expect(ReaderChrome.pillHasRoom(reflowable: false, screen: screen, jumpFailed: true))
        }
    }

    @Test(arguments: [0, 20, 21, 34]) func theBandHoldsThePillWhereOuroRestsIt(_ safeBottom: CGFloat) {
        let screen = CGSize(width: 402, height: 874)
        let pill = OuroImmersiveControlsPlacement.resolve(
            size: screen, safeArea: EdgeInsets(top: 0, leading: 0, bottom: safeBottom, trailing: 0), topHeight: 0, bottomHeight: BackPill.height).bottom
        #expect(pill.minY > screen.height - ReaderChrome.pillBand(safeBottom: safeBottom))
    }
}
