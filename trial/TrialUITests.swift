import OuroHXTesting
import XCTest

/// Tries the fixes listed in anyhoo#1668 on the builds' commits, the same steps on each. Prints what it saw as lines starting TRIAL; never fails.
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

    // MARK: Turning and folding

    private var side = false
    /// Turns the iPad, or moves the Duo's hinge.
    private func flip() {
        side.toggle()
        if let hinge { do { try hinge.set(side ? .open : .closed) } catch { say("hinge: \(error)") } }
        else { XCUIDevice.shared.orientation = side ? .landscapeLeft : .portrait }
    }
    private func upright() { if side { flip(); pause(2) } }
    private func useHinge() -> Bool {
        do { let h = try OuroDuoHinge(); try h.set(.closed); hinge = h; side = false; return true } catch { say("no hinge, no result: \(error)"); return false }
    }
    private func read(_ name: String) -> String { (try? String(contentsOfFile: cmd + "." + name, encoding: .utf8)) ?? "" }
    private func forget(_ name: String) { try? FileManager.default.removeItem(atPath: cmd + "." + name) }
    private func swipe(back: Bool = false, y: Double = 0.55) {
        app.coordinate(withNormalizedOffset: CGVector(dx: back ? 0.15 : 0.85, dy: y))
            .press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: back ? 0.85 : 0.15, dy: y)))
    }

    // MARK: Shared by the goes below

    private func now() -> (Int, Int)? { span(command("seen")) ?? span(words) }
    private func chapter(_ at: Int) -> Int { at / 2700 + 1 }
    private func at(_ c: Int, _ p: Int) -> Int { (c - 1) * 2700 + (p - 1) * 45 }
    /// Goes to a paragraph and waits until it is there: where each go begins.
    private func home(_ c: Int, _ p: Int) -> (Int, Int)? {
        _ = command("do place \(c) \(p)")
        guard wait(80, { now().map { chapter($0.0) == c && holds($0, at(c, p), 60) } ?? false }) else { return nil }
        pause(1.5); _ = settled(40); return now()
    }
    private func turnedOn(_ style: String) -> [String] { ["-GatefoldPageTurn", style] }
    private let slow = ["-GatefoldNoChapterKeptReady", "YES", "-GatefoldSlowChapterSeconds"]
    private func named(_ s: (Int, Int)?, asked: Int?, left: (Int, Int), first: Int? = nil, near: Int = 5) -> String {
        guard let s else { return "NO WORDS" }
        if let asked, holds(s, asked, near) { return "WHERE HE ASKED" }
        if let first, holds(s, first, near) { return "THE FIRST JUMP'S PAGE" }
        if abs(s.0 - left.0) <= 5 { return "THE PAGE HE LEFT" }
        if abs(s.0 - left.1 - 1) <= 12 { return "THE PAGE HE SWIPED TO" }
        if let asked, chapter(s.0) == chapter(asked) { return "RIGHT CHAPTER, ANOTHER PAGE" }
        if chapter(s.0) == chapter(left.0) { return "THE CHAPTER HE LEFT, ANOTHER PAGE" }
        return "ELSEWHERE"
    }
    private func closeAndOpen() {
        if controls(), app.buttons["reader.close"].firstMatch.exists { app.buttons["reader.close"].firstMatch.tap(); pause(3) }
        let tile = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'book.' AND label CONTAINS %@", ownTitle)).firstMatch
        if wait(20, { tile.exists }) { pause(1); tile.tap() }
        _ = settled(150)
    }
    private func run<T>(_ issue: String, _ list: [T], minutes: Double, _ go: (Int, T) -> Void) {
        let end = Date().addingTimeInterval(minutes * 60)
        say("\(issue): starting, on \(hinge == nil ? "an iPad" : "an iPhone Duo")")
        for (i, one) in list.enumerated() {
            if Date() > end { say("\(issue): stopped at its time limit after \(i) of \(list.count)"); break }
            go(i + 1, one)
        }
        upright(); summary(issue)
    }

    // MARK: #1500 and #1573: two moves in quick succession, then the book opened again

    private struct Two { let issue: String, way: String, moves: String, gap: Int, first: Int?, second: Int?, style: String, leaveAfter: Double, from: Int }
    func testQuick() {
        // A share of the book is a share of ten chapters of one length, so 0.52 is a fifth of the way into chapter 6.
        let s3 = at(6, 41)
        func two(_ issue: String, _ way: String, _ a: String, _ b: String, _ gap: Int, _ first: Int?, _ second: Int?, _ style: String = "curl", _ after: Double = 15, _ from: Int = 3) -> Two {
            Two(issue: issue, way: way, moves: "\(a) ~ \(gap) ~ \(b)", gap: gap, first: first, second: second, style: style, leaveAfter: after, from: from)
        }
        var list: [Two] = []
        for (gap, style) in [(200, "curl"), (200, "slide"), (200, "scroll"), (500, "curl"), (80, "curl")] {
            list += [two("#1500", "scrub, scrub", "jump 0.65", "jump 0.55", gap, nil, nil, style),
                     two("#1573", "scrub, link in the same chapter", "jump 0.52", "link c6.xhtml#s3", gap, nil, s3, style),
                     two("#1573", "link, scrub in the same chapter", "link c6.xhtml#s3", "jump 0.52", gap, s3, nil, style),
                     two("#1500", "bookmark, bookmark", "place 8 30", "place 5 20", gap, at(8, 30), at(5, 20), style),
                     two("#1500", "scrub, Contents", "jump 0.65", "contents Part eight", gap, nil, at(8, 1), style),
                     two("#1500", "Contents, scrub", "contents Part seven", "jump 0.35", gap, at(7, 1), nil, style)]
        }
        for style in ["scroll", "scroll", "curl"] {
            list += [two("#1573", "scrub, Contents in the same chapter, left within 2 s", "jump 0.52", "contents Sixth, third part", 200, nil, s3, style, 1),
                     two("#1573", "scrub, link inside his own chapter", "jump 0.52", "link c6.xhtml#s3", 200, nil, s3, style, 15, 6)]
        }
        run("#1500 #1573", list, minutes: 75) { n, go in
            let way = "\(go.issue) \(go.way), \(go.style)"
            @MainActor func bad(_ why: String) { count(way, "NO RESULT"); say("\(go.issue) \(n) \(way): NO RESULT, \(why)"); shot("quick-\(n)-none") }
            guard !openMade(own, ownTitle, turnedOn(go.style)).isEmpty else { return bad("not opened") }
            guard let left = home(go.from, 12) else { return bad("not at its start but at \(shown)") }
            forget("armed")
            guard command("seq " + go.moves) == "started" else { return bad("not sent") }
            _ = wait(20) { !read("armed").isEmpty }
            var log: [String] = [], began = Date()
            _ = wait(go.leaveAfter) { let p = "saved \(saved) shown \(shown)"; if log.last?.hasSuffix(p) != true { log.append("\(since(began)) s \(p)") }; return false }
            let end = now(), kept = saved; began = Date()
            leave(); _ = reopenMade(turnedOn(go.style)); let back = now()
            let near = go.style == "scroll" ? 25 : 5
            let onEnd = named(end, asked: go.second, left: left, first: go.first, near: near)
            // A second move by the scrubber has no words of its own: the page he ended on is where he asked to go.
            let same = end.flatMap { e in back.map { holds($0, e.0, near) || holds(e, $0.0, near) } } ?? false
            let verdict = end == nil || back == nil ? "NO RESULT" : same ? "KEPT" : "ANOTHER PAGE (\(named(back, asked: go.second, left: left, first: go.first, near: near)))"
            count(way, verdict)
            if !same { shot("quick-\(n)-reopened") }
            say("\(go.issue) \(n) \(way), \(go.gap) ms apart: \(verdict); left \(spot(left)), ended on \(spot(end)) \(go.second == nil ? "" : onEnd), saved \(kept), reopened on \(spot(back)); \(log.suffix(6).joined(separator: " | "))")
        }
    }

    // MARK: #1546, #1552, #1534, #1533 and #1561: leaving while a jump is on its way, or after one that never went

    private struct Out { let issue: String, way: String, args: [String], swipe: Int?, move: String, target: Int?, style: String, after: Double, close: Bool, from: Int }
    func testClosing() {
        func out(_ issue: String, _ way: String, _ move: String, _ target: Int?, swipe: Int? = nil, _ args: [String]? = nil, _ style: String = "curl", after: Double = 3, close: Bool = false, from: Int = 3) -> Out {
            Out(issue: issue, way: way, args: args ?? slow + ["20"], swipe: swipe, move: move, target: target, style: style, after: after, close: close, from: from)
        }
        var list: [Out] = []
        for (r, style) in ["slide", "curl", "slide"].enumerated() {
            let ms = [0, 150, 400][r], shut = r == 1
            list += [out("#1546", "a swipe, then a slow bookmark", "place 8 30", at(8, 30), swipe: ms, nil, style, close: shut),
                     out("#1546", "a swipe, then a slow Contents entry", "contents Part seven", at(7, 1), swipe: ms, nil, style, close: shut),
                     out("#1552", "a slow Back", "back", at(3, 12), nil, style, close: shut, from: 8),
                     out("#1552", "a swipe, then a jump in the same chapter", "place 3 45", at(3, 45), swipe: ms, [], style, after: 6),
                     out("#1552", "a jump in the same chapter, left at once", "place 3 45", at(3, 45), [], style, after: 0.2),
                     out("#1534", "a swipe, then a Contents entry that never comes", "contents Part seven", at(7, 1), swipe: ms, ["-GatefoldHangLinkJumps", "YES"], style, after: 8, close: shut),
                     out("#1534", "a swipe, then a Contents entry in the same chapter that never comes", "contents Sixth, third part", at(6, 41), swipe: ms, ["-GatefoldHangLinkJumps", "YES"], style, after: 8, from: 6),
                     out("#1533", "a bookmark that couldn't be reached", "place 8 30", at(8, 30), ["-GatefoldReadiumBusyForJump", "2"], style, after: 20, close: shut),
                     out("#1533", "a scrub that couldn't be reached", "jump 0.75", nil, ["-GatefoldReadiumBusyForJump", "2"], style, after: 20),
                     out("#1561", "a link to a spot, left while it loads", "link c6.xhtml#s3", at(6, 41), nil, style, close: shut),
                     out("#1561", "a link to a spot, left after reading there", "link c6.xhtml#s3", at(6, 41), slow + ["8"], style, after: 20),
                     out("#1546", "a swipe, then a slow scrub", "jump 0.75", nil, swipe: ms, nil, style)]
        }
        run("Leaving", list, minutes: 100) { n, go in
            let way = "\(go.issue) \(go.way), \(go.style)\(go.close ? ", book closed" : "")"
            @MainActor func bad(_ why: String) { count(way, "NO RESULT"); say("\(go.issue) \(n) \(way): NO RESULT, \(why)"); shot("closing-\(n)-none") }
            guard !openMade(own, ownTitle, turnedOn(go.style) + go.args).isEmpty else { return bad("not opened") }
            var target = go.target
            // Back needs a page he jumped from.
            if go.move == "back" { guard let was = home(3, 12) else { return bad("not at the page Back goes to") }; target = was.0 }
            guard let left = home(go.from, 12) else { return bad("not at its start but at \(shown)") }
            pause(2); down()
            let before = saved
            if let ms = go.swipe {
                forget("armed")
                guard command("arm touch \(ms) \(go.move)") == "armed" else { return bad("couldn't arm") }
                swipe()
                _ = wait(20) { !read("armed").isEmpty }
                guard read("armed").contains("after") else { return bad("the move after the swipe never went: \(read("armed"))") }
            } else { let did = command("do " + go.move); guard !did.hasPrefix("no") else { return bad(did) } }
            pause(go.after)
            let end = now(), kept = saved, veiled = el("reader.veil").exists
            shot("closing-\(n)-left")
            if go.close { closeAndOpen() } else { leave(); _ = reopenMade(turnedOn(go.style)) }
            let back = now()
            let verdict = named(back, asked: target, left: left)
            count(way, verdict)
            shot("closing-\(n)-back")
            say("\(go.issue) \(n) \(way)\(go.swipe.map { ", \($0) ms after the swipe" } ?? ""): reopened on \(verdict); left \(spot(left)) saved \(before), asked for \(target.map { spot($0) } ?? go.move); as he left \(spot(end)), covered \(veiled), saved \(kept); reopened on \(spot(back)) saved \(saved)")
        }
    }

    // MARK: #1503 and #1502: the layout changes, or the page dies, around a jump

    private struct Go { let issue: String, way: String, move: String, target: Int?, style: String, turnAt: [Double], land: Int?, kill: Double?, from: Int }
    private func turning(_ n: Int, _ go: Go) {
        let way = "\(go.issue) \(go.way), \(go.style)"
        @MainActor func bad(_ why: String) { count(way, "NO RESULT"); say("\(go.issue) \(n) \(way): NO RESULT, \(why)"); shot("turning-\(n)-none") }
        upright()
        guard !openMade(own, ownTitle, turnedOn(go.style) + slow + ["8"]).isEmpty else { return bad("not opened") }
        if controlsUp { down() }
        var target = go.target
        if go.move == "back" {
            guard let was = home(3, 11 + n % 7) else { return bad("not at the page Back goes to") }
            target = was.0; pause(2)
        }
        let start = go.move == "back" ? 8 : go.from
        guard let left = home(start, 11 + n % 7) else { return bad("not at its start but at \(shown)") }
        pause(2)
        forget("armed")
        if let land = go.land { guard command("arm land \(land) turn") == "armed" else { return bad("couldn't arm") } }
        let did = command("do " + go.move); guard !did.hasPrefix("no") else { return bad(did) }
        let began = Date()
        var acts: [(Double, String)] = go.turnAt.map { ($0, "flip") }
        if let kill = go.kill { acts.append((kill, "kill")) }
        var killed = ""
        for (when, what) in acts.sorted(by: { $0.0 < $1.0 }) {
            let rest = when - Date().timeIntervalSince(began); if rest > 0 { pause(rest) }
            if what == "flip" { flip() } else { killed = command("kill") }
        }
        var trail: [String] = [], came: Double?, off: Double?
        let near = go.style == "scroll" ? 25 : 5
        while Date().timeIntervalSince(began) < 28, app.state == .runningForeground {
            let t = Date().timeIntervalSince(began), s = now(), here = s.map { spot($0) } ?? "no words"
            if trail.last?.hasSuffix(here) != true { trail.append(String(format: "%.1f s ", t) + here) }
            if let s, let target { if holds(s, target, near) { if came == nil { came = t } } else if came != nil, off == nil { off = t } }
            pause(0.6)
        }
        let end = now(), kept = saved, frame = app.windows.firstMatch.frame
        let onEnd = named(end, asked: target, left: left, near: near)
        shot("turning-\(n)")
        leave(); _ = reopenMade(turnedOn(go.style)); let back = now()
        let onBack = named(back, asked: target, left: left, near: near)
        if onBack != "WHERE HE ASKED" { shot("turning-\(n)-reopened") }
        count(way, "on \(onEnd), reopened on \(onBack)")
        say("\(go.issue) \(n) \(way): on \(onEnd), reopened on \(onBack); left \(spot(left)), asked for \(target.map { spot($0) } ?? go.move), turned at \(go.turnAt)\(go.land.map { " and \($0) ms after landing (\(read("armed")))" } ?? "")\(go.kill.map { ", page ended at \($0) s (\(killed))" } ?? ""); came \(came.map { String(format: "%.1f s", $0) } ?? "never")\(off.map { String(format: ", MOVED OFF at %.1f s", $0) } ?? ""); window \(Int(frame.width))x\(Int(frame.height)); ended on \(spot(end)) saved \(kept), reopened on \(spot(back)); \(trail.joined(separator: " > "))")
        // The app turned itself: put it back the way the next go expects.
        if go.land != nil { XCUIDevice.shared.orientation = .landscapeLeft; pause(1); XCUIDevice.shared.orientation = .portrait; pause(1); side = false }
    }
    private func turningList() -> [Go] {
        var list: [Go] = []
        let moves: [(String, String, Int?)] = [("Back", "back", nil), ("bookmark or search result", "place 8 30", at(8, 30)), ("link", "link c6.xhtml#s3", at(6, 41)), ("Back", "back", nil), ("Contents", "contents Sixth, third part", at(6, 41))]
        for round in 0..<3 {
            for (way, move, target) in moves {
                let style = round == 1 && way != "Contents" ? "slide" : "curl"
                list.append(Go(issue: "#1503", way: "\(way), turned on the way", move: move, target: target, style: style, turnAt: [round == 2 ? 6.5 : 1], land: nil, kill: nil, from: 3))
                list.append(Go(issue: "#1503", way: "\(way), turned as it lands", move: move, target: target, style: style, turnAt: hinge == nil ? [] : [7.6 + Double(round) * 0.4], land: hinge == nil ? [0, 60, 250][round] : nil, kill: nil, from: 3))
            }
            for (way, move, target, kill) in [("Contents", "contents Part seven", at(7, 1), 2.0), ("bookmark", "place 8 30", at(8, 30), 6.0), ("link", "link c6.xhtml#s3", at(6, 41), 3.0)] {
                list.append(Go(issue: "#1502", way: "\(way), its page ended while the chapter loads", move: move, target: target, style: "curl", turnAt: [], land: nil, kill: kill, from: 3))
            }
            list.append(Go(issue: "#1502", way: "Contents, its page ended, then turned", move: "contents Sixth, third part", target: at(6, 41), style: "curl", turnAt: [10.5 + Double(round)], land: nil, kill: 2, from: 3))
            list.append(Go(issue: "#1502", way: "a jump in the same chapter, turned at once", move: "place 3 45", target: at(3, 45), style: ["curl", "slide", "scroll"][round], turnAt: [0], land: nil, kill: nil, from: 3))
            list.append(Go(issue: "#1503", way: "Back, turned on the way", move: "back", target: nil, style: "scroll", turnAt: [1], land: nil, kill: nil, from: 3))
        }
        return list
    }
    func testTurning() { run("Turning", turningList(), minutes: 110) { n, go in turning(n, go) } }
    func testFolding() { if useHinge() { run("Folding", turningList(), minutes: 90) { n, go in turning(n, go) } } }

    // MARK: #1504 and #1558: the layout changes after a jump that never finished

    private struct Hung { let way: String, args: [String], from: Int, moves: [String], wait: Double, swipe: Bool, style: String }
    private func givenUp() {
        let hang = ["-GatefoldHangLinkJumps", "YES"]
        var list: [Hung] = []
        for style in ["curl", "slide", "curl"] {
            list += [Hung(way: "#1504 Back gave up", args: ["-GatefoldHoldBackSends", "400"], from: 8, moves: ["back"], wait: 80, swipe: false, style: style),
                     Hung(way: "#1504 a jump in the same chapter hung", args: hang, from: 6, moves: ["contents Sixth, third part"], wait: 30, swipe: false, style: style),
                     Hung(way: "#1504 a jump to another chapter hung", args: hang, from: 6, moves: ["contents Part seven"], wait: 30, swipe: false, style: style),
                     Hung(way: "#1504 a jump hung, then a swipe", args: hang, from: 6, moves: ["contents Sixth, third part"], wait: 30, swipe: true, style: style),
                     Hung(way: "#1558 two jumps hung", args: hang, from: 6, moves: ["contents Sixth, third part", "contents Sixth, second part"], wait: 30, swipe: false, style: style)]
        }
        run("Given up", list, minutes: 60) { n, go in
            let way = "\(go.way), \(go.style)"
            @MainActor func bad(_ why: String) { count(way, "NO RESULT"); say("\(n) \(way): NO RESULT, \(why)"); shot("hung-\(n)-none") }
            upright()
            guard !openMade(own, ownTitle, turnedOn(go.style) + go.args).isEmpty else { return bad("not opened") }
            if go.moves == ["back"] { guard home(3, 14) != nil else { return bad("no page to go back to") }; pause(2) }
            guard let left = home(go.from, 13 + n % 5) else { return bad("not at its start but at \(shown)") }
            pause(2); down()
            for move in go.moves { _ = command("do " + move); pause(2) }
            pause(go.wait)
            if go.swipe { swipe(); pause(4) }
            guard let his = now() else { return bad("no words after the jump") }
            let veiled = el("reader.veil").exists
            shot("hung-\(n)-before")
            var seen: [String] = [], lost = 0
            for _ in 0..<3 {
                flip(); pause(6); _ = settled(30)
                let there = now(), ok = there.map { holds($0, his.0, 3) } ?? false
                if !ok { lost += 1 }
                seen.append("\(spot(there)) \(ok ? "his words" : "NOT HIS WORDS")")
            }
            shot("hung-\(n)-after")
            let kept = saved
            leave(); _ = reopenMade(turnedOn(go.style)); let back = now()
            let again = back.map { holds($0, his.0, 3) } ?? false
            count(way, "his words \(lost == 0 ? "KEPT" : "LOST"), reopened on \(again ? "his words" : named(back, asked: nil, left: left))")
            say("\(n) \(way): his words lost after \(lost) of 3 turns; left \(spot(left)), on \(spot(his)) covered \(veiled) before them; \(seen.joined(separator: " > ")); saved \(kept), reopened on \(spot(back))")
        }
    }
    func testGivenUp() { givenUp(); slowButComes() }

    /// The chapter comes long after the page he asked from is back in view, and he turns the iPad before it does and after.
    private func slowButComes() {
        run("Slow, but comes", ["curl", "slide", "curl"], minutes: 30) { n, style in
            let way = "#1504 a slow chapter that comes after all, \(style)"
            @MainActor func bad(_ why: String) { count(way, "NO RESULT"); say("\(n) \(way): NO RESULT, \(why)"); shot("slow-\(n)-none") }
            upright()
            guard !openMade(own, ownTitle, turnedOn(style) + slow + ["35"]).isEmpty else { return bad("not opened") }
            guard let left = home(5, 13 + n % 5) else { return bad("not at its start but at \(shown)") }
            pause(2); down()
            let asked = Date()
            _ = command("do contents Part seven")
            pause(12)
            guard let his = now(), chapter(his.0) == 5 else { return bad("the page he asked from wasn't in view 12 s on: \(spot(now()))") }
            flip(); pause(8)
            let early = now(), turnedAt = since(asked), ok = early.map { holds($0, his.0, 3) } ?? false
            shot("slow-\(n)-early")
            let came = wait(90) { now().map { chapter($0.0) == 7 } ?? false }, cameAt = since(asked)
            pause(5); _ = settled(40)
            let landed = now()
            flip(); pause(6); _ = settled(30)
            let end = now(), ended = end.map { holds($0, at(7, 1)) } ?? false
            shot("slow-\(n)-end")
            let kept = saved
            leave(); _ = reopenMade(turnedOn(style)); let back = now()
            let again = back.map { holds($0, at(7, 1)) } ?? false
            count(way, "his words meanwhile \(ok ? "KEPT" : "LOST"), ended \(ended ? "WHERE HE ASKED" : "ELSEWHERE"), reopened \(again ? "WHERE HE ASKED" : "ELSEWHERE")")
            say("\(n) \(way): left \(spot(left)), on \(spot(his)); turned, by \(turnedAt) s on \(spot(early)); came \(came) by \(cameAt) s, on \(spot(landed)); turned again, on \(spot(end)); saved \(kept), reopened on \(spot(back))")
        }
    }

    // MARK: #1535 and #1565: a place picked on the right-hand page

    private struct Pick { let issue: String, way: String, chapter: Int, closes: Bool, style: String, move: (Int) -> String }
    private func rightHand() {
        let kinds: [(String, String, Int, (Int) -> String)] = [("#1535", "a Contents entry", 9, { "contents Ninth at \($0)" }), ("#1535", "a link", 5, { "link c5.xhtml#p\($0)" }), ("#1565", "a search result or highlight", 7, { "place 7 \($0)" })]
        var list: [Pick] = []
        for style in ["curl", "slide", "curl"] {
            for closes in [false, true] { for k in kinds { list.append(Pick(issue: closes ? "#1565" : k.0, way: k.1 + (closes ? ", closed on two pages and opened on one" : ", then one page"), chapter: k.2, closes: closes, style: style, move: k.3)) } }
        }
        run("Right-hand page", list, minutes: 65) { n, go in
            let way = "\(go.issue) \(go.way), \(go.style)"
            @MainActor func bad(_ why: String) { count(way, "NO RESULT"); say("\(go.issue) \(n) \(way): NO RESULT, \(why)"); shot("right-\(n)-none") }
            upright()
            guard !openMade(own, ownTitle, turnedOn(go.style)).isEmpty else { return bad("not opened") }
            flip(); pause(2); _ = settled(60)
            var picked: Int?, tried: [String] = [], where_ = ""
            for p in stride(from: 18 + n % 3, to: 43, by: 3) {
                _ = command("do " + go.move(p)); pause(4); _ = settled(40)
                let spotOn = command("side \(go.chapter) \(p)").split(separator: " ").compactMap { Double($0) }
                tried.append("p\(p) " + spotOn.map { String(format: "%.2f", $0) }.joined(separator: ","))
                // Low on the right-hand page, so one page cannot show it by luck.
                if spotOn.count == 2, spotOn[0] > 0.5, spotOn[0] < 1, spotOn[1] > 0.3, spotOn[1] < 1 { picked = p; where_ = tried.last ?? ""; break }
            }
            guard let picked, let pair = now() else { return bad("nothing landed low on the right-hand page: \(tried.joined(separator: "; "))") }
            let target = at(go.chapter, picked)
            pause(3); shot("right-\(n)-pair")
            var sawAt = ""
            if go.closes {
                leave(); let wide = pair
                flip(); pause(3); _ = reopenMade(turnedOn(go.style)); sawAt = "left on \(spot(wide)), "
            } else { flip(); pause(6); _ = settled(60) }
            let one = now(), ok = one.map { holds($0, target, 0) } ?? false
            count(way, one == nil ? "NO WORDS" : ok ? "ON THE PAGE" : "NOT ON THE PAGE")
            shot("right-\(n)-one")
            say("\(go.issue) \(n) \(way): \(one == nil ? "NO WORDS" : ok ? "ON THE PAGE" : "NOT ON THE PAGE"); picked \(where_), \(sawAt)pair \(spot(pair)), one page \(spot(one)), saved \(saved)")
        }
    }
    func testRightHand() { rightHand() }
    func testRightHandFolded() { if useHinge() { rightHand() } }

    // MARK: #1498 and #1519: a move just after the layout changes, and the app then ended with no leave

    private func unsaved() {
        var list: [(String, Int, String)] = []
        for style in ["slide", "curl", "slide"] {
            for ms in [300, 900] { list.append(("a first swipe", ms, style)) }
            for ms in [0, 100, 300, 600] { list.append((ms % 200 == 0 ? "a bookmark" : "a scrub", ms, style)) }
        }
        run("#1498", list, minutes: 50) { n, go in
            let way = "#1498 \(go.0) as the layout changes, \(go.2)"
            @MainActor func bad(_ why: String) { count(way, "NO RESULT"); say("#1498 \(n) \(way): NO RESULT, \(why)"); shot("unsaved-\(n)-none") }
            upright()
            guard !openMade(own, ownTitle, turnedOn(go.2)).isEmpty, let opened = now() else { return bad("not opened") }
            down()
            if go.0 == "a first swipe" { flip(); pause(Double(go.1) / 1000); swipe(y: 0.4) }
            else {
                forget("armed")
                guard command("arm size \(go.1) \(go.0 == "a scrub" ? "jump 0.75" : "place 8 30")") == "armed" else { return bad("couldn't arm") }
                flip(); _ = wait(70) { !read("armed").isEmpty }
                guard !read("armed").hasPrefix("never") else { return bad("the layout never changed") }
            }
            pause(4); _ = settled(60)
            guard let his = now() else { return bad("no words after the move") }
            let kept = saved, page = command("range").split(separator: " ").compactMap { Double($0) }
            if holds(his, opened.0, 0) { count(way, "MOVE NOT TAKEN"); say("#1498 \(n) \(way): MOVE NOT TAKEN, on \(spot(his))"); return }
            // #1519: is the number kept with the place on the page he sees?
            if let number = kept.split(separator: "@").last.flatMap({ Double($0.prefix { $0.isNumber || $0 == "." }) }), page.count == 2 {
                let on = number >= page[0] - 0.0006 && number <= page[1] + 0.0006
                count("#1519 the number kept, \(go.0)", on ? "on the page" : "OFF THE PAGE")
                say("#1519 \(n) \(go.0) \(go.1) ms: number \(number) \(on ? "on" : "OFF") the page \(page[0]) to \(page[1])")
            }
            app.terminate(); _ = app.wait(for: .notRunning, timeout: 30)
            _ = reopenMade(turnedOn(go.2)); let back = now()
            let ok = back.map { holds($0, his.0, 5) } ?? false
            count(way, back == nil ? "NO WORDS" : ok ? "KEPT" : "AN EARLIER PAGE")
            say("#1498 \(n) \(way) \(go.1) ms: \(back == nil ? "NO WORDS" : ok ? "KEPT" : "NOT KEPT"); opened on \(spot(opened)), went to \(spot(his)) saved \(kept), ended without leaving, reopened on \(spot(back)); \(read("armed"))")
        }
    }
    func testUnsaved() { unsaved() }
    func testUnsavedFolded() { if useHinge() { unsaved() } }

    // MARK: #345: swipes on a page that didn't load

    private let base = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                        "-GatefoldSignedIn", "YES", "-GatefoldAllowReopen", "YES", "-GatefoldNoLatency", "YES"]
    private func open(_ at: String, _ extra: [String]) -> String {
        start(base + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", at] + extra)
        return settled()
    }
    private func pageTurn(_ style: String) -> Bool {
        guard controls() else { return false }
        el("reader.appearance").tap()
        guard wait(10, { el("appearance.pageTurn").exists }) else { return false }
        el("appearance.pageTurn").tap()
        let choice = app.buttons[style].firstMatch
        guard wait(10, { choice.exists }) else { return false }
        choice.tap()
        for id in ["appearance.close", "appearance.back"] where app.buttons[id].exists { app.buttons[id].tap(); break }
        return true
    }
    private func head(_ s: String, _ n: Int = 40) -> String { String(s.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(n)) }
    private func stamp() -> String { let f = DateFormatter(); f.dateFormat = "HH:mm:ss.S"; f.timeZone = TimeZone(identifier: "UTC"); return f.string(from: Date()) }
    func test345() {
        run("#345", ["on the message", "on the message", "on the sign", "on the message", "on the message", "on the sign", "on the message"], minutes: 40) { n, way in
            _ = open("0.31", ["-GatefoldPageTurn", "curl", "-GatefoldSlowChapterSeconds", "26"])
            let was = words; tap(0.96); _ = wait(40) { !words.isEmpty && words != was }
            let left = settled(60), leftAt = shown
            guard pageTurn("Scroll") else { count(way, "NO RESULT"); say("#345 \(n) \(way): NO RESULT, no switch to Scroll"); return }
            let began = Date(), message = app.staticTexts["This page didn't load."]
            var swiped = 0
            if way == "on the message" { _ = wait(22) { message.exists } } else { pause(8) }
            let up = message.exists, from = stamp()
            while Date().timeIntervalSince(began) < 20, message.exists == up {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62)).press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42)))
                swiped += 1; if swiped == 1 { shot("345-\(n)-swiped") }
            }
            let to = stamp()
            pause(max(0, 55 - Date().timeIntervalSince(began)))
            _ = settled(60); let kept = saved, there = shown
            leave(); start(base + ["-GatefoldPageTurn", "scroll"]); let back = settled()
            shot("345-\(n)-back")
            func share(_ p: String) -> Double? { p.split(separator: "@").last.flatMap { Double($0.prefix { $0.isNumber || $0 == "." }) } }
            let ok = fileOf(shown) == fileOf(leftAt) && abs((share(shown) ?? 9) - (share(leftAt) ?? 0)) < 0.05
            count(way, ok ? "place kept" : "PLACE LOST")
            say("#345 \(n) \(way): \(ok ? "place kept" : "PLACE LOST"); \(swiped) swipes from \(from) to \(to) UTC, message up \(up); left \(leftAt) [\(head(left))]; loaded at \(there) saved \(kept); reopened at \(shown) [\(head(back))]")
        }
    }

    // MARK: #75: a picture book's right-hand page

    private let papers: [(Int, Int, Int)] = [(225, 70, 60), (240, 150, 40), (235, 215, 70), (90, 185, 90), (60, 185, 200), (70, 110, 225), (150, 85, 205), (230, 125, 185)]
    /// The painted pages on the screen, left to right, by their colours in a screenshot.
    private func painted() -> [Int] {
        let image = XCUIScreen.main.screenshot().image, w = 80, h = 80
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let small = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }()).image(actions: { _ in image.draw(in: CGRect(x: 0, y: 0, width: w, height: h)) }).cgImage,
              let context = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        context.draw(small, in: CGRect(x: 0, y: 0, width: w, height: h))
        var found: [Int: (n: Int, x: Int)] = [:]
        for y in 0..<h { for x in 0..<w {
            let i = (y * w + x) * 4, r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2])
            for (k, p) in papers.enumerated() where abs(p.0 - r) + abs(p.1 - g) + abs(p.2 - b) < 45 { found[k + 1, default: (0, 0)].n += 1; found[k + 1]!.x += x; break }
        } }
        return found.filter { $0.value.n > 250 }.sorted { $0.value.x / $0.value.n < $1.value.x / $1.value.n }.map(\.key)
    }
    private func paintedStill(_ timeout: Double = 40) -> [Int] {
        var last: [Int] = [], same = 0
        _ = wait(timeout) { let p = painted(); if p == last, !p.isEmpty { same += 1 } else { same = 0; last = p }; pause(0.4); return same >= 4 }
        return last
    }
    func testPictures() {
        struct Pic { let way: String, file: String, title: String, move: String, page: Int, during: Bool }
        let l = ("trial-fixed", "Eight Painted Pages"), r = ("trial-fixed-rtl", "Painted Right To Left")
        func pic(_ way: String, _ b: (String, String), _ move: String, _ page: Int, _ during: Bool = false) -> Pic { Pic(way: way, file: b.0, title: b.1, move: move, page: page, during: during) }
        let list = [pic("Contents", l, "contents Picture Five", 5), pic("the scrubber", l, "jump 0.56", 5), pic("Contents, turned as it jumps", l, "contents Picture Five", 5, true), pic("Back", l, "back", 5),
                    pic("right to left, Contents", r, "contents Picture Three", 3), pic("Contents", l, "contents Picture Three", 3), pic("the scrubber", l, "jump 0.81", 7), pic("Contents, turned as it jumps", l, "contents Picture Seven", 7, true),
                    pic("Contents", l, "contents Picture Seven", 7), pic("a left-hand page", l, "contents Picture Four", 4)]
        run("#75", list, minutes: 40) { n, go in
            upright()
            guard !openMade(go.file, go.title).isEmpty || el("reader.page").exists else { count(go.way, "NO RESULT"); say("#75 \(n) \(go.way): NO RESULT, not opened"); return }
            let first = paintedStill()
            if go.during { _ = command("do " + go.move); flip() } else {
                flip(); pause(3); _ = paintedStill()
                _ = command("do " + (go.move == "back" ? "contents Picture Five" : go.move)); pause(3)
                if go.move == "back" { _ = paintedStill(); pause(2); _ = command("do contents Picture One"); pause(3); _ = paintedStill(); pause(2); _ = command("do back"); pause(3) }
            }
            pause(4); let pair = paintedStill(); shot("75-\(n)-pair"); let kept = saved
            flip(); pause(5); let one = paintedStill(); shot("75-\(n)-one")
            leave()
            start(["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldAllowReopen", "YES", "-GatefoldNoLatency", "YES", "-GatefoldNoWarm", "YES"])
            pause(8); let back = paintedStill(); shot("75-\(n)-back")
            count(go.way, "\(pair.contains(go.page) ? "" : "PAIR WITHOUT IT, ")\(one == [go.page] ? "right page upright" : "WRONG PAGE UPRIGHT"), \(back == [go.page] ? "right page reopened" : "WRONG PAGE REOPENED")")
            say("#75 \(n) \(go.way): asked for \(go.page); opened on \(first), two pages \(pair) saved \(kept), turned upright \(one), reopened \(back)")
        }
    }

    // MARK: #1475 and #1586: the bottom bar

    private func bars(_ name: String) {
        for style in ["scroll", "curl"] {
            guard !open(["0.31", "0.45"][style == "scroll" ? 0 : 1], ["-GatefoldPageTurn", style]).isEmpty else { say("bar \(name) \(style): NO RESULT, not opened"); continue }
            for go in 1...(style == "scroll" ? 4 : 1) {
                if go > 1 { down(); drag(by: 0.31); pause(2) }
                _ = controls(); pause(2)
                let bar = el("reader.scrubber").frame, contents = app.buttons["reader.contents"].frame
                shot("bar-\(name)-\(style)-\(go)")
                say("bar \(name) \(style) \(go): scrubber \(Int(bar.width)) x \(Int(bar.height)) at \(Int(bar.minX)),\(Int(bar.minY)); Contents button \(Int(contents.width)) x \(Int(contents.height)); window \(app.windows.firstMatch.frame.size)")
            }
        }
    }
    func testBar() { bars("ipad-upright"); XCUIDevice.shared.orientation = .landscapeLeft; pause(3); bars("ipad-side") }
    func testBarDuo() {
        guard useHinge() else { return }
        bars("duo-folded")
        do { try hinge?.set(.open); pause(3); bars("duo-open"); try hinge?.rotateRight(); pause(3); bars("duo-open-turned"); for _ in 0..<3 { try hinge?.rotateRight() }; try hinge?.set(.closed) } catch { say("hinge: \(error)") }
    }
}
