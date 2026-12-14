import Foundation
import GatefoldCore
import ReadiumNavigator
import Testing
@testable import Gatefold

/// Hosts made in a test share nothing the app's hosts share with other tests' hosts. On a suite, each test in it gets
/// its own, let go when the test ends:
/// - A warm web view keep (`ReaderHostController.warmWebViewInTests`): its hosts' navigators take a web view from it and
///   hand their closed book's on to it, never to the app's (`WarmWebView.shared`). Run beside each other, one test's
///   next book took the web view the other's closed book handed on (probe run 48077192077). It hears memory warnings on
///   a notification center of its own: posted to the app's, as WebWarmupTests posts them, they would empty it while its
///   test runs.
/// - Turns to count in (`ReaderHostController.countingTurnsInTests`): the app counts one book at a time, and a test's
///   count waited its turn behind another test's book (#1191's run 49384801107).
struct IsolatedHosts: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        testCase == nil ? nil : self
    }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        let keep = await WarmWebView(notifications: NotificationCenter())
        let turns = await CountingTurns()
        do {
            try await ReaderHostController.$warmWebViewInTests.withValue(keep) {
                try await ReaderHostController.$countingTurnsInTests.withValue(turns) { try await function() }
            }
        } catch {
            await keep.release()
            throw error
        }
        await keep.release()
    }

    /// The running test's keep.
    @MainActor static var keep: WarmWebView {
        get throws { try #require(ReaderHostController.warmWebViewInTests, "the test has no keep of its own (`.isolatedHosts`)") }
    }
}

extension Trait where Self == IsolatedHosts {
    /// See `IsolatedHosts`.
    static var isolatedHosts: Self { Self() }
}
