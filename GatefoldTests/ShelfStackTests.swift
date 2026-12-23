import SwiftUI
import UIKit
import XCTest
@testable import Gatefold

/// The shelf has no navigation bar of its own, hidden or not. Its NavigationStack pushed nothing (Catalogs and
/// sign-in bring their own stacks) and hid its bar, and that hidden bar stayed laid out under the reader: each time
/// the controls brought the status bar in, UIKit slid the hidden bar 32 pt under the cover. On main's run
/// 46285674021 one of those slides was started twice and stopped once on a bar out of the layer tree, so XCTest's
/// count of running animations never came back to zero and a tap waited out its 60 s twice
/// ("xctest hold: … on UIKitNavigationBar … off any superlayer, hidden").
@MainActor
final class ShelfStackTests: XCTestCase {
    private struct Shelf: View {
        @Namespace private var covers
        var body: some View { LibraryView(namespace: covers) { _ in } }
    }

    private func controllers(under root: UIViewController) -> [UIViewController] {
        [root] + root.children.flatMap { controllers(under: $0) }
    }

    func testTheShelfHasNoNavigationController() async throws {
        let app = AppModel(sync: StubSync(), libraryRoot: URL.temporaryDirectory.appending(path: "shelf-stack-\(UUID().uuidString)"))
        let host = UIHostingController(rootView: Shelf().environment(app))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        // SwiftUI builds the stack's controller once the hosting view is laid out.
        for _ in 0..<5 {
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
        let stacks = controllers(under: host).filter { $0 is UINavigationController }
        XCTAssertTrue(stacks.isEmpty, "the shelf keeps no navigation controller (and so no hidden bar): \(stacks.map { String(describing: type(of: $0)) })")
    }

    /// A phone on its side: an inset at both ends. The shelf counted the leading one into the space it measures itself
    /// in, so it grew by that much a layout, without end, and the app froze (anyhoo run 51320886122).
    func testTheShelfSettlesWithAnInsetAtBothSides() async throws {
        final class Widths { var seen: [CGFloat] = [] }
        let widths = Widths()
        let app = AppModel(sync: StubSync(), libraryRoot: URL.temporaryDirectory.appending(path: "shelf-stack-\(UUID().uuidString)"))
        let host = UIHostingController(rootView: Shelf()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widths.seen.append($0) }
            .environment(app))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 912, height: 420))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        // On top of what this device's own window already insets.
        let own = window.safeAreaInsets
        host.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 68 - min(own.left, 68), bottom: 0, right: 68 - min(own.right, 68))
        for _ in 0..<20 {
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
        let safe = host.view.bounds.width - host.view.safeAreaInsets.left - host.view.safeAreaInsets.right
        XCTAssertGreaterThan(host.view.safeAreaInsets.left, 0, "the window has an inset at its leading side, or this tests nothing")
        XCTAssertEqual(widths.seen.last ?? 0, safe, accuracy: 0.5, "the shelf keeps the safe width; it was \(widths.seen.suffix(6))")
    }
}
