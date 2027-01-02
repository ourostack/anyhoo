import GatefoldCore
import QuartzCore
import UIKit

/// Watches the frames of the 30 s after he asks for a book (`OpenHolds`) and sends its holds, counted by bucket, with
/// the longest and whether it was the first open since launch (gatefold#832). An open that leaves the screen inside the
/// 30 s (to the background, or under Control Center, a call or a system alert) is not sent, and neither is one a later
/// open cuts short.
@MainActor
final class OpenHoldWatch: NSObject {
    private static var current: OpenHoldWatch?
    private static var opensSinceLaunch = 0

    private var holds: OpenHolds
    private let firstSinceLaunch: Bool
    private var link: CADisplayLink?
    private var observers: [NSObjectProtocol] = []

    private init(asked: Double, firstSinceLaunch: Bool) {
        holds = OpenHolds(asked: asked)
        self.firstSinceLaunch = firstSinceLaunch
    }

    /// He asked for a book (a tap on it, or on one opened ahead of the tap behind the shelf).
    static func asked() {
        asked(inBackground: UIApplication.shared.applicationState == .background) { firstSinceLaunch in
            let watch = OpenHoldWatch(asked: CACurrentMediaTime(), firstSinceLaunch: firstSinceLaunch)
            current = watch
            watch.start()
        }
    }

    /// Watches now, or, `inBackground`, once the app comes forward: a launch into the last book asks for it while iOS can
    /// still count the app as in the background, and those opens were never sent (gatefold#1070). Not one another open
    /// followed meanwhile, nor one the app came forward for long after, which nobody was waiting for.
    static func asked(inBackground: Bool, center: NotificationCenter = .default, now: @escaping @MainActor () -> Date = { Date() },
                      watch: @escaping @MainActor (_ firstSinceLaunch: Bool) -> Void) {
        opensSinceLaunch += 1
        let open = opensSinceLaunch
        current?.stop(send: false)
        LaunchHoldWatch.whenForward(inBackground: inBackground, center: center, now: now) { waitedMs in
            guard open == opensSinceLaunch, LaunchHold.isHisLaunch(cameForwardAfterMs: waitedMs ?? 0) else { return }
            watch(open == 1)
        }
    }

    private func start() {
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        let leave: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.holds.left()
                self.stop(send: true)
            }
        }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main, using: leave),
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main, using: leave),
            center.addObserver(forName: GatefoldTelemetry.switched, object: GatefoldTelemetry.shared, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop(send: false) }
            },
        ]
    }

    @objc private func frame(_ link: CADisplayLink) {
        holds.frame(at: link.timestamp)
        if holds.isOver { stop(send: true) }
    }

    private func stop(send: Bool) {
        guard link != nil else { return }
        link?.invalidate()
        link = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if Self.current === self { Self.current = nil }
        guard send, let report = holds.report else {
            readerLog.notice("open: its holds aren't sent; it left the screen, another open began or the counts were switched inside the 30 s")
            return
        }
        let counts = OpenHolds.Bucket.allCases.map { "\($0.rawValue) \(report.count($0))" }.joined(separator: ", ")
        readerLog.notice("open: main held \(report.holds, privacy: .public) times in the 30 s after the ask (\(counts, privacy: .public)), the longest \(report.longestMs, privacy: .public) ms; first since launch \(self.firstSinceLaunch, privacy: .public)")
        GatefoldTelemetry.shared.capture("gatefold_open_holds",
                                         properties: GatefoldTelemetry.openHoldsProperties(report, firstSinceLaunch: firstSinceLaunch))
    }
}
