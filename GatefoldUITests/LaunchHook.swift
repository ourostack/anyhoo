import ObjectiveC
import XCTest

/// The UI-test bundle's principal class (`NSPrincipalClass`, project.yml): made once when the bundle loads,
/// before any test, so every launch of the app, in every test class, runs `LaunchHook`, and every test fails if its app
/// held XCTest's idle wait (`IdleGuard`).
@objc(GatefoldUITestsPrincipal)
final class GatefoldUITestsPrincipal: NSObject {
    override init() {
        super.init()
        LaunchHook.install()
        XCTestObservationCenter.shared.addTestObserver(IdleGuard.shared)
    }
}

/// Runs before every launch of the app: names the file the app writes its idle holds to (`IdleGuard`) and notes when it
/// launched (`AppGone`). Ouro Feel, linked into this bundle, also turns off os_log's copy to the app's stderr there
/// (gatefold#28, ourostack/ouro-ui-apple#559).
enum LaunchHook {
    static func install() { _ = swapped }

    private static let swapped: Void = {
        let type: AnyClass = XCUIApplication.self
        guard let original = class_getInstanceMethod(type, #selector(XCUIApplication.launch)),
              let replacement = class_getInstanceMethod(type, #selector(XCUIApplication.gatefoldLaunch))
        else { return }
        method_exchangeImplementations(original, replacement)
    }()
}

extension XCUIApplication {
    /// Swapped with `launch` (`LaunchHook`), then runs XCTest's own launch.
    /// `dynamic` keeps the call below going through the swap, so it reaches XCTest's launch at any optimization.
    @objc fileprivate dynamic func gatefoldLaunch() {
        // Names the file the app writes its idle holds to (`IdleGuard`).
        IdleGuard.shared.prepare(self)
        // And notes when, so a crash report from an earlier launch is never named as this one's (`AppGone`).
        AppGone.launched = Date()
        gatefoldLaunch()
    }
}
