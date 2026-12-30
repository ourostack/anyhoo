import Foundation
import Testing
@testable import GatefoldCore

/// "Pages left in chapter" counts to where the contents say the next chapter starts, not to the end of the file
/// (anyhoo#1712).
@Suite("Pages left in the chapter")
struct ChapterPagesTests {
    private typealias Entry = ContentsIndex.Entry
    private typealias Start = ScreenPageGeometry.MeasuredStart
    private static let width = 400.0

    private func layout(per: Int) -> ScreenPageLayout {
        ScreenPageLayout(width: Self.width * Double(per), height: 600, columnsPerScreen: per, fontScale: 1.3, lineHeight: 1.5,
                         margins: 0.06, font: "original", justify: true)
    }

    private func map(_ files: [(String, Int)], per: Int = 1) -> ScreenPageMap {
        var map = ScreenPageMap(book: "b", layout: layout(per: per), readingOrder: files.map(\.0))
        for (href, pages) in files { map.record(href: href, columns: pages) }
        return map
    }

    /// The page `column` of a file `columns` long. `starts`: the column each anchor starts on, and whether words of what
    /// comes before are above it there.
    private func page(_ column: Int, of columns: Int, per: Int = 1, verso: Bool = false,
                      _ starts: [String: (Int, Bool)] = [:]) -> ScreenPageGeometry {
        ScreenPageGeometry(scrollWidth: Double(columns) * Self.width, scrollLeft: Double(column) * Self.width,
                           viewportWidth: Double(per) * Self.width, columnsPerScreen: per, verso: verso,
                           starts: starts.mapValues { at, partway in
                               Start(at: Double(at) * Self.width + 12, after: Double(partway ? at : at - 1) * Self.width + 30)
                           })
    }

    private func left(_ map: ScreenPageMap, _ href: String, _ geometry: ScreenPageGeometry, _ entries: [Entry], opens: Set<Int> = []) -> Int? {
        map.pagesLeftInChapter(href: href, geometry: geometry, contents: ContentsIndex(entries: entries, readingOrder: map.readingOrder),
                               opensFile: opens.contains)
    }

    /// The book in the issue: page 546, the next chapter on page 556, in a file that runs on past it.
    @Test func manyChaptersInOneFile() {
        let book = map([("all.xhtml", 588)])
        let entries = [Entry(title: "Chapter 60", href: "all.xhtml", fragment: "c60", level: 0),
                       Entry(title: "Chapter 61", href: "all.xhtml", fragment: "c61", level: 0)]
        #expect(left(book, "all.xhtml", page(546, of: 588, ["c60": (530, true), "c61": (556, false)]), entries) == 9)
        // The next chapter's heading comes partway down page 556: that page is this chapter's last.
        #expect(left(book, "all.xhtml", page(546, of: 588, ["c60": (530, true), "c61": (556, true)]), entries) == 10)
        #expect(left(book, "all.xhtml", page(556, of: 588, ["c60": (530, true), "c61": (556, true)]), entries) == 0)
        #expect(left(book, "all.xhtml", page(556, of: 588, ["c60": (530, true), "c61": (556, false)]), entries) == 31)
    }

    @Test func aChapterOverSeveralFiles() {
        let book = map([("1.xhtml", 5), ("1b.xhtml", 4), ("2.xhtml", 6)])
        let entries = [Entry(title: "Chapter 1", href: "1.xhtml", fragment: nil, level: 0),
                       Entry(title: "Chapter 2", href: "2.xhtml", fragment: nil, level: 0)]
        #expect(left(book, "1.xhtml", page(2, of: 5), entries) == 6)
        #expect(left(book, "1b.xhtml", page(3, of: 4), entries) == 0)
        #expect(left(book, "2.xhtml", page(0, of: 6), entries) == 5)
    }

    @Test func aNextChapterInsideAnotherFileCountsOnlyWhereItOpensIt() {
        let book = map([("1.xhtml", 5), ("2.xhtml", 6)])
        let entries = [Entry(title: "Chapter 1", href: "1.xhtml", fragment: nil, level: 0),
                       Entry(title: "Chapter 2", href: "2.xhtml", fragment: "c2", level: 0)]
        #expect(left(book, "1.xhtml", page(1, of: 5), entries, opens: [1]) == 3)
        #expect(left(book, "1.xhtml", page(1, of: 5), entries) == nil, "the end of Chapter 1 may be some way into the next file")
    }

    @Test func aSpreadCountsThePagesAfterBoth() {
        let book = map([("1.xhtml", 8), ("2.xhtml", 5)], per: 2)
        let entries = [Entry(title: "Chapter 1", href: "1.xhtml", fragment: nil, level: 0),
                       Entry(title: "Chapter 2", href: "2.xhtml", fragment: nil, level: 0)]
        #expect(left(book, "1.xhtml", page(4, of: 8, per: 2), entries) == 2)
        #expect(left(book, "1.xhtml", page(6, of: 8, per: 2), entries) == 0)
        #expect(left(book, "2.xhtml", page(4, of: 6, per: 2), entries) == 0, "only the blank page is left")
        // The unfold's blank left page isn't one of the chapter's.
        #expect(left(book, "1.xhtml", page(0, of: 9, per: 2, verso: true), entries) == 7)
    }

    @Test func aChapterKeepsItsSectionsAndAPartEndsIt() {
        let book = map([("all.xhtml", 60)])
        let entries = [Entry(title: "VOLUME I", href: "all.xhtml", fragment: "v1", level: 0),
                       Entry(title: "CHAPTER I", href: "all.xhtml", fragment: "c1", level: 1),
                       Entry(title: "The letter", href: "all.xhtml", fragment: "s1", level: 2),
                       Entry(title: "CHAPTER II", href: "all.xhtml", fragment: "c2", level: 1),
                       Entry(title: "VOLUME II", href: "all.xhtml", fragment: "v2", level: 0)]
        let starts = ["v1": (0, false), "c1": (0, true), "s1": (6, false), "c2": (20, false), "v2": (40, false)]
        #expect(left(book, "all.xhtml", page(0, of: 60, starts), entries) == 19, "Chapter I begins under its volume's title")
        #expect(left(book, "all.xhtml", page(8, of: 60, starts), entries) == 11, "a section isn't the chapter's end")
        #expect(left(book, "all.xhtml", page(30, of: 60, starts), entries) == 9)
    }

    @Test func theLastChapterEndsWhereTheBackMatterBegins() {
        let book = map([("all.xhtml", 50)])
        let entries = [Entry(title: "Chapter 9", href: "all.xhtml", fragment: "c9", level: 0),
                       Entry(title: "THE FULL PROJECT GUTENBERG LICENSE", href: "all.xhtml", fragment: "pg", level: 0)]
        #expect(left(book, "all.xhtml", page(10, of: 50, ["c9": (0, false), "pg": (31, false)]), entries) == 20)
    }

    @Test func anUnknownEndSaysNothing() {
        let entries = [Entry(title: "Chapter 1", href: "1.xhtml", fragment: "c1", level: 0),
                       Entry(title: "Chapter 2", href: "3.xhtml", fragment: nil, level: 0)]
        var book = ScreenPageMap(book: "b", layout: layout(per: 1),
                                 readingOrder: ["0.xhtml", "1.xhtml", "2.xhtml", "3.xhtml", "4.xhtml"])
        book.record(href: "0.xhtml", columns: 2)
        book.record(href: "1.xhtml", columns: 5)
        let opening = ["c1": (0, false)]
        #expect(left(book, "1.xhtml", page(0, of: 5, opening), entries) == nil, "a file between isn't counted yet")
        book.record(href: "2.xhtml", columns: 3)
        #expect(left(book, "1.xhtml", page(0, of: 5, opening), entries) == 7)
        #expect(left(book, "1.xhtml", page(0, of: 5), entries) == nil, "the page has no such anchor")
        #expect(left(book, "0.xhtml", page(0, of: 2), entries) == nil, "before the first chapter")
        book.record(href: "3.xhtml", columns: 4)
        #expect(left(book, "3.xhtml", page(0, of: 4), entries) == nil, "nothing says whether the last file is still Chapter 2")
        #expect(left(book, "nowhere.xhtml", page(0, of: 4), entries) == nil)
    }

    @Test func withNoContentsAFileIsAChapter() {
        let book = map([("1.xhtml", 5), ("2.xhtml", 5)])
        #expect(left(book, "1.xhtml", page(2, of: 5), []) == 2)
    }

    @Test func anAnchorOpensItsFileOnlyWithNothingBeforeIt() {
        func opens(_ body: String) -> Bool {
            FragmentPlace.opensFile("c2", in: Data("<html><head><title>T</title></head><body>\(body)</body></html>".utf8))
        }
        #expect(opens(#"<div class="chapter"><h2><a id="c2"></a>Chapter 2</h2></div>"#))
        #expect(opens(#"<span class="pagenum">[Pg 41]</span><!-- end --><h2 id="c2">Chapter 2</h2>"#))
        #expect(!opens(#"<p>the last of Chapter 1</p><h2 id="c2">Chapter 2</h2>"#))
        #expect(!opens(#"<img src="plate.jpg"/><h2 id="c2">Chapter 2</h2>"#))
        #expect(!opens("<h2>Chapter 2</h2>"))
    }
}
