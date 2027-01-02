import GatefoldCloud
import GatefoldCore
import ReadiumNavigator
import ReadiumShared
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// As the app goes to the Home Screen on an open iPhone Duo, iOS lays the page out wider and back. In Scroll the page came
/// back a line off where he was reading.
@MainActor @Suite(.serialized, .oneHostAtATime) struct ScrollRoundTripTests {
    private static let reading = CGSize(width: 951, height: 669), wide = CGSize(width: 1221, height: 669)

    enum Trip: CaseIterable {
        /// The page goes back before the wide one is placed.
        case atOnce
        /// The wide page is placed before the page goes back.
        case settled
        /// The wide page's layout reaches its scroll view only after the page was placed, as it does in the background.
        case settledLate
        /// He asks for a place earlier in the chapter just before the page widens.
        case withAJumpOut
        /// He scrolls while the page is laid out at its first size again.
        case withHisScroll
    }

    @Test(arguments: Trip.allCases) func aWiderLayoutAndBackKeepsThePageToThePoint(trip: Trip) async throws {
        let publication = try await HighlightTests.publication()
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: Self.reading)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }
        let app = AppModel(sync: FakeSyncService(), libraryRoot: URL.temporaryDirectory.appending(path: "round-trip-\(UUID().uuidString)"))
        await app.library.merge([CloudBook(fastHash: "round-trip", name: "pride-and-prejudice.epub", title: "Pride and Prejudice")])
        let entry = try #require(app.library.book("round-trip"))
        app.preferences.update(entry.id) { $0.pageTurn = .scroll }
        let model = ReaderModel(book: entry, publication: publication, app: app)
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
        }
        // The waits are only hang guards.
        func until(_ what: Comment, _ done: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(120)
            while !done(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            try #require(done(), what)
        }
        func resize(_ size: CGSize) {
            window.frame = CGRect(origin: .zero, size: size)
            root.view.frame = window.bounds
            host.view.frame = window.bounds
            host.view.layoutIfNeeded()
        }
        try await until("the reader opened its first page") { model.pageReady }
        let chapter = publication.readingOrder[10]
        let name = (chapter.href as NSString).lastPathComponent
        nonisolated(unsafe) let p = publication
        let located = await p.locate(chapter)
        let start = try #require(located)
        await model.go(to: start.copy(locations: { $0.progression = 0.574 }), rememberBack: false)
        try await until("the chapter is on screen, halfway down") {
            host.screenNow().map { $0.path.hasSuffix(name) && ($0.down?.top ?? 0) > 1000 } ?? false && model.keeper.anchor != nil
        }
        try await Task.sleep(for: .seconds(2))
        let web = try #require(ReaderHostController.webViewOnScreen(in: host.navigator.view))
        // Off a line's start, as a page he scrolled himself stands.
        web.scrollView.setContentOffset(CGPoint(x: 0, y: web.scrollView.contentOffset.y + 37), animated: false)
        try await Task.sleep(for: .seconds(2))
        let before = web.scrollView.contentOffset.y

        var jump: Task<Void, Never>?
        if trip == .withAJumpOut {
            let steps = model.hisSteps
            jump = Task { await model.go(to: start.copy(locations: { $0.progression = 0.2 }), rememberBack: false) }
            while model.hisSteps == steps { await Task.yield() }
        }
        let jumpWasUnsettled = model.hisJumpIsUnsettled
        try #require(jumpWasUnsettled == (trip == .withAJumpOut), "his jump was still to settle as the page widened")
        let placed = host.restoresPlacedForTest
        resize(Self.wide)
        await jump?.value
        if trip == .atOnce {
            try await until("the page took the wide size") { web.scrollView.bounds.width == Self.wide.width }
        } else {
            try await until("the wide page was placed") { model.keeper.reflowing == nil && (host.restoresPlacedForTest > placed || trip == .withAJumpOut) }
        }
        if trip == .settledLate {
            let length = web.scrollView.contentSize.height
            // Readium's stylesheet sets the page's padding as important, so a plain style changes nothing.
            _ = try await web.evaluateJavaScript("document.body.style.setProperty('padding-bottom', '600px', 'important'); true")
            try await until("the page's new length reached its scroll view") { abs(web.scrollView.contentSize.height - length) > 100 }
            web.scrollView.setContentOffset(CGPoint(x: 0, y: web.scrollView.contentOffset.y + 45), animated: false)
        }
        let wide = web.scrollView.contentOffset.y, stillMoving = model.keeper.reflowing != nil
        let again = host.restoresPlacedForTest
        resize(Self.reading)
        if trip == .settledLate { _ = try await web.evaluateJavaScript("document.body.style.removeProperty('padding-bottom'); true") }
        if trip == .withHisScroll {
            try #require(model.keeper.reflowing != nil, "the page was still being laid out as he scrolled")
            model.noteDrag()
            web.scrollView.setContentOffset(CGPoint(x: 0, y: before - 60), animated: false)
        }
        // A restore that gives way to his jump or his scroll places nothing.
        try await until("the page was placed at its first size") {
            model.keeper.reflowing == nil && (host.restoresPlacedForTest > again || trip == .withAJumpOut || trip == .withHisScroll)
        }
        // A later look at the page must leave it there too.
        try await Task.sleep(for: .seconds(2))
        let after = try #require(ReaderHostController.webViewOnScreen(in: host.navigator.view)).scrollView.contentOffset.y
        let words = try #require(model.keeper.anchor)
        let read = await host.visibleRange()
        let shown = try #require(read)
        print("ROUND TRIP \(trip): \(before) pt, \(wide) wide, \(after) back, unsettled \(stillMoving), jump unsettled \(jumpWasUnsettled)")
        if trip == .withAJumpOut {
            #expect(after < before - 1000, "his jump was undone: \(before) pt before it, \(after) pt after")
        } else if trip == .withHisScroll {
            #expect(abs(after - before) >= 1, "his scroll was undone: the page went back to \(before) pt")
        } else {
            #expect(abs(after - before) < 1, "the page came back \(after - before) pt from where he was reading")
            #expect(shown.contains(words), "his words read as off the page they were taken from")
        }
    }
}
