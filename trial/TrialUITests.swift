import OuroHXTesting
import XCTest

/// Tries anyhoo#1576's fixes on the builds' commits, the same steps on each. Prints what it saw as lines starting TRIAL; never fails.
/// Bundled public-domain books and made-up ones; no real account.
@MainActor
final class TrialUITests: XCTestCase {
    private var app: XCUIApplication!
    private var hinge: OuroDuoHinge?
    private let pp = "gutenberg-pride-and-prejudice"
    override func setUp() {
        continueAfterFailure = true
        executionTimeAllowance = 7200
        app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
    }
    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        if hinge != nil { try? hinge?.set(.closed) }
    }

    // MARK: Tools

    private let base = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                        "-GatefoldSignedIn", "YES", "-GatefoldAllowReopen", "YES", "-GatefoldNoLatency", "YES"]
    private let fresh = ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES"]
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
    private func head(_ s: String, _ n: Int = 40) -> String { String(s.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(n)) }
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
    private func turn(back: Bool = false) -> Bool {
        let before = words
        tap(back ? 0.04 : 0.96)
        return wait(40) { let now = words; return !now.isEmpty && now != before }
    }
    private func start(_ args: [String]) { app.launchArguments = args + ["-TrialCmd", cmd]; app.launch() }
    private func open(_ at: String, _ extra: [String] = [], book: String? = nil) -> String {
        start(base + fresh + ["-GatefoldOpenBook", book ?? pp, "-GatefoldGoTo", at] + extra)
        return settled()
    }
    private func leave(_ wait: Double = 3) {
        XCUIDevice.shared.press(.home); pause(wait)
        app.terminate(); _ = app.wait(for: .notRunning, timeout: 30)
    }
    private func reopen(_ extra: [String] = []) -> String { start(base + extra); return settled() }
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
    private var dir: String { ProcessInfo.processInfo.environment["TRIAL_SHOTS"] ?? NSTemporaryDirectory() }
    private var cmd: String { dir + "/cmd" }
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

    private func swipe(back: Bool = false, y: Double = 0.55) {
        app.coordinate(withNormalizedOffset: CGVector(dx: back ? 0.15 : 0.85, dy: y))
            .press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: back ? 0.85 : 0.15, dy: y)))
    }
    /// Picks another page turn in Your Page.
    private func pageTurn(_ name: String) -> Bool {
        guard controls() else { return false }
        el("reader.appearance").tap()
        guard wait(8, { el("appearance.pageTurn").exists }) else { return false }
        el("appearance.pageTurn").tap()
        let choice = app.buttons[name].firstMatch
        guard wait(8, { choice.exists }) else { return false }
        choice.tap()
        for id in ["appearance.close", "appearance.back"] where app.buttons[id].exists { app.buttons[id].tap(); break }
        return true
    }
    private func down() { if controlsUp { tap(0.5); _ = wait(5) { !controlsUp } } }
    private func since(_ d: Date) -> String { String(format: "%.1f", Date().timeIntervalSince(d)) }
    private func fileOf(_ p: String) -> String { p.split(separator: "@").first.map(String.init) ?? "" }
    private func read(_ name: String) -> String { (try? String(contentsOfFile: cmd + "." + name, encoding: .utf8)) ?? "" }
    private func forget(_ name: String) { try? FileManager.default.removeItem(atPath: cmd + "." + name) }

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
    private func judge(old: (Int, Int), his: (Int, Int), now: (Int, Int)) -> String {
        let hasOld = holds(now, old.0)
        if holds(now, his.0, 0) { return hasOld ? "BOTH ON THE PAGE" : "KEPT" }
        return hasOld ? "OLD PAGE" : holds(now, his.0) ? "KEPT" : now.0 < 200 ? "BOOK'S START" : "ELSEWHERE"
    }

    // MARK: A move made just after, or during, a layout change (#1472, #1525)

    private var side = false
    /// Turns the iPad, or moves the Duo's hinge, and makes `during` while it moves (iPad: at once after).
    private func flip(_ during: (() -> Void)? = nil) {
        side.toggle()
        if let hinge {
            do { if let during { try hinge.set(side ? .open : .closed, whileMoving: during) } else { try hinge.set(side ? .open : .closed) } } catch { say("hinge: \(error)") }
        } else { XCUIDevice.shared.orientation = side ? .landscapeLeft : .portrait; during?() }
    }
    private func upright() { if side { flip(); pause(2) } }

    /// One go: settle on a page, change the layout with a move of his just after (or as) it changes, settle, then change the
    /// layout again and touch nothing. The page then shown should still hold the first words of the page he moved to.
    private func round(_ issue: String, _ style: String, _ go: Int, _ move: String, _ trigger: String, _ ms: Int, startOther: Bool) {
        let way = "\(style), \(move)" + (trigger == "hand" ? "" : ", \(trigger)")
        func bad(_ why: String) { count(way, "NO RESULT"); say("\(issue) \(go) \(way): NO RESULT, \(why)"); shot("\(issue)-\(style)-\(go)-none") }
        guard app.state == .runningForeground else { return bad("the app isn't running") }
        if side != startOther { flip(); pause(1); _ = settled(60) }
        if controlsUp { down() }
        // Back needs somewhere to go: the page in chapter 3 he jumped from.
        _ = command("do place 3 \(12 + go % 5)"); pause(1); _ = settled(60)
        if move == "back" { _ = command("do place 8 \(12 + go % 5)"); pause(1); _ = settled(60) }
        pause(1.5)
        guard let old = span(settled(60)) else { return bad("no words to start from") }
        let home = move == "back" ? "c8.xhtml" : "c3.xhtml"
        guard fileOf(shown).hasSuffix(home) else { return bad("not in \(home) but at \(shown)") }
        var did = ""
        forget("touch")
        if trigger == "hand" {
            var sent = 0
            flip { guard sent < (self.hinge == nil ? 1 : 2) else { return }; sent += 1
                if move == "tap" { self.tap(0.96, 0.35) } else if style == "scroll" { self.drag() } else { self.swipe(y: 0.35) } }
            pause(1); did = "\(sent) by hand, last touch \(read("touch")) ms after a layout settled"
        } else {
            forget("armed")
            guard command("arm \(trigger) \(ms) \(move)") == "armed" else { return bad("couldn't arm") }
            flip()
            _ = wait(70) { !read("armed").isEmpty }
            did = read("armed")
            guard !did.isEmpty, did != "never" else { return bad("the layout change never came: \(did)") }
        }
        pause(2)
        guard let his = span(settled(90)) else { return bad("no words after the move (\(did))") }
        let hisPlace = shown, hisSaved = saved
        if holds(his, old.0, 0) {
            // A turn or swipe the layout swallowed says nothing about the fix; a jump that ends on the page he left does.
            let what = trigger == "hand" || move.hasPrefix("turn") ? "MOVE NOT TAKEN" : "STILL ON THE PAGE HE LEFT"
            count(way, what); say("\(issue) \(go) \(way) \(ms) ms: \(what), on \(spot(his)), saved \(hisSaved), from \(spot(old)); \(did)"); shot("\(issue)-\(style)-\(go)-nottaken"); return
        }
        flip(); pause(1)
        guard let now = span(settled(90)) else { return bad("no words after the second change (\(did))") }
        pause(1)
        let verdict = judge(old: old, his: his, now: now)
        let keeps = fileOf(saved) == fileOf(shown) && fileOf(saved) == fileOf(hisPlace) ? "" : " and SAVED ANOTHER CHAPTER"
        count(way, verdict + keeps)
        say("\(issue) \(go) \(way) \(ms) ms: \(verdict)\(keeps); left \(spot(old)), went to \(spot(his)) (saved \(hisSaved)), then \(spot(now)) at \(shown) saved \(saved); \(did)")
        if verdict != "KEPT", verdict != "BOTH ON THE PAGE" { shot("\(issue)-\(style)-\(go)-off") }
    }
    private func drag(up: Bool = true, by: Double = 0.45) {
        let a = app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: up ? 0.75 : 0.75 - by)), b = app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: up ? 0.75 - by : 0.75))
        a.press(forDuration: 0.03, thenDragTo: b)
    }
    private func rounds(_ issue: String, _ moves: [String], _ trigger: String, _ delays: [Int], _ slow: [String: String], minutes: Double) {
        let end = Date().addingTimeInterval(minutes * 60)
        say("\(issue): starting, on \(hinge == nil ? "an iPad that turns" : "an iPhone Duo that folds")")
        styles: for (s, style) in ["curl", "slide", "scroll"].enumerated() {
            upright()
            let args = ["-GatefoldPageTurn", style] + (slow[style].map { ["-GatefoldNoChapterKeptReady", "YES"] + ($0 == "0" ? [] : ["-GatefoldSlowChapterSeconds", $0]) } ?? [])
            guard !openMade(own, ownTitle, args).isEmpty else { say("\(issue) \(style): NO RESULT, the book didn't open"); continue }
            var go = 0
            for pass in 0..<2 {
                for (m, move) in moves.enumerated() {
                    // A turn in Scroll is a swipe, tried by hand.
                    if style == "scroll", move.hasPrefix("turn") || move == "tap" { continue }
                    if Date() > end { say("\(issue): stopped at its time limit, in \(style) after \(go)"); break styles }
                    go += 1
                    let hand = move == "tap" || move == "swipe"
                    round(issue, style, go, move, hand ? "hand" : trigger, hand ? 0 : delays[(m + pass * 2 + s) % delays.count], startOther: (go + pass) % 2 == 0)
                }
            }
            // Left on the page he sees, and opened again.
            guard app.state == .runningForeground else { say("\(issue) \(style): the app had stopped"); continue }
            let last = span(settled(60)), kept = saved
            leave(); let back = span(reopenMade(["-GatefoldPageTurn", style]))
            let same = last.flatMap { l in back.map { holds($0, l.0, 60) } }
            count("\(style), left and reopened", same == nil ? "NO RESULT" : same! ? "KEPT" : "ELSEWHERE")
            say("\(issue) \(style) left on \(spot(last)) saved \(kept), reopened on \(spot(back)): \(same == nil ? "NO RESULT" : same! ? "KEPT" : "ELSEWHERE")")
        }
        upright(); summary(issue)
    }
    private func useHinge() -> Bool {
        do { let h = try OuroDuoHinge(); try h.set(.closed); hinge = h; side = false; return true } catch { say("no hinge, no result: \(error)"); return false }
    }
    private let moves1472 = ["turn", "jump 0.7", "tap", "link c8.xhtml", "turnback", "back", "swipe", "contents Part seven"]
    private let moves1525 = ["back", "link c6.xhtml#s3", "contents Sixth, third part", "two"]
    func test1472Turning() { rounds("#1472", moves1472, "settled", [100, 400, 800, 1100], [:], minutes: 30) }
    func test1472Folding() { if useHinge() { rounds("#1472", moves1472, "settled", [100, 400, 800, 1100], [:], minutes: 50) } }
    func test1525Turning() { rounds("#1525", moves1525, "size", [0, 100, 300, 600, 1000], ["curl": "0", "slide": "1", "scroll": "3"], minutes: 30) }
    func test1525Folding() { if useHinge() { rounds("#1525", moves1525, "size", [0, 100, 300, 600, 1000], ["curl": "0", "slide": "1", "scroll": "3"], minutes: 50) } }

    // MARK: A touch that moves nothing, as the iPad's turn settles (#1376)

    func test1376() {
        let end = Date().addingTimeInterval(40 * 60)
        let ways = ["hold at once", "hold after", "tap after", "slight drag after", "nothing", "hold at once", "hold after 0.5 s", "tap the edge of the text after", "hold at once", "swipe that turns after"]
        styles: for style in ["curl", "slide", "scroll"] {
            upright()
            guard !open("0.31", ["-GatefoldPageTurn", style]).isEmpty else { say("#1376 \(style): NO RESULT, not opened"); continue }
            if style == "scroll" { drag(); _ = settled(40); drag() } else { _ = turn(); _ = turn() }
            _ = settled(40)
            var reopened = false
            for (r, way) in (ways + ways).enumerated() {
                if Date() > end { say("#1376: stopped at its time limit, in \(style) after \(r)"); break styles }
                pause(1.5)
                let place = saved, kept = head(probe("reader.savedWords"), 30), reflow = probe("reader.reflow")
                forget("touch")
                side.toggle(); XCUIDevice.shared.orientation = side ? .landscapeLeft : .portrait
                if way.contains("after") { _ = wait(30) { let now = probe("reader.reflow"); return now != reflow && now.hasSuffix("settled") }; if way.hasSuffix("0.5 s") { pause(0.5) } }
                let low = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.985)), mid = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                if way.hasPrefix("hold") { low.press(forDuration: 0.7) }
                if way.hasPrefix("tap after") { mid.tap() }
                if way.hasPrefix("tap the edge") { low.tap() }
                if way.hasPrefix("slight") { mid.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.49, dy: 0.505))) }
                if way.hasPrefix("swipe") { if style == "scroll" { drag() } else { swipe() } }
                let touch = read("touch").split(separator: " ").first.flatMap { Int($0) }
                let when = way == "nothing" ? "no touch" : touch == nil ? "touch not seen" : touch! < 0 ? "during" : touch! < 1200 ? "0 to 1.2 s after" : "later or during"
                _ = settled(60); pause(2)
                let off = place != saved || kept != head(probe("reader.savedWords"), 30)
                let verdict = way.hasPrefix("swipe") ? (off ? "COUNTED" : "LOST") : off ? "MOVED" : "KEPT"
                count("\(style), \(way), \(when)", verdict)
                say("#1376 \(style) \(r + 1) \(way): \(verdict), touch [\(read("touch"))] ms after a layout settled; saved \(place) [\(kept)] -> \(saved) [\(head(probe("reader.savedWords"), 30))], shown \(shown)")
                down()
                if verdict == "MOVED" {
                    if !reopened {
                        reopened = true
                        let was = head(words); leave(); let back = reopen(["-GatefoldPageTurn", style])
                        say("#1376 \(style) \(r + 1): left on [\(was)], reopened at \(shown) saved \(saved) [\(head(back))]")
                    }
                    if style == "scroll" { drag() } else { _ = turn() }
                    _ = settled(40)
                }
            }
        }
        summary("#1376")
    }

    // MARK: Left before Scroll's page settles (#1477)

    func test1477() {
        let end = Date().addingTimeInterval(45 * 60)
        let ways = ["at once", "at once", "at once", "at once", "at once", "after 6 s", "after 20 s", "after 20 s", "after 20 s", "by Close", "by Close", "by Close", "after turning the iPad", "after larger type", "at once, chapters not slowed", "to Slide, at once"]
        for (r, way) in ways.enumerated() {
            if Date() > end { say("#1477: stopped at its time limit after \(r)"); break }
            XCUIDevice.shared.orientation = .portrait
            _ = open("0.31", ["-GatefoldPageTurn", "curl"] + (way.contains("not slowed") ? [] : ["-GatefoldSlowChapterSeconds", "60"]))
            _ = turn(); let was = settled(60), at = shown
            let to = way.hasPrefix("to Slide") ? "Slide" : "Scroll"
            guard !was.isEmpty, pageTurn(to) else { count(way, "NO RESULT"); say("#1477 \(r + 1) \(way): NO RESULT, no switch"); shot("1477-\(r + 1)-none"); continue }
            let seen = wait(20) { probe("reader.shownUnsettled").hasPrefix("1") }
            if way.hasPrefix("after 6") { pause(6) }
            if way.hasPrefix("after 20") { pause(20) }
            if way.contains("turning") { XCUIDevice.shared.orientation = .landscapeLeft; pause(3); XCUIDevice.shared.orientation = .portrait; pause(3) }
            if way.contains("larger") { if controls() { el("reader.appearance").tap(); let b = app.buttons["appearance.larger"].firstMatch; if wait(8, { b.exists }) { b.tap(); pause(1) } } }
            let kept = saved, keptWords = head(probe("reader.savedWords"), 30)
            if way.hasPrefix("by Close") {
                guard controls(), app.buttons["reader.close"].firstMatch.exists else { count(way, "NO RESULT"); say("#1477 \(r + 1) \(way): NO RESULT, no Close"); continue }
                app.buttons["reader.close"].firstMatch.tap(); pause(4); app.terminate(); _ = app.wait(for: .notRunning, timeout: 30)
                start(base + ["-GatefoldPageTurn", to.lowercased()]); let tile = el("book.\(pp)"); if wait(30, { tile.exists }) { pause(1); tile.tap() }
            } else { leave(); start(base + ["-GatefoldPageTurn", to.lowercased()]) }
            let back = settled(), a = head(was, 24), b = head(back, 24)
            let verdict = back.isEmpty || a.isEmpty ? "NO RESULT" : head(back, 20000).contains(a) || head(was, 20000).contains(b) ? "KEPT" : "LOST"
            count(way, verdict); shot("1477-\(r + 1)")
            say("#1477 \(r + 1) \(way): \(verdict); unsettled seen \(seen); read \(at) [\(head(was))]; saved on leaving \(kept) [\(keptWords)]; reopened at \(shown) saved \(saved) [\(head(back))]")
        }
        summary("#1477")
    }

    // MARK: In Scroll, a chapter that never comes up, placed by the app itself (#1497, #1478)

    private func lastResort() {
        let end = Date().addingTimeInterval(35 * 60), args = ["-GatefoldPageTurn", "scroll", "-GatefoldNoChapterKeptReady", "YES"]
        guard !openMade(own, ownTitle, args).isEmpty else { say("#1497: NO RESULT, the book didn't open"); return }
        // (what to ask for, the line to look at, why)
        var goes: [(String, String, String)] = [("place 3 1", "3 1", "the chapter's first words"), ("place 7 60 end", "7 60 end", "the chapter's last words")]
        for c in [3, 7] {
            _ = command("do place \(c) 30"); pause(2); _ = settled(60)
            let parts = command("tops").split(separator: " ").map(String.init)
            guard parts.count > 40, let h = Int(parts[0]), let inset = Int(parts[1]), h > 0 else { say("#1497: couldn't measure c\(c): \(parts.prefix(4))"); continue }
            let tops = parts.dropFirst(2).compactMap { s -> (Int, Int)? in let n = s.split(separator: ":").compactMap { Int($0) }; return n.count == 2 ? (n[0], n[1]) : nil }
            let under = tops.filter { $0.0 > 1 && $0.0 < 57 && $0.1 % h > h - inset + 1 }
            say("#1497: c\(c), screen \(h), top inset \(inset), paragraphs in the last \(inset) pt of a screen: \(under.map { "p\($0.0) at \($0.1)" })")
            for u in under.prefix(3) { goes.append(("place \(c) \(u.0)", "\(c) \(u.0)", "a line that old moves left under the top bar")) }
            goes.append(("place \(c) 33", "\(c) 33", "mid-chapter"))
        }
        goes += [("link c8.xhtml", "h1", "a chapter opened at its start"), ("contents Sixth, third part", "#s3", "a Contents heading partway in")]
        for (r, go) in goes.enumerated() {
            if Date() > end { say("#1497: stopped at its time limit after \(r)"); break }
            guard !openMade(own, ownTitle, args + ["-GatefoldLoseChapterLoad", "YES", "-TrialLoadsToLose", "2"]).isEmpty else { count(go.2, "NO RESULT"); say("#1497 \(r + 1) \(go.0): NO RESULT, not opened"); continue }
            pause(2); down()
            let before = fileOf(shown), began = Date()
            _ = command("do " + go.0)
            var line = "none", took = ""
            _ = wait(75) { line = command("where " + go.1); if line != "none", line != "no answer" { took = since(began); return probe("reader.pageReady") == "1" && !el("reader.veil").exists }; pause(1); return false }
            let up = since(began); _ = settled(60); line = command("where " + go.1)
            let verdict = String(line.split(separator: ":").first ?? "none")
            count(go.2, verdict == "none" ? "NO RESULT" : verdict); shot("1497-\(r + 1)")
            say("#1497 \(r + 1) \(go.0) (\(go.2)): \(line); from \(before), words there after \(took) s, page ready after \(up) s; shown \(shown) saved \(saved), page \(spot(span(words)))")
        }
        summary("#1497")
    }
    func test1497() { lastResort() }
    func test1497Folded() { if useHinge() { lastResort() } }

    // MARK: In Scroll, a touch that moves nothing after a chapter is loaded again (#152). Uses only what build 147's app has.

    /// The first and last words on the screen, from the page itself, once they stay put.
    private func onScreen(_ timeout: Double = 40) -> (Int, Int)? {
        let end = Date().addingTimeInterval(timeout)
        var last = ""
        while Date() < end { let now = command("seen"); if now == last, let s = span(now) { return s }; last = now; pause(1.2) }
        return span(last)
    }
    func test152() {
        let end = Date().addingTimeInterval(80 * 60)
        let preps = ["Readium never told of the move", "reopened, Readium never told"]
        let touches = ["tap", "hold", "slight drag", "small drag and back", "turning the iPad", "tap"]
        var r = 0
        outer: for prep in preps { for touch in touches {
            if Date() > end { say("#152: stopped at its time limit after \(r)"); break outer }
            r += 1
            XCUIDevice.shared.orientation = .portrait
            let way = "\(prep), then \(touch)"
            func bad(_ why: String) { count(prep, "NO RESULT"); say("#152 \(r) \(way): NO RESULT, \(why)"); shot("152-\(r)-none") }
            let args = ["-GatefoldPageTurn", "scroll"] + (prep.contains("never told") ? ["-GatefoldLoseMoveReport", "YES", "-GatefoldMoveReportLostForGood", "YES"] : [])
            guard !openMade(own, ownTitle, args).isEmpty else { bad("not opened"); continue }
            let back = prep.hasPrefix("back into")
            guard contents(back ? "Part four" : "Part three") else { bad("no jump by Contents"); continue }
            pause(2); _ = settled(60); down()
            var did = ""
            if back {
                did = command("hidden"); pause(1)
                for _ in 0..<4 where !(span(words).map { $0.0 < 3 * 2700 - 60 } ?? false) { drag(up: false); pause(2); _ = settled(40) }
                if !(span(words).map { $0.0 < 3 * 2700 } ?? false) { tap(0.04); pause(2); _ = settled(40) }
            } else {
                for _ in 0..<4 { drag(by: 0.6); pause(1) }
                _ = settled(60)
                if prep.hasPrefix("the page's") { did = command("kill"); pause(3); _ = settled(90) }
                if prep.hasPrefix("reopened") { leave(); _ = reopenMade(args); pause(2) }
            }
            _ = settled(60); guard let page = onScreen() else { bad("no words (\(did))"); continue }
            let before = saved
            guard page.0 % 2700 > 135 else { bad("on the chapter's first words, \(spot(page)), so a wrong place wouldn't show"); continue }
            let mid = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            switch touch {
            case "tap": mid.tap(); pause(1); down()
            case "hold": app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.985)).press(forDuration: 0.8)
            case "slight drag": mid.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.503, dy: 0.503)))
            case "small drag and back":
                mid.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.44))); mid.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.56)))
            default: XCUIDevice.shared.orientation = .landscapeLeft; pause(3); XCUIDevice.shared.orientation = .portrait
            }
            pause(3)
            _ = settled(60); guard let now = onScreen() else { bad("no words after the touch"); continue }
            let kept = saved, depth = Double(kept.split(separator: "@").last ?? "") ?? -1, real = Double(now.0 % 2700) / 2700
            let wrong = depth < 0 || abs(depth - real) > 0.08 || !fileOf(kept).hasSuffix("c\(now.0 / 2700 + 1).xhtml")
            leave()
            _ = reopenMade(["-GatefoldPageTurn", "scroll"]); let again = onScreen()
            let opened = again.map { holds($0, now.0, 90) }
            let verdict = (wrong ? "WRONG PLACE SAVED" : "KEPT") + (opened == nil ? ", reopen no result" : opened! ? "" : ", REOPENED ELSEWHERE")
            count(prep, verdict); shot("152-\(r)")
            say("#152 \(r) \(way): \(verdict); \(did); saved \(before) before, \(kept) after, on \(spot(page)) then \(spot(now)), which is \(String(format: "%.3f", real)) into its chapter; reopened on \(spot(again))")
        } }
        summary("#152")
    }
}
