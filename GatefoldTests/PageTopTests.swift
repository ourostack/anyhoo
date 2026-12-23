import Foundation
import Testing
import UIKit
@testable import Gatefold

/// The page's top clearance is remembered across launches so a reopen cuts the book into the same
/// pages he read. Build 15 also remembered what iOS reported while Gatefold was in the background
/// (laid out again for the app switcher, status bar up): the folded Duo's 62 pt instead of the bare
/// page's 46.33, so the next launch cut every page a line shorter and reopened before his page.
@MainActor
@Suite(.serialized)
struct PageTopTests {
    private let size = CGSize(width: 466, height: 678)
    /// This test's own memory, so no host test laying out a page of the same size alongside reaches it (gatefold#989).
    private let memory = PageTop.Memory(store: UserDefaults(suiteName: "page-top-\(UUID().uuidString)")!)

    @Test func aReadingTakenInTheBackgroundIsNotRemembered() {
        PageTop.$memory.withValue(memory) {
            PageTop.forgetEverything()
            // He reads: the bare page reports the camera clearance.
            #expect(PageTop.settled(46.33, known: true, size: size, posture: .single, active: true) == 46.33)
            // He leaves: iOS lays the app out again with the status bar up.
            _ = PageTop.settled(0, known: true, size: size, posture: .single, active: false)
            _ = PageTop.settled(62, known: true, size: size, posture: .single, active: false)
            // Gatefold is ended and relaunched: the page is cut as he read it.
            PageTop.forgetLaunch()
            #expect(PageTop.settled(0, known: false, size: size, posture: .single, active: true) == 46.33)
        }
    }

    @Test func anUprightPhoneForgetsWhatAnEarlierBuildRemembered() {
        PageTop.$memory.withValue(memory) {
            PageTop.forgetEverything()
            let phone = CGSize(width: 402, height: 874)
            // An earlier build kept the shift that left the first line under the Close button.
            #expect(PageTop.settled(34, known: true, size: phone, posture: .single, active: true) == 34)
            PageTop.forgetLaunch()
            #expect(PageTop.settled(62, known: true, size: phone, posture: .single, atControls: true, active: true) == 62)
        }
    }

    @Test func aLaunchKeepsTheClearanceItStartedWith() {
        PageTop.$memory.withValue(memory) {
            PageTop.forgetEverything()
            #expect(PageTop.settled(46.33, known: true, size: size, posture: .single, active: true) == 46.33)
            // A different reading later in the same launch never moves the page under him.
            #expect(PageTop.settled(62, known: true, size: size, posture: .single, active: true) == 46.33)
        }
    }

    /// Where Close ended on each iPhone on its side, measured in run 51381984657: the room the page keeps must reach it. The
    /// SE's was taken as 60, so Close covered the first word there.
    @Test(arguments: [(956, 440, 114), (912, 420, 116.67), (874, 402, 114), (844, 390, 107), (667, 375, 80)] as [(CGFloat, CGFloat, CGFloat)])
    func aSidewaysPageKeepsRoomForTheWholeCloseButton(width: CGFloat, height: CGFloat, closeEnds: CGFloat) {
        let room = ReaderChrome.sidewaysTopControls(on: CGSize(width: width, height: height))
        #expect(room.width >= closeEnds)
        #expect(room.height == 52)
    }
}
