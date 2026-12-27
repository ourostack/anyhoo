import Foundation
import Testing

/// Suites that put a page or a view on screen run one at a time, while the other suites run up to three tests at a time
/// beside them (`app.yml`'s unit job). They share what the app has one of: its scene and key window, WebKit's page
/// processes, the web view a closed book hands on, the turns to count in. Beside each other they failed a different test
/// each time (#1191, #1208: three host tests in five unit runs).
///
/// On the suite, not its tests: a suite waits here before any of its tests asks for one of the three places, so waiting
/// takes no place from the suites that can run.
struct OneHostAtATime: SuiteTrait, TestScoping {
    /// True in the suite whose turn it is.
    @TaskLocal static var isMyTurn = false

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        await HostTurns.shared.take()
        do {
            try await Self.$isMyTurn.withValue(true) { try await function() }
        } catch {
            await HostTurns.shared.giveBack()
            throw error
        }
        await HostTurns.shared.giveBack()
    }
}

extension Trait where Self == OneHostAtATime {
    /// See `OneHostAtATime`. For any suite that makes a reader's host, a web view or a window.
    static var oneHostAtATime: Self { Self() }
}

/// Whose turn it is, in the order they asked.
private actor HostTurns {
    static let shared = HostTurns()
    private var taken = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func take() async {
        guard taken else { taken = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    /// Handed straight to the next in line, so no suite can take it in between.
    func giveBack() {
        if waiting.isEmpty { taken = false } else { waiting.removeFirst().resume() }
    }
}

/// The trait does what it says: these two suites hold their turn across a wait, and neither ever sees the other in it.
private actor InTurn {
    static let shared = InTurn()
    private var now = 0
    func enter() -> Int { now += 1; return now }
    func leave() { now -= 1 }
}

private func onlyOneInTurn() async throws {
    let inTurn = await InTurn.shared.enter()
    try await Task.sleep(for: .milliseconds(200))
    await InTurn.shared.leave()
    #expect(OneHostAtATime.isMyTurn, "the suite's turn doesn't reach its tests")
    #expect(inTurn == 1, "\(inTurn) suites had their turn at once")
}

@Suite(.serialized, .oneHostAtATime) struct OneHostAtATimeFirstTests {
    @Test func holdsItsTurn() async throws { try await onlyOneInTurn() }
}

@Suite(.serialized, .oneHostAtATime) struct OneHostAtATimeSecondTests {
    @Test func holdsItsTurn() async throws { try await onlyOneInTurn() }
}
