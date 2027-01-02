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
    /// comes before are above it there; `early`: the same for the earliest it can start.
    private func page(_ column: Int, of columns: Int, per: Int = 1, verso: Bool = false,
                      _ starts: [String: (Int, Bool)] = [:], early: [String: (Int, Bool)] = [:]) -> ScreenPageGeometry {
        func after(_ at: Int, _ partway: Bool) -> Double? { at == 0 && !partway ? nil : Double(partway ? at : at - 1) * Self.width + 30 }
        var measured: [String: Start] = [:]
        for (id, (at, partway)) in starts {
            let first = early[id]
            measured[id] = Start(at: Double(at) * Self.width + 40, after: after(at, partway),
                                 earliest: first.map { Double($0.0) * Self.width + 35 }, afterEarliest: first.flatMap { after($0.0, $0.1) })
        }
        return ScreenPageGeometry(scrollWidth: Double(columns) * Self.width, scrollLeft: Double(column) * Self.width,
                                  viewportWidth: Double(per) * Self.width, columnsPerScreen: per, verso: verso, starts: measured)
    }

    private func left(_ map: ScreenPageMap, _ href: String, _ geometry: ScreenPageGeometry, _ entries: [Entry], opens: Set<Int>? = []) -> Int? {
        map.pagesLeftInChapter(href: href, geometry: geometry, contents: ContentsIndex(entries: entries, readingOrder: map.readingOrder),
                               opensFile: { opens?.contains($0) })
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

    @Test func aFileOpensOnTheChapterWhoseOpeningIsAllThatComesFirst() {
        func opener(_ body: String, _ ids: [String] = ["c2"]) -> String? {
            FragmentPlace.opener(of: ids, in: Data("<html><head><title>a title</title></head><body>\(body)</body></html>".utf8))
        }
        #expect(opener(#"<div class="chapter"><h2><a id="c2"></a>Chapter 2</h2></div>"#) == "c2")
        #expect(opener(#"<span class="pagenum">[Pg 41]</span><!-- end --><h2 id="c2">Chapter 2</h2>"#) == "c2")
        #expect(opener(#"<span class="pagenum">p. 41</span><h2 id="c2">Chapter 2</h2>"#) == "c2")
        #expect(opener(#"<p>CHAPTER II</p><h2 id="c2">The Storm</h2>"#) == "c2")
        #expect(opener(#"<p>chapter two</p><h2 id="c2">The Storm</h2>"#) == "c2")
        #expect(opener("<blockquote><p>\(String(repeating: "all the world&rsquo;s a stage. ", count: 30))</p></blockquote><h2 id=\"c2\">The Storm</h2>") == nil, "a letter that ends Chapter 1, or an epigraph")
        #expect(opener(#"<blockquote class="epigraph"><p>all the world&rsquo;s a stage.</p></blockquote><h2 id="c2">The Storm</h2>"#) == "c2")
        #expect(opener(#"<p class="epigraph">all the world&rsquo;s a stage.</p><h2 id="c2">The Storm</h2>"#) == "c2")
        #expect(opener(#"<div class="chapter"><p>all the world&rsquo;s a stage.</p><h2 id="c2">The Storm</h2></div>"#) == "c2")
        #expect(opener(#"<div class="chapter"><p>and so he died.</p></div><h2 id="c2">The Storm</h2>"#) == nil, "that box is Chapter 1's")
        #expect(opener(#"<p>&ldquo;All the world&rsquo;s a stage.&rdquo;</p><h2 id="c2">The Storm</h2>"#) == nil, "an epigraph, or Chapter 1's last words")
        #expect(opener("<p>AND SO HE DIED</p><h2 id=\"c2\">Chapter 2</h2>") == nil)
        #expect(opener(#"<footer id="pg-footer"><div>*** END OF THE PROJECT GUTENBERG EBOOK EMMA ***</div>"#, ["pg-footer"]) == "pg-footer")
        #expect(opener(#"<p>End of Project Gutenberg's Emma, by Jane Austen</p><h2 id="pg">LICENSE</h2>"#, ["pg"]) == "pg")
        #expect(opener(#"<img src="plate.jpg" alt=""/><h2 id="c2">Chapter 2</h2>"#) == "c2")
        #expect(opener(#"<p>and so he died.</p><h2 id="c2">Chapter 2</h2>"#) == nil, "the end of Chapter 1's last sentence")
        #expect(opener("<p>\(String(repeating: "The last of Chapter 1. ", count: 30))</p><h2 id=\"c2\">Chapter 2</h2>") == nil)
        #expect(opener("<h2>Chapter 2</h2>") == nil, "no such anchor")
        #expect(opener(#"<h2 id="c2">2</h2><p>Words.</p><h2 id="c3">3</h2>"#, ["c3", "c2"]) == "c2", "only the first of them opens it")
    }

    /// Words above a chapter's title that can be the last chapter's end or this one's opening: a count shows only where it is
    /// the same either way.
    @Test func wordsThatCanBeEitherChaptersSayNothing() {
        let book = map([("1.xhtml", 5), ("2.xhtml", 9)])
        let entries = [Entry(title: "Chapter 1", href: "1.xhtml", fragment: "c1", level: 0),
                       Entry(title: "Chapter 2", href: "2.xhtml", fragment: "c2", level: 0),
                       Entry(title: "Chapter 3", href: "2.xhtml", fragment: "c3", level: 0)]
        func at(_ columns: ClosedRange<Int>, _ early: [String: (Int, Bool)]) -> [Int?] {
            columns.map { left(book, "2.xhtml", page($0, of: 9, ["c2": (1, false), "c3": (6, false)], early: early), entries, opens: [0]) }
        }
        #expect(at(0...1, ["c2": (0, false)]) == [nil, 4], "a page of them at the top of the file")
        #expect(at(0...1, [:]) == [0, 4], "a page of prose: Chapter 1's last")
        #expect(at(3...8, ["c3": (5, false)]) == [nil, nil, nil, 2, 1, 0], "a page of them inside it")
        #expect(at(3...8, ["c3": (5, true)]) == [2, 1, 0, 2, 1, 0], "on Chapter 2's last page, whosever they are")
    }

    /// The contents point at a file, then at an anchor in it.
    @Test func aShortChapterThatOpensAFileIsCountedToTheNextOneInIt() {
        let book = map([("1.xhtml", 9)])
        let short = [Entry(title: "Chapter 1", href: "1.xhtml", fragment: nil, level: 0),
                     Entry(title: "Chapter 2", href: "1.xhtml", fragment: "c2", level: 0)]
        #expect(left(book, "1.xhtml", page(0, of: 9, ["c2": (0, true)]), short) == 0, "Chapter 1 ends on the page it starts on")
        #expect(left(book, "1.xhtml", page(0, of: 9, ["c2": (2, false)]), short) == 1)
        #expect(left(book, "1.xhtml", page(3, of: 9, ["c2": (2, false)]), short) == 5)
        // A part's title right above its first chapter is that chapter's page.
        let part = [Entry(title: "VOLUME I", href: "1.xhtml", fragment: nil, level: 0),
                    Entry(title: "CHAPTER I", href: "1.xhtml", fragment: "c1", level: 0),
                    Entry(title: "CHAPTER II", href: "1.xhtml", fragment: "c2", level: 0)]
        #expect(left(book, "1.xhtml", page(0, of: 9, ["c1": (0, true), "c2": (5, false)]), part) == 4)
    }

    @Test func nothingIsSaidUntilTheFilesHaveBeenRead() {
        let book = map([("1.xhtml", 5), ("2.xhtml", 9)])
        let entries = [Entry(title: "Chapter 1", href: "1.xhtml", fragment: "c1", level: 0),
                       Entry(title: "Chapter 2", href: "2.xhtml", fragment: "c2", level: 0)]
        let opening = page(0, of: 5, ["c1": (0, false)])
        #expect(left(book, "1.xhtml", opening, entries, opens: nil) == nil)
        #expect(left(book, "1.xhtml", opening, entries, opens: [0, 1]) == 4)
    }

    /// Pages left on the first page of each entry of a book in one file, ten pages to an entry.
    private func leftAtEach(_ levels: [(String, Int)]) -> [Int?] {
        let entries = levels.enumerated().map { Entry(title: $1.0, href: "all.xhtml", fragment: "e\($0)", level: $1.1) }
        let starts = Dictionary(uniqueKeysWithValues: entries.indices.map { ("e\($0)", ($0 * 10, false)) })
        let book = map([("all.xhtml", entries.count * 10)])
        return entries.indices.map { left(book, "all.xhtml", page($0 * 10, of: entries.count * 10, starts), entries) }
    }

    @Test func aPartOrTheBookIsNoChapter() {
        #expect(leftAtEach([("The Sea", 0), ("Chapter 1", 1), ("Chapter 2", 1), ("The Land", 0), ("Chapter 3", 1)]) == [nil, 9, 9, nil, 9])
        #expect(leftAtEach([("I", 0), ("Chapter 1", 1), ("Chapter 2", 1), ("II", 0), ("Chapter 3", 1)]) == [nil, 9, 9, nil, 9])
        #expect(leftAtEach([("The Sea", 0), ("Chapter I The Storm", 1), ("Chapter II The Calm", 1), ("The Land", 0)]) == [nil, 9, 9, 9])
        #expect(leftAtEach([("The Sea", 0), ("Interlude", 1), ("Chapter 1", 1), ("The Land", 0)]) == [nil, 9, 9, 9])
        #expect(leftAtEach([("The Sea", 0), ("Chapter 1: The Storm", 1), ("Chapter 2: The Calm", 1), ("The Land", 0)]) == [nil, 9, 9, 9])
        #expect(leftAtEach([("The Sea", 0), ("Interlude", 1), ("Chapter Twenty-One", 1), ("The Land", 0), ("Interlude", 1), ("Chapter Twenty Two", 1)])
            == [nil, 9, 9, nil, 9, 9])
        // One entry over all the others is the book.
        #expect(leftAtEach([("1984", 0), ("The Storm", 1), ("The Calm", 1), ("Home", 1)]) == [nil, 9, 9, 9])
    }

    /// Plain titles in one file: Morning can be a chapter of a part called The Storm, or its first section.
    @Test func titlesThatCanBeEitherSayOnlyWhatIsTrueOfBoth() {
        #expect(leftAtEach([("The Storm", 0), ("Morning", 1), ("Evening", 1), ("The Calm", 0), ("Noon", 1), ("Home", 0)])
            == [nil, nil, 9, nil, 9, 9])
    }

    /// Titles that only sound like a part's or a chapter's. Typed, or a busy machine's compiler gives up on the list.
    private static let soundAlikes: [(String, [String], String)] = [
        ("The Storm", ["1", "2", "3"], "The Calm"),
        ("The Storm", ["I Go Home", "I Stay"], "The Calm"),
        ("The Storm", ["Letter from Jane", "Her Answer"], "The Calm"),
        ("1. The Storm", ["Part 1", "Part 2"], "2. The Calm"),
        ("Getting Started", ["Installing", "First Steps"], "Going On"),
        ("Book of Sand", ["Morning", "Evening"], "Home"),
        ("3. Cells", ["Cell Walls", "The Nucleus", "Chapter Summary"], "4. Tissues"),
        ("3. Cells", ["Cell Walls", "Chapter 3 Summary", "Chapter 3 Quiz"], "4. Tissues"),
        ("3. Cells", ["Cell Walls", "Chapter 3 Assessment", "Chapter 3: Wrap-Up"], "4. Tissues"),
        ("3. Cells", ["Cell Walls", "Chapter 3 Summary", "Chapter 4 Preview"], "4. Tissues"),
        ("3. Cells", ["Cell Walls", "Chapter 3 at a Glance", "Chapter 4 Sneak Peek"], "4. Tissues"),
        ("4. Midterm Review", ["Chapter 1 Review", "Chapter 2 Problems"], "5. Tissues"),
        ("20. Cells", ["Cell Walls", "Chapter Twenty Assessment"], "21. Tissues"),
        ("4. Midterm Review", ["Chapter 1 Review", "Chapter 2 Review", "Chapter 3 Review"], "5. Tissues"),
        ("The Storm", ["Letter I Never Sent", "Her Answer"], "The Calm"),
        ("3. Cells", ["Chapter 3 Key Takeaways", "Chapter 4 Sneak Peek"], "4. Tissues"),
        ("3. The Affair", ["Morning", "Letter 1", "Evening"], "4. Home"),
        ("3. The Odyssey", ["Book 1", "Book 2"], "4. The Aeneid"),
        ("Introduction to Biology", ["Chapter 1: Cells", "Chapter 2: Genes"], "Ecology"),
        ("CHAPTER I", ["CHAPTER II", "CHAPTER III"], "Notes"),
        ("Introduction to Biology", ["1. Cells", "2. Genes"], "Ecology"),
        ("Introduction à la biologie", ["Chapitre 1", "Chapitre 2"], "Écologie"),
        ("Letter 1", ["Letter 2", "Letter 3"], "Chapter 1"),
    ]
    @Test(arguments: soundAlikes)
    func aTitleThatOnlySoundsLikeOneSaysNothing(title: String, under: [String], next: String) {
        #expect(leftAtEach([(title, 0)] + under.map { ($0, 1) } + [(next, 0)]) == [Int?](repeating: nil, count: under.count) + [9, 9])
    }

    @Test func aChapterKeepsPiecesWithItsOwnNumber() {
        #expect(leftAtEach([("Chapter 3", 0), ("Cell Walls", 1), ("Chapter 3 Summary", 1), ("Chapter 4", 0)]) == [29, 19, 9, 9])
        #expect(leftAtEach([("Introduction", 0), ("Aims", 1), ("Scope", 1), ("Chapter 1", 0)]) == [29, 19, 9, 9])
    }

    @Test func numberedSectionsBesideTheirChapterDontEndIt() {
        #expect(leftAtEach([("Chapter 1", 0), ("Section 1.1", 0), ("Section 1.2", 0), ("Chapter 2", 0)]) == [nil, nil, 9, 9])
        #expect(leftAtEach([("Chapter 1", 0), ("1.1 Walls", 0), ("1.2 Nucleus", 0), ("Chapter 2", 0)]) == [nil, nil, 9, 9])
    }

    @Test func aListOfIllustrationsDoesntEndAChapter() {
        let book = map([("all.xhtml", 60)])
        let titles = [("Part One", 0, 0), ("Chapter 1", 1, 10), ("Chapter 2", 1, 30), ("Illustrations", 0, 50), ("Plate 1", 1, 20), ("Plate 2", 1, 40)]
        let entries = titles.map { Entry(title: $0.0, href: "all.xhtml", fragment: $0.0, level: $0.1) }
        let starts = Dictionary(uniqueKeysWithValues: titles.map { ($0.0, ($0.2, false)) })
        #expect(left(book, "all.xhtml", page(10, of: 60, starts), entries) == nil)
    }

    @Test func aTitleAboveAChapterOnItsPageCanBeAPartInAnyLanguage() {
        let book = map([("1.xhtml", 9)])
        let entries = [("Erster Teil", "t"), ("Kapitel 1", "k1"), ("Kapitel 2", "k2")].map { Entry(title: $0.0, href: "1.xhtml", fragment: $0.1, level: 0) }
        let starts = ["t": (0, false), "k1": (0, true), "k2": (5, false)]
        #expect(left(book, "1.xhtml", page(0, of: 9, starts), entries) == nil)
        #expect(left(book, "1.xhtml", page(1, of: 9, starts), entries) == 3)
        let underTheBooksTitle = ["t": (0, true), "k1": (0, true), "k2": (5, false)]
        #expect(left(book, "1.xhtml", page(0, of: 9, underTheBooksTitle), entries) == nil)
    }

    @Test func theBooksTitleAfterItsCoverIsNoChapterForSure() {
        #expect(leftAtEach([("Cover", 0), ("Emma", 0), ("The Storm", 1), ("The Calm", 1)]) == [9, nil, nil, 9])
    }

    /// How many sections a chapter has says nothing about what it is.
    @Test(arguments: [2, 9, 20]) func theNumberOfEntriesUnderATitleNeverMatters(count: Int) {
        let under = (1...count).map { ("Scene \($0)", 1) }
        let one = leftAtEach([("Chapter 1", 0)] + under + [("Chapter 2", 0)])
        #expect(one.first == count * 10 + 9)
        #expect(one[1] == count * 10 - 1, "a section is a page of its chapter")
        let part = leftAtEach([("PART ONE", 0)] + under + [("PART TWO", 0), ("Home", 1)])
        #expect(Array(part.dropLast(2)) == [Int?.none] + [Int?](repeating: 9, count: count))
        let either = leftAtEach([("The Storm", 0)] + under + [("The Calm", 0)])
        #expect(Array(either.dropLast()) == [Int?](repeating: nil, count: count) + [9])

        // One file to a chapter with its scenes, or to a part with its chapters: the same contents, so the same answer.
        let book = map([("storm.xhtml", count * 10 + 10), ("calm.xhtml", 10)])
        let entries = [Entry(title: "The Storm", href: "storm.xhtml", fragment: nil, level: 0)]
            + (1...count).map { Entry(title: "Scene \($0)", href: "storm.xhtml", fragment: "s\($0)", level: 1) }
            + [Entry(title: "The Calm", href: "calm.xhtml", fragment: nil, level: 0)]
        let starts = Dictionary(uniqueKeysWithValues: (1...count).map { ("s\($0)", ($0 * 10, false)) })
        let inFile = (0...count).map { left(book, "storm.xhtml", page($0 * 10, of: count * 10 + 10, starts), entries) }
        #expect(inFile == [Int?](repeating: nil, count: count) + [9])
    }
}
