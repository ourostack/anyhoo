import GatefoldCloud
import GatefoldCore
import ReadiumNavigator
import ReadiumShared
import Testing
import UIKit
@testable import Gatefold

/// gatefold#1477 on a real page: leaving while a page's layout hasn't settled saves the middle of the span the screen
/// shows, worked out from widths. A chapter in Scroll is as wide as the screen, so its whole length was "on screen" and its
/// middle was saved. Its span goes unread there, and the place saved before stands (`shownOnLeavingReadNow`).
@MainActor @Suite(.serialized, .oneHostAtATime) struct ScrollSpanOnLeavingTests {
    @Test(arguments: [false, true]) func onlyPagesThatRunAcrossHaveASpanOnScreen(inScroll: Bool) async throws {
        let publication = try await HighlightTests.publication()
        let order = publication.readingOrder
        try #require(order.count > 12, "the book has long chapters")
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 466, height: 678)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }
        let app = AppModel(sync: FakeSyncService(), libraryRoot: URL.temporaryDirectory.appending(path: "scroll-span-\(UUID().uuidString)"))
        await app.library.merge([CloudBook(fastHash: "scroll-span", name: "pride-and-prejudice.epub", title: "Pride and Prejudice")])
        let entry = try #require(app.library.book("scroll-span"))
        // Before the reader is made: its page is laid out with the settings it opens with.
        if inScroll { app.preferences.update(entry.id) { $0.pageTurn = .scroll } }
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
        // 2 min is only a hang guard, kept on the clock (gatefold#751).
        var deadline = ContinuousClock.now + .seconds(120)
        while !model.pageReady, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
        try #require(model.pageReady, "the reader finished opening its first page")
        _ = await host.navigator.go(to: order[10], options: .init(animated: false))
        let name = (order[10].href as NSString).lastPathComponent
        deadline = ContinuousClock.now + .seconds(120)
        while host.screenNow()?.path.hasSuffix(name) != true || host.navigator.currentLocation?.href.string.hasSuffix(name) != true,
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        try #require(host.screenNow()?.path.hasSuffix(name) == true, "the chapter came up")
        #expect(host.navigator.settings.scroll == inScroll)

        let here = try #require(host.navigator.currentLocation)
        try #require(here.href.string.hasSuffix(name), "Readium names another chapter")
        let span = host.spanOnScreenNow(of: here)
        if inScroll {
            #expect(span == nil, "a page that runs down was read across, as \(span.map { "\($0)" } ?? "")")
        } else {
            let read = try #require(span, "a page of pages wasn't read")
            #expect(read.upperBound - read.lowerBound < 0.5, "one page of a long chapter was read as \(read)")
        }
    }
}
