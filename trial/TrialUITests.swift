import OuroHXTesting
import XCTest

/// Tries anyhoo#1576's fixes on the builds' commits, the same steps on each. Prints what it saw as lines starting TRIAL; never fails.
/// A made-up book; no real account.
@MainActor
final class TrialUITests: XCTestCase {
    private var app: XCUIApplication!
    private var hinge: OuroDuoHinge?
    override func setUp() {
        continueAfterFailure = true
        executionTimeAllowance = 7200
        app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
    }
    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        try? hinge?.set(.closed)
    }

    // MARK: Tools

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    private func probe(_ id: String) -> String { let e = el(id); return e.exists ? (e.value as? String ?? "") : "" }
    private func short(_ p: String) -> String {
        guard let at = p.lastIndex(of: "@") else { return p }
        let file = p[..<at].split(separator: "-").last.map(String.init) ?? String(p[..<at])
        return file.replacingOccurrences(of: ".htm.html", with: "").replacingOccurrences(of: ".htm.xhtml", with: "") + String(p[at...])
    }
    private var shown: String { short(probe("reader.shownPlace")) }
    private var saved: String { short(probe("reader.savedPlace")) }
    private var words: String { probe("reader.visibleText") }
    private let build = ProcessInfo.processInfo.environment["TRIAL_BUILD"] ?? "?"
    private func say(_ s: String) { print("TRIAL build \(build) | \(s)") }
    private func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    private func wait(_ seconds: Double, _ done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if app.state == .notRunning { return false }; if done() { return true }; pause(0.15) }
        return done()
    }
    /// The page's words once shown, uncovered and unchanged for 2.5 s.
    private func settled(_ timeout: Double = 120) -> String {
        let end = Date().addingTimeInterval(timeout)
        var last = "", since = Date()
        while Date() < end, app.state != .notRunning {
            let ready = probe("reader.pageReady") == "1" && !el("reader.reopenPicture").exists && !el("reader.veil").exists
            let now = ready ? words : ""
            if now != last { last = now; since = Date() }
            if !now.isEmpty, Date().timeIntervalSince(since) > 2.5 { return now }
            pause(0.3)
        }
        return last
    }
    private func tap(_ x: Double, _ y: Double = 0.5) { app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap() }
    private func start(_ args: [String]) { app.launchArguments = args + ["-TrialCmd", cmd]; app.launch() }
    private func leave(_ wait: Double = 3) {
        XCUIDevice.shared.press(.home); pause(wait)
        app.terminate(); _ = app.wait(for: .notRunning, timeout: 30)
    }
    private var controlsUp: Bool { app.buttons["reader.contents"].exists }
    private func controls() -> Bool {
        for _ in 0..<4 { if controlsUp { return true }; tap(0.5); if wait(4, { controlsUp }) { return true } }
        return controlsUp
    }
    /// Opens Contents and taps the row whose name holds `name`. Returns as soon as the tap is sent.
    private func contents(_ name: String) -> Bool {
        guard controls() else { return false }
        app.buttons["reader.contents"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", name)).firstMatch
        _ = wait(10) { app.collectionViews.firstMatch.exists }
        pause(0.8)
        return ContentsRow.tap(row, in: app).ok
    }
    private func shot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["TRIAL_SHOTS"] else { return }
        try? XCUIScreen.main.screenshot().image.jpegData(compressionQuality: 0.6)?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".jpg"))
    }
    private var cmd: String { (ProcessInfo.processInfo.environment["TRIAL_SHOTS"] ?? NSTemporaryDirectory()) + "/cmd" }
    private func command(_ word: String) -> String {
        try? FileManager.default.removeItem(atPath: cmd + ".out")
        try? word.write(toFile: cmd, atomically: false, encoding: .utf8)
        var out = ""
        _ = wait(10) { out = (try? String(contentsOfFile: cmd + ".out", encoding: .utf8)) ?? ""; return !out.isEmpty }
        return out.isEmpty ? "no answer" : out
    }
    /// A made-up book, brought in as if from Files and opened from the shelf.
    private func openMade(_ file: String, _ title: String, _ extra: [String] = []) -> String {
        start(["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldAllowReopen", "YES",
               "-GatefoldNoLatency", "YES", "-GatefoldReset", "YES", "-GatefoldArrive", file, "-GatefoldNoWarm", "YES"] + extra)
        let tile = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'book.' AND label CONTAINS %@", title)).firstMatch
        guard wait(60, { tile.exists }) else { say("made: no tile for \(title)"); shot("made-\(file)-none"); return "" }
        pause(2); tile.tap()
        return settled()
    }
    private func reopenMade(_ extra: [String] = []) -> String {
        start(["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldAllowReopen", "YES", "-GatefoldNoLatency", "YES", "-GatefoldNoWarm", "YES"] + extra)
        return settled()
    }

    private func down() { if controlsUp { tap(0.5); _ = wait(5) { !controlsUp } } }
    private func since(_ d: Date) -> String { String(format: "%.1f", Date().timeIntervalSince(d)) }
    private func fileOf(_ p: String) -> String { p.split(separator: "@").first.map(String.init) ?? "" }
    /// Counts by way, printed at the end of a test, or when its time is up.
    private var tally: [String: [String: Int]] = [:]
    private func count(_ way: String, _ what: String) { tally[way, default: [:]][what, default: 0] += 1 }
    private func summary(_ issue: String) {
        for (way, counts) in tally.sorted(by: { $0.key < $1.key }) {
            say("\(issue) SUMMARY \(way): " + counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ") + " of \(counts.values.reduce(0, +))")
        }
        tally = [:]
    }

    // MARK: The Own English book, whose every word carries its own number

    private let own = "trial-ltr-own", ownTitle = "Own English"
    /// The page's first and last words, each as its count from the book's start.
    private func span(_ text: String) -> (Int, Int)? {
        let found = text.matches(of: /\d{6,7}/).compactMap { Int($0.output) }.map { ($0 / 100_000 - 1) * 2700 + ($0 / 100 % 1000 - 1) * 45 + $0 % 100 }
        guard let a = found.first, let b = found.last else { return nil }
        return (a, b)
    }
    private func spot(_ at: Int) -> String { "c\(at / 2700 + 1) p\(at % 2700 / 45 + 1)" }
    private func spot(_ s: (Int, Int)?) -> String { s.map { "\(spot($0.0)) to \(spot($0.1))" } ?? "no words" }
    private func holds(_ s: (Int, Int), _ at: Int, _ near: Int = 5) -> Bool { s.0 - near <= at && at <= s.1 + near }
    private func drag(up: Bool = true, by: Double = 0.45) {
        let a = app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: up ? 0.75 : 0.75 - by)), b = app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: up ? 0.75 - by : 0.75))
        a.press(forDuration: 0.03, thenDragTo: b)
    }

    // MARK: In Scroll, a chapter that never comes up, placed by the app itself (#1497, #1620)

    private let scroll = ["-GatefoldPageTurn", "scroll", "-GatefoldNoChapterKeptReady", "YES"]
    private var message: Bool { app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "This page didn")).firstMatch.exists }

    /// One go: the book opened afresh, a jump whose chapter loses its load and its reload's, and where the line asked for ends
    /// up once the app has shown the page itself. With the last resort not run, there is no result.
    private func unplaced(_ r: Int, _ move: String, _ line: String, _ why: String) {
        func bad(_ reason: String) { count(why, "NO RESULT"); say("#1497 \(r) \(move) (\(why)): NO RESULT, \(reason)"); shot("1497-\(r)-none") }
        guard !openMade(own, ownTitle, scroll + ["-GatefoldLoseChapterLoad", "YES", "-TrialLoadsToLose", "2"]).isEmpty else { return bad("not opened") }
        pause(2); down()
        let began = Date()
        let did = command("do " + move)
        guard wait(120, { probe("reader.neverPlaced").hasPrefix("shown at its anchor") }) else {
            return bad("the app never had to place the page itself (\(did); last resort \"\(probe("reader.neverPlaced"))\"); \(command("where " + line))")
        }
        let up = since(began)
        pause(3)
        let at = command("where " + line), early = message
        shot("1497-\(r)")
        pause(20)
        let later = command("where " + line), late = message
        // With the bars up, whether they cover it; away from Try again, which stands mid-screen.
        tap(0.5, 0.3); pause(2); shot("1497-\(r)-bars")
        let verdict = String(at.split(separator: ":").first ?? "none")
        count(why, verdict == "none" || verdict == "no answer" ? "NO RESULT" : verdict)
        count("the words \"This page didn't load.\" over the page (#1620)", early || late ? "UP" : "NOT UP")
        say("#1497 \(r) \(move) (\(why)): \(at); shown by the app after \(up) s, off by \(probe("reader.anchorMiss")); 20 s later \(later == at ? "the same" : later); #1620 message \(early ? "up" : "not up") then \(late ? "up" : "not up")")
    }
    func test1497() { lastResort() }
    func test1497Folded() {
        do { let h = try OuroDuoHinge(); try h.set(.closed); hinge = h } catch { say("no hinge, no result: \(error)"); return }
        lastResort()
    }
    private func lastResort() {
        let end = Date().addingTimeInterval(50 * 60)
        guard !openMade(own, ownTitle, scroll).isEmpty else { say("#1497: NO RESULT, the book didn't open"); return }
        // (the jump, the line to look at, why)
        var goes: [(String, String, String)] = [
            ("link c8.xhtml", "h1", "a chapter opened at its start"),
            ("place 3 1", "3 1", "a place, the chapter's first words"),
            ("place 7 60 end", "7 60 end", "a place, the chapter's last words")]
        for c in [3, 7] {
            _ = command("do place \(c) 30"); pause(2); _ = settled(60)
            let parts = command("tops").split(separator: " ").map(String.init)
            guard parts.count > 40, let h = Int(parts[0]), let inset = Int(parts[1]), h > inset else { say("#1497: couldn't measure c\(c): \(parts.prefix(4))"); continue }
            // Moved by whole screens from the chapter's top, a line this far down its screen ends that much less than a screen
            // up, under the top bar: the nearest to the top first.
            let under = parts.dropFirst(2).compactMap { s -> (p: Int, left: Int)? in
                let n = s.split(separator: ":").compactMap { Int($0) }
                return n.count == 2 && n[0] > 1 && n[0] < 57 && n[1] % h > h - inset + 5 && n[1] % h < h - 25 ? (n[0], n[1] % h - (h - inset)) : nil
            }.sorted { $0.left < $1.left }
            say("#1497: c\(c), screen \(h), top inset \(inset), lines 148's moves would leave under the bar: \(under.map { "p\($0.p) at \($0.left)" })")
            for u in under.prefix(2) { goes.append(("link c\(c).xhtml#p\(u.p)", "\(c) \(u.p)", "a link to a line 148's moves leave under the top bar")) }
        }
        for (r, go) in goes.enumerated() {
            if Date() > end { say("#1497: stopped at its time limit after \(r)"); break }
            unplaced(r + 1, go.0, go.1, go.2)
        }
        summary("#1497")
    }
    /// For #1620's branch: only the link to a chapter's start, twice.
    func test1620() {
        for r in 1...2 { unplaced(r, "link c8.xhtml", "h1", "a chapter opened at its start") }
        summary("#1620")
    }

    // MARK: In Scroll, Readium names the file's start again after a touch that moves nothing (#152)

    /// The first and last words on the screen, from the page itself, once they stay put.
    private func onScreen(_ timeout: Double = 40) -> (Int, Int)? {
        let end = Date().addingTimeInterval(timeout)
        var last = ""
        while Date() < end { let now = command("seen"); if now == last, let s = span(now) { return s }; last = now; pause(1.2) }
        return span(last)
    }
    private func into(_ at: Int) -> Double { Double(at % 2700) / 2700 }
    private func off(_ place: String, _ at: Int) -> Bool {
        guard let depth = place.split(separator: "@").last.flatMap({ Double($0) }) else { return true }
        return abs(depth - into(at)) > 0.05 || !fileOf(place).hasSuffix("c\(at / 2700 + 1).xhtml")
    }
    func test152() {
        let end = Date().addingTimeInterval(50 * 60)
        let ways = ["tap", "slight drag", "tap", "slight drag", "tap, then a jump and Back", "no touch"]
        for (n, way) in ways.enumerated() {
            let r = n + 1
            if Date() > end { say("#152: stopped at its time limit after \(n)"); break }
            func bad(_ why: String) { count(way, "NO RESULT"); say("#152 \(r) \(way): NO RESULT, \(why)"); shot("152-\(r)-none") }
            guard !openMade(own, ownTitle, ["-GatefoldPageTurn", "scroll"]).isEmpty else { bad("not opened"); continue }
            guard contents("Part three") else { bad("no jump by Contents"); continue }
            pause(2); _ = settled(60); down()
            // His own scrolls, each told to Readium as ever.
            for _ in 0..<5 { drag(by: 0.6); pause(1.5) }
            _ = settled(60)
            guard let page = onScreen() else { bad("no words"); continue }
            let before = saved
            guard into(page.0) > 0.1 else { bad("only \(spot(page)), too near the chapter's start for a wrong place to show"); continue }
            guard !off(before, page.0) else { bad("the place saved before the touch was already \(before), on \(spot(page))"); continue }
            let mid = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            if way.hasPrefix("tap") { mid.tap() }
            if way == "slight drag" { mid.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.503, dy: 0.503))) }
            pause(0.6)
            let told = command("stale")
            guard wait(8, { shown.hasSuffix("c3.xhtml@0.00000") }) else { bad("Readium never named the file's start (\(told)); it names \(shown)"); continue }
            pause(3)
            guard let now = onScreen() else { bad("no words after the touch"); continue }
            guard holds(now, page.0, 90) else { bad("the page itself moved, from \(spot(page)) to \(spot(now))"); continue }
            let kept = saved, wrong = off(kept, now.0)
            var ended: (Int, Int)?, how = "reopened"
            if way.hasSuffix("Back") {
                how = "Back"
                _ = command("do link c8.xhtml"); pause(3); _ = settled(60)
                _ = command("do back"); pause(3); _ = settled(60); ended = onScreen()
            } else { leave(); _ = reopenMade(["-GatefoldPageTurn", "scroll"]); ended = onScreen() }
            let same = ended.map { holds($0, now.0, 90) }
            let verdict = (wrong ? "WRONG PLACE SAVED" : "KEPT") + (same == nil ? ", \(how) no result" : same! ? ", \(how) there" : ", \(how) ELSEWHERE")
            count(way, verdict); shot("152-\(r)")
            say("#152 \(r) \(way): \(verdict); saved \(before) before, \(kept) after Readium named the file's start; on \(spot(page)) then \(spot(now)), \(String(format: "%.3f", into(now.0))) into its chapter; \(how) on \(spot(ended))")
        }
        summary("#152")
    }
}
