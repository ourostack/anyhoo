import XCTest

/// The Back pill never stands on a line of a page (gatefold#1225): on page 1 of The Machine Stops it covered the last
/// line's middle, as it would on any page whose words reach the foot. Every page keeps the pill's band clear, so with
/// the pill up no line's frame (`reader.lineFrames`, which never reads the words) meets the pill's, on the page he
/// jumped to and the pages after it, at the default text size and the largest. `BackPillTests` holds the pill to that
/// band at every size.
///
/// With the controls up it stands in the bar, or between Close and Bookmark where the bar has no room (gatefold#1230).
///
/// A scrolling page runs on under the glass, as Ari chose (2026-11-27, when opaque paper under the pill took the page's
/// last lines away): there every line still shows its ink beside the pill. Judged in reads, never seconds; `HangGuard`
/// only catches a hang.
@MainActor
final class BackPillClearOfTextUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
    }

    override func tearDown() { app.terminate() }

    func testTheBackPillStandsClearOfEveryLine() { check(pageTurn: "curl") }
    func testTheBackPillStandsClearOfEveryLineAtTheLargestText() {
        check(pageTurn: "curl", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL", "-GatefoldFontScale", "2.4"])
    }
    func testTheBackPillFloatsOverEveryLineInScroll() { check(pageTurn: "scroll") }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private var hung = false
    private func readsUntil(reads: Int, _ done: () -> Bool) -> (ok: Bool, reads: Int) {
        if hung { return (false, 0) }
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: reads))
        for read in 1...reads {
            if AppGone.ended(app, "readsUntil", read: read) { hung = true; return (false, read) }
            if done() { return (true, read) }
            if Date() > guardEnds { hung = true; return (false, read) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return (false, reads)
    }

    /// The line frames once the probe's last pass has read the same three times running.
    private func settledLines(_ step: String) -> [CGRect] {
        let probe = el("reader.lineFrames")
        var last = "", same = 0
        let settled = readsUntil(reads: 150) {
            let now = (probe.value as? String) ?? ""
            same = now == last && now.hasPrefix("pass 3: ") ? same + 1 : 0
            last = now
            return same >= 3
        }
        XCTAssertTrue(settled.ok, "\(step): the line frames settled within \(settled.reads) reads (\(last.prefix(80)))")
        return last.dropFirst("pass 3: ".count).split(separator: ";").compactMap { item in
            let n = item.split(separator: ",").compactMap { Double($0) }
            return n.count == 4 ? CGRect(x: n[0], y: n[1], width: n[2], height: n[3]) : nil
        }
    }

    /// Dark pixels (a line's ink on a light theme) inside `rect`, in window points.
    private func ink(in rect: CGRect, of shot: XCUIScreenshot, window: CGRect) -> Int {
        guard let image = shot.image.cgImage, let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return 0 }
        let scale = CGFloat(image.width) / window.width
        let perRow = image.bytesPerRow, perPixel = image.bitsPerPixel / 8
        let x0 = max(0, Int(((rect.minX - window.minX) * scale).rounded())), x1 = min(image.width, Int(((rect.maxX - window.minX) * scale).rounded()))
        let y0 = max(0, Int(((rect.minY - window.minY) * scale).rounded())), y1 = min(image.height, Int(((rect.maxY - window.minY) * scale).rounded()))
        guard x1 > x0, y1 > y0 else { return 0 }
        var dark = 0
        for y in y0..<y1 {
            for x in x0..<x1 {
                let p = bytes + y * perRow + x * perPixel
                if Int(p[0]) + Int(p[1]) + Int(p[2]) < 3 * 110 { dark += 1 }
            }
        }
        return dark
    }

    private func attach(_ shot: XCUIScreenshot, _ name: String) {
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func check(pageTurn: String, _ extra: [String] = []) {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES",
            "-GatefoldNoLatency", "YES", "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldLineFramesProbe", "YES",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31", "-GatefoldTheme", "daylight",
            "-GatefoldPageTurn", pageTurn,
        ] + extra
        app.launch()
        let ready = readsUntil(reads: 600) { el("reader.pageReady").exists && (el("reader.pageReady").value as? String) == "1" }
        XCTAssertTrue(ready.ok, "the book opened (\(ready.reads) reads)")
        let window = app.windows.firstMatch.frame
        let at = "\(pageTurn), window \(Int(window.width))x\(Int(window.height))"

        // A Contents jump: the way back comes with it.
        let contents = el("reader.contents")
        for _ in 0..<3 where !contents.exists {
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            _ = readsUntil(reads: 25) { contents.exists && contents.isHittable }
        }
        contents.tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Chapter XL")).firstMatch
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Chapter")).firstMatch.waitForExistence(timeout: 10),
                      "the contents list opens")
        XCTAssertTrue(ContentsRow.tap(row, in: app).ok, "the contents list's Chapter XL")
        // The jump back, then its veil gone: the veil comes up only once the old page is pictured (up to 1.1 s on
        // CI's Duo), so a wait on the veil alone could end before it came, and the hide tap below then fell on the
        // veil, which takes a tap as "let go" and leaves the controls up (runs 46367707375, 46358714309,
        // 46342873674). The Contents jump is this test's only veiled one, so the marker is its own.
        XCTAssertTrue(readsUntil(reads: 600) { el("reader.jumpBack").exists && !el("reader.veil").exists }.ok,
                      "the jump came back and its veil lifted")

        // The controls down: the pill stands alone at the foot.
        let back = el("reader.back")
        _ = readsUntil(reads: 30) { contents.exists && contents.isHittable }
        if contents.exists { el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap() }
        XCTAssertTrue(readsUntil(reads: 50) { !contents.exists }.ok, "the controls went down")
        XCTAssertTrue(readsUntil(reads: 50) { back.exists && !back.frame.isEmpty }.ok, "the way back stands on the page alone")

        guard pageTurn == "scroll" else {
            var lowest: CGFloat = 0
            // The page he jumped to, then two turns on: the pill leaves at the third (`JumpBack.turnsToKeep`).
            for turn in 0...2 {
                if turn > 0 {
                    let words = el("reader.visibleText"), was = words.value as? String
                    el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
                    XCTAssertTrue(readsUntil(reads: 150) { words.value as? String != was }.ok, "the page turned (\(at), turn \(turn))")
                }
                let lines = settledLines("\(turn) turns on")
                // Never a count: at the largest text the folded Duo's page across a chapter's end holds 3 lines.
                XCTAssertFalse(lines.isEmpty, "the probe found the page's lines (\(at), \(turn) turns on)")
                XCTAssertTrue(back.exists, "the pill is still up \(turn) turns on")
                let pill = back.frame
                attach(app.windows.firstMatch.screenshot(), "\(name)-\(turn)")
                print("BACKPILL \(at), \(turn) turns on: pill \(pill), \(lines.count) lines, last at y \(lines.map(\.maxY).max() ?? 0)")
                lowest = max(lowest, lines.map(\.maxY).max() ?? 0)
                let covered = lines.filter { $0.intersects(pill) }
                XCTAssertTrue(covered.isEmpty, "\(at), \(turn) turns on: the pill at \(pill) stands on \(covered)")
            }
            // The controls up over the same page: the pill keeps off its lines, and off every other button (gatefold#1230).
            for _ in 0..<3 where !contents.exists {
                el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                _ = readsUntil(reads: 25) { contents.exists && contents.isHittable }
            }
            var pill = CGRect.null, same = 0
            let still = readsUntil(reads: 60) {
                let now = back.exists ? back.frame : .null
                same = now == pill && !now.isEmpty ? same + 1 : 0
                pill = now
                return same >= 5
            }
            XCTAssertTrue(still.ok, "the pill stands still with the controls up (\(at))")
            let under = settledLines("the controls up")
            attach(app.windows.firstMatch.screenshot(), "\(name)-controls-up")
            print("BACKPILL \(at), controls up: pill \(pill), last line at y \(under.map(\.maxY).max() ?? 0)")
            let covered = under.filter { $0.intersects(pill) }
            XCTAssertTrue(covered.isEmpty, "\(at), controls up: the pill at \(pill) stands on \(covered)")
            for id in ["reader.close", "reader.bookmark", "reader.scrubber", "reader.contents", "reader.search"] {
                XCTAssertFalse(el(id).frame.intersects(pill), "\(at): the pill at \(pill) stands on \(id) at \(el(id).frame)")
            }
            // A page that stops short proves nothing: one of them fills to its foot (a tablet's band is deeper).
            XCTAssertGreaterThan(lowest, back.frame.minY - (window.width > 700 && window.height > 700 ? 220 : 80), "no page's words reached its foot (\(at))")
            return
        }
        let lines = settledLines("with the pill up")
        XCTAssertGreaterThan(lines.count, 5, "the probe found the page's lines (\(at))")
        // Let the paper (if any) finish fading in: its own measures run 120, 600 and 1400 ms after the pill comes.
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let shot = app.windows.firstMatch.screenshot()
        attach(shot, "\(name)-pill-up")
        let pill = back.frame
        print("BACKPILL \(at): pill \(pill), \(lines.count) lines, last at y \(lines.map(\.maxY).max() ?? 0)")

        // Every line keeps ink beside the pill: the part of it left of the pill and the part right of it, whichever
        // holds words (a short last line of a paragraph may end before the pill).
        var hidden: [String] = []
        for line in lines where line.width > 40 {
            let parts = line.intersects(pill.insetBy(dx: -4, dy: -4))
                ? [CGRect(x: line.minX, y: line.minY, width: max(0, pill.minX - 4 - line.minX), height: line.height),
                   CGRect(x: pill.maxX + 4, y: line.minY, width: max(0, line.maxX - pill.maxX - 4), height: line.height)]
                : [line]
            let shown = parts.filter { $0.width > 8 }.map { ink(in: $0, of: shot, window: window) }.reduce(0, +)
            if shown == 0 { hidden.append("y \(Int(line.minY))") }
        }
        XCTAssertTrue(hidden.isEmpty, "every line shows its words beside the Back pill (\(at)); hidden: \(hidden.joined(separator: ", "))")
    }
}
