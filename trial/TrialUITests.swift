import OuroHXTesting
import UIKit
import XCTest

/// Tries the fixes listed in anyhoo#1678 on the builds' commits, the same steps on each. Prints what it saw as lines starting TRIAL; never fails.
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

    // MARK: Opening, and what is saved

    private func open(_ n: Int, _ way: String, _ args: [String]) -> Bool {
        upright()
        if !openMade(own, ownTitle, args).isEmpty { return true }
        none(n, way, "not opened"); return false
    }
    private func none(_ n: Int, _ way: String, _ why: String) { count(way, "NO RESULT"); say("\(n) \(way): NO RESULT, \(why)"); shot("\(way.prefix(5).dropFirst())-\(n)-none") }
    /// The app turned its own window: puts the iPad back upright, as the next go expects.
    private func backUpright() { XCUIDevice.shared.orientation = .landscapeLeft; pause(1); XCUIDevice.shared.orientation = .portrait; pause(2); side = false }
    private var savedWords: String { probe("reader.savedWords") }
    private func brief(_ s: String) -> String { String(s.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(48)) }

    // MARK: #1502 (#1649): a link inside his chapter, and the layout changes before the page moves

    private struct Near { let way: String, steps: String?, armed: Int?, target: Int, move: String, style: String, stay: Double }
    private func nearLinks() {
        var list: [Near] = []
        for style in ["curl", "slide", "scroll"] {
            for (stay, target) in [(1.0, 45), (12.0, 45), (12.0, 3)] {
                let move = "link c3.xhtml#p\(target)", to = at(3, target)
                if hinge == nil {
                    list += [Near(way: "a link, turned at once", steps: "\(move) ~ 0 ~ window", armed: nil, target: to, move: move, style: style, stay: stay),
                             Near(way: "a link, turned after 60 ms", steps: "\(move) ~ 60 ~ window", armed: nil, target: to, move: move, style: style, stay: stay)]
                }
                list += [Near(way: "a link as the layout changes", steps: nil, armed: 0, target: to, move: move, style: style, stay: stay),
                         Near(way: "a link just after the layout changes", steps: nil, armed: 150, target: to, move: move, style: style, stay: stay)]
            }
        }
        run("#1502", list, minutes: 85) { n, go in
            let way = "#1502 \(go.way), \(go.style)"
            guard open(n, way, turnedOn(go.style)) else { return }
            guard let left = home(3, 20 + n % 4) else { return none(n, way, "not at its start but at \(shown)") }
            pause(2); down(); forget("armed")
            let before = saved
            if let steps = go.steps {
                guard command("seq " + steps) == "started" else { return none(n, way, "not sent") }
            } else {
                guard command("arm size \(go.armed ?? 0) \(go.move)") == "armed" else { return none(n, way, "couldn't arm") }
                flip()
            }
            _ = wait(65) { !read("armed").isEmpty }
            let did = read("armed")
            guard !did.isEmpty, !did.hasPrefix("never") else { return none(n, way, "the layout never changed") }
            pause(go.stay)
            let end = now(), kept = saved
            leave(); _ = reopenMade(turnedOn(go.style)); let back = now()
            let near = go.style == "scroll" ? 25 : 5
            let verdict = named(back, asked: go.target, left: left, near: near)
            count(way, "reopened on \(verdict)")
            if verdict != "WHERE HE ASKED" { shot("1502-\(n)-reopened") }
            say("#1502 \(n) \(way), left \(go.stay) s later: reopened on \(verdict); left \(spot(left)) saved \(before), asked for \(spot(go.target)); as he left \(spot(end)) saved \(kept); reopened on \(spot(back)) saved \(saved); \(did)")
            if go.steps != nil { backUpright() }
        }
    }
    func test1502() { nearLinks() }
    func test1502Folded() { if useHinge() { nearLinks() } }

    // MARK: #1584: the layout changes as a jump to a chapter lands, and then again

    private struct Land { let way: String, move: String, target: Int, delay: Int, style: String }
    private func landings() {
        var list: [Land] = []
        for (r, delay) in [0, 40, 100, 200, 350, 600].enumerated() {
            let style = r % 3 == 2 ? "slide" : "curl"
            for (way, move, target) in [("a chapter in Contents", "contents Part seven", at(7, 1)), ("a chapter's heading by link", "link c6.xhtml#s3", at(6, 41)), ("a bookmark", "place 8 1", at(8, 1))] {
                list.append(Land(way: way, move: move, target: target, delay: delay, style: style))
            }
            list.append(Land(way: "Back", move: "back", target: at(3, 1), delay: delay, style: style))
        }
        run("#1584", list + list, minutes: 100) { n, go in
            // Half the goes jump as the layout changes; on an iPad the other half turn as the jump lands.
            let landing = hinge == nil && n % 2 == 0
            let way = "#1584 \(go.way), \(landing ? "turned as it lands" : "jumped as the layout changes")"
            guard open(n, way, turnedOn(go.style)) else { return }
            if go.move == "back" { guard home(3, 1) != nil else { return none(n, way, "no page to go back to") }; pause(2) }
            guard home(5, 14) != nil else { return none(n, way, "not at its start but at \(shown)") }
            pause(2); down(); forget("armed")
            if landing {
                guard command("arm land \(go.delay) turn") == "armed" else { return none(n, way, "couldn't arm") }
                _ = command("do " + go.move)
            } else {
                guard command("arm size \(go.delay) \(go.move)") == "armed" else { return none(n, way, "couldn't arm") }
                flip()
            }
            _ = wait(65) { !read("armed").isEmpty }
            let did = read("armed")
            guard !did.isEmpty, !did.hasPrefix("never") else { return none(n, way, "it never landed or turned") }
            pause(3); _ = settled(60)
            if landing { side = true }
            var seen = ["\(spot(now())) saved \(saved) [\(brief(savedWords))]"], on = now().map { holds($0, go.target, 0) } ?? false
            guard on else { count(way, "NOT ON HIS PLACE at the start"); shot("1584-\(n)-start"); say("#1584 \(n) \(way) \(go.delay) ms: NOT ON HIS PLACE at the start; asked \(spot(go.target)), \(seen[0]); \(did)"); return }
            var lost = 0
            for _ in 0..<3 {
                flip(); pause(4); _ = settled(40)
                on = now().map { holds($0, go.target, 0) } ?? false
                if !on { lost += 1 }
                seen.append("\(spot(now())) saved \(saved) [\(brief(savedWords))]\(on ? "" : " LOST")")
            }
            count(way, lost == 0 ? "kept through 3 more turns" : "MOVED OFF")
            if lost > 0 { shot("1584-\(n)-lost") }
            say("#1584 \(n) \(way) \(go.delay) ms, \(go.style): \(lost == 0 ? "kept" : "MOVED OFF"); asked \(spot(go.target)); \(seen.joined(separator: " > ")); \(did)")
        }
    }
    func test1584() { landings() }
    func test1584Folded() { if useHinge() { landings() } }

    // MARK: #1609: in Slide, a small drag that springs back, then a turn

    private func pull(_ points: Double, back: Bool = false) {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: back ? 0.4 : 0.6, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: back ? points : -points, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.3)
    }
    private func springs() {
        // (how, how long after letting go he turns, points, the other way, style)
        let ways: [(String, Double, Double, Bool, String)] = [("a small drag, at rest before the turn", 3, 40, false, "slide"), ("a small drag, turned as it springs back", 0, 40, false, "slide"),
                                                              ("a small drag back, at rest before the turn", 3, 40, true, "slide"), ("a longer drag, at rest before the turn", 3, 90, false, "slide"),
                                                              ("a small drag in Curl", 3, 40, false, "curl")]
        run("#1609", ways + ways + ways, minutes: 60) { n, go in
            let way = "#1609 \(go.0)"
            guard open(n, way, turnedOn(go.4)) else { return }
            guard home(4, 15 + n) != nil else { return none(n, way, "not at its start") }
            pause(1); down()
            let first = now(); swipe(); pause(2); _ = settled(40)
            guard let his = now(), let first, his.0 != first.0 else { return none(n, way, "the first swipe turned no page") }
            let words = savedWords, kept = saved
            var trail: [String] = [], lost = 0, turned = false
            for _ in 0..<4 {
                let was = now(); pull(go.2, back: go.3)
                if go.1 > 0 { pause(go.1); if let was, let after = now(), after.0 != was.0 { turned = true } }
                flip(); pause(4); _ = settled(40)
                if savedWords != words { lost += 1 }
                trail.append("\(spot(now())) saved \(saved) [\(brief(savedWords))]")
            }
            leave(); _ = reopenMade(turnedOn(go.4)); let back = now()
            let ok = back.map { holds($0, his.0, 3) } ?? false
            count(way, turned ? "THE DRAG TURNED A PAGE" : "\(ok ? "reopened on his words" : "REOPENED ELSEWHERE"), saved words \(lost == 0 ? "kept" : "CHANGED")")
            if !ok { shot("1609-\(n)-reopened") }
            say("#1609 \(n) \(way): \(ok ? "his words" : "REOPENED ELSEWHERE"), saved words changed after \(lost) of 4 turns, a drag turned a page \(turned); on \(spot(his)) saved \(kept) [\(brief(words))]; \(trail.joined(separator: " > ")); reopened on \(spot(back))")
        }
    }
    func test1609() { springs() }
    func test1609Folded() { if useHinge() { springs() } }

    // MARK: #1615: a reopened page slides up over its own picture

    func test1615() {
        run("#1615", [1, 0, 1, 0.3, 1, 0, 2, 0.3, 1, 0, 2, 0.3] as [Double], minutes: 40) { n, stall in
            let way = "#1615 \(stall == 0 ? "an ordinary launch" : "main held for \(stall) s as the reader is asked for")"
            guard open(n, way, turnedOn("curl")) else { return }
            guard let his = home(4, 15 + n) else { return none(n, way, "not at its start") }
            pause(2); leave(); forget("moved")
            let text = reopenMade(turnedOn("curl") + (stall == 0 ? [] : ["-TrialReopenStall", "\(stall)"]))
            pause(1); let back = now(), moved = read("moved")
            let points = Double(moved.split(separator: " ").first ?? "")
            count(way, points.map { $0 > 2 ? "SLID" : "still" } ?? "NOT MEASURED")
            say("#1615 \(n) \(way): \(points.map { $0 > 2 ? "SLID" : "still" } ?? "NOT MEASURED"), \(moved); on \(spot(his)), reopened on \(spot(back)) \(text.isEmpty ? "NO WORDS" : "")")
        }
    }

    // MARK: #1620: "This page didn't load." over words that are there

    func test1620() {
        let goes: [(String, String, String)] = [("a link to a chapter's start", "link c8.xhtml", "scroll"), ("a Contents entry partway in", "contents Sixth, third part", "scroll"), ("a bookmark", "place 7 33", "scroll"),
                                                ("a link to a chapter's start", "link c8.xhtml", "curl"), ("a Contents entry partway in", "contents Sixth, third part", "slide")]
        run("#1620", goes + goes, minutes: 50) { n, go in
            let way = "#1620 \(go.0), \(go.2)"
            guard open(n, way, turnedOn(go.2) + ["-GatefoldNoChapterKeptReady", "YES", "-GatefoldLoseChapterLoad", "YES", "-TrialLoadsToLose", "2"]) else { return }
            pause(2); down()
            let left = shown, began = Date(), message = app.staticTexts["This page didn't load."]
            _ = command("do " + go.1)
            var trail: [String] = [], came = false, pictured = false
            _ = wait(110) {
                let up = message.exists, veiled = el("reader.veil").exists, on = spot(span(command("seen")))
                if up { came = true }
                let line = "message \(up), covered \(veiled), page \(on)"
                if trail.last?.hasSuffix(line) != true { trail.append("\(since(began)) s \(line)") }
                if up, !pictured { pictured = true; shot("1620-\(n)-message") }
                pause(0.7); return false
            }
            let up = message.exists, on = span(command("seen")), elsewhere = shown
            shot("1620-\(n)-end")
            let verdict = !came ? "THE MESSAGE NEVER CAME" : up && on != nil && !el("reader.veil").exists ? "MESSAGE STILL OVER THE PAGE" : up ? "message on a page that isn't shown" : on != nil ? "words, no message" : "NOTHING SHOWN"
            count(way, verdict)
            say("#1620 \(n) \(way): \(verdict); from \(left) to \(elsewhere), page \(spot(on)); \(trail.joined(separator: " > "))")
        }
    }
}
