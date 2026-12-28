import Network
import XCTest

/// Tries anyhoo#1524's fixes on the two builds' commits, the same steps on each. Prints what it saw, and judges nothing.
/// Bundled public-domain books and made-up ones; no real account.
@MainActor
final class TrialUITests: XCTestCase {
    private var app: XCUIApplication!
    private let pp = "gutenberg-pride-and-prejudice"
    override func setUp() {
        continueAfterFailure = true
        executionTimeAllowance = 3600
        app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
    }
    override func tearDown() { XCUIDevice.shared.orientation = .portrait }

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
    private func say(_ s: String) { print("TRIAL \(s)") }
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
    private func start(_ args: [String]) { app.launchArguments = args; app.launch() }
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
        start(["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldAllowReopen", "YES", "-GatefoldNoLatency", "YES"] + extra)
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
    private var ended: Bool { el("endLeaf").exists }
    private func since(_ d: Date) -> String { String(format: "%.1f", Date().timeIntervalSince(d)) }
    /// Leaves for the shelf's own word on the book, then gives it.
    private func shelfSays(_ book: String) -> String {
        start(base); pause(3)
        if app.buttons["reader.contents"].exists || el("reader.page").exists {
            _ = settled(60)
            if ended { return "reopened on the end page" }
            if controls(), app.buttons["reader.close"].firstMatch.exists { app.buttons["reader.close"].firstMatch.tap() }
        }
        let tile = el("book.\(book)")
        return wait(30) { tile.exists } ? String(tile.label.prefix(160)) : "no tile"
    }

    // MARK: A turn while the page is busy ends the book (#1457, #66)

    private func busy(_ r: Int, _ way: String) {
        XCUIDevice.shared.orientation = .portrait
        let near = way.hasPrefix("boundary")
        let first = open(near ? "0.476" : "0.31", ["-GatefoldSlowChapterSeconds", way.contains("change") ? "8" : "20"]
            + (way.hasPrefix("jump") || way.hasPrefix("scrub") ? ["-GatefoldVeilLimitSeconds", "2"] : []) + (way.contains("slide") ? ["-GatefoldPageTurn", "slide"] : []))
        guard !first.isEmpty else { say("1457 \(r) \(way): no result, not opened"); return }
        let at = shown
        var sawEnd = "", sent = 0
        let began = Date()
        func look(_ what: String) { if sawEnd.isEmpty, ended { sawEnd = "\(what) at \(since(began)) s"; shot("1457-\(r)-end") } }
        func send(_ how: String) {
            if how == "key" { app.typeKey(.rightArrow, modifierFlags: []) } else if how == "swipe" { swipe() } else { tap(0.97) }
            sent += 1; look("\(how) \(sent)")
        }
        let how = way.contains("key") ? "key" : way.contains("swipe") ? "swipe" : "tap"
        if way.hasPrefix("jump") {
            guard contents("Chapter XL") else { say("1457 \(r) \(way): no result, no jump"); return }
            _ = wait(10) { el("reader.veil").exists }; _ = wait(15) { !el("reader.veil").exists }
            for _ in 0..<5 { send(how) }
        } else if way.hasPrefix("scrub") {
            _ = controls(); let bar = el("reader.scrubber")
            bar.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).press(forDuration: 0.1, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)))
            pause(0.5); for _ in 0..<5 { send(how) }
        } else if near { for _ in 0..<12 { send(how); if !sawEnd.isEmpty { break } } }
        else if way.hasPrefix("rotate") {
            for side in [UIDeviceOrientation.landscapeLeft, .portrait, .landscapeRight] { XCUIDevice.shared.orientation = side; for _ in 0..<3 { send(how) } }
        } else if way.contains("change") {
            guard pageTurn(way.contains("scroll") ? "Scroll" : "Slide") else { say("1457 \(r) \(way): no result, no change"); return }
            for _ in 0..<5 { send(how) }
        } else if way.hasPrefix("type") {
            _ = controls(); el("reader.appearance").tap(); let bigger = app.buttons["appearance.larger"].firstMatch
            if wait(10, { bigger.exists }) { bigger.tap(); bigger.tap() }
            for id in ["appearance.close", "appearance.back"] where app.buttons[id].exists { app.buttons[id].tap(); break }
            for _ in 0..<5 { send(how) }
        } else if way.hasPrefix("reopen") {
            leave(); start(base + ["-GatefoldHoldOpeningLoad", "300"])
            _ = wait(20) { el("reader.reopenPicture").exists }
            for _ in 0..<5 { send(how) }
        }
        _ = wait(12) { look("after"); return !sawEnd.isEmpty }
        let stays = ended
        if ended, el("endLeaf.back").exists { el("endLeaf.back").tap(); pause(2) }
        let end = settled(100), there = shown
        look("settled")
        leave()
        say("1457 \(r) \(way): END PAGE \(sawEnd.isEmpty ? "never" : sawEnd) (still up later \(stays)), \(sent) sent; from \(at) to \(there) [\(head(end))]; shelf: \(shelfSays(pp))")
    }
    func test1457TurnsWhileBusy() {
        for (r, way) in ["boundary tap", "jump key", "boundary key slide", "rotate tap", "scrub tap", "jump swipe slide", "change scroll tap", "type tap", "reopen tap"].enumerated() { busy(r + 1, way) }
    }
    func test14572TurnsWhileBusyMore() {
        for (r, way) in ["boundary swipe slide", "boundary key", "scrub key slide", "jump tap", "rotate key slide", "change slide key", "type key slide", "reopen swipe", "rotate swipe slide", "jump key slide"].enumerated() { busy(r + 11, way) }
    }
    func test14573TheRealEnd() {
        for (r, style) in ["curl", "slide", "curl"].enumerated() {
            _ = open(r == 2 ? "0.9999" : "0.997", ["-GatefoldPageTurn", style])
            var n = 0, last = ""
            while n < 40, !ended { last = words; if style == "slide" { swipe() } else { tap(0.97) }; n += 1; _ = wait(12) { ended || (!words.isEmpty && words != last) }; pause(0.8) }
            let up = ended; shot("1457-last-\(r + 1)")
            leave()
            say("1457 last page \(style): END PAGE \(up) after \(n) turns; last words [\(String(last.suffix(60)))]; shelf: \(shelfSays(pp))")
        }
    }

    // MARK: The page seen is the page kept (#128)

    func test128ATurnBackIntoTheChapterBefore() {
        for (r, way) in ["late layout tap", "late paragraphs swipe", "lost report tap", "slow swipe slide", "late layout swipe", "plain swipe", "late paragraphs tap slide", "slow tap", "lost report swipe", "late layout tap spread"].enumerated() {
            XCUIDevice.shared.orientation = .portrait
            var extra: [String] = ["-GatefoldPageTurn", way.contains("slide") ? "slide" : "curl"]
            if way.contains("late layout") { extra += ["-GatefoldLateLayout", "3"] }
            if way.contains("late paragraphs") { extra += ["-GatefoldLateParagraphs", "3"] }
            if way.contains("lost") { extra += ["-GatefoldLoseTurnReport", "YES"] }
            if way.contains("slow") { extra += ["-GatefoldSlowChapterSeconds", "6"] }
            _ = open("0.31", extra)
            // To a chapter's first page, so the one before it must be loaded again.
            guard contents("Chapter XLVI") else { say("128 \(r + 1): no result, no jump"); continue }
            if way.contains("spread") { XCUIDevice.shared.orientation = .landscapeLeft }
            var now = settled(120), n = 0
            down()
            let begin = shown, file = begin.split(separator: "@").first.map(String.init) ?? ""
            while n < 25, (shown.split(separator: "@").first.map(String.init) ?? "") == file {
                let before = words
                if way.contains("swipe") { swipe(back: true) } else { tap(0.04) }
                n += 1
                _ = wait(30) { !words.isEmpty && words != before }
                pause(0.4)
            }
            pause(way.contains("late") ? 4 : 2)
            now = settled(60)
            let seen = shown, kept = saved, keptWords = probe("reader.savedWords")
            tap(0.5); pause(2); let touched = saved
            shot("128-\(r + 1)-left"); leave()
            let back = reopen(["-GatefoldPageTurn", way.contains("slide") ? "slide" : "curl"])
            shot("128-\(r + 1)-back")
            say("128 \(r + 1) \(way): \(head(back) == head(now) ? "SAME PAGE" : "OTHER PAGE"); from \(begin) \(n) turns back; seen \(seen) kept \(kept) [\(head(keptWords, 24))], after a touch \(touched); left [\(head(now))]; reopened \(shown) [\(head(back))]")
        }
    }

    // MARK: A chapter that loses its load messages (#827)

    func test827AChapterThatNeverSaysItLoaded() {
        for (r, wait_) in [8.0, 45, 120, 20, 200].enumerated() {
            let first = open("0.31", ["-GatefoldLoseChapterLoad", "YES", "-GatefoldNoChapterKeptReady", "YES"]), at = shown
            guard contents("Chapter XL") else { say("827 \(r + 1): no result, no jump"); continue }
            let began = Date()
            var places: [String] = []
            _ = wait(wait_) { let p = "\(saved)/shown \(shown)"; if places.last?.hasSuffix(p) != true { places.append("\(since(began))s \(p)") }; return false }
            let lost = el("reader.chapterLoadLost").exists, seen = words
            shot("827-\(r + 1)-left"); leave()
            let back = reopen()
            shot("827-\(r + 1)-back")
            say("827 \(r + 1) left after \(Int(wait_)) s: load lost \(lost); from \(at) [\(head(first))]; kept \(places.suffix(8).joined(separator: " | ")); on screen [\(head(seen))]; reopened \(shown) [\(head(back))]")
        }
    }

    // MARK: Leaving a tapped link still loading (#1479, #284)

    private func followed(_ r: Int, _ way: String) {
        let style = way.contains("scroll") ? ["-GatefoldPageTurn", "scroll"] : way.contains("slide") ? ["-GatefoldPageTurn", "slide"] : []
        let first = openMade("trial-book", "Trial Book", ["-GatefoldSlowChapterSeconds", way.contains("wait") ? "12" : "60"] + style)
        guard !first.isEmpty else { say("284 \(r) \(way): no result, not opened"); return }
        guard contents("Part two") else { say("284 \(r) \(way): no result, no chapter two"); return }
        _ = wait(100) { words.contains("chapter eight") }; _ = settled(100); down()
        let name = way.contains("part") ? "third part" : "chapter eight"
        let link = app.links.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        guard wait(15, { link.exists }) else { say("284 \(r) \(way): no result, no link"); shot("284-\(r)-nolink"); return }
        let at = shown
        link.tap()
        pause(way.contains("quick") ? 0.3 : 4)
        if way.contains("twice") { if link.exists { link.tap() }; pause(2) }
        if way.contains("middle") { tap(0.5); pause(2) }
        if way.contains("turn") { swipe(); pause(3) }
        if way.contains("wait") { _ = wait(60) { shown.hasPrefix(way.contains("part") ? "c6" : "c8") }; _ = settled(60); pause(2) }
        let kept = saved, seen = words
        shot("284-\(r)-left")
        if way.contains("close") {
            if controls(), app.buttons["reader.close"].firstMatch.exists { app.buttons["reader.close"].firstMatch.tap(); pause(3) }
            let tile = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'book.' AND label CONTAINS 'Trial Book'")).firstMatch
            if wait(20, { tile.exists }) { pause(1); tile.tap() }
        } else { leave(); start(["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldAllowReopen", "YES", "-GatefoldNoLatency", "YES"] + style) }
        let back = settled(150)
        shot("284-\(r)-back")
        say("284 \(r) \(way): from \(at), kept \(kept) as he left on [\(head(seen, 24))]; reopened \(shown) [\(head(back))]")
    }
    func test284ATappedLink() {
        for (r, way) in ["home", "close", "home part", "home", "close part", "home turn", "home scroll"].enumerated() { followed(r + 1, way) }
    }
    func test2842ATappedLinkMore() {
        for (r, way) in ["home quick", "home middle", "home twice", "close scroll", "home slide turn", "home wait", "home part scroll", "home wait part"].enumerated() { followed(r + 11, way) }
    }

    // MARK: A swipe after Back has hung (#63)

    private func hung(_ r: Int, _ way: String) {
        let style = way.contains("scroll") ? "scroll" : way.contains("slide") ? "slide" : "curl"
        let first = open("0.31", ["-GatefoldHoldBackSends", way.contains("long") ? "45" : "25", "-GatefoldPageTurn", style]), at = shown
        guard contents("Chapter XL") else { say("63 \(r) \(way): no result, no jump"); return }
        _ = wait(60) { !shown.isEmpty && shown.split(separator: "@")[0] != at.split(separator: "@")[0] }
        let there = settled(120); let jumped = shown
        guard controls(), app.buttons["reader.back"].firstMatch.exists else { say("63 \(r) \(way): no result, no Back"); return }
        app.buttons["reader.back"].firstMatch.tap()
        let began = Date()
        guard wait(60, { el("reader.backSendsHeldOnce").exists }) else { say("63 \(r) \(way): no result, Back was not held"); return }
        _ = wait(60) { !el("reader.veil").exists && !words.isEmpty }
        let free = since(began), landed = shown
        pause(way.contains("wait") ? 32 - min(31, Date().timeIntervalSince(began)) : 1)
        var log: [String] = []
        for _ in 0..<(way.contains("many") ? 6 : 3) {
            if style == "scroll" {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)))
            } else if way.contains("tap") { tap(0.97) } else { swipe() }
            pause(1.5); log.append("\(since(began))s \(shown)")
        }
        let his = words, hisPlace = shown, held = el("reader.loadingHeld").exists
        shot("63-\(r)-his")
        var places: [String] = []
        _ = wait(way.contains("long") ? 130 : 90) { let p = shown; if places.last?.hasSuffix(p) != true { places.append("\(since(began))s \(p)") }; return false }
        let end = settled(60)
        shot("63-\(r)-end")
        say("63 \(r) \(way): \(head(end) == head(his) ? "STOOD" : head(end) == head(first) ? "TAKEN BACK" : "MOVED"); first \(at), jumped \(jumped) [\(head(there, 20))], freed at \(free) s on \(landed); \(log.joined(separator: " | ")); Back still held \(held); then \(places.joined(separator: " | ")); his \(hisPlace) [\(head(his))] end \(shown) saved \(saved) [\(head(end))]")
    }
    func test63AfterAHungBack() {
        for (r, way) in ["slide", "slide wait", "curl tap", "slide many long", "scroll many", "curl swipe wait"].enumerated() { hung(r + 1, way) }
    }

    // MARK: Nothing moves the page as the picture lifts (#1461, #66)

    func test66AsThePictureLifts() {
        for (r, way) in ["still", "tap 0", "swipe 1", "tap 2", "still late", "tap late 0", "swipe late 1", "tap late 3", "still held", "tap held 2", "swipe held 3", "tap late 5", "swipe late 0", "rotate late"].enumerated() {
            XCUIDevice.shared.orientation = .portrait
            _ = open(["0.31", "0.45", "0.62"][r % 3])
            _ = turn(); _ = turn(); let next = settled(40)
            _ = turn(back: true); let left = settled(40), leftAt = shown
            pause(2); leave()
            start(base + (way.contains("late") ? ["-GatefoldReopenOffHisWords", "YES", "-GatefoldStallOpenScripts", "300"] : [])
                  + (way.contains("held") ? ["-GatefoldHoldReopenPicture", "6"] : []))
            let picture = el("reader.reopenPicture")
            guard picture.waitForExistence(timeout: 20) else { say("66 \(r + 1) \(way): no result, no picture"); continue }
            pause(Double(way.split(separator: " ").last ?? "0") ?? 0)
            let up = picture.exists
            if way.hasPrefix("tap") { tap(0.97) } else if way.hasPrefix("swipe") { swipe() } else if way.hasPrefix("rotate") { XCUIDevice.shared.orientation = .landscapeLeft }
            var places: [String] = []
            _ = wait(60) { !picture.exists }
            _ = wait(12) { let p = head(words, 24); if !p.isEmpty, p != places.last { places.append(p) }; return false }
            let now = settled(60)
            let place = head(now) == head(next) ? "NEXT PAGE" : head(now) == head(left) ? "STAYED" : "ELSEWHERE"
            shot("66-\(r + 1)")
            say("66 \(r + 1) \(way): \(place); picture up at the touch \(up); page seen after the picture \(places.count) time(s) [\(places.joined(separator: "] ["))]; left \(leftAt) [\(head(left))] now \(shown) saved \(saved) [\(head(now))]")
        }
    }

    // MARK: A page whose process ended and whose rebuild is lost (#1452)

    func test1452AnEmptyPage() {
        for (r, way) in ["once", "twice turn", "twice tap", "away turn", "twice away turn", "many turn", "twice contents", "many tap", "once turn"].enumerated() {
            let first = open("0.31", ["-TrialCmd", cmd, "-GatefoldSlowChapterSeconds", "6"])
            guard !first.isEmpty else { say("1452 \(r + 1): no result, not opened"); continue }
            _ = turn(); let page = settled(60), at = shown
            pause(2)
            if way.contains("away") { XCUIApplication(bundleIdentifier: "com.apple.Preferences").activate(); pause(1) }
            var log = [command("kill")]
            for _ in 0..<(way.contains("many") ? 6 : way.contains("twice") ? 1 : 0) { pause(2.5); log.append(command("all")) }
            if way.contains("away") { pause(8); app.activate() }
            pause(20)
            let still = words, blank = still.isEmpty
            shot("1452-\(r + 1)-after")
            var moves = 0
            if way.contains("turn") {
                for _ in 0..<4 { tap(0.97); moves += 1; pause(9); if !words.isEmpty, head(words) != head(page) { break } }
            } else if way.contains("tap") { tap(0.5); pause(12); down() }
            else if way.contains("contents") { log.append("jumped \(contents("Chapter L"))") }
            let now = settled(60)
            shot("1452-\(r + 1)-end")
            say("1452 \(r + 1) \(way): \(log.joined(separator: ", ")); after 20 s \(blank ? "NO WORDS" : head(still) == head(page) ? "his page" : "other page"); \(moves) turns; ended \(now.isEmpty ? "EMPTY" : head(now) == head(page) ? "on his page" : "on another page") at \(shown) from \(at) [\(head(now))] process \(probe("reader.pageProcess")) seen \(probe("reader.seen"))")
        }
    }

    // MARK: The web (#1192)

    func test1192ABookThatAsksTheWeb() {
        final class Heard: @unchecked Sendable { let lock = NSLock(); var lines: [String] = []; func add(_ s: String) { lock.lock(); lines.append(s); lock.unlock() } }
        let heard = Heard(), queue = DispatchQueue(label: "trial.web")
        var listeners: [NWListener] = []
        for port in [47811, 47812] as [UInt16] {
            guard let l = try? NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!) else { say("1192: no result, port \(port) taken"); return }
            l.newConnectionHandler = { c in
                c.start(queue: queue)
                c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                    let line = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
                    heard.add(port == 47812 ? "https" : line.split(separator: " ").dropFirst().first.map(String.init) ?? "nothing said")
                    c.send(content: Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), completion: .contentProcessed { _ in c.cancel() })
                }
            }
            l.start(queue: queue); listeners.append(l)
        }
        pause(1)
        for r in 1...3 {
            heard.lock.lock(); heard.lines = []; heard.lock.unlock()
            let first = r == 3 ? reopenMade() : openMade("trial-web", "Web Book", r == 2 ? ["-GatefoldPageTurn", "scroll"] : [])
            pause(25)
            heard.lock.lock(); let got = heard.lines; heard.lock.unlock()
            let plain = Set(got.filter { $0 != "https" })
            shot("1192-\(r)")
            say("1192 \(r) \(["opened", "opened in Scroll", "reopened"][r - 1]): \(plain.count) kinds asked for over http [\(plain.sorted().joined(separator: " "))], \(got.filter { $0 == "https" }.count) https connections; own picture: \(words.contains("own picture shows") ? "shows" : words.contains("missing") ? "missing" : "unread"); page [\(head(first))]")
            if r == 2 { pause(3); leave() }
            if r == 1 {
                down()
                let link = app.links.matching(NSPredicate(format: "label CONTAINS 'link to the web'")).firstMatch
                if wait(10, { link.exists }) { link.tap() }
                let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
                var where_ = "nothing opened"
                _ = wait(20) { if safari.state == .runningForeground { where_ = "Safari opened"; return true }; return false }
                shot("1192-link"); say("1192 link tapped \(link.exists || where_ == "Safari opened"): \(where_)")
                app.activate(); pause(1)
            }
        }
        listeners.forEach { $0.cancel() }
    }

    // MARK: What the timing reports say (#1418, #1456)

    private func reports(_ sink: String, _ from: Int, _ kinds: [String]) -> (Int, [String]) {
        let lines = ((try? String(contentsOfFile: sink, encoding: .utf8)) ?? "").split(separator: "\n")
        let keep = ["$", "app_", "os", "device", "token"]
        return (lines.count, lines.dropFirst(from).compactMap { line in
            guard let j = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], let name = j["event"] as? String, kinds.contains(where: { name.contains($0) }) else { return nil }
            let p = (j["properties"] as? [String: Any] ?? [:]).filter { k, _ in !keep.contains { k.hasPrefix($0) } }
            return name + "{" + p.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ") + "}"
        })
    }
    func test1418WhatAJumpReports() {
        let sink = dir + "/jumps.jsonl"
        _ = open("0.31", ["-TrialSink", sink]); pause(3)
        var n = reports(sink, 0, []).0
        func after(_ what: String) {
            _ = settled(60); pause(4)
            // Reports can wait for the app to leave.
            XCUIDevice.shared.press(.home); pause(4); app.activate(); pause(2)
            let (count, said) = reports(sink, n, ["jump", "chapter_arrival"]); n = count
            say("1418 \(what): at \(shown); \(said.isEmpty ? "no report" : said.joined(separator: " ; "))")
        }
        after("open")
        if contents("Chapter XL") { after("contents") } else { say("1418 contents: no result") }
        _ = controls(); if app.buttons["reader.back"].firstMatch.exists { app.buttons["reader.back"].firstMatch.tap(); after("back") } else { say("1418 back: no result") }
        _ = controls(); let bar = el("reader.scrubber")
        if bar.exists { bar.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).press(forDuration: 0.1, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))); after("slider") }
        _ = controls(); el("reader.bookmark").tap(); pause(1); down()
        for _ in 0..<3 { _ = turn() }
        _ = controls(); app.buttons["reader.contents"].tap(); pause(2)
        let tab = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Bookmark'")).firstMatch
        if tab.exists { tab.tap(); pause(1.5) }
        let mark = app.collectionViews.firstMatch.cells.firstMatch
        if mark.exists { mark.tap(); after("bookmark") } else { say("1418 bookmark: no result"); shot("1418-bookmark") }
        _ = controls(); el("reader.search").tap()
        let field = app.textFields.firstMatch.waitForExistence(timeout: 15) ? app.textFields.firstMatch : app.searchFields.firstMatch
        if field.exists { field.tap(); field.typeText("Pemberley\n"); let hit = el("search.result"); let any = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'search.result'")).element(boundBy: 2)
            _ = wait(40) { any.exists || hit.exists }; pause(2); if any.exists { any.tap() } else if hit.exists { hit.tap() }; after("search") } else { say("1418 search: no result"); shot("1418-search") }
        _ = openMade("trial-book", "Trial Book", ["-TrialSink", sink]); n = reports(sink, 0, []).0
        if contents("Part two") { after("contents, made-up book"); down()
            let link = app.links.matching(NSPredicate(format: "label CONTAINS 'chapter eight'")).firstMatch
            if wait(15, { link.exists }) { link.tap(); after("link") } else { say("1418 link: no result") } }
        if contents("Sixth, second") { after("contents to partway"); if contents("Sixth, third") { after("contents inside the chapter") } }
    }
    func test1456AnOpenFromTheBackground() {
        let sink = dir + "/opens.jsonl"
        _ = open("0.31", ["-TrialSink", sink]); _ = turn(); pause(3); leave()
        var n = reports(sink, 0, []).0
        for (r, way) in ["plain", "home at once", "plain", "home at once", "home after 1", "away and back"].enumerated() {
            start(base + ["-TrialSink", sink])
            if way.hasPrefix("home") { if way.hasSuffix("1") { pause(1) }; XCUIDevice.shared.press(.home); pause(6); app.activate() }
            _ = settled(60)
            if way == "away and back" { XCUIDevice.shared.press(.home); pause(5); app.activate(); pause(5) }
            pause(20); leave(6)
            let (count, said) = reports(sink, n, ["open", "launch"]); n = count
            say("1456 \(r + 1) \(way): \(said.isEmpty ? "no report" : said.joined(separator: " ; "))")
        }
    }

    // MARK: Pages kept alive after a book is closed (#116)

    func test116ClosingWhileItCounts() {
        start(base + fresh + ["-TrialCmd", cmd])
        let tile = el("book.\(pp)")
        guard wait(90, { tile.exists }) else { say("116: no result, no shelf"); return }
        pause(8); say("116 shelf at first: \(command("count"))")
        for (r, delay) in [0.0, 1, 2, 4, 0.5, 3, 6, 0, 1.5, 2.5, 5, 0.2].enumerated() {
            tile.tap()
            _ = wait(60) { el("reader.page").exists && probe("reader.pageReady") == "1" }
            pause(delay)
            let counting = probe("reader.pageCounting"), open = command("count")
            if r % 3 == 2, controls() {
                el("reader.appearance").tap(); let bigger = app.buttons[r % 2 == 0 ? "appearance.larger" : "appearance.smaller"].firstMatch
                if wait(6, { bigger.exists }) { bigger.tap() }
                for id in ["appearance.close", "appearance.back"] where app.buttons[id].exists { app.buttons[id].tap(); break }
            }
            guard controls() else { say("116 \(r + 1): no result, no controls"); continue }
            app.buttons["reader.close"].firstMatch.tap()
            _ = wait(20) { !el("reader.page").exists && tile.exists }
            pause(2); let soon = command("count"); pause(12)
            say("116 \(r + 1) closed after \(delay) s, counting [\(counting)]: open \(open); closed 2 s \(soon); 14 s \(command("count"))")
        }
        pause(120); say("116 two minutes on: \(command("count"))"); shot("116")
    }

    // MARK: Second round, aimed at what each old fault needs

    private func fileOf(_ p: String) -> String { p.split(separator: "@").first.map(String.init) ?? "" }
    /// Every change of the place kept and the page shown, for this long.
    private func follow(_ seconds: Double, _ began: Date) -> [String] {
        var seen: [String] = [], last = ""
        _ = wait(seconds) { let p = "\(saved)/shown \(shown)"; if p != last { last = p; seen.append("\(since(began))s \(p)") }; return false }
        return seen
    }

    func test1457Again() {
        for (r, way) in ["boundary key slide", "boundary key slide", "boundary swipe slide", "boundary key slide", "boundary key slide", "boundary key slide", "boundary key slide", "boundary key slide", "boundary swipe slide", "boundary key slide"].enumerated() { busy(r + 31, way) }
    }

    /// A turn back into the file before, whose page iOS has ended or which is still loading (#128).
    func test128Again() {
        for (r, way) in ["hidden tap", "hidden swipe", "hidden slow tap", "slow tap", "hidden swipe slide", "hidden late tap", "hidden slow swipe", "hidden slow swipe slide", "hidden lost tap", "slow swipe", "hidden tap", "hidden slow tap"].enumerated() {
            let style = ["-GatefoldPageTurn", way.contains("slide") ? "slide" : "curl"]
            let slow = way.contains("slow") ? ["-GatefoldSlowChapterSeconds", "6"] : []
            let first = openMade("trial-book", "Trial Book", ["-TrialCmd", cmd] + style + slow + (way.contains("late") ? ["-GatefoldLateLayout", "3"] : []) + (way.contains("lost") ? ["-GatefoldLoseTurnReport", "YES"] : []))
            guard !first.isEmpty, contents("Part six") else { say("128b \(r + 1) \(way): no result, no jump"); continue }
            _ = wait(60) { words.contains("Chapter 6") }; _ = settled(60); down()
            let from = shown
            let did = way.contains("hidden") ? command("hidden") : ""
            let began = Date()
            if way.contains("swipe") { swipe(back: true) } else { tap(0.04) }
            _ = wait(60) { words.contains("Chapter 5 ") }
            let landed = since(began), places = follow(6, began)
            let seen = settled(60), at = shown, kept = saved
            shot("128b-\(r + 1)-left"); leave()
            let back = reopenMade(style)
            shot("128b-\(r + 1)-back")
            say("128b \(r + 1) \(way): \(head(back) == head(seen) ? "SAME PAGE" : "OTHER PAGE"); \(did); from \(from), words after \(landed) s; \(places.joined(separator: " | ")); left \(at) kept \(kept) [\(head(seen))]; reopened \(shown) [\(head(back))]")
        }
    }

    /// A chosen chapter that never comes up while he waits, then he leaves (#827).
    func test827Again() {
        for (r, way) in ["lose slow 60 leave 45", "slow 90 leave 45", "stall 90 leave 45", "lose slow 90 leave 60", "stall 60 leave 40", "slow 60 leave 100", "stall 60 leave 100", "lose slow 60 leave 100"].enumerated() {
            let n = way.split(separator: " ").compactMap { Double($0) }
            let first = open("0.31", ["-TrialCmd", cmd, "-GatefoldNoChapterKeptReady", "YES"] + (way.contains("lose") ? ["-GatefoldLoseChapterLoad", "YES"] : []) + (way.contains("slow") ? ["-GatefoldSlowChapterSeconds", "\(Int(n[0]))"] : [])), at = shown
            guard contents("Chapter XL") else { say("827b \(r + 1) \(way): no result, no jump"); continue }
            let began = Date()
            let did = way.contains("stall") ? command("stall \(Int(n[0]))") : ""
            let places = follow(max(5, n[1] - Date().timeIntervalSince(began)), began), on = shown
            shot("827b-\(r + 1)-left"); leave()
            let back = reopen()
            shot("827b-\(r + 1)-back")
            say("827b \(r + 1) \(way): \(fileOf(shown) == fileOf(at) ? "BACK IN THE CHAPTER HE LEFT" : "in the chosen chapter"); \(did); from \(at) [\(head(first))]; \(places.suffix(8).joined(separator: " | ")); left on \(on); reopened \(shown) [\(head(back))]")
        }
    }

    /// A page whose process ended while nothing can load (#1452).
    func test1452Again() {
        for (r, way) in ["stall 60 turn", "stall 60 tap", "stall 60 away", "stall 60 contents", "stall 150 turn", "stall 150 away", "slow 45 turn", "stall 60 still", "stall 40 turn"].enumerated() {
            let n = way.split(separator: " ").compactMap { Double($0) }.first ?? 60
            let first = open("0.31", ["-TrialCmd", cmd] + (way.contains("slow") ? ["-GatefoldSlowChapterSeconds", "45"] : []))
            guard !first.isEmpty else { say("1452b \(r + 1) \(way): no result, not opened"); continue }
            _ = turn(); let page = settled(60), at = shown
            pause(2)
            var log: [String] = []
            if way.contains("stall") { log.append(command("kill")); log.append(command("stall \(Int(n))")) } else { log.append(command("kill")) }
            pause(n + 20)
            shot("1452b-\(r + 1)-after")
            let ready = settled(8), untouched = ready.isEmpty ? "NO WORDS" : head(ready) == head(page) ? "his page" : "another page"
            var tries = 0
            if way.contains("away") { XCUIDevice.shared.press(.home); pause(4); app.activate(); pause(15) }
            else if way.contains("contents") { log.append("jumped \(contents("Chapter L"))") }
            else if !way.contains("still") { while tries < 5 { if way.contains("tap") { tap(0.5) } else { tap(0.97) }; tries += 1; pause(12); if !settled(6).isEmpty { break } } }
            else { pause(60) }
            let now = settled(60)
            shot("1452b-\(r + 1)-end")
            say("1452b \(r + 1) \(way): \(log.joined(separator: ", ")); untouched \(untouched); \(tries) tries; ended \(now.isEmpty ? "EMPTY" : head(now) == head(page) ? "on his page" : "on another page") at \(shown) from \(at) [\(head(now))] process \(probe("reader.pageProcess"))")
        }
    }

    /// Back still on its way after he has the page again; he turns several pages, and it lands (#63).
    func test63Again() {
        for (r, way) in ["hold slide 33", "slow slide 34", "hold curl 36", "slow scroll 36", "hold slide 40", "slow curl 38", "hold scroll 34", "slow slide 42", "hold slide 28", "slow slide 34"].enumerated() {
            let style = way.contains("scroll") ? "scroll" : way.contains("curl") ? "curl" : "slide", at_ = Double(way.split(separator: " ").last ?? "34") ?? 34
            let first = open("0.31", ["-GatefoldPageTurn", style, "-GatefoldNoChapterKeptReady", "YES"] + (way.hasPrefix("hold") ? ["-GatefoldHoldBackSends", "90"] : ["-GatefoldSlowChapterSeconds", "55"])), at = shown
            guard contents("Chapter XL") else { say("63b \(r + 1) \(way): no result, no jump"); continue }
            _ = wait(120) { !shown.isEmpty && fileOf(shown) != fileOf(at) }
            let there = settled(120), jumped = shown
            guard controls(), app.buttons["reader.back"].firstMatch.exists else { say("63b \(r + 1) \(way): no result, no Back"); continue }
            app.buttons["reader.back"].firstMatch.tap()
            let began = Date()
            var log = follow(at_, began)
            for _ in 0..<5 {
                if style == "scroll" { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))) } else { swipe() }
                pause(1); log.append("swiped \(since(began))s \(shown)")
            }
            let his = words, hisPlace = shown
            shot("63b-\(r + 1)-his")
            let later = follow(90, began), end = settled(60)
            shot("63b-\(r + 1)-end")
            say("63b \(r + 1) \(way): \(head(end) == head(his) ? "STOOD" : head(end) == head(first) ? "TAKEN BACK" : "MOVED"); first \(at), jumped \(jumped) [\(head(there, 20))]; \(log.joined(separator: " | ")); then \(later.joined(separator: " | ")); his \(hisPlace) [\(head(his))] end \(shown) saved \(saved) [\(head(end))]")
        }
    }

    /// Books closed quickly, one after another, with the page's type changed just before (#116).
    func test116Again() {
        start(base + fresh + ["-TrialCmd", cmd, "-GatefoldSlowChapterSeconds", "8"])
        let tile = el("book.\(pp)")
        guard wait(90, { tile.exists }) else { say("116b: no result, no shelf"); return }
        pause(8); say("116b shelf at first: \(command("count"))")
        for r in 1...15 {
            tile.tap()
            _ = wait(30) { el("reader.page").exists }
            if r % 3 == 0 { _ = wait(40) { probe("reader.pageReady") == "1" }; _ = contents("Chapter XL") } else { pause(Double(r % 5) * 0.7) }
            guard controls() else { say("116b \(r): no result, no controls"); _ = wait(60) { controlsUp }; continue }
            app.buttons["reader.close"].firstMatch.tap()
            _ = wait(20) { !el("reader.page").exists && tile.exists }
            if r % 5 == 0 { pause(20); say("116b after \(r) closes: \(command("count"))") }
        }
        pause(120); say("116b two minutes on: \(command("count"))")
    }

    /// Jumps that stay in the chapter on screen (#1418).
    func test1418Again() {
        let sink = dir + "/inside.jsonl"
        _ = open("0.31", ["-TrialSink", sink]); _ = controls(); el("reader.bookmark").tap(); pause(1); down()
        let marked = shown
        _ = turn(); _ = settled(30)
        let from = shown, n = reports(sink, 0, []).0
        _ = controls(); app.buttons["reader.contents"].tap(); pause(2)
        let tab = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Bookmark'")).firstMatch
        if tab.exists { tab.tap(); pause(1.5) }
        app.collectionViews.firstMatch.cells.firstMatch.tap()
        _ = settled(60); pause(4); XCUIDevice.shared.press(.home); pause(4)
        say("1418b bookmark inside its chapter: marked \(marked), from \(from) to \(shown); \(reports(sink, n, ["jump"]).1.joined(separator: " ; "))")
    }

    /// A link to a spot partway into another chapter, followed until its page shows, then he leaves (#284).
    func test284Again() {
        for (r, way) in ["stay 3", "stay 10", "stay 30", "slow stay 10", "scroll stay 10", "tap stay 5", "turn stay 5", "slide stay 10", "close stay 10", "stay 10", "contents stay 10"].enumerated() {
            let stay = Double(way.split(separator: " ").last ?? "5") ?? 5
            let style = way.contains("scroll") ? ["-GatefoldPageTurn", "scroll"] : way.contains("slide") ? ["-GatefoldPageTurn", "slide"] : []
            let first = openMade("trial-book", "Trial Book", style + (way.contains("slow") ? ["-GatefoldSlowChapterSeconds", "12"] : []))
            guard !first.isEmpty, contents("Part two") else { say("284b \(r + 1) \(way): no result, no chapter two"); continue }
            _ = wait(60) { words.contains("chapter eight") }; _ = settled(60); down(); pause(4)
            if way.hasPrefix("contents") { _ = contents("Sixth, third") } else {
                let link = app.links.matching(NSPredicate(format: "label CONTAINS 'third part'")).firstMatch
                guard wait(15, { link.exists }) else { say("284b \(r + 1) \(way): no result, no link"); continue }
                link.tap()
            }
            _ = wait(60) { shown.hasPrefix("c6") }; _ = settled(60)
            if way.contains("tap") { tap(0.5); pause(1); down() } else if way.contains("turn") { swipe() }
            pause(stay)
            let seen = settled(20), at = shown, kept = saved
            shot("284b-\(r + 1)-left")
            if way.contains("close") {
                if controls(), app.buttons["reader.close"].firstMatch.exists { app.buttons["reader.close"].firstMatch.tap(); pause(3) }
                app.terminate(); start(["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldAllowReopen", "YES", "-GatefoldNoLatency", "YES"] + style)
                let tile = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'book.' AND label CONTAINS 'Trial Book'")).firstMatch
                if wait(20, { tile.exists }) { pause(1); tile.tap() }
            } else { leave(); start(["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldAllowReopen", "YES", "-GatefoldNoLatency", "YES"] + style) }
            let back = settled(150)
            shot("284b-\(r + 1)-back")
            say("284b \(r + 1) \(way): \(head(back) == head(seen) ? "SAME PAGE" : "OTHER PAGE"); left \(at) kept \(kept) [\(head(seen))]; reopened \(shown) [\(head(back))]")
        }
    }

    /// Reading on past the book's last page (#1457's other half).
    func testTheEndAgain() {
        for (r, way) in ["slide tap", "slide swipe", "slide key", "scroll swipe", "curl swipe", "slide fast swipe"].enumerated() {
            let style = String(way.split(separator: " ")[0])
            _ = open("0.9999", ["-GatefoldPageTurn", style])
            var n = 0
            while n < 12, !ended {
                if way.hasSuffix("tap") { tap(0.97) } else if way.hasSuffix("key") { app.typeKey(.rightArrow, modifierFlags: []) }
                else if way == "slide fast swipe" { app.swipeLeft(velocity: .fast) }
                else if style == "scroll" { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))) }
                else { swipe() }
                n += 1; _ = wait(5) { ended }
            }
            shot("end-\(r + 1)")
            say("end \(r + 1) \(way): END PAGE \(ended) after \(n); last words [\(String(words.suffix(50)))]")
        }
    }
}
