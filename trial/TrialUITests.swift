import OuroHXTesting
import UIKit
import XCTest

/// Tries the fixes listed in anyhoo#1745 on the builds' commits, the same steps on each. Prints what it saw as lines starting TRIAL; never fails.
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
        // On the open Duo the main screen is the outer one, which is off: take every screen.
        for (n, screen) in XCUIScreen.screens.enumerated() { try? screen.screenshot().image.jpegData(compressionQuality: 0.6)?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name)-screen\(n).jpg")) }
    }
    private var cmd: String { (ProcessInfo.processInfo.environment["TRIAL_SHOTS"] ?? NSTemporaryDirectory()) + "/cmd" }
    private func command(_ word: String) -> String {
        try? FileManager.default.removeItem(atPath: cmd + ".out")
        try? word.write(toFile: cmd, atomically: false, encoding: .utf8)
        var out = ""
        _ = wait(25) { out = (try? String(contentsOfFile: cmd + ".out", encoding: .utf8)) ?? ""; return !out.isEmpty }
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

    private func now() -> (Int, Int)? { span(command("seen")) }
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

    private func none(_ issue: String, _ n: Int, _ way: String, _ why: String) { count(way, "NO RESULT"); say("\(issue) \(n) \(way): NO RESULT, \(why)"); shot("\(issue.dropFirst())-\(n)-none") }
    private var savedWords: String { probe("reader.savedWords") }
    private func brief(_ s: String) -> String { String(s.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(48)) }
    private var ended: Bool { el("endLeaf").exists }
    private var loading: Bool { probe("reader.pageLoading") == "1" }
    private var page: XCUIElement { el("reader.page") }
    /// One turn, made his way. Positive trackpad scrolls go forward.
    private func turn(_ how: String, back: Bool = false) {
        switch how {
        case "key": app.typeKey(back ? .leftArrow : .rightArrow, modifierFlags: [])
        case "tap": tap(back ? 0.03 : 0.97)
        case "fling": back ? app.swipeRight(velocity: .fast) : app.swipeLeft(velocity: .fast)
        case "trackpad": page.scroll(byDeltaX: page.frame.width * (back ? -0.7 : 0.7), deltaY: 0)
        default: swipe(back: back)
        }
    }

    // MARK: #1663 and #1670: turns at a chapter still loading

    private struct Loading { let how: String, start: String, style: String, back: Bool }
    /// Lands on a chapter served 45 s late, turns five times under its loading sign, waits for it, then turns once more.
    private func loadings(_ issue: String, _ list: [Loading], minutes: Double) {
        run(issue, list, minutes: minutes) { n, go in
            let way = "\(issue) \(go.start), then \(go.how)\(go.back ? " back" : ""), \(go.style)"
            guard !openMade(own, ownTitle, turnedOn(go.style) + slow + ["45"]).isEmpty else { return none(issue, n, way, "not opened") }
            // His own chapter, 3; the chapter he is headed for when the turns come: 3 by Back, 8 by a jump, 4 off 3's end.
            _ = command(go.start == "a turn off a chapter's end" ? "do place 3 60 end" : "do place 3 20")
            guard wait(150, { now().map { chapter($0.0) == 3 } ?? false }) else { return none(issue, n, way, "never reached chapter 3, at \(shown)") }
            pause(2); _ = settled(40); down()
            var want = 3
            switch go.start {
            case "Back":
                _ = command("do place 8 20")
                guard wait(150, { now().map { chapter($0.0) == 8 } ?? false }) else { return none(issue, n, way, "the jump never landed, at \(shown)") }
                pause(2); _ = settled(40)
                guard controls(), app.buttons["reader.back"].firstMatch.exists else { return none(issue, n, way, "no Back button") }
                app.buttons["reader.back"].firstMatch.tap(); pause(1); down()
            case "a turn off a chapter's end":
                want = 4
                var turns = 0
                while turns < 4, !loading, now().map({ chapter($0.0) == 3 }) ?? false { turn(go.how); turns += 1; _ = wait(4) { loading } }
            default: want = 8; _ = command("do place 8 20")
            }
            guard wait(12, { loading }) else { return none(issue, n, way, "no loading sign was seen, at \(shown)") }
            let began = Date()
            shot("\(issue.dropFirst())-\(n)-loading")
            var log: [String] = [], under = 0
            for i in 0..<5 {
                guard loading else { break }
                turn(go.how, back: go.back); if loading { under += 1 }
                pause(0.7); log.append("\(since(began)) s \(shown)\(loading ? "" : " not loading")\(app.staticTexts["This page didn't load."].exists ? " SAID IT DIDN'T LOAD" : "")")
                if go.how == "swipe", go.start == "Back", i == 2, n % 2 == 0 { flip(); pause(3); log.append("turned the screen") }
            }
            _ = wait(140) { !loading && now() != nil }; pause(3); _ = settled(90)
            let on = now(), at = on.map { chapter($0.0) }, kept = saved
            shot("\(issue.dropFirst())-\(n)-loaded")
            let moved = at.map { $0 - want }
            let target = self.at(want, want == 4 ? 1 : 20), right = on.map { holds($0, target, 60) } ?? false
            count(way, moved == nil ? "NO WORDS" : moved != 0 ? "\(moved! > 0 ? "+" : "")\(moved!) CHAPTERS OFF" : under == 0 ? "NO TURN MADE WHILE IT LOADED" : right ? "stayed on its page" : "ITS CHAPTER, ANOTHER PAGE")
            // The turn after the load still turns one page.
            var after = "not tried"
            if at == want, let on {
                turn(go.how); pause(3); _ = settled(40)
                let next = now(); after = "\(spot(next))\(next.map { $0.0 > on.0 && chapter($0.0) == want } ?? false ? "" : " NOT THE NEXT PAGE")"
            }
            let left = now()
            leave(); _ = reopenMade(turnedOn(go.style)); let back = now()
            let ok = left.flatMap { l in back.map { holds($0, l.0, 60) } } ?? false
            count(way + ", reopened", ok ? "on the same page" : "ELSEWHERE")
            say("\(issue) \(n) \(way): \(under) turns while it loaded; wanted chapter \(want), on \(spot(on)) saved \(kept); [\(log.joined(separator: " | "))]; the next turn \(after); reopened on \(spot(back))\(ok ? "" : " ELSEWHERE")")
        }
    }
    private func slideLoadings() -> [Loading] {
        var list: [Loading] = []
        for _ in 0..<2 {
            for how in ["swipe", "swipe", "key", "tap", "fling"] { list.append(Loading(how: how, start: "Back", style: "slide", back: false)) }
            list.append(Loading(how: "swipe", start: "Back", style: "slide", back: true))
            list.append(Loading(how: "swipe", start: "a jump", style: "slide", back: false))
            list.append(Loading(how: "swipe", start: "a turn off a chapter's end", style: "slide", back: false))
            list.append(Loading(how: "key", start: "a turn off a chapter's end", style: "slide", back: false))
            list.append(Loading(how: "swipe", start: "Back", style: "curl", back: false))
        }
        return list
    }
    func test1663() { loadings("#1663", slideLoadings(), minutes: 105) }
    func test1663Folded() { if useHinge() { loadings("#1663", slideLoadings(), minutes: 105) } }

    /// A chapter that is never answered: once it is let go, his next turn has to be able to leave it.
    func test1663Failed() {
        run("#1663", ["swipe", "key", "swipe"], minutes: 35) { n, how in
            let way = "#1663 a chapter that never loads, then \(how)"
            guard !openMade(own, ownTitle, turnedOn("slide") + ["-GatefoldHoldNextChapterSeconds", "900"]).isEmpty else { return none("#1663", n, way, "not opened") }
            down(); _ = command("do place 1 60 end")
            guard wait(60, { now().map { $0.1 >= 2600 && chapter($0.0) == 1 } ?? false }) else { return none("#1663", n, way, "not at chapter 1's end, at \(shown)") }
            pause(2); _ = settled(40)
            var turns = 0
            while turns < 4, !loading { turn(how); turns += 1; _ = wait(6) { loading } }
            guard loading else { return none("#1663", n, way, "chapter 2 was never seen loading, at \(shown) \(spot(now()))") }
            let began = Date(); var trail: [String] = [], left: String?, on: (Int, Int)?
            while Date().timeIntervalSince(began) < 150, left == nil {
                turn(how); pause(4); on = now()
                trail.append("\(since(began)) s \(spot(on)) \(shown) loading \(loading) said \(app.staticTexts["This page didn't load."].exists)")
                if let on, chapter(on.0) != 2 { left = since(began) }
            }
            shot("1663f-\(n)")
            count(way, left == nil ? "STILL HELD after 150 s" : "left it for chapter \(chapter(on!.0))")
            say("#1663 \(n) \(way): left after \(left ?? "never") s; \(trail.joined(separator: " | "))")
        }
    }

    // MARK: #1664 and #1670: on past the book's last page

    private struct Ending { let how: String, style: String, file: String, title: String, back: Bool }
    private func endings(_ issue: String, _ list: [Ending], minutes: Double) {
        run(issue, list, minutes: minutes) { n, go in
            let way = "\(issue) \(go.how) past the last page, \(go.style)\(go.file == own ? "" : ", right to left")"
            guard !openMade(go.file, go.title, turnedOn(go.style)).isEmpty else { return none(issue, n, way, "not opened") }
            down(); _ = command(go.file == own ? "do place 10 60 end" : "do jump 0.9999")
            let last = 10 * 2700 - 1
            guard wait(60, { now().map { $0.1 >= last - 200 } ?? false }) else { return none(issue, n, way, "never near the end, at \(shown) \(spot(now()))") }
            pause(2); _ = settled(40)
            // On to the last page itself, whose last word is the book's.
            var walked = 0
            while walked < 6, !ended, (now()?.1 ?? 0) < last { swipe(back: go.back); walked += 1; pause(1.5); _ = settled(20) }
            guard !ended, let onLast = now(), onLast.1 >= last else { return none(issue, n, way, "never on the last page: end page \(ended), at \(spot(now()))") }
            // A small drag that springs back brings nothing.
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: go.back ? 40 : -40, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.3)
            let sprang = wait(7) { ended }
            shot("\(issue.dropFirst())e-\(n)-last")
            var turns = 0
            if !sprang { while turns < 8, !ended { turn(go.how, back: go.back); turns += 1; _ = wait(8) { ended } } }
            shot("\(issue.dropFirst())e-\(n)-end")
            let came = ended
            count(way, sprang ? "A SMALL DRAG BROUGHT IT" : came ? "end page after \(turns)" : "NO END PAGE after \(turns)")
            // Back to the last page, then on again.
            var again = "not tried"
            if came, el("endLeaf.back").exists {
                el("endLeaf.back").tap(); pause(2); _ = settled(40)
                let returned = now(); let gone = !ended && (returned?.1 ?? 0) >= last
                turn(go.how, back: go.back); let second = wait(5) { ended }
                again = "back on \(spot(returned))\(gone ? "" : " NOT THE LAST PAGE"), again \(second ? "end page" : "NO END PAGE")"
                count(way + ", back then again", gone && second ? "end page" : "NOT")
            }
            say("\(issue) \(n) \(way): \(sprang ? "a small drag brought the end page" : "end page \(came) after \(turns)"); on \(spot(onLast)); \(again); saved \(saved)")
        }
    }
    private func ends() -> [Ending] {
        let own_ = { (how: String, style: String) in Ending(how: how, style: style, file: self.own, title: self.ownTitle, back: false) }
        return (0..<2).flatMap { _ in
            [own_("swipe", "slide"), own_("fling", "slide"), own_("tap", "slide"), own_("key", "slide"), own_("tap", "curl"),
             Ending(how: "swipe", style: "slide", file: "trial-rtl-own", title: "Own Hebrew", back: true)]
        }
    }
    func test1664() { endings("#1664", ends(), minutes: 45) }
    func test1664Folded() { if useHinge() { endings("#1664", ends(), minutes: 45) } }

    // MARK: #1670: a trackpad's two fingers

    func test1670() {
        let load = ["Back", "a jump", "a turn off a chapter's end"].map { Loading(how: "trackpad", start: $0, style: "slide", back: false) } + [Loading(how: "trackpad", start: "Back", style: "slide", back: true)]
        loadings("#1670", load + load, minutes: 50)
        endings("#1670", (0..<3).map { _ in Ending(how: "trackpad", style: "slide", file: own, title: ownTitle, back: false) }, minutes: 20)
        run("#1670", ["slide", "curl", "fade", "slide", "curl", "fade"], minutes: 35) { n, style in
            let way = "#1670 trackpad on a loaded page, \(style)"
            guard !openMade(own, ownTitle, turnedOn(style)).isEmpty, var last = home(4, 20) else { return none("#1670", n, way, "not at its start") }
            down(); var trail = [spot(last)], results: Set<String> = []
            for back in [false, false, false, true, true] {
                turn("trackpad", back: back); pause(3); _ = settled(30)
                guard let s = now() else { results.insert("NO WORDS"); trail.append("no words"); continue }
                let gap = back ? last.0 - s.1 : s.0 - last.1
                let what = s.0 == last.0 ? "never moved" : (-3...12).contains(gap) ? "one page each" : "NOT ONE PAGE"
                results.insert(what); trail.append("\(back ? "back" : "on") \(spot(s)) \(what)"); last = s
            }
            count(way, results.sorted().joined(separator: " and "))
            say("#1670 \(n) \(way): \(trail.joined(separator: " > "))")
        }
    }

    // MARK: #1698: a small drag that turns no page

    private func pull(_ points: Double, back: Bool = false) {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: back ? 0.4 : 0.6, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: back ? points : -points, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.3)
    }
    private func springs() {
        // (how, how long after letting go the screen turns, points, the other way, the screen turns)
        let ways: [(String, Double, Double, Bool, Bool)] = [("a small drag, at rest before the turn", 3, 40, false, true), ("a small drag, turned as it falls back", 0, 40, false, true),
                                                            ("a small drag back, at rest before the turn", 3, 40, true, true), ("a longer drag, at rest before the turn", 3, 90, false, true),
                                                            ("small drags, the screen never turned", 3, 40, false, false)]
        run("#1698", ways + ways + ways, minutes: 75) { n, go in
            let way = "#1698 \(go.0)"
            guard !openMade(own, ownTitle, turnedOn("curl")).isEmpty else { return none("#1698", n, way, "not opened") }
            guard home(4, 15 + n) != nil else { return none("#1698", n, way, "not at its start") }
            pause(1); down()
            let first = now(); swipe(); pause(2); _ = settled(40)
            guard let his = now(), let first, his.0 != first.0 else { return none("#1698", n, way, "the first swipe turned no page") }
            let words = savedWords, kept = saved
            var trail: [String] = [], lost = 0, turned = false
            for _ in 0..<4 {
                let was = now(); pull(go.2, back: go.3)
                pause(go.1); let after = go.4 && go.1 == 0 ? nil : now()
                if let was, let after, after.0 != was.0 { turned = true }
                if go.4 { flip(); pause(4); _ = settled(40) }
                if savedWords != words || (!go.4 && saved != kept) { lost += 1 }
                trail.append("\(spot(now())) saved \(saved) [\(brief(savedWords))]")
            }
            if side { flip(); pause(4); _ = settled(40) }
            let last = now()
            leave(); _ = reopenMade(turnedOn("curl")); let back = now()
            let ok = back.map { holds($0, his.0, 3) } ?? false
            // A real swipe afterwards still counts as his.
            pull(go.2, back: go.3); pause(3)
            let before = now(), beforeWords = savedWords; swipe(); pause(2); _ = settled(40)
            let next = now(), counted = savedWords != beforeWords
            count(way, turned ? "THE DRAG TURNED A PAGE" : "saved words \(lost == 0 ? "kept" : "CHANGED")")
            count(way + ", then a real swipe", next.flatMap { a in before.map { a.0 > $0.0 } } ?? false ? (counted ? "saved" : "NOT SAVED") : "TURNED NO PAGE")
            count(way + ", reopened", ok ? "on his page" : "ELSEWHERE")
            say("#1698 \(n) \(way): saved words changed after \(lost) of 4, a drag turned a page \(turned); on \(spot(his)) saved \(kept) [\(brief(words))]; \(trail.joined(separator: " > ")); left on \(spot(last)), reopened on \(spot(back)); then a swipe to \(spot(next))")
        }
    }
    func test1698() { springs() }
    func test1698Folded() { if useHinge() { springs() } }

    // MARK: #1682: what the check says after a real unfold, beside the words on the screen

    private func plain(_ s: String) -> String { String(s.filter { $0.isLetter || $0.isNumber }) }
    func test1682Folded() {
        guard useHinge(), let hinge else { return }
        let fold = { (to: OuroDuoHinge.Posture) in do { try hinge.set(to) } catch { self.say("hinge: \(error)") } }
        run("#1682", Array(0..<60), minutes: 105) { n, i in
            // The report's own way (at rest before the unfold), and unfolded 2 s after the page shows.
            let early = i % 4 == 3, way = "#1682 unfolded at 0.31\(early ? ", 2 s after the page shows" : "")"
            fold(.closed); pause(2)
            start(["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES", "-GatefoldDownloadAll", "YES",
                   "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31"])
            guard !settled().isEmpty else { return none("#1682", n, way, "not opened") }
            pause(early ? 0 : 5)
            let began = shown, narrow = app.frame.width
            for (what, to) in [("unfolded", OuroDuoHinge.Posture.open), ("folded again", .closed)] {
                let was = el("reader.anchorCheck").label
                fold(to)
                let label = "\(way), \(what)"
                guard wait(40, { let c = el("reader.anchorCheck").label; return c != was && c.hasPrefix("anchor-") }) else { count(label, "NO VERDICT"); say("#1682 \(n) \(label): NO VERDICT, \(el("reader.anchorCheck").label)"); continue }
                // The page itself is read beside the app's first word on it, and again once all is still.
                let first = el("reader.anchorCheck").label, early = command("words")
                pause(5); _ = settled(40)
                let last = el("reader.anchorCheck").label, detail = probe("reader.anchorCheck"), late = command("words"), wide = app.frame.width
                guard to == .closed || wide > narrow + 50 else { count(label, "NOT UNFOLDED"); say("#1682 \(n) \(label): NOT UNFOLDED, \(narrow) to \(wide)"); continue }
                let his = detail.split(separator: "[", maxSplits: 1).dropFirst().first.map { String($0.prefix { $0 != "]" }) } ?? ""
                // The app's 40 letters may be cut at the end, and his first words are what the page has to hold.
                let key = plain(his.split(whereSeparator: \.isWhitespace).dropLast().prefix(4).joined(separator: " "))
                let on = { (page: String) in key.count < 8 || self.plain(page).count < 20 ? "not judged" : self.plain(page).contains(key) ? "on the screen" : "NOT ON THE SCREEN" }
                let kind = { (c: String) in String(c.split(separator: " ").first ?? "") }
                count(label, "said \(kind(first))\(kind(last) == kind(first) ? "" : " then \(kind(last))"), his words \(on(late))")
                if kind(first) != "anchor-visible" || kind(last) != "anchor-visible" || on(late) != "on the screen" { shot("1682-\(n)-\(to == .open ? "open" : "shut")") }
                say("#1682 \(n) \(label): \(first), his words \(on(early)); then \(last), his words \(on(late)); his [\(his)]; page [\(brief(late))]; from \(began) to \(shown)")
            }
        }
    }
}
