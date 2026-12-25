import Foundation
import Testing
import UIKit
@testable import Gatefold

/// The chapter beside the page was asked for as an open's cover lifted: a web view, and so a page process launched, that
/// a jump made just then waited behind for 3 to 6 s (gatefold#1188). It waits until the page has been left alone.
@MainActor @Suite(.serialized) struct JumpGoesFirstTests {
    @Test(.timeLimit(.minutes(6))) func theChapterBesideThePageWaitsForAQuietPageAndGivesWayToAJump() async throws {
        let publication = try await HighlightTests.publication()
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 466, height: 678)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }
        let name = "jump-first"
        let app = AppModel(sync: FakeSyncService(), libraryRoot: URL.temporaryDirectory.appending(path: "\(name)-\(UUID().uuidString)"))
        await app.library.merge([CloudBook(fastHash: name, name: "pride-and-prejudice.epub", title: "Pride and Prejudice")])
        let book = try #require(app.library.book(name))
        func opened() async throws -> (ReaderModel, ReaderHostController) {
            let model = ReaderModel(book: book, publication: publication, app: app)
            let host = try #require(model.hostController)
            root.addChild(host)
            host.view.frame = root.view.bounds
            root.view.addSubview(host.view)
            host.didMove(toParent: root)
            Task { await model.load() }
            let deadline = ContinuousClock.now + .seconds(60)
            while !model.coverLifted, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            try #require(model.coverLifted, "the cover lifted within a minute")
            return (model, host)
        }
        func end(_ model: ReaderModel, _ host: ReaderHostController) {
            model.close()
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
        }

        // Its page map laid out and every chapter recorded, so the opens below have no count to make.
        let (first, firstHost) = try await opened()
        let mapped = ContinuousClock.now + .seconds(60)
        // A new book: its count begins before the page has been left alone long enough, and doesn't hold the ask back.
        let shownAt = ContinuousClock.now
        var askedWhileCounting = false, countedFor = Duration.zero
        while first.screenPages == nil || countedFor == .zero || (firstHost.countingForTest && !askedWhileCounting), ContinuousClock.now < mapped {
            if firstHost.countingForTest {
                countedFor = ContinuousClock.now - shownAt
                if !firstHost.chapterAsksForTest.isEmpty { askedWhileCounting = true }
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        print("JUMPFIRST new book: asked while counting \(askedWhileCounting), counting until \(countedFor) after the page")
        #expect(countedFor > .zero, "no count was seen, so nothing is tested")
        #expect(askedWhileCounting || countedFor < .seconds(4), "a new book's count held back the chapter beside its page")
        let laidOut = first.screenPages
        end(first, firstHost)
        var map = try #require(laidOut, "the first open laid out its page map")
        for href in map.uncounted { map.record(href: href, columns: 1) }
        first.pageStore.save(map)

        // Left alone, the page gets the chapter beside it, and not before the quiet.
        let (quiet, quietHost) = try await opened()
        let lifted = ContinuousClock.now
        #expect(quietHost.chapterAsksForTest.isEmpty, "asked for as the cover lifted")
        // The controls up: he may be about to jump, so it waits for them to go.
        quiet.setChrome(true)
        try await Task.sleep(for: ReaderHostController.openChapterQuiet * 2)
        #expect(quietHost.chapterAsksForTest.isEmpty, "asked for with the controls up")
        quiet.setChrome(false)
        let down = ContinuousClock.now
        let deadline = down + .seconds(20)
        while quietHost.chapterAsksForTest.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        let asked = try #require(quietHost.chapterAsksForTest.first, "the chapter beside the page was never asked for")
        #expect(asked - down >= ReaderHostController.openChapterQuiet, "asked for \(asked - down) after the controls went")
        print("JUMPFIRST asked \(asked - lifted) after the cover lifted, \(asked - down) after the controls went")
        end(quiet, quietHost)

        // A jump as the page comes up: nothing is launched beside it, and the page he went to gets its own chapter after.
        let (jumped, jumpedHost) = try await opened()
        let jumpedAt = ContinuousClock.now
        await jumped.go(toProgression: 0.6, rememberBack: true)
        #expect(jumpedHost.jumpsStartedForTest > 0, "no jump set out, so nothing is tested")
        #expect(jumpedHost.chapterAsksForTest.isEmpty, "a chapter was asked for under his jump")
        let after = ContinuousClock.now + .seconds(60)
        while jumpedHost.chapterAsksForTest.isEmpty, ContinuousClock.now < after { try await Task.sleep(for: .milliseconds(50)) }
        let besideHisJump = try #require(jumpedHost.chapterAsksForTest.first, "no chapter was ever kept beside the page he went to")
        #expect(besideHisJump - jumpedAt >= ReaderHostController.openChapterQuiet)
        print("JUMPFIRST asked \(besideHisJump - jumpedAt) after the jump set out")
        end(jumped, jumpedHost)
    }
}
