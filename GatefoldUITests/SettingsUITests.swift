import XCTest

/// Settings, from the shelf's account button. What its switch stops is `GatefoldTelemetryTests`' to check; here it turns
/// off at a tap and is still off at the next launch.
@MainActor
final class SettingsUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testTheCountsStayOffOnceTurnedOff() {
        let app = XCUIApplication()
        let shelf = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                     "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES"]
        app.launchArguments = shelf + ["-GatefoldReset", "YES"]
        app.launch()
        let counts = openSettings(app)
        // Another test's app on this simulator may have left it off.
        if !reads(counts, on: true) { counts.tap() }
        expect(counts, on: true)
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = "settings"
        picture.lifetime = .keepAlways
        add(picture)
        counts.tap()
        expect(counts, on: false)
        // Leaving first lets iOS save the choice before the app ends.
        XCUIDevice.shared.press(.home)
        // A Duo simulator can miss the Home press (ReopenLandingUITests).
        if !app.wait(for: .runningBackground, timeout: 3) {
            XCUIApplication(bundleIdentifier: "com.apple.springboard").activate()
        }
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 30), "the app left the screen")
        app.terminate()

        app.launchArguments = shelf
        app.launch()
        let again = openSettings(app)
        expect(again, on: false)
        again.tap()
        expect(again, on: true)
    }

    private func openSettings(_ app: XCUIApplication) -> XCUIElement {
        let account = app.descendants(matching: .any)["library.account"].firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 60), "the shelf's account button")
        account.tap()
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 30), "the account menu offers Settings")
        settings.tap()
        let counts = app.descendants(matching: .any)["settings.counts"].firstMatch
        XCTAssertTrue(counts.waitForExistence(timeout: 30), "Settings has the switch")
        return counts
    }

    /// iOS gives a switch's state as "1" or as the words it reads aloud.
    private func reads(_ counts: XCUIElement, on: Bool) -> Bool {
        (on ? ["1", "On"] : ["0", "Off"]).contains(counts.value as? String ?? "")
    }

    private func expect(_ counts: XCUIElement, on: Bool) {
        let until = Date().addingTimeInterval(30)
        while Date() < until, !reads(counts, on: on) { usleep(200_000) }
        XCTAssertTrue(reads(counts, on: on), "the switch reads \(counts.value ?? "nothing"), and should be \(on ? "on" : "off")")
    }
}
