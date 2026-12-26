import Foundation
import Testing

/// The unit job runs these tests at most 3 at a time (`app.yml`, `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH`).
/// The setting is Swift Testing's own, and experimental: a toolchain that drops it says nothing and runs every test at
/// once, which failed 29 tests in probe run 48052836337, against 2 at a width of 3 in probe run 48077192077. These
/// tests are its canary: six that may run side by side, each counting how many of them are under way, fail if more of
/// them than the job's width ever were. On a GitHub runner they also fail when the width never reached them, or when no
/// two tests run at once, so the job can't fall back to one at a time, or to no limit, unnoticed (gatefold#1208).
/// Anywhere else (Xcode, a local run) no width is needed.
@Suite struct ParallelWidthTests {
    private actor InFlight {
        private(set) var most = 0
        private var now = 0
        func enter() { now += 1; most = max(most, now) }
        func leave() { now -= 1 }
    }

    private static let inFlight = InFlight()

    /// The width the job set, as the test process sees it: xcodebuild hands a `TEST_RUNNER_` setting on without its
    /// prefix.
    private static var width: Int? {
        ProcessInfo.processInfo.environment["SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH"].flatMap(Int.init)
    }

    /// On a GitHub runner, told by where the simulator keeps this app, never by a setting that could be lost with the width.
    private static let onGitHub = NSHomeDirectory().hasPrefix("/Users/runner/")

    @Test func theJobsWidthReachesTheTests() {
        print("PARALLEL WIDTH on a GitHub runner \(Self.onGitHub), width \(Self.width.map(String.init) ?? "none")")
        guard Self.onGitHub else { return }
        #expect(Self.width == 3, """
            the unit job's width didn't reach the tests (\(Self.width.map(String.init) ?? "none")): \
            TEST_RUNNER_SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH in app.yml
            """)
    }

    private static let sideBySide = InFlight()

    /// Each of the two waits for the other to be under way, which tests run one at a time never are. The two ask for their
    /// places together; the guard only ends the wait when nothing runs beside it.
    @Test(arguments: ["one", "the other"]) func twoTestsRunAtOnce(_ which: String) async throws {
        guard Self.onGitHub else { return }
        await Self.sideBySide.enter()
        let guarded = HangGuard(.seconds(240))
        while await Self.sideBySide.most < 2, !guarded.hasPassed { try await Task.sleep(for: .milliseconds(50)) }
        let most = await Self.sideBySide.most
        await Self.sideBySide.leave()
        #expect(most == 2, "\(which) waited 4 min and no other test ran beside it: the unit job runs its tests one at a time")
    }

    /// Under way for long enough that any of the six run at the same time overlap.
    private func underWay() async throws {
        await Self.inFlight.enter()
        try await Task.sleep(for: .milliseconds(500))
        let most = await Self.inFlight.most
        await Self.inFlight.leave()
        if let width = Self.width {
            #expect(most <= width, "\(most) of these tests ran at once under a width of \(width): the toolchain no longer honours SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH")
        }
    }

    @Test func first() async throws { try await underWay() }
    @Test func second() async throws { try await underWay() }
    @Test func third() async throws { try await underWay() }
    @Test func fourth() async throws { try await underWay() }
    @Test func fifth() async throws { try await underWay() }
    @Test func sixth() async throws { try await underWay() }
}
