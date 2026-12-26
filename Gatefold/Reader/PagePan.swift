import UIKit
import UIKit.UIGestureRecognizerSubclass

/// The page's drag, which keeps how long his finger rested before it lifted. Timed by the touches themselves, so main
/// held between his last move and the lift neither hides a rest nor makes one up (gatefold#110).
final class PagePan: UIPanGestureRecognizer {
    private var movedAt: TimeInterval?
    private(set) var stillBeforeLift: TimeInterval = 0

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        // A second finger down doesn't end the first one's rest.
        if movedAt == nil, let touch = touches.first { movedAt = touch.timestamp; stillBeforeLift = 0 }
        super.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch = touches.first { movedAt = event.coalescedTouches(for: touch)?.last?.timestamp ?? touch.timestamp }
        super.touchesMoved(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch = touches.first, let movedAt { stillBeforeLift = max(0, touch.timestamp - movedAt) }
        super.touchesEnded(touches, with: event)
    }

    override func reset() {
        super.reset()
        movedAt = nil
    }
}
