import Testing
@testable import GatefoldCore

/// Which taps the reader's own view catches, and what answers a tap wherever it landed.
@Suite struct PageTapTests {
    /// Main's App run 46568767335 (ipad-taps-rest at 7ee879a1): a tap 1 to 2 s into the open's reflow, the page hidden
    /// under its cover, reached no page and got no answer. The reader's own view takes it.
    @Test func aTapThatReachedNoPageWhileAReflowHidesItIsCaught() {
        #expect(PageTap.hostCatches(landedOnPage: false, pageHidden: true, pageEnded: false), "a tap while a reflow hid the page went to nothing")
    }

    /// A tap the page took is the page's: caught again, it would be answered twice.
    @Test func aTapThePageTookIsThePagesOwn() {
        #expect(!PageTap.hostCatches(landedOnPage: true, pageHidden: false, pageEnded: false))
        #expect(!PageTap.hostCatches(landedOnPage: true, pageHidden: true, pageEnded: false))
    }

    /// A touch on no page while the page shows (the controls, the margins beside the page) has its own answer.
    @Test func aTouchBesideAPageInViewIsNotCaught() {
        #expect(!PageTap.hostCatches(landedOnPage: false, pageHidden: false, pageEnded: false))
        #expect(!PageTap.hostCatches(landedOnPage: false, pageHidden: false, pageEnded: true))
    }

    /// App run 51923795964 (ipad-reviewer-rest): the page's process crashed, and a tap on the page still on screen,
    /// 5 s before the page built again was in, got no answer. The reader's own view takes it (gatefold#1441).
    @Test func aTapOnAPageWhoseProcessEndedIsCaught() {
        #expect(PageTap.hostCatches(landedOnPage: true, pageHidden: false, pageEnded: true), "a tap on a dead page went to nothing")
    }

    /// The controls and a veil can be answered without a page; a turn can't.
    @Test func onlyATurnNeedsThePage() {
        #expect(PageTap.Answer.turn(forward: true).needsPage)
        #expect(!PageTap.Answer.controls(up: false).needsPage)
        #expect(!PageTap.Answer.veil.needsPage)
    }

    /// A caught tap is answered as any tap: the middle brings the controls...
    @Test func theMiddleBringsTheControls() {
        #expect(PageTap.answer(zone: .middle, controlsUp: false, scroll: false, veiled: false) == .controls(up: true))
    }

    /// ...the edge turns (mid-reflow too, as a key's turn already does: the restore gives way to his move)...
    @Test func theEdgeTurns() {
        #expect(PageTap.answer(zone: .forward, controlsUp: false, scroll: false, veiled: false) == .turn(forward: true))
        #expect(PageTap.answer(zone: .back, controlsUp: false, scroll: false, veiled: false) == .turn(forward: false))
    }

    /// ...and under a jump's veil it neither turns nor brings the controls: the veil lets go.
    @Test func underAVeilNothingTurnsAndTheVeilLetsGo() {
        for zone in [TapZones.Zone.back, .middle, .forward] {
            #expect(PageTap.answer(zone: zone, controlsUp: false, scroll: false, veiled: true) == .veil)
            #expect(PageTap.answer(zone: zone, controlsUp: true, scroll: false, veiled: true) == .veil)
        }
    }

    /// Controls that are up go on any tap, even at the edge; in Scroll every tap is the controls'.
    @Test func upControlsGoFirstAndScrollTapsAreTheControls() {
        #expect(PageTap.answer(zone: .forward, controlsUp: true, scroll: false, veiled: false) == .controls(up: false))
        #expect(PageTap.answer(zone: .forward, controlsUp: false, scroll: true, veiled: false) == .controls(up: true))
    }
}
