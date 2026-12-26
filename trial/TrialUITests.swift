import XCTest

/// A trial of anyhoo#1377, #1387 and #1396 on two commits. Prints what it saw; made-up reading of bundled public-domain books.
@MainActor
final class TrialUITests: XCTestCase {
    private var app: XCUIApplication!
    override func setUp() { continueAfterFailure = true; executionTimeAllowance = 3600; app = XCUIApplication() }

    private let base = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                        "-GatefoldSignedIn", "YES", "-GatefoldAllowReopen", "YES", "-GatefoldNoLatency", "YES"]
    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    private func probe(_ id: String) -> String { let e = el(id); return e.exists ? (e.value as? String ?? "") : "" }
    private var shown: String { probe("reader.shownPlace") }
    private func say(_ s: String) { print("TRIAL \(s)") }
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    private func wait(_ seconds: Double, _ done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if app.state == .notRunning { return false }; if done() { return true }; pause(0.2) }
        return done()
    }
    /// The page's words once shown, uncovered and unchanged for 2.5 s.
    private func settled(_ timeout: Double = 120) -> String {
        let end = Date().addingTimeInterval(timeout)
        var last = "", since = Date()
        while Date() < end, app.state != .notRunning {
            let ready = probe("reader.pageReady") == "1" && !el("reader.reopenPicture").exists
            let now = ready ? probe("reader.visibleText") : ""
            if now != last { last = now; since = Date() }
            if !now.isEmpty, Date().timeIntervalSince(since) > 2.5 { return now }
            pause(0.3)
        }
        return last
    }
    private func turn() -> Bool {
        let before = shown
        el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        return wait(60) { let now = shown; return !now.isEmpty && now != before }
    }
    private func head(_ s: String) -> String { String(s.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(50)) }
    private func open(_ book: String, _ at: String, _ extra: [String] = []) -> String {
        app.launchArguments = base + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldOpenBook", book, "-GatefoldGoTo", at] + extra
        app.launch()
        return settled()
    }
    private func reopen() -> String { app.launchArguments = base; app.launch(); return settled() }
    private func shot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["TRIAL_SHOTS"] else { return }
        try? XCUIScreen.main.screenshot().image.jpegData(compressionQuality: 0.6)?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".jpg"))
    }

    /// #1387: he turns a page and the app dies 3 s into the save, with no leave. `slow`: the chapter takes 20 s to read.
    private func crash(slow: Bool, rounds: Int) {
        let what = slow ? "crash-slow" : "crash-normal"
        var kept = 0, lost = 0, bad = 0
        for r in 1...rounds {
            let first = open("gutenberg-pride-and-prejudice", ["0.31", "0.45", "0.62"][(r - 1) % 3],
                             ["-TrialKillAfter", "3"] + (slow ? ["-TrialSlowRead", "20"] : []))
            let opened = shown
            guard !first.isEmpty, turn() else { bad += 1; say("\(what) \(r): no result, the turn never happened (words \(!first.isEmpty), state \(app.state.rawValue))"); continue }
            let turned = shown
            guard app.wait(for: .notRunning, timeout: 40) else { bad += 1; say("\(what) \(r): no result, the app didn't die"); continue }
            let back = reopen(), place = shown
            let result = place == turned ? "KEPT" : place == opened ? "LOST" : "OTHER"
            if place == turned { kept += 1 } else { lost += 1 }
            say("\(what) \(r): \(result) opened \(opened) turned to \(turned) reopened \(place) saved \(probe("reader.savedPlace")) words before [\(head(first))] after [\(head(back))]")
            shot("\(what)-\(r)")
        }
        say("\(what) SUMMARY kept \(kept) lost \(lost) no-result \(bad)")
    }
    func test1CrashWhileTheChapterIsSlow() { crash(slow: true, rounds: 6) }
    func test2CrashWithAnOrdinaryChapter() { crash(slow: false, rounds: 3) }

    /// What Ari would do: read into a chapter, close, come back.
    func test3CloseMidChapterAndReopen() {
        var same = 0, off = 0, bad = 0, r = 0
        for (book, at) in [("gutenberg-pride-and-prejudice", "0.31"), ("gutenberg-moby-dick", "0.53"), ("gutenberg-dracula", "0.44"), ("gutenberg-emma", "0.62")] {
            _ = open(book, at)
            for way in ["shelf", "home", "quit"] {
                r += 1
                for _ in 1...(r % 3 + 1) { _ = turn() }
                let left = settled(60), place = shown
                guard !left.isEmpty else { bad += 1; say("close \(r) \(way): no result, no words"); _ = open(book, at); continue }
                var back = ""
                if way == "shelf" {
                    let close = app.buttons["reader.close"].firstMatch
                    for _ in 0..<4 where !close.exists { el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap(); pause(1.5) }
                    if close.exists { close.tap() }
                    let cover = el("book.\(book)")
                    guard wait(30, { cover.exists && cover.isHittable }) else { bad += 1; say("close \(r) shelf: no result, couldn't get back to the shelf"); _ = open(book, at); continue }
                    pause(2); cover.tap(); pause(1.5)
                    back = settled()
                } else {
                    if way == "home" { XCUIDevice.shared.press(.home); pause(4) } else { pause(1) }
                    app.terminate(); _ = app.wait(for: .notRunning, timeout: 30)
                    back = reopen()
                }
                let ok = head(back) == head(left)
                if ok { same += 1 } else { off += 1 }
                say("close \(r) \(way) \(book): \(ok ? "SAME" : "DIFFERENT") left \(place) [\(head(left))] back \(shown) [\(head(back))]")
                shot("close-\(r)-\(way)")
            }
            app.terminate()
        }
        say("close SUMMARY same \(same) different \(off) no-result \(bad)")
    }

    /// #1396: reopen deep in a chapter again and again, the second half with the Mac kept busy.
    func test4ReopenDeepAgainAndAgain() {
        let left = open("gutenberg-moby-dick", "0.53")
        _ = turn(); _ = turn()
        let words = settled(), place = shown
        guard !left.isEmpty, !words.isEmpty else { say("reopen SUMMARY no result: never opened"); return }
        pause(3); XCUIDevice.shared.press(.home); pause(4); app.terminate()
        var same = 0, off = 0, bad = 0
        for r in 1...20 {
            let busy = r > 10
            let flag = StopFlag()
            if busy { for _ in 0..<4 { Thread.detachNewThread { var x = 1.0; while !flag.on { for _ in 0..<100_000 { x = (x * 1.0000001).truncatingRemainder(dividingBy: 1e6) + 1 } } } } }
            let back = reopen()
            flag.on = true
            let now = shown
            if back.isEmpty { bad += 1; say("reopen \(r): no result, no words"); app.terminate(); continue }
            let ok = head(back) == head(words)
            if ok { same += 1 } else { off += 1; shot("reopen-\(r)-different") }
            say("reopen \(r)\(busy ? " busy" : ""): \(ok ? "SAME" : "DIFFERENT") left \(place) [\(head(words))] back \(now) [\(head(back))]")
            app.terminate(); _ = app.wait(for: .notRunning, timeout: 30)
        }
        say("reopen SUMMARY same \(same) different \(off) no-result \(bad)")
    }

    /// #1377: he jumps to a chapter that fails to come up, and another device's place arrives as it is loaded again.
    private func reload(cloud: Bool, rounds: Int) {
        let what = cloud ? "reload-cloud" : "reload-alone"
        for r in 1...rounds {
            let words = open("gutenberg-pride-and-prejudice", "0.52", ["-GatefoldLoseChapterLoad", "YES", "-GatefoldNoChapterKeptReady", "YES"]
                + (cloud ? ["-GatefoldRemoteAheadAfter", "0", "-GatefoldRemoteAheadTo", "0.9", "-TrialRemoteOnReload", "YES"] : []))
            guard !words.isEmpty else { say("\(what) \(r): no result, never opened"); continue }
            for _ in 0..<4 where !app.buttons["reader.contents"].exists { el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap(); pause(2) }
            guard app.buttons["reader.contents"].exists else { say("\(what) \(r): no result, no controls"); continue }
            app.buttons["reader.contents"].tap()
            let window = app.windows.firstMatch
            func row() -> XCUIElement? { (37...39).map { el("contents.entry.\($0)") }.last { $0.exists && window.frame.insetBy(dx: 0, dy: 120).contains($0.frame) } }
            _ = wait(20) { el("contents.entry.37").exists || el("contents.entry.30").exists }
            for _ in 0..<5 where row() == nil {
                let below = (37...39).contains { let e = el("contents.entry.\($0)"); return !e.exists || e.frame.minY > window.frame.midY }
                window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: below ? 0.7 : 0.35)).press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: below ? 0.35 : 0.7)))
                pause(1)
            }
            guard let target = row() else { say("\(what) \(r): no result, chapter not in the list"); continue }
            let chapter = target.identifier
            target.tap()
            let t = Date()
            let ended = wait(150) { let v = probe("reader.neverPlaced"); return v.hasPrefix("reloaded") || v.hasPrefix("shown at its anchor") }
            let how = probe("reader.neverPlaced"), took = Date().timeIntervalSince(t)
            pause(4)
            let at = shown, before = settled(40)
            shot("\(what)-\(r)-came-up")
            var moved = 0
            for _ in 0..<3 {
                let w = probe("reader.visibleText"), p = shown
                el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
                if wait(12, { probe("reader.visibleText") != w || shown != p }) { moved += 1 }
                pause(1.5)
            }
            shot("\(what)-\(r)-after-turns")
            say("\(what) \(r): \(ended ? how : "NEVER ENDED (\(how))") after \(String(format: "%.1f", took)) s, to \(chapter), at \(at), offer \(app.buttons["banner.jump"].exists), turns that moved \(moved) of 3, now \(shown) [\(head(before))] -> [\(head(probe("reader.visibleText")))]")
            app.terminate()
        }
    }
    func test5AFailedChapterWithAnotherDevicesPlace() { reload(cloud: true, rounds: 4) }
    func test6AFailedChapterAlone() { reload(cloud: false, rounds: 2) }
}

/// Tells the busy threads to stop.
final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var on: Bool { get { lock.lock(); defer { lock.unlock() }; return value } set { lock.lock(); value = newValue; lock.unlock() } }
}
