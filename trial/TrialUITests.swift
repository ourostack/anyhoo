import OuroHXTesting
import UIKit
import XCTest

/// Tries the fixes listed in anyhoo#1722 on the builds' commits, the same steps on each. Prints what it saw as lines starting TRIAL; never fails.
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

    private let papers: [(Int, Int, Int)] = [(225, 70, 60), (240, 150, 40), (235, 215, 70), (90, 185, 90), (60, 185, 200), (70, 110, 225), (150, 85, 205), (230, 125, 185)]
    /// The painted pages on the screen, left to right, by their colours in a screenshot.
    private func painted() -> [Int] {
        let image = XCUIScreen.main.screenshot().image, w = 80, h = 80
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let small = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }()).image(actions: { _ in image.draw(in: CGRect(x: 0, y: 0, width: w, height: h)) }).cgImage else { return [] }
        let drawn = px.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(small, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return [] }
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
    // MARK: Shared by this list

    private let pics = "trial-pics", picsTitle = "Picture Openings"
    private struct Line { var on = false, raw = "none", top = 0, clear = 0 }
    /// Where a heading's words are.
    private func line(_ words: String) -> Line {
        let raw = command("text " + words), parts = raw.split(separator: " ").map(String.init)
        guard parts.count == 5 else { return Line(raw: raw) }
        return Line(on: parts[0] == "ON", raw: raw, top: Int(parts[1]) ?? 0, clear: Int(parts[2]) ?? 0)
    }
    private func begin(_ n: Int, _ way: String, _ file: String, _ title: String, _ args: [String]) -> Bool {
        upright()
        if !openMade(file, title, args).isEmpty { return true }
        none(n, way, "not opened"); return false
    }
    private func file(_ s: String) -> String { String(s.prefix { $0 != "." && $0 != "@" }) }
    /// The reader is up and has been still a while, words or not.
    private func up(_ seconds: Double = 60) {
        _ = wait(seconds) { probe("reader.pageReady") == "1" && !el("reader.veil").exists && !el("reader.reopenPicture").exists }
        pause(4)
    }
    private func again(_ args: [String]) {
        start(["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldAllowReopen", "YES", "-GatefoldNoLatency", "YES", "-GatefoldNoWarm", "YES"] + args)
        up()
    }

    // MARK: #1543, cases 1 to 3: a jump that Readium refuses

    private struct Refused { let way: String, steps: String, refuse: String, turned: Bool, style: String }
    private func refusals() {
        var list: [Refused] = []
        for style in ["curl", "slide", "scroll"] {
            for (a, b) in [(0, 50), (0, 400), (150, 200), (0, 900)] {
                // On the Duo the hinge is moved by the test, and the second jump comes that long after the layout changes.
                let steps = hinge == nil ? "place 8 30 ~ landed ~ \(a) ~ window ~ \(b) ~ jump 0.35" : "\(b)"
                list.append(Refused(way: "1: a jump lands, the layout changes, the next jump is refused", steps: steps, refuse: "1", turned: false, style: style))
            }
            for (a, b) in [(0, 0), (60, 60), (200, 100)] where style != "scroll" {
                list.append(Refused(way: "2: a page turned, then two jumps, both refused", steps: "turn ~ \(a) ~ jump 0.75 ~ \(b) ~ jump 0.35", refuse: "1,2", turned: true, style: style))
            }
            for a in [0, 40, 120, 300] {
                list.append(Refused(way: "3: a jump lands, the next is refused as it's saved", steps: "place 8 30 ~ landed ~ \(a) ~ jump 0.35", refuse: "1", turned: false, style: style))
            }
        }
        run("#1543", list, minutes: 100) { n, go in
            let way = "#1543 \(go.way)"
            guard begin(n, way, own, ownTitle, turnedOn(go.style)) else { return }
            guard let left = home(3, 12 + n % 5) else { return none(n, way, "not at its start but at \(shown)") }
            pause(2); down(); forget("armed")
            let refusing = command("refuse " + go.refuse)
            guard refusing.hasPrefix("refusing") else { return none(n, way, refusing) }
            if hinge != nil, go.way.hasPrefix("1") {
                _ = command("do place 8 30")
                guard wait(60, { file(command("loc")) == "c8" }) else { return none(n, way, "the first jump never landed") }
                guard command("arm size \(go.steps) jump 0.35") == "armed" else { return none(n, way, "couldn't arm") }
                flip()
            } else {
                guard command("seq " + go.steps) == "started" else { return none(n, way, "not sent") }
            }
            _ = wait(70) { !read("armed").isEmpty }
            guard !read("armed").isEmpty, !read("armed").hasPrefix("never") else { return none(n, way, "the moves never went") }
            pause(25)
            let target = go.turned ? left.1 + 1 : at(8, 30), near = go.style == "scroll" ? 25 : 5
            let end = now(), kept = saved
            shot("1543-\(n)-left")
            leave(); _ = reopenMade(turnedOn(go.style)); let back = now()
            let onEnd = named(end, asked: target, left: left, near: near), onBack = named(back, asked: target, left: left, near: near)
            // The second jump went after all when the page is in its chapter.
            let refusedIt = end.map { chapter($0.0) != 4 } ?? false
            let verdict = !refusedIt ? "THE REFUSED JUMP WENT" : onEnd != "WHERE HE ASKED" ? "NOT ON HIS PAGE BEFORE LEAVING (\(onEnd)), reopened on \(onBack)" : onBack == "WHERE HE ASKED" ? "reopened on his page" : "REOPENED ON \(onBack)"
            count(way, verdict)
            if onBack != "WHERE HE ASKED" { shot("1543-\(n)-reopened") }
            say("#1543 \(n) \(way), \(go.style) [\(go.steps)]: \(verdict); from \(spot(left)); his page \(spot(target)); on \(spot(end)) saved \(kept); reopened on \(spot(back)) saved \(saved)")
            if go.steps.contains("window") { backUpright() }
        }
    }
    func test1543() { refusals() }
    func test1543Folded() { if useHinge() { refusals() } }

    // MARK: #1543, case 5: a page turned into a chapter that opens with a picture, as the layout changes

    private func pictureTurns() {
        let ways: [(String, Int)] = hinge == nil ? [("window", 0), ("window", 60), ("window", 150), ("window", 300), ("turn", 0), ("turn", 100), ("turn", 300), ("turn", 600)] : [("arm", 0), ("arm", 60), ("arm", 150), ("arm", 300), ("arm", 600)]
        var list: [(String, Int, String)] = []
        for style in ["curl", "slide"] { list += ways.map { ($0.0, $0.1, style) } }
        run("#1543", list, minutes: 75) { n, go in
            let way = "#1543 5: a page turned into a picture's chapter as the layout changes"
            guard begin(n, way, pics, picsTitle, turnedOn(go.2)) else { return }
            _ = command("do place 4 60 end")
            guard wait(80, { file(command("loc")) == "c4" && now().map { chapter($0.0) == 4 } ?? false }) else { return none(n, way, "not at the end of part four but at \(shown)") }
            pause(3); _ = settled(40); down()
            guard let last = now(), last.1 >= at(4, 60) + 30 else { return none(n, way, "not on part four's last page but at \(shown)") }
            pause(2); forget("armed")
            switch go.0 {
            case "window": _ = command("seq window ~ \(go.1) ~ turn")
            case "turn": _ = command("seq turn ~ \(go.1) ~ window")
            default: _ = command("arm size \(go.1) turn"); flip()
            }
            _ = wait(65) { !read("armed").isEmpty }
            let did = read("armed"); pause(8)
            let on = now(), where1 = command("loc"), kept = saved
            shot("1543p-\(n)-left")
            leave(); again(turnedOn(go.2))
            let back = now(), where2 = command("loc")
            shot("1543p-\(n)-reopened")
            let never = on.map { chapter($0.0) == 4 && $0.1 >= last.1 - 3 } ?? false
            let backIn = back.map { chapter($0.0) == 5 } ?? (file(where2) == "c5")
            let verdict = never ? "the page never turned" : backIn && file(kept) == "c5" ? "saved and reopened in the picture's chapter" : "WRONG CHAPTER: saved \(file(kept)), reopened \(file(where2))"
            count(way, verdict)
            say("#1543 \(n) \(way), \(go.2), \(go.0) \(go.1) ms: \(verdict); from \(spot(last)); on \(spot(on)) named \(where1) saved \(kept); reopened on \(spot(back)) named \(where2); \(did)")
            if go.0 != "arm" { backUpright() }
        }
    }
    func testPictureTurn() { pictureTurns() }
    func testPictureTurnFolded() { if useHinge() { pictureTurns() } }

    // MARK: #1543, case 6: a link to a heading in another chapter, and the layout changes at once

    private func foldedLinks() {
        var list: [(Int, String, String)] = []
        for style in ["curl", "slide", "scroll"] { for ms in [0, 200, 900, 1800, 2600] { list.append((ms, style, "c6.xhtml#s3")) } }
        for ms in [0, 900, 2600] { list.append((ms, "curl", "c9.xhtml#h9")) }
        run("#1543", list, minutes: 75) { n, go in
            let way = "#1543 6: a link to a heading in another chapter, the layout changes at once", late = go.2.hasPrefix("c9")
            guard begin(n, way, pics, picsTitle, turnedOn(go.1) + slow + ["2"]) else { return }
            guard let left = home(3, 14) else { return none(n, way, "not at its start but at \(shown)") }
            pause(2); down(); forget("armed")
            if hinge == nil {
                guard command("seq link \(go.2) ~ \(go.0) ~ window") == "started" else { return none(n, way, "not sent") }
                _ = wait(30) { !read("armed").isEmpty }
            } else {
                guard command("do link " + go.2) == "link" else { return none(n, way, "not sent") }
                pause(Double(go.0) / 1000); flip()
            }
            pause(14); _ = settled(60)
            let title = late ? "Ninth, later part" : "Sixth, third part"
            let on = line(title), end = now(), kept = saved
            if !on.on { shot("1543f-\(n)-left") }
            leave(); _ = reopenMade(turnedOn(go.1)); let back = line(title)
            let verdict = "heading \(on.on ? "on the screen" : "NOT ON THE SCREEN"), \(back.on ? "and after reopening" : "AND NOT AFTER REOPENING")"
            count(way, verdict)
            say("#1543 \(n) \(way), \(go.1), \(go.0) ms: \(verdict); from \(spot(left)), on \(spot(end)) saved \(kept) [\(on.raw)]; reopened on \(spot(now())) [\(back.raw)]")
            if hinge == nil { backUpright() }
        }
    }
    func testLinkFold() { foldedLinks() }
    func testLinkFoldFolded() { if useHinge() { foldedLinks() } }

    // MARK: #1543, case 4, and #1659: a fixed-layout book

    private struct Plate { let issue: String, way: String, steps: String, page: Int, wide: Bool, slow: String?, stay: Double }
    func testFixed() {
        var list: [Plate] = []
        for ms in [0, 40, 100, 200, 400] {
            list.append(Plate(issue: "#1543", way: "4: the left of two facing pages, then the right", steps: "contents Picture Four ~ \(ms) ~ contents Picture Five", page: 5, wide: true, slow: nil, stay: 6))
            list.append(Plate(issue: "#1543", way: "4: the right of two facing pages, then the left", steps: "contents Picture Seven ~ \(ms) ~ contents Picture Six", page: 6, wide: true, slow: nil, stay: 6))
        }
        for ms in [150, 1000, 3000, 3900] {
            list.append(Plate(issue: "#1659", way: "a slow jump, then a Contents entry inside a page", steps: "contents Picture Seven ~ \(ms) ~ contents Plate Three", page: 3, wide: false, slow: "4", stay: 16))
            list.append(Plate(issue: "#1659", way: "a slow scrub, then a Contents entry inside a page", steps: "jump 0.81 ~ \(ms) ~ contents Plate Three", page: 3, wide: false, slow: "4", stay: 16))
        }
        for stay in [0.5, 2, 4, 6] {
            list.append(Plate(issue: "#1659", way: "a Contents entry inside a page, left while it loads", steps: "contents Plate Five", page: 5, wide: false, slow: "8", stay: stay))
            list.append(Plate(issue: "#1659", way: "a link inside a page, left while it loads", steps: "link page5.xhtml#plate", page: 5, wide: false, slow: "8", stay: stay))
        }
        run("fixed", list, minutes: 100) { n, go in
            let way = "\(go.issue) \(go.way)"
            upright()
            guard !openMade("trial-fixed", "Eight Painted Pages", go.slow.map { slow + [$0] } ?? []).isEmpty || el("reader.page").exists else { return none(n, way, "not opened") }
            let first = paintedStill()
            if go.wide { flip(); pause(3); _ = paintedStill() }
            forget("armed")
            guard command("seq " + go.steps) == "started" else { return none(n, way, "not sent") }
            _ = wait(20) { !read("armed").isEmpty }
            pause(go.stay)
            let on = painted(), kept = saved
            leave()
            if go.wide { flip(); pause(2) }
            again([]); let back = paintedStill()
            let ok = back == [go.page]
            if !ok { shot("fixed-\(n)-reopened") }
            count(way, ok ? "reopened on the page asked for" : "REOPENED ON \(back)")
            say("\(go.issue) \(n) \(way) [\(go.steps)]: \(ok ? "right page" : "WRONG PAGE"), asked for \(go.page); opened on \(first), as he left \(on) saved \(kept), reopened \(back)")
        }
    }

    // MARK: #1601: the same chapter picked again after a turn to two pages

    private func pickedAgain() {
        struct Pick { let book: String, entry: String, words: String, move: String, style: String }
        var list: [Pick] = []
        for style in ["curl", "slide"] {
            for move in ["contents", "link"] { list.append(Pick(book: "made", entry: "Seventh with a picture", words: "Seventh with a picture", move: move, style: style)) }
            for entry in ["XXXVII.", "XLIII.", "XXXIV."] { list.append(Pick(book: "real", entry: entry, words: "CHAPTER " + entry, move: "contents", style: style)) }
        }
        run("#1601", list + list, minutes: 90) { n, go in
            let way = "#1601 \(go.book == "real" ? "Pride and Prejudice" : "the made-up book"), by \(go.move)"
            upright()
            if go.book == "made" { guard begin(n, way, pics, picsTitle, turnedOn(go.style)) else { return } } else {
                start(["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldNoLatency", "YES",
                       "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", n % 2 == 0 ? "0.45" : "0.52"] + turnedOn(go.style))
                guard !settled(150).isEmpty else { return none(n, way, "not opened") }
            }
            down()
            let again = go.move == "link" ? "do link c7.xhtml#h7" : "do contents \(go.entry)"
            let sent = command("do contents \(go.entry)"); guard sent == "contents" else { return none(n, way, sent) }
            pause(4); _ = settled(60)
            let first = line(go.words)
            var trail = ["upright \(first.raw)"], lost = 0
            guard first.on else { shot("1601-\(n)-first"); return none(n, way, "the title wasn't on the page at first: \(first.raw)") }
            for turn in ["two pages", "one page", "two pages"] {
                flip(); pause(4); _ = settled(40)
                let kept = line(go.words)
                _ = command(again); pause(4); _ = settled(40)
                let picked = line(go.words)
                if !picked.on { lost += 1; shot("1601-\(n)-\(trail.count)") }
                trail.append("\(turn) \(kept.raw), picked again \(picked.raw)")
            }
            count(way, lost == 0 ? "title on the screen each time" : "TITLE NOT ON THE SCREEN")
            say("#1601 \(n) \(way) \(go.entry), \(go.style): \(lost == 0 ? "title on the screen each time" : "TITLE OFF \(lost) of 3 times"); \(trail.joined(separator: " > "))")
        }
    }
    func test1601() { pickedAgain() }
    func test1601Folded() { if useHinge() { pickedAgain() } }

    // MARK: #1604, #1655 and #1653: leaving as a Contents entry's or a link's chapter opens

    private struct Early { let issue: String, way: String, steps: String, slow: String?, stay: Double, words: String?, chapter: String, style: String }
    private func earlies() {
        var list: [Early] = []
        for (stay, slow) in [(1.0, "6"), (3, "6"), (5, "6"), (6.5, "6"), (0.6, nil), (1.2, nil)] as [(Double, String?)] {
            list.append(Early(issue: "#1604", way: "a Contents entry after pictures, left while its chapter loads", steps: "contents Ninth, later part", slow: slow, stay: stay, words: "Ninth, later part", chapter: "c9", style: "scroll"))
            list.append(Early(issue: "#1604", way: "a Contents entry partway in, left while its chapter loads", steps: "contents Sixth, third part", slow: slow, stay: stay, words: "Sixth, third part", chapter: "c6", style: "scroll"))
        }
        for (r, ms) in [0, 200, 700, 1300].enumerated() {
            let style = ["curl", "scroll", "slide", "scroll"][r]
            list.append(Early(issue: "#1655", way: "a link to a spot that isn't there, left as its chapter opens", steps: "link c6.xhtml#gone ~ landed ~ \(ms)", slow: r % 2 == 0 ? nil : "2", stay: 0, words: nil, chapter: "c6", style: style))
            list.append(Early(issue: "#1655", way: "a Contents entry to a spot that isn't there, left as its chapter opens", steps: "contents Sixth, missing part ~ landed ~ \(ms)", slow: r % 2 == 0 ? nil : "2", stay: 0, words: nil, chapter: "c6", style: style))
            list.append(Early(issue: "#1653", way: "a heading on its file's first screen, the page touched, then left", steps: "contents Fourth, near the top", slow: r % 2 == 0 ? nil : "2", stay: -1, words: "Fourth, near the top", chapter: "c4", style: "scroll"))
        }
        for ms in [300, 1500] {
            list.append(Early(issue: "#1653", way: "a slow jump, then a Contents entry", steps: "place 8 30 ~ \(ms) ~ contents Ninth, later part", slow: "3", stay: 14, words: "Ninth, later part", chapter: "c9", style: "scroll"))
        }
        run("Leaving", list + list, minutes: 110) { n, go in
            let way = "\(go.issue) \(go.way)"
            guard begin(n, way, pics, picsTitle, turnedOn(go.style) + (go.slow.map { slow + [$0] } ?? [])) else { return }
            guard let left = home(3, 12 + n % 5) else { return none(n, way, "not at its start but at \(shown)") }
            pause(4); down(); forget("armed")
            guard command("seq " + go.steps) == "started" else { return none(n, way, "not sent") }
            _ = wait(70) { !read("armed").isEmpty }
            var touched = ""
            if go.stay < 0 {
                _ = wait(30) { file(command("loc")) == go.chapter }
                pause(1)
                let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.6))
                from.press(forDuration: 0.1, thenDragTo: from.withOffset(CGVector(dx: 0, dy: n % 2 == 0 ? -14 : -30)))
                pause(1); touched = "touched, "
            } else { pause(go.stay) }
            let kept = saved, veiled = el("reader.veil").exists
            leave(1); _ = reopenMade(turnedOn(go.style))
            let back = now(), at = go.words.map { line($0) }
            let inIt = back.map { chapter($0.0) == Int(go.chapter.dropFirst()) } ?? false
            var verdict = inIt ? "reopened in the chapter" : back.map { abs($0.0 - left.0) < 30 } ?? false ? "REOPENED ON THE PAGE HE LEFT" : "REOPENED ELSEWHERE"
            if inIt, let at {
                let off = at.top - at.clear
                verdict = go.issue == "#1653" && go.stay < 0 ? (at.on ? "reopened with the heading on the screen" : "HEADING OFF THE SCREEN")
                    : at.on && off < 60 ? "reopened with the heading at the top" : at.on ? "HEADING LOWER ON THE SCREEN" : "HEADING OFF THE SCREEN"
            }
            count(way, verdict)
            if verdict.uppercased() == verdict { shot("\(go.issue.dropFirst())-\(n)-reopened") }
            say("\(go.issue) \(n) \(way), \(go.style), chapters \(go.slow ?? "0") s late, left after \(go.stay) s [\(go.steps)]: \(verdict); \(touched)from \(spot(left)), covered \(veiled), saved \(kept); reopened on \(spot(back)) saved \(saved), heading [\(at?.raw ?? "-")]")
        }
    }
    func testEarly() { earlies() }
    func testEarlyFolded() { if useHinge() { earlies() } }

    // MARK: #1636 and #1653: the layout changes as a chapter lands

    private func landingTurns() {
        var list: [(String, String, String, Int, String)] = []
        for (r, ms) in [0, 20, 60, 120, 200, 320, 500, 800].enumerated() {
            for (move, words) in [("contents Part seven", "Part seven"), ("contents Part eight", "Part eight")] {
                list.append(("#1636 a chapter lands as the layout changes to two pages", move, words, ms, r % 2 == 0 ? "curl" : "slide"))
            }
            list.append(("#1653 Scroll: a Contents entry lands as the layout changes", "contents Ninth, later part", "Ninth, later part", ms, "scroll"))
            if r % 2 == 0 { list.append(("#1653 Scroll: a Contents entry lands as the layout changes", "contents Sixth, third part", "Sixth, third part", ms, "scroll")) }
        }
        run("Landing", list + list, minutes: 110) { n, go in
            let way = go.0
            guard begin(n, way, pics, picsTitle, turnedOn(go.4)) else { return }
            guard home(3, 10 + n % 7) != nil else { return none(n, way, "not at its start but at \(shown)") }
            pause(2); down(); forget("armed")
            if hinge == nil, n % 3 != 0 {
                guard command("arm land \(go.3) turn") == "armed" else { return none(n, way, "couldn't arm") }
                _ = command("do " + go.1)
            } else {
                guard command("arm size \(go.3) \(go.1)") == "armed" else { return none(n, way, "couldn't arm") }
                flip()
            }
            _ = wait(65) { !read("armed").isEmpty }
            let did = read("armed")
            guard !did.isEmpty, !did.hasPrefix("never") else { return none(n, way, "it never landed or turned") }
            pause(6); _ = settled(60)
            let at = line(go.2), kept = saved, off = at.top - at.clear
            let verdict = !at.on ? "TITLE NOT ON THE SCREEN" : go.4 == "scroll" && off > 60 ? "TITLE LOWER ON THE SCREEN" : "title where it should be"
            count(way, verdict)
            if verdict != "title where it should be" { shot("land-\(n)") }
            say("\(n) \(way), \(go.4), \(go.3) ms: \(verdict) [\(at.raw)]; \(go.1), on \(spot(now())) saved \(kept); \(did)")
            if hinge == nil { if did.contains("asked the window") { backUpright() } }
        }
    }
    func testLanding() { landingTurns() }
    func testLandingFolded() { if useHinge() { landingTurns() } }

    // MARK: #1583: an iPad on its side, one tap on Close and on the ribbon

    func testBars() {
        for round in 1...3 {
            for turned in [UIDeviceOrientation.landscapeLeft, .landscapeRight] {
                let name = turned == .landscapeLeft ? "left" : "right", way = "#1583 iPad on its side"
                XCUIDevice.shared.orientation = .portrait; pause(1); XCUIDevice.shared.orientation = turned; pause(1)
                start(["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                       "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31", "-GatefoldPageTurn", round == 2 ? "scroll" : "slide"])
                guard !settled(150).isEmpty, controls() else { none(round, way, "not opened"); continue }
                pause(2)
                let close = el("reader.close"), ribbon = el("reader.bookmark"), a = close.frame, b = ribbon.frame, time = el("reader.statusBar").label, window = app.windows.firstMatch.frame.size
                shot("1583-\(name)-\(round)")
                let was = ribbon.label + (ribbon.value as? String ?? "")
                ribbon.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                let marked = wait(8) { ribbon.exists && ribbon.label + (ribbon.value as? String ?? "") != was }
                var stayed = close.exists
                if !stayed { stayed = controls() }
                close.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                let closed = wait(15) { !el("reader.page").exists }
                count(way, "ribbon \(marked ? "took one tap" : "MISSED THE TAP"), Close \(closed ? "took one tap" : "MISSED THE TAP"), time \(time)")
                say("#1583 \(round) turned \(name): ribbon \(marked), Close \(closed), time \(time); Close \(a), ribbon \(b), window \(window)")
            }
        }
        XCUIDevice.shared.orientation = .portrait
        summary("#1583")
    }

    // MARK: #1612 and #1654: where the buttons, the panel and the slips stand

    private func place(_ e: XCUIElement) -> String {
        guard e.exists else { return "not there" }
        let f = e.frame, w = app.windows.firstMatch.frame
        return String(format: "x %.0f to %.0f, y %.0f to %.0f, below it %.0f, right of it %.0f", f.minX, f.maxX, f.minY, f.maxY, w.maxY - f.maxY, w.maxX - f.maxX)
    }
    private func frames(_ name: String) {
        let window = app.windows.firstMatch.frame.size
        guard controls() else { say("frames \(name): NO RESULT, no controls"); return }
        pause(2)
        say("frames \(name): window \(window); Close \(place(el("reader.close"))); ribbon \(place(el("reader.bookmark"))); Your Page's button \(place(app.buttons["reader.appearance"]))")
        shot("frames-\(name)-controls")
        app.buttons["reader.appearance"].tap()
        let there = wait(10) { el("appearance.panel").exists }; pause(2)
        say("frames \(name): Your Page \(there ? place(el("appearance.panel")) : "NEVER OPENED"); the foot's button under it \(app.buttons["reader.appearance"].exists ? "SHOWS" : "is away"), Contents' \(app.buttons["reader.contents"].exists ? "SHOWS" : "is away")")
        shot("frames-\(name)-panel")
        let shut = app.buttons["appearance.close"].firstMatch
        if shut.exists { shut.tap() } else { tap(0.5, 0.12) }
        _ = wait(6) { !el("appearance.panel").exists }
        for up in [false, true] {
            if up { _ = controls() } else { down() }
            for kind in ["landed", "ahead"] {
                _ = command("slip " + kind)
                let slip = el(kind == "ahead" ? "banner" : "slip")
                _ = wait(6) { slip.exists }; pause(1.5)
                say("frames \(name): slip at the \(kind == "landed" ? "foot" : "top"), controls \(up ? "up" : "down"): \(place(slip))")
                shot("frames-\(name)-\(kind)-\(up ? "up" : "down")")
                _ = wait(26) { !slip.exists }
            }
        }
        down()
    }
    private func openForFrames(_ fixed: Bool) -> Bool {
        if fixed { _ = openMade("trial-fixed", "Eight Painted Pages"); return el("reader.page").exists }
        return !openMade(own, ownTitle, turnedOn("slide")).isEmpty
    }
    func testFrames() {
        XCUIDevice.shared.orientation = .portrait; pause(1)
        for fixed in [false, true] {
            let book = fixed ? "fixed pages" : "words"
            guard openForFrames(fixed) else { say("frames \(book): NO RESULT, not opened"); continue }
            frames("\(book) upright")
            XCUIDevice.shared.orientation = .landscapeLeft; pause(4); up(); frames("\(book) on its side")
            XCUIDevice.shared.orientation = .landscapeRight; pause(4); up(); frames("\(book) on its other side")
            XCUIDevice.shared.orientation = .portrait; pause(3)
        }
    }
    func testFramesFolded() {
        guard useHinge(), let hinge else { return }
        for fixed in [false, true] {
            let book = fixed ? "fixed pages" : "words"
            do {
                try hinge.set(.closed); pause(2)
                guard openForFrames(fixed) else { say("frames \(book): NO RESULT, not opened"); continue }
                frames("\(book) folded")
                try hinge.set(.open); pause(4); up(); frames("\(book) open")
                try hinge.rotateRight(); pause(4); up(); frames("\(book) open, turned")
                for _ in 0..<3 { try hinge.rotateRight() }
                try hinge.set(.closed); pause(2)
            } catch { say("hinge: \(error)") }
        }
    }
}
