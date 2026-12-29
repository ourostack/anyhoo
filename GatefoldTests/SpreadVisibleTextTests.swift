import Foundation
import GatefoldCore
import ReadiumShared
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// On a spread, the words on screen are both pages': the left page's and then the right's. Real unfold
/// (#58) opened a chapter whose left page starts with a picture's caption, then the heading his place
/// was taken from. The scan for the first words ran across both pages row by row, skipped the caption
/// and found the right page's first line before the left page's heading, so his words, plainly on the
/// left page, read as lost, and the restore jumped for them.
@MainActor
@Suite(.serialized, .oneHostAtATime)
struct SpreadVisibleTextTests {
    private static func html(columns: Int, picture: Bool, words: Int, tail: Bool = false) -> String {
        """
        <!doctype html><html><head><meta name="viewport" content="width=400, height=200, initial-scale=1, maximum-scale=1, user-scalable=no, shrink-to-fit=no">
        <style>
        :root { height: 100vh; column-width: \(columns == 2 ? "50vw" : "100vw"); column-gap: 0; column-fill: auto; overflow: hidden; }
        body { margin: 0; padding: 0 12px; font: 14px/18px Menlo, monospace; }
        .figcenter { height: 60px; } h2 { margin: 0; font-size: 14px; }
        .full { height: 182px; overflow: hidden; margin: 0; } .tail { break-before: column; margin: 0; }
        </style></head><body>
        \(picture ? "<div class=\"figcenter\"><span class=\"caption\">alpha caption words under the picture</span></div>" : "")
        <h2>Heading Nineteen.</h2>
        <p\(tail ? " class=\"full\"" : "")>\((0..<words).map { "word\($0)" }.joined(separator: " "))</p>
        \(tail ? "<p class=\"tail\">tail0 tail1 tail2</p>" : "")
        </body></html>
        """
    }

    private final class Loaded: NSObject, WKNavigationDelegate {
        var done: CheckedContinuation<Void, Never>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done?.resume(); done = nil }
    }

    private func eval(_ web: WKWebView, _ js: String) async -> Any? {
        try? await web.evaluateJavaScript(js)
    }

    /// A 400 x 200 page laid out in `columns` columns, with the reader's script installed.
    private func load(_ html: String, columns: Int?) async throws -> (UIWindow, WKWebView) {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 200, width: 400, height: 200)
        let web = WKWebView(frame: window.bounds)
        web.scrollView.contentInsetAdjustmentBehavior = .never
        window.addSubview(web)
        window.isHidden = false
        let loaded = Loaded()
        web.navigationDelegate = loaded
        await withCheckedContinuation { continuation in
            loaded.done = continuation
            web.loadHTMLString(html, baseURL: nil)
        }
        var size = ""
        for _ in 0..<50 where size != "400x200" {
            size = await eval(web, "[window.innerWidth, window.innerHeight].join('x')") as? String ?? ""
            if size != "400x200" { try? await Task.sleep(for: .milliseconds(100)) }
        }
        try #require(size == "400x200", "the page never laid out at 400x200 (\(size))")
        _ = await eval(web, ReaderJS.install)
        if let columns { _ = await eval(web, ReaderJS.setColumns(columns)) }
        return (window, web)
    }

    /// His place as the reader takes it, and the words the reader reads as on screen.
    private func placeAndScreen(_ web: WKWebView) async throws -> (ReadingAnchor, String?) {
        let json = try #require(await eval(web, ReaderJS.anchor(column: 0)) as? String)
        struct Found: Decodable { var highlight: String }
        let found = try JSONDecoder().decode(Found.self, from: Data(json.utf8))
        let anchor = ReadingAnchor(href: "chapter.html", progression: 0, text: ReaderJS.normalize(found.highlight))
        return (anchor, await eval(web, ReaderJS.visibleText) as? String)
    }

    /// Real unfold's chapter: the left page opens with a captioned picture, then the heading his place was
    /// taken from; the right page is full of words from its first line.
    @Test func theLeftPagesWordsAreOnScreenWhenItOpensWithAPicture() async throws {
        let (window, web) = try await load(Self.html(columns: 2, picture: true, words: 40), columns: 2)
        defer { window.isHidden = true }
        let (anchor, text) = try await placeAndScreen(web)
        #expect(anchor.text?.hasPrefix("Heading Nineteen.") == true, "the place is the heading under the picture")
        let visible = VisibleRange(href: "chapter.html", start: 0, end: 0.1, text: text)
        #expect(visible.contains(anchor), "his words on the left page read as lost")
        #expect(text?.hasPrefix("Heading Nineteen.") == true, "the words on screen start with the left page's")
    }

    /// anyhoo#1535: an element the book hides has no place. Its box reads 0 wherever the page is, so it named the page on
    /// screen, and folding took that for the heading he had picked. An empty anchor is drawn, and has one.
    @Test func anElementTheBookHidesHasNoPlace() async throws {
        let html = Self.html(columns: 2, picture: false, words: 400)
            .replacingOccurrences(of: "</body>", with: "<p><a id=\"empty\"></a>last words</p><p id=\"hidden\" style=\"display: none\">a note</p></body>")
        let (window, web) = try await load(html, columns: 2)
        defer { window.isHidden = true }
        let found = await eval(web, ReaderJS.progressionOfId("empty")) as? Double, empty = try #require(found)
        #expect(empty > 0, "an empty anchor further on has a place")
        let hidden = await eval(web, ReaderJS.progressionOfId("hidden")) as? Double
        #expect(hidden == -1)
    }

    /// anyhoo#1601: his words start the left page by a column break put in front of them. A heading is then where its title
    /// is, past its picture and caption, not on the page before, where its box or its anchor still starts. What has words
    /// before the break, or a picture outside a heading, keeps its start, and so does a picture that is itself asked for.
    @Test(arguments: [
        ("<h2 id=\"ch\">Chapter Seven.</h2>", true), ("<h2><a id=\"ch\"></a>Chapter Seven.</h2>", true),
        ("<h2 id=\"ch\"><svg width=\"20\" height=\"30\"></svg><br><span class=\"caption\">His bow.</span><br>Chapter Seven.</h2>", true),
        ("<h2><a id=\"ch\"></a><svg width=\"20\" height=\"30\"></svg><br><span class=\"caption\">His bow.</span><br>Chapter Seven.</h2>", true),
        ("<h2><span id=\"ch\"><svg width=\"20\" height=\"30\"></svg></span><br>Chapter Seven.</h2>", false), ("<div id=\"ch\"><svg width=\"20\" height=\"30\"></svg><p>Chapter Seven.</p></div>", false),
        ("<div id=\"ch\"><svg width=\"20\" height=\"30\"></svg></div><h2>Chapter Seven.</h2>", false), ("<div id=\"ch\"><p>before it</p><h2>Chapter Seven.</h2></div>", false),
    ])
    func aHeadingIsWhereItsTitleIsPastAColumnBreak(heading: String, atItsTitle: Bool) async throws {
        let html = Self.html(columns: 2, picture: false, words: 200)
            .replacingOccurrences(of: "<h2>Heading Nineteen.</h2>", with: "<p>\((0..<12).map { "lead\($0)" }.joined(separator: " "))</p>\(heading)")
        let (window, web) = try await load(html, columns: 2)
        defer { window.isHidden = true }
        func place(_ script: String) async throws -> Double {
            let answer = await eval(web, script)
            return try #require(answer as? Double)
        }
        let start = try await place(ReaderJS.progressionOfId("ch"))
        let broken = await eval(web, ReaderJS.pinToTop("Chapter Seven.")) as? Int
        try #require(broken == 1, "setup: a break went in front of the title")
        let found = try await place(ReaderJS.progressionOfId("ch")), title = try await place(ReaderJS.progressionOf("Chapter Seven."))
        try #require(title > start + 0.01, "setup: the break moved the title to the next page")
        #expect(abs(found - (atItsTitle ? title : start)) < 0.001, "it is at \(found); it began at \(start), its title is at \(title)")
    }

    /// anyhoo#1565: where a place he picked is, and words that find it again. Of the same words in several places, the ones
    /// nearest; a heading whose words come earlier in the file is found by the paragraph after it.
    @Test func aPlaceHePickedIsFoundByItsElementOrItsWords() async throws {
        let filler = (0..<60).map { "filler\($0)" }.joined(separator: " ")
        let html = Self.html(columns: 2, picture: false, words: 60).replacingOccurrences(of: "</body>", with: """
        <h2>XVII.</h2><p>\(filler) his very <i>own</i> words here</p><h2 id="seven">VII.</h2><p>Only here does this begin.</p><p>Then more.</p>
        <p>\(filler) and his very own words there</p><p id="hidden" style="display: none">never drawn at all</p></body>
        """)
        let (window, web) = try await load(html, columns: 2)
        defer { window.isHidden = true }
        func find(_ what: PickedWhat, near: Double = 0) async throws -> PickedFound {
            let answer = await eval(web, ReaderJS.placePicked(what, near: near)) as? String
            let json = try #require(answer)
            return try JSONDecoder().decode(PickedFound.self, from: Data(json.utf8))
        }
        let seven = try await find(.element("seven"))
        let element = await eval(web, ReaderJS.progressionOfId("seven")) as? Double
        #expect(seven.p == element)
        #expect(seven.words == "Only here does this begin.")
        let own = PickedWhat.words(.init(highlight: "very own words"))
        let before = try await find(own, near: 0), after = try await find(own, near: 1)
        #expect(before.p < seven.p && seven.p < after.p, "\(before.p), \(seven.p), \(after.p)")
        #expect(before.words == "very own words here")
        let told = try await find(.words(.init(after: " there", before: "and his ", highlight: "very own words")), near: 0)
        #expect(told.p == after.p, "what stands around the words tells them apart")
        let across = try await find(.words(.init(highlight: "this begin.\nThen more.")))
        #expect(across.p >= seven.p && across.p < after.p, "words picked across two paragraphs")
        let hidden = try await find(.words(.init(highlight: "never drawn at all"))), missing = try await find(.words(.init(highlight: "not in this book")))
        #expect(hidden.p < 0 && missing.p < 0)
    }

    /// Nor on a file of one page, where null, as while the file still loads, had a link ask for it until its limit (anyhoo#1503).
    @Test func anElementNotDrawnOnAFileOfOnePageHasNoPlace() async throws {
        let html = Self.html(columns: 1, picture: false, words: 10)
            .replacingOccurrences(of: "<h2>", with: "<p id=\"hidden\" style=\"display: none\">note</p><h2>")
        let (window, web) = try await load(html, columns: 1)
        defer { window.isHidden = true }
        let hidden = await eval(web, ReaderJS.progressionOfId("hidden")) as? Double
        #expect(hidden == -1)
    }

    /// A chapter's own web view, turned or jumped into on a spread before the reader has told it the
    /// page count: the layout's two columns are read as two pages all the same.
    @Test func aChapterNotYetToldItsPagesIsReadPageByPage() async throws {
        let (window, web) = try await load(Self.html(columns: 2, picture: true, words: 40), columns: nil)
        defer { window.isHidden = true }
        let (anchor, text) = try await placeAndScreen(web)
        #expect(anchor.text?.hasPrefix("Heading Nineteen.") == true, "the place is the heading under the picture")
        #expect(VisibleRange(href: "chapter.html", start: 0, end: 0.1, text: text).contains(anchor), "his words on the left page read as lost")
    }

    /// Readium's own count decides when it gives one: a one-page window whose column width is under half
    /// of it (an 850-pt-wide landscape window takes Readium's 20em columns) is one page, and a count of
    /// two is two.
    @Test func aChapterNotYetToldItsPagesTakesReadiumsCount() async throws {
        for (style, pages) in [("column-count: 1; column-width: 150px", 1), ("column-count: 2; column-width: 150px", 2),
                               ("column-width: 200px", 2), ("column-width: 400px", 1)] {
            let html = Self.html(columns: 1, picture: false, words: 30)
                .replacingOccurrences(of: "column-width: 100vw;", with: style + ";")
            let (window, web) = try await load(html, columns: nil)
            defer { window.isHidden = true }
            #expect(await eval(web, "window.gatefold.pages()") as? Int == pages, "\(style) read as \(pages == 1 ? "two pages" : "one page")")
        }
    }

    /// The mirror: a chapter's last spread, whose right page ends a few lines down while the left page is
    /// full. The words on screen run to the right page's last word, not the left page's.
    @Test func theRightPagesWordsAreOnScreenWhenItEndsHigher() async throws {
        let (window, web) = try await load(Self.html(columns: 2, picture: false, words: 200, tail: true), columns: 2)
        defer { window.isHidden = true }
        let (_, text) = try await placeAndScreen(web)
        #expect(text?.hasPrefix("Heading Nineteen.") == true)
        #expect(text?.contains("tail1") == true, "the right page's last words are missing from the words on screen")
    }

    /// One page: unchanged, the page's first words to its last.
    @Test func aSinglePageReadsFromItsFirstWordsToItsLast() async throws {
        let (window, web) = try await load(Self.html(columns: 1, picture: false, words: 30), columns: 1)
        defer { window.isHidden = true }
        let (anchor, text) = try await placeAndScreen(web)
        #expect(VisibleRange(href: "chapter.html", start: 0, end: 0.1, text: text).contains(anchor))
        #expect(text?.hasPrefix("Heading Nineteen.") == true)
        #expect(text?.contains("word28") == true)
    }
}
