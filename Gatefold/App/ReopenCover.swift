import SwiftUI
import UIKit

/// Brings a reopened book's reader up over the picture of his page without a slide. UIKit presents the reader, so
/// UIKit's animations are held off until it says the reader is up. They were held off for 100 ms: a launch that kept
/// main busy for longer had them back before the reader was presented, and his page slid up over itself (anyhoo#1615).
@MainActor @Observable
final class ReopenCover {
    /// UI tests only: how far, in points, the reader was drawn from its place as it came up, and in how many frames
    /// that was looked at.
    private(set) var moved: (points: Double, frames: Int)?
    @ObservationIgnored private var held = false
    @ObservationIgnored private var limit: Task<Void, Never>?

    /// Call before the reader is asked for.
    func hold() {
        held = true
        UIView.setAnimationsEnabled(false)
        // A reader that never comes up leaves the rest of the app its animations.
        limit = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, held else { return }
            readerLog.notice("reopen: the reader wasn't up after 5 s, so animations are back on")
            release()
        }
    }

    /// UI tests only: between the reader being asked for and UIKit presenting it, main is busy for `seconds`, then runs
    /// what waited for it, timers included. A busy launch took that order only some of the time, and slid only then.
    static func stall(_ seconds: Double) async {
        hang(seconds)
        try? await Task.sleep(for: .milliseconds(500))
    }

    private static func hang(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }

    fileprivate func up() {
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            release()
        }
    }

    fileprivate func saw(_ points: Double, frames: Int) { moved = (points, frames) }

    private func release() {
        guard held else { return }
        held = false
        limit?.cancel()
        UIView.setAnimationsEnabled(true)
    }
}

/// Behind the reader: tells its `ReopenCover` when UIKit has it up.
struct ReopenCoverUp: UIViewControllerRepresentable {
    let cover: ReopenCover

    func makeUIViewController(context: Context) -> Controller { Controller(cover: cover) }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        private let cover: ReopenCover
        private var link: CADisplayLink?
        private var farthest = 0.0
        private var frames = 0
        private var ends: Date?

        init(cover: ReopenCover) {
            self.cover = cover
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
        }

        override func viewIsAppearing(_ animated: Bool) {
            super.viewIsAppearing(animated)
            guard LaunchOptions.isUITest, link == nil, ends == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard ends == nil else { return }
            ends = Date().addingTimeInterval(1)
            cover.up()
        }

        @objc private func frame(_ link: CADisplayLink) {
            if let window = view.window, let shown = view.layer.presentation(), let screen = window.layer.presentation() {
                let at = shown.convert(CGPoint.zero, to: screen), place = view.convert(CGPoint.zero, to: window)
                farthest = max(farthest, hypot(at.x - place.x, at.y - place.y))
                frames += 1
            }
            guard let ends, Date() >= ends else { return }
            link.invalidate()
            self.link = nil
            if frames > 0 { cover.saw(farthest, frames: frames) }
        }
    }
}
