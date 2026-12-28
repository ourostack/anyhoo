import Foundation
import Testing
@testable import Gatefold

/// The book opener's start is cheap: Readium's HTTP client, whose user agent and URL session held main 78 ms of CI's
/// iPad's launch (probe run 47801915042), before the first frame of a reopen, is made only when Readium asks for
/// something over the network, which a book on the device never does.
@MainActor
struct BookOpenerStartTests {
    @Test func aBookOnTheDeviceOpensWithoutMakingTheHTTPClient() async throws {
        let opener = BookOpener()
        #expect(!opener.httpClientIsMade, "made with the opener")
        let url = try #require(Bundle.main.url(forResource: "pride-and-prejudice", withExtension: "epub"))
        let publication = try await opener.open(url)
        let chapters = publication.readingOrder.count
        publication.close()
        #expect(chapters > 0)
        let made = opener.httpClientIsMade
        #expect(!made, "made to open a book on the device")
    }

    /// Made off main, the client's user agent doesn't ask `UIDevice`: the app, its version and the system's.
    @Test func theUserAgentNamesTheAppAndTheSystem() {
        let agent = OnFirstUseHTTPClient.userAgent
        let version = ProcessInfo.processInfo.operatingSystemVersion
        #expect(agent.hasSuffix(" iOS/\(version.majorVersion).\(version.minorVersion)"), "\(agent)")
        #expect(agent.hasPrefix("Gatefold/"), "\(agent)")
    }

    /// The Try again UI test's hook holds a chapter's picture for its first two asks. On a busy Mac the fresh page was
    /// given up on before it asked, so Try again's load was the second ask, held for good (run 52121786548).
    @Test func tryAgainsPictureIsNeverHeldWhenTheFreshPageNeverAsked() async {
        let picture = FrozenPicture(held: 2)
        // Asked in a cancelled task, a held ask ends at once.
        func isHeld() async -> Bool {
            let before = BookOpener.stallForTest.withLock { $0.held }
            let ask = Task { _ = await picture.stream(range: nil) { @Sendable _ in } }
            ask.cancel()
            await ask.value
            return BookOpener.stallForTest.withLock { $0.held } > before
        }
        let first = await isHeld()
        #expect(first, "the chapter's own load is held")
        FrozenPicture.triedAgain()
        let second = await isHeld()
        #expect(!second, "Try again's load is served")
    }
}
