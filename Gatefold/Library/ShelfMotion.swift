import SwiftUI

/// Whether the shelf is being scrolled, so work he didn't ask for keeps out of the way of his finger: the books opened
/// ahead of a tap each launch a page process (gatefold#313).
@MainActor final class ShelfMotion {
    static let shared = ShelfMotion()
    /// How long the shelf has been let alone before the next book opens behind it.
    static let still: Duration = .seconds(1)

    private var movedAt: ContinuousClock.Instant?
    private(set) var isMoving = false

    func changed(moving: Bool) {
        isMoving = moving
        movedAt = .now
    }

    /// How much longer the shelf must be let alone: nil while it moves, zero once it is still.
    func stillIn(now: ContinuousClock.Instant = .now) -> Duration? {
        if isMoving { return nil }
        guard let movedAt else { return .zero }
        return max(.zero, Self.still - (now - movedAt))
    }

    /// Returns once the shelf has been still for `still`, at once if it already has, or when cancelled.
    func untilStill() async {
        while !Task.isCancelled, stillIn() != .zero {
            try? await Task.sleep(for: stillIn() ?? .milliseconds(200))
        }
    }
}

extension View {
    /// This scroll view's movement counts as the shelf's.
    func movesTheShelf() -> some View {
        onScrollPhaseChange { _, new in ShelfMotion.shared.changed(moving: new != .idle) }
            // Gone mid-scroll, it says no more: nothing may wait on it.
            .onDisappear { ShelfMotion.shared.changed(moving: false) }
    }
}
