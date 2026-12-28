import OuroFeel
import OuroFeelCore
import OuroHXTesting
import XCTest

/// A fixed-layout book (`FixedLayoutBook`: eight painted pages, in pairs when the screen is wider than it is tall)
/// opens, turns forward and back, zooms, jumps from Contents to a right-hand page and back, and reopens on the page it
/// was left on (gatefold#75). Nothing refused such a book, and nothing tested one.
///
/// Every page has a paper of its own colour, so the pages shown, their sides and their size are read from the
/// screenshot, which is what a reader sees, never from the reader's own account of itself: that account was wrong for
/// every page of a pair.
@MainActor
final class FixedLayoutUITests: XCTestCase {
    private var app: XCUIApplication!
    private var hinge: OuroDuoHinge?
    private var turned = false
    private var shots = 0
    /// Seconds the last `look` took.
    private var lookTook: TimeInterval = 0
    private let began = Date()

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() {
        app?.terminate()
        XCUIDevice.shared.orientation = .portrait
        if turned { for _ in 0..<3 { try? hinge?.rotateRight() } }
        if hinge != nil { try? hinge?.set(.closed) }
    }

    /// One page at a time: an iPhone, or the folded Duo.
    func testUpright() throws {
        try walk()
        // Turned on its side with page 3 up, the page is there with its partner; turned back, it is there alone.
        XCUIDevice.shared.orientation = .landscapeLeft
        for _ in 0..<40 where window.frame.width < window.frame.height { RunLoop.current.run(until: Date().addingTimeInterval(0.25)) }
        // The folded Duo's window stays as it is however it is held.
        guard window.frame.width > window.frame.height else { return say("this window doesn't turn") }
        expect(FixedLayoutBook.spread(of: 3), "turned on its side", within: Self.turnLimit)
        XCUIDevice.shared.orientation = .portrait
        for _ in 0..<40 where window.frame.width > window.frame.height { RunLoop.current.run(until: Date().addingTimeInterval(0.25)) }
        expect([3], "turned back upright", within: Self.turnLimit)
    }

    /// anyhoo#1476 in a painted book: page 5 picked from Contents, and the device turned while it loads. The page he picked
    /// is there with its partner, stays there, and is there alone once he turns back and when he opens the book again.
    func testAJumpAsItTurns() throws {
        launch(["-GatefoldReset", "YES"], arriving: true)
        XCTAssertTrue(el("reader.page").waitForExistence(timeout: 180), "the book opened")
        expect([1], "opened")
        jump(to: 5)
        XCUIDevice.shared.orientation = .landscapeLeft
        for _ in 0..<40 where window.frame.width < window.frame.height { RunLoop.current.run(until: Date().addingTimeInterval(0.25)) }
        guard window.frame.width > window.frame.height else { return say("this window doesn't turn") }
        expect(FixedLayoutBook.spread(of: 5), "turned as the jump was on its way", within: Self.turnLimit)
        RunLoop.current.run(until: Date().addingTimeInterval(20))
        expect(FixedLayoutBook.spread(of: 5), "20 s later")
        XCUIDevice.shared.orientation = .portrait
        for _ in 0..<40 where window.frame.width > window.frame.height { RunLoop.current.run(until: Date().addingTimeInterval(0.25)) }
        expect([5], "turned back upright after the jump", within: Self.turnLimit)
        controls(up: true)
        el("reader.close").tap()
        let cover = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'book.'")).firstMatch
        XCTAssertTrue(cover.waitForExistence(timeout: 60), "the shelf has the book")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        cover.tap()
        expect([5], "closed and reopened upright")
    }

    /// Seconds from the window's turn to its pages standing on screen, three looks included. A turn that waited for nothing
    /// took 6.5 to 9.5 s on CI's iPhone and iPad; one held 8 s by the restore took 13.7 to 17.6 s and passed, because
    /// nothing looked at the time (runs 52092428391 and 52105056318).
    private static let turnLimit: TimeInterval = 12

    /// Two pages at a time: an iPad or an iPhone on its side.
    func testOnItsSide() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        try walk()
        // The walk ends on the pair 2-3, sent to page 3: that is the page he has once there is room for one.
        XCUIDevice.shared.orientation = .portrait
        for _ in 0..<40 where window.frame.width > window.frame.height { RunLoop.current.run(until: Date().addingTimeInterval(0.25)) }
        expect([3], "turned upright after the slider", within: Self.turnLimit)
    }

    /// The open Duo, as it opens and a quarter turn round: one of the two is wider than it is tall.
    func testDuoOpen() throws {
        try open()
        try walk()
    }

    func testDuoOpenTurned() throws {
        try open()
        try hinge?.rotateRight()
        turned = true
        try walk()
    }

    private func open() throws {
        guard ProcessInfo.processInfo.environment["OURO_DUO_POSTURE_DIR"] != nil else {
            throw XCTSkip("the open Duo needs the hinge: run in a shard with `hinge: true`")
        }
        let hinge = try OuroDuoHinge()
        self.hinge = hinge
        try hinge.set(.open)
    }

    // MARK: The walk

    private func walk() throws {
        launch(["-GatefoldReset", "YES"], arriving: true)
        XCTAssertTrue(el("reader.page").waitForExistence(timeout: 180), "the book opened")
        let frame = window.frame
        let pairs = frame.width > frame.height
        /// The pages that should be on screen with `page`.
        func with(_ page: Int) -> [Int] { pairs ? FixedLayoutBook.spread(of: page) : [page] }
        say("window \(frame), \(pairs ? "two pages" : "one page") at a time")

        let first = expect(with(1), "opened")

        tapEdge(forward: true)
        expect(with(2), "a tap forward")
        swipe(forward: true)
        expect(with(pairs ? 4 : 3), "a swipe forward")
        tapEdge(forward: true)
        expect(with(pairs ? 6 : 4), "a second tap forward")
        tapEdge(forward: false)
        expect(with(pairs ? 4 : 3), "a tap back")
        swipe(forward: false)
        let before = expect(with(2), "a swipe back")
        if pairs, let before { sideBySide(before) }

        zoom(from: before, showing: with(2))

        let left = look("before the jump", until: { !$0.numbers.isEmpty })?.numbers ?? []
        jump(to: 5)
        expect(with(5), "Contents to a right-hand page")
        say("landing \(value("reader.jumpLanding")), Back \(el("reader.back").exists)")
        let back = el("reader.back")
        if back.waitForExistence(timeout: 10) {
            back.tap()
            expect(left, "Back after the jump")
        } else {
            XCTFail("a jump offers Back")
        }
        jump(to: 5)
        expect(with(5), "Contents to a right-hand page again")
        // The jump leaves the controls up, and the first tap would only put them away.
        controls(up: false)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        // It holds: nothing sends the jump again, or puts another page back, a while later.
        feelsRight()
        expect(with(5), "a while after the jump")
        // Read for that long, the pages either side are ready: these two turns wait for no page to load.
        tapEdge(forward: true)
        expect(with(6), "a tap forward after a while on the page")
        tapEdge(forward: false)
        expect(with(5), "a tap back to it")

        controls(up: true)
        el("reader.close").tap()
        let cover = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'book.'")).firstMatch
        XCTAssertTrue(cover.waitForExistence(timeout: 60), "the shelf has the book")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        shoot("the shelf")
        cover.tap()
        expect(with(5), "closed and reopened")

        // Ended and launched again: the place is in the library, not in memory.
        app.quit()
        launch([], arriving: false)
        if !el("reader.page").waitForExistence(timeout: 30), cover.waitForExistence(timeout: 60) {
            say("RETRY: the launch showed the shelf, so the book was tapped")
            cover.tap()
        }
        let last = expect(with(5), "ended, launched and reopened")
        tapEdge(forward: true)
        expect(with(6), "a tap forward after the reopen")
        // The bar's slider goes to a place inside a page (0.32 of eight pages is well into the third).
        controls(up: true)
        let bar = el("reader.scrubber")
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.5)))
        expect(with(3), "the slider to a right-hand page")
        if let first, let last { say("plate \(first.plate) at the open, \(last.plate) at the reopen") }
    }

    /// Ouro Feel on the page at rest: nothing on it comes, goes or moves with no touch, and it lies inside the window.
    /// Watched for five of this runner's looks and never under 8 s, since Feel needs three (as `FeelReaderUITests`).
    private func feelsRight() {
        let feel = OuroFeel(app), page = ["reader.page"], start = Date()
        _ = feel.stillWhileIdle(for: 0.001, every: 0, watch: page)
        let seconds = min(max(8, Date().timeIntervalSince(start) * 5), HangGuard.seconds(reads: 5))
        for result in [feel.stillWhileIdle(for: seconds, watch: page), feel.insideWindow(poses: [.current], also: page)] {
            feel.record(result)
            XCTAssertTrue(result.passed, result.text)
        }
    }

    /// The left page is left of the right one, both are as tall, and they meet in the middle.
    private func sideBySide(_ seen: Seen) {
        guard seen.pages.count == 2 else { return }
        let (left, right) = (seen.pages[0].box, seen.pages[1].box)
        XCTAssertLessThan(abs(left.maxX - right.minX), 0.03, "the two pages meet: \(left) \(right)")
        XCTAssertLessThan(abs(left.height - right.height), 0.03, "the two pages are as tall: \(left) \(right)")
    }

    private func zoom(from before: Seen?, showing pages: [Int]) {
        guard let before else { return XCTFail("no still page to zoom") }
        window.pinch(withScale: 2, velocity: 2)
        // The iPad simulator loses the first 1.6 s of a pinch, on a plain scroll view too (run 52079838758), so a quick
        // one zooms nothing there: a slow one follows, and is said.
        if let still = look("pinched in", looks: 8, until: { $0.plate > before.plate * 1.4 }), still.plate < before.plate * 1.4 {
            say("RETRY: the quick pinch zoomed nothing; pinched slowly")
            window.pinch(withScale: 4, velocity: 1)
        }
        let near = look("zoomed in", until: { $0.plate > before.plate * 1.4 })
        say("zoom: plate \(before.plate) to \(near?.plate ?? -1)")
        XCTAssertGreaterThan(near?.plate ?? 0, before.plate * 1.4, "a pinch zooms in")
        // Zoomed in, a drag looks round the page: it turns nothing.
        let at = window.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.6))
        at.press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.6)))
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let dragged = look("zoomed in and dragged", until: { $0.plate > before.plate * 1.4 })
        XCTAssertTrue(Set(dragged?.numbers ?? [0]).isSubset(of: pages), "a drag on a zoomed page turned it: \(dragged?.numbers ?? [])")
        // By the plates, or by an edge of a page: a pair's two plates, each cut off by the screen, can balance out.
        func edges(_ seen: Seen?) -> [Double] { (seen?.pages ?? []).flatMap { [$0.box.minX, $0.box.maxX] } }
        let moved = abs((dragged?.plateAcross ?? 0) - (near?.plateAcross ?? 0)) > 0.05 || edges(dragged).count != edges(near).count
            || zip(edges(dragged), edges(near)).contains { abs($0 - $1) > 0.05 }
        XCTAssertTrue(moved, "a drag on a zoomed page moves it: \(edges(near)) to \(edges(dragged))")
        window.pinch(withScale: 0.3, velocity: -2)
        // The simulator can give the page one finger of the two, which drags it (run 52072055657): asked again on the
        // page itself, which leaves the window's margins out, and said. A plate cut off by the edge reads small, so the
        // page is back only when its plate is the size it was.
        func isBack(_ seen: Seen) -> Bool { seen.numbers == pages && abs(seen.plate - before.plate) < 0.02 }
        for again in 1...4 {
            guard let still = look("pinched out", looks: 8, until: isBack), !isBack(still) else { break }
            say("RETRY: the pinch out didn't reach the page; pinched again, \(again)")
            let page = app.webViews.allElementsBoundByIndex.first { $0.isHittable } ?? window
            if again == 1 { page.pinch(withScale: 0.4, velocity: -2) } else { page.pinch(withScale: 0.25, velocity: -0.3) }
        }
        let far = expect(pages, "zoomed out again")
        XCTAssertEqual(far?.plate ?? 0, before.plate, accuracy: 0.02, "zoomed out, the page is as it was")
    }

    private func jump(to page: Int) {
        controls(up: true)
        el("reader.contents").tap()
        let row = app.descendants(matching: .any).matching(NSPredicate(
            format: "(identifier == 'contents.current' OR identifier BEGINSWITH 'contents.entry.') AND label CONTAINS %@",
            FixedLayoutBook.contentsTitle(page))).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30), "Contents lists \(FixedLayoutBook.contentsTitle(page))")
        shoot("Contents")
        // Five rows, all on screen: tapped once the row holds still, through the window (see `window`).
        var last = CGRect.null
        for _ in 0..<40 where row.frame != last || last.isEmpty {
            last = row.frame
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        }
        let origin = window.frame.origin
        window.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: last.midX - origin.x, dy: last.midY - origin.y)).tap()
    }

    // MARK: Touches

    /// Where a tap on the page brings the controls, clear of the open Duo's hinge down the middle.
    private func controls(up: Bool) {
        for tap in 1...4 where el("reader.close").exists != up {
            // A second tap is a tap the reader or the simulator lost: said, never silent.
            if tap > 1 { say("RETRY: tap \(tap) for the controls \(up ? "up" : "away")") }
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.35)).tap()
            for _ in 0..<20 where el("reader.close").exists != up { RunLoop.current.run(until: Date().addingTimeInterval(0.25)) }
        }
        XCTAssertEqual(el("reader.close").exists, up, up ? "a tap brings the controls" : "a tap puts the controls away")
    }

    /// High on the page: halfway down an iPhone on its side, the left edge is the Dynamic Island, whose taps the system keeps.
    private func tapEdge(forward: Bool) {
        window.coordinate(withNormalizedOffset: CGVector(dx: forward ? 0.95 : 0.05, dy: 0.25)).tap()
    }

    private func swipe(forward: Bool) {
        let from = window.coordinate(withNormalizedOffset: CGVector(dx: forward ? 0.85 : 0.15, dy: 0.45))
        from.press(forDuration: 0.02, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: forward ? 0.15 : 0.85, dy: 0.45)),
                   withVelocity: .fast, thenHoldForDuration: 0)
    }

    // MARK: What is on screen

    private struct Seen {
        /// The pages shown, left to right, each with its box in fractions of the screen.
        var pages: [(page: Int, box: CGRect)]
        /// The tallest dark plate on screen, in fractions of the screen's height.
        var plate: Double
        /// How far across the screen the plates' darkness is centred, 0 to 1.
        var plateAcross: Double
        var numbers: [Int] { pages.map(\.page) }
    }

    /// Looks until the pages on screen are `pages` on three looks in a row; fails after `looks`, naming what is there.
    /// Counted in looks, never seconds, but for `within`: the seconds a step may take, where a wait is the fault looked for.
    @discardableResult
    private func expect(_ pages: [Int], _ step: String, within limit: TimeInterval? = nil, file: StaticString = #filePath, line: UInt = #line) -> Seen? {
        let seen = look(step, until: { $0.numbers == pages })
        XCTAssertEqual(seen?.numbers ?? [], pages, "\(step): the pages on screen", file: file, line: line)
        if let limit { XCTAssertLessThan(lookTook, limit, "\(step): seconds until the pages stood", file: file, line: line) }
        return seen?.numbers == pages ? seen : nil
    }

    @discardableResult
    private func look(_ step: String, looks: Int = 60, until done: (Seen) -> Bool) -> Seen? {
        let start = Date(), hung = start.addingTimeInterval(HangGuard.seconds(reads: looks))
        var same = 0, last: Seen?, path: [String] = []
        for read in 1...looks where Date() < hung {
            if AppGone.ended(app, step, read: read) { return nil }
            let now = Self.read(picture())
            let words = "\(now.numbers)"
            if path.last != words { path.append(words) }
            same = done(now) && now.numbers == last?.numbers && abs(now.plate - (last?.plate ?? -1)) < 0.01 ? same + 1 : 0
            last = now
            if same >= 2 { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        lookTook = Date().timeIntervalSince(start)
        say("\(step): \(same >= 2 ? "as it should be" : "NOT") after \(String(format: "%.1f", lookTook)) s, \(path.joined(separator: " ")), "
            + "boxes \((last?.pages ?? []).map { "\($0.page) \(Self.text($0.box))" }), plate \(String(format: "%.3f", last?.plate ?? 0)) at \(String(format: "%.2f", last?.plateAcross ?? 0)), "
            + "ready \(value("reader.pageReady")) shown \(value("reader.shownPlace")) saved \(value("reader.savedPlace")) number \(value("reader.number")) head \(el("reader.runningHead").exists)")
        shoot(step)
        return last
    }

    private static func text(_ box: CGRect) -> String {
        String(format: "%.2f-%.2f x %.2f-%.2f", box.minX, box.maxX, box.minY, box.maxY)
    }

    /// The screen the reader is on, as he holds the device. The open Duo has two screens and the folded one's is black
    /// (`app.screenshot()` took that one, run 52052252859), so it is the first picture that isn't blank.
    private func picture() -> UIImage {
        let takes: [(String, () -> UIImage)] = [("main", { XCUIScreen.main.screenshot().image })]
            + XCUIScreen.screens.enumerated().map { n, screen in ("screen \(n)", { screen.screenshot().image }) }
            + [("window", { self.window.screenshot().image })]
        var first: UIImage?
        for (name, take) in takes {
            let image = Self.upright(take())
            if first == nil { first = image }
            guard !Self.isBlank(image) else { continue }
            if name != source { source = name; say("pictures from \(name), \(image.size)") }
            return image
        }
        return first ?? UIImage()
    }
    private var source = ""

    /// Upright: a screenshot taken on its side keeps its pixels upright and says so beside them.
    private static func upright(_ image: UIImage) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in image.draw(at: .zero) }
    }

    /// Black all over: a screen that is off.
    private static func isBlank(_ image: UIImage) -> Bool {
        var px = [UInt8](repeating: 0, count: 32 * 32 * 4)
        guard let cg = image.cgImage else { return true }
        px.withUnsafeMutableBytes { raw in
            CGContext(data: raw.baseAddress, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 32 * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(cg, in: CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        return !stride(from: 0, to: px.count, by: 4).contains { px[$0] > 8 || px[$0 + 1] > 8 || px[$0 + 2] > 8 }
    }

    /// The pages in `image`, by their papers' colours. A paper counts once it covers 2% of the screen, so the edge of a
    /// page on its way out, or a control's tint, is no page.
    private static func read(_ image: UIImage) -> Seen {
        let w = 200, h = max(1, Int(200 * image.size.height / max(1, image.size.width)))
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        px.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            context.interpolationQuality = .none
            // UIKit's drawing turns the picture the way it is held.
            context.translateBy(x: 0, y: CGFloat(h))
            context.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(context)
            image.draw(in: CGRect(x: 0, y: 0, width: w, height: h))
            UIGraphicsPopContext()
        }
        var boxes = [Int: (n: Int, x0: Int, x1: Int, y0: Int, y1: Int)]()
        var plate = 0, dark = (n: 0, x: 0)
        for x in 0..<w {
            var run = 0
            for y in 0..<h {
                let i = (y * w + x) * 4
                let (r, g, b) = (Int(px[i]), Int(px[i + 1]), Int(px[i + 2]))
                run = abs(r - 16) < 14 && abs(g - 16) < 14 && abs(b - 28) < 14 ? run + 1 : 0
                if run > 0 { dark = (dark.n + 1, dark.x + x) }
                plate = max(plate, run)
                guard let page = FixedLayoutBook.papers.firstIndex(where: { abs(r - $0.red) < 16 && abs(g - $0.green) < 16 && abs(b - $0.blue) < 16 })
                else { continue }
                var box = boxes[page + 1] ?? (0, x, x, y, y)
                box = (box.n + 1, min(box.x0, x), max(box.x1, x), min(box.y0, y), max(box.y1, y))
                boxes[page + 1] = box
            }
        }
        let shown = boxes.filter { $0.value.n > w * h / 50 }.map { page, b in
            (page: page, box: CGRect(x: Double(b.x0) / Double(w), y: Double(b.y0) / Double(h),
                                     width: Double(b.x1 - b.x0 + 1) / Double(w), height: Double(b.y1 - b.y0 + 1) / Double(h)))
        }
        return Seen(pages: shown.sorted { $0.box.minX < $1.box.minX }, plate: Double(plate) / Double(h),
                    plateAcross: Double(dark.x) / Double(max(1, dark.n) * w))
    }

    // MARK: The app

    private func launch(_ also: [String], arriving: Bool) {
        app = XCUIApplication()
        app.launchArguments = ["-GatefoldUITest", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldNoLatency", "YES",
                               "-GatefoldAllowReopen", "YES"] + also
        if arriving {
            app.launchEnvironment["GatefoldArrivingBook"] = FixedLayoutBook.epub().base64EncodedString()
            app.launchEnvironment["GatefoldArrivingBookName"] = "eight-painted-pages"
        }
        app.relaunch()
    }

    /// Aimed at the window, not the app: on the open Duo a touch aimed at the app never reached it (anyhoo#418).
    private var window: XCUIElement { app.windows.firstMatch }
    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    private func value(_ id: String) -> String { el(id).valueText(missing: "none") }
    private func say(_ line: String) { print("FXL \(name) \(String(format: "%.0f", Date().timeIntervalSince(began))) s: \(line)") }

    /// A screenshot for a person to look at, kept with the run's logs.
    private func shoot(_ step: String) {
        guard let dir = ProcessInfo.processInfo.environment["GATEFOLD_PROOF_SHOTS"] else { return }
        shots += 1
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let test = name.filter { $0.isLetter || $0 == " " }.split(separator: " ").last.map(String.init) ?? "test"
        let file = "fixed-\(test)-\(String(format: "%02d", shots))-\(step.replacingOccurrences(of: " ", with: "-")).png"
        try? picture().pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(file))
    }
}
