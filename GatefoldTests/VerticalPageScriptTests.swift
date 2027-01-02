import Foundation
import ReadiumShared
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// What the page's script reads in vertical text, set as Readium sets it: his place is on the first line he sees, however
/// few spaces the text has, and only a page that scrolls is read this way (#1709).
@MainActor @Suite(.serialized, .oneHostAtATime) struct VerticalPageScriptTests {
    private final class Loaded: NSObject, WKNavigationDelegate {
        var done: CheckedContinuation<Void, Never>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done?.resume(); done = nil }
    }

    private struct Shown { let window: UIWindow, web: WKWebView, loaded: Loaded }

    private func show(_ body: String, mode: String = "vertical-rl", scrolls: Bool = true, css: String = "") async throws -> Shown {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        // Clear of the screen's safe areas, which would shrink the page the web view lays out.
        window.frame = CGRect(x: 0, y: 200, width: 300, height: 200)
        let web = WKWebView(frame: window.bounds)
        web.scrollView.contentInsetAdjustmentBehavior = .never
        window.addSubview(web)
        window.isHidden = false
        let loaded = Loaded()
        web.navigationDelegate = loaded
        await withCheckedContinuation { continuation in
            loaded.done = continuation
            web.loadHTMLString("""
            <!doctype html><html style="--USER__view: readium-\(scrolls ? "scroll" : "paged")-on"><head>
            <meta name="viewport" content="width=300, height=200, initial-scale=1, maximum-scale=1, user-scalable=no">
            <style>:root { writing-mode: \(mode); -webkit-text-size-adjust: 100%; } body { margin: 0; font: 20px/30px sans-serif; } p { margin: 0; } \(css)</style>
            </head><body>\(body)</body></html>
            """, baseURL: nil)
        }
        for _ in 0..<50 {
            if try await web.evaluateJavaScript("[innerWidth, innerHeight].join('x')") as? String == "300x200" { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        _ = try await web.evaluateJavaScript(ReaderJS.install)
        return Shown(window: window, web: web, loaded: loaded)
    }

    /// Every character is one of its own, so each is found in one place.
    private static func unspaced(_ count: Int, from first: Int = 0) -> String {
        String(String.UnicodeScalarView((0..<count).compactMap { UnicodeScalar(0x4E00 + first + $0) }))
    }

    /// The place the page reads as his with the page `into` points on, and how far across the page its first letter is.
    private func place(_ shown: Shown, into: Int, goesLeft: Bool = true) async throws -> (words: String, across: Double) {
        let found = try await shown.web.evaluateJavaScript("""
        (() => {
          scrollTo(\(goesLeft ? -into : into), 0);
          const a = window.gatefold.anchor(0, []);
          if (!a) { return null; }
          const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT), first = a.highlight.trim();
          while (walker.nextNode()) {
            const at = walker.currentNode.data.indexOf(first);
            if (at < 0) { continue; }
            const r = document.createRange(); r.setStart(walker.currentNode, at); r.setEnd(walker.currentNode, at + 1);
            const b = r.getBoundingClientRect();
            return [first, \(goesLeft ? "innerWidth - b.right" : "b.left")];
          }
          return [first, 1e6];
        })()
        """) as? [Any]
        let answer = try #require(found, "the page read no place")
        return (try #require(answer[0] as? String), try #require(answer[1] as? Double))
    }

    /// Two lines of his page at most, one of them cut by the screen's edge.
    private static let firstLines = -30.0...60.0

    @Test(arguments: ["none", "late", "every word"], ["vertical-rl", "vertical-lr"])
    func hisPlaceIsOnTheFirstLineHeSees(spaces: String, mode: String) async throws {
        let text: String
        switch spaces {
        case "none": text = Self.unspaced(800)
        // One wide space, three screens on from where he stands.
        case "late": text = Self.unspaced(700) + "\u{3000}" + Self.unspaced(100, from: 700)
        default: text = (0..<200).map { Self.unspaced(4, from: $0 * 4) }.joined(separator: " ")
        }
        let shown = try await show("<p>\(text)</p><p>\(Self.unspaced(400, from: 2000))</p>", mode: mode)
        defer { shown.window.isHidden = true }
        for into in [0, 310, 615, 900] {
            let (words, across) = try await place(shown, into: into, goesLeft: mode == "vertical-rl")
            #expect(Self.firstLines.contains(across), "\(into) pt on, his place starts \(across) pt across the screen: \(words.prefix(12))")
            if spaces == "every word", into > 0 {
                let first = try #require(words.split(separator: " ").first)
                #expect(first.count == 4, "\(into) pt on, his place starts in the middle of a word: \(words.prefix(12))")
            }
        }
    }

    /// A paragraph's last line leaves the screen: the sliver still showing of it names the paragraph's end, where no word starts.
    @Test(arguments: ["vertical-rl", "vertical-lr"])
    func hisPlaceIsReadAsAParagraphsLastLineLeaves(mode: String) async throws {
        let shown = try await show("<p>\(Self.unspaced(45))</p><p>\(Self.unspaced(400, from: 2000))</p>", mode: mode)
        defer { shown.window.isHidden = true }
        for into in 120...150 {
            let (words, across) = try await place(shown, into: into, goesLeft: mode == "vertical-rl")
            #expect(Self.firstLines.contains(across), "\(into) pt on, his place starts \(across) pt across the screen: \(words.prefix(12))")
        }
    }

    /// Lines that run across, on a page set to scroll sideways, are read from their left.
    @Test func linesThatRunAcrossAreReadFromTheirStart() async throws {
        let shown = try await show("<p>first words of the line and then its end</p>", css: "body { writing-mode: horizontal-tb; width: 280px; }")
        defer { shown.window.isHidden = true }
        let words = try await place(shown, into: 0).words
        #expect(words.hasPrefix("first words"), "his place starts at \(words)")
    }

    /// Vertical text in pages keeps its columns and its verso; the page that scrolls is one page.
    @Test(arguments: [true, false]) func onlyAPageThatScrollsIsReadAsOnePage(scrolls: Bool) async throws {
        let shown = try await show("<p>\(Self.unspaced(800))</p>", scrolls: scrolls)
        defer { shown.window.isHidden = true }
        let verso = try await shown.web.evaluateJavaScript("window.gatefold.toggleVerso()") as? Int
        #expect(verso == (scrolls ? 0 : 1))
        let measured = try await shown.web.evaluateJavaScript(ReaderJS.columnsLaidOut)
        let landed = ColumnsLanded.landed(measured, wanted: 1, width: 300)
        if scrolls { #expect(landed == true, "a laid-out page is waited for: \(String(describing: measured))") }
    }

    /// A chapter one screen wide still says where its words and its elements are.
    @Test func aShortChapterPlacesWhatHePicks() async throws {
        let shown = try await show("<p id=\"there\" style=\"height: 500px\">\(Self.unspaced(40))</p>")
        defer { shown.window.isHidden = true }
        let picks: [PickedWhat] = [.words(Locator.Text(highlight: Self.unspaced(8, from: 20))), .element("there")]
        for pick in picks {
            let json = try await shown.web.evaluateJavaScript(ReaderJS.placePicked(pick, near: 0)) as? String
            let answer = try #require(json, "\(pick) has no place")
            let at = try JSONDecoder().decode(PickedFound.self, from: Data(answer.utf8)).p
            #expect(at >= 0 && at < 1, "\(pick) is at \(at)")
        }
    }
}
