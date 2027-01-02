import Foundation
import GatefoldCloud
import GatefoldCore
import ReadiumNavigator
import ReadiumShared
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// In a right-to-left book WebKit's scroll view counts its offset from the left, where the chapter ends, and Readium
/// counts from the right, where it starts. The screen read off the scroll view (`screenNow`) was off there, so a leave,
/// Back and a landing kept whatever place Readium named (anyhoo#869).
@MainActor @Suite(.serialized) struct RightToLeftScreenTests {
    @Test func aRightToLeftBooksScreenIsWhereReadiumCountsIt() async throws {
        let publication = try await BookOpener.shared.open(try RightToLeftBook.write())
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 466, height: 678)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }
        let app = AppModel(sync: FakeSyncService(), libraryRoot: URL.temporaryDirectory.appending(path: "rtl-\(UUID().uuidString)"))
        await app.library.merge([CloudBook(fastHash: "rtl", name: "rtl.epub", title: "Right to left")])
        let entry = try #require(app.library.book("rtl"))
        let model = ReaderModel(book: entry, publication: publication, app: app)
        let host = try #require(model.hostController)
        root.addChild(host)
        host.view.frame = root.view.bounds
        root.view.addSubview(host.view)
        host.didMove(toParent: root)
        defer {
            model.close()
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
        }
        // 2 min is only a hang guard, kept on the clock (gatefold#751).
        func until(_ done: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(120)
            while !done(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
        }
        try await until { model.pageReady }
        try #require(model.pageReady, "the reader finished opening its first page")
        try #require(host.navigator.settings.readingProgression == .rtl, "the book reads right to left")

        // The chapter's start is its first screen, not its last.
        try await until { host.screenNow() != nil }
        let first = try #require(host.screenNow(), "no screen is read in a right-to-left book")
        try #require(first.scrollWidth >= 20 * first.viewportWidth, "the chapter is at least 20 screens long, so a page is within the 0.05 below (\(first.scrollWidth) of \(first.viewportWidth) pt)")
        #expect(abs(first.scrollLeft) < 1, "the chapter's first page read as \(first.scrollLeft) pt into it")

        // Two turns on: the screen is where Readium says it is, and moves away from the start.
        // Each is on the screen before the next, as the app's Curl and Fade turns wait. Sent back to back, the second was
        // undone: the page's script stood two pages on, and the page then stayed on the first turn's (run 52197266587).
        for turn in 1...2 {
            try await until { !host.navigator.isNavigating }
            let taken = await host.navigator.goForward(options: .init(animated: false))
            try #require(taken, "Readium refused turn \(turn)")
            try await until { (host.screenNow()?.scrollLeft ?? 0) >= Double(turn) * first.viewportWidth - 1 }
        }
        let on = try #require(host.screenNow())
        #expect(abs(on.scrollLeft - 2 * on.viewportWidth) < 1, "two pages on read as \(on.scrollLeft) pt, a page being \(on.viewportWidth)")
        func agrees() -> Bool {
            ScreenPageGeometry.shows(progression: host.navigator.currentLocation?.locations.progression ?? -1, scrollWidth: on.scrollWidth,
                                     scrollLeft: on.scrollLeft, viewportWidth: on.viewportWidth)
        }
        try await until(agrees)
        let named = try #require(host.navigator.currentLocation)
        #expect(agrees(), "Readium names \(named.locations.progression ?? -1), the screen is \(on.scrollLeft / on.scrollWidth)")

        // Words are found where they are, not at the chapter's start: paragraph 60 of 120 like it is halfway in.
        let wordsFound = await host.progression(of: "60. كان الكتاب على الطاولة قرب النافذة وكانت")
        let words = try #require(wordsFound, "the page found none of paragraph 60's words")
        #expect(abs(words - 59.0 / 120) < 0.05, "paragraph 60 is found at \(words) of the chapter")

        // Readium's name a page behind: the place kept is the screen's.
        let behind = named.copy(locations: { $0.progression = 0 })
        let kept = try #require(model.placeAsShown(naming: behind), "a place off the screen was kept")
        #expect(abs((kept.locations.progression ?? -1) - on.scrollLeft / on.scrollWidth) < 0.001,
                "the place kept is \(kept.locations.progression ?? -1), the screen's \(on.scrollLeft / on.scrollWidth)")
        // A landing puts the scroll view on the page that holds its place.
        let target = named.copy(locations: { $0.progression = (4.5 * on.viewportWidth) / on.scrollWidth })
        let came = await host.bringScreen(to: target)
        #expect(came, "the scroll view never reached the landing's page")
        let landed = try #require(host.screenNow())
        #expect(abs(landed.scrollLeft - 4 * on.viewportWidth) < 1, "the landing's page read as \(landed.scrollLeft) pt, not \(4 * on.viewportWidth)")
    }
}

/// A one-chapter right-to-left book, synthetic, written as an EPUB with nothing compressed.
enum RightToLeftBook {
    /// `numbered`: a number after every other word, so each page's words are found on that page alone.
    static func write(numbered: Bool = false) throws -> URL {
        let words = "كان الكتاب على الطاولة قرب النافذة وكانت الصفحات تنتظر من يقرأها في هدوء المساء "
        var count = 1000
        func sentence() -> String {
            guard numbered else { return words }
            return words.split(separator: " ").enumerated().map { at, word in
                guard at.isMultiple(of: 2) else { return "\(word) " }
                count += 1
                return "\(word) \(count) "
            }.joined()
        }
        let chapter = (1...120).map { "<p>\($0). \((1...4).map { _ in sentence() }.joined())</p>" }.joined()
        return try write(chapter, language: "ar", title: "Right to left")
    }

    enum Page: String, CaseIterable { case fromItsRight, fromItsLeft, down, downWithAWideTable }

    /// The same in Traditional Chinese, which the reader sets in vertical text: columns from the right, scrolled sideways. Every word is
    /// numbered and spaced, so each is found in one place. Not `spaced`: no space, as Chinese is printed, but one wide one
    /// late in each paragraph. `page`: the way the chapter's own style sets it, over Readium's.
    static func writeVertical(spaced: Bool = true, page: Page = .fromItsRight) throws -> URL {
        var count = 1000
        guard spaced else {
            let chapter = (0..<20).map { _ in
                "<p>" + (0..<200).map { word in count += 1; return "窗邊之書\(count)" + (word == 190 ? "\u{3000}" : "") }.joined() + "</p>"
            }.joined()
            return try write(chapter, language: "zh-TW", title: "Vertical")
        }
        let chapter = (1...120).map { paragraph in
            "<p>\(paragraph). " + (1...40).map { _ in count += 1; return "窗邊之書\(count) " }.joined() + "</p>"
        }.joined()
        let mode = switch page {
        case .fromItsRight: ""
        case .fromItsLeft: "vertical-lr"
        case .down, .downWithAWideTable: "horizontal-tb"
        }
        let style = mode.isEmpty ? "" : "<style>html:root, html:root body { writing-mode: \(mode) !important; -webkit-writing-mode: \(mode) !important; }</style>"
        let table = page == .downWithAWideTable ? "<div style=\"width: 900px\">1</div>" : ""
        return try write(style + table + chapter, language: "zh-TW", title: "Vertical")
    }

    private static func write(_ chapter: String, language: String, title: String) throws -> URL {
        let files: [(String, String)] = [
            ("mimetype", "application/epub+zip"),
            ("META-INF/container.xml", """
            <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles>\
            <rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
            """),
            ("book.opf", """
            <?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">\
            <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">anyhoo-rtl</dc:identifier>\
            <dc:title>\(title)</dc:title><dc:language>\(language)</dc:language><meta property="dcterms:modified">2026-01-01T00:00:00Z</meta></metadata>\
            <manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>\
            <item id="c1" href="one.xhtml" media-type="application/xhtml+xml"/></manifest>\
            <spine page-progression-direction="rtl"><itemref idref="c1"/></spine></package>
            """),
            ("nav.xhtml", page(language, "<nav epub:type=\"toc\"><ol><li><a href=\"one.xhtml\">One</a></li></ol></nav>")),
            ("one.xhtml", page(language, chapter)),
        ]
        let url = URL.temporaryDirectory.appending(path: "rtl-\(UUID().uuidString).epub")
        try stored(files.map { ($0.0, Data($0.1.utf8)) }).write(to: url)
        return url
    }

    private static func page(_ language: String, _ body: String) -> String {
        """
        <?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" \
        xml:lang="\(language)" lang="\(language)"><head><title>One</title></head><body>\(body)</body></html>
        """
    }

    /// A ZIP with every file stored as it is.
    static func stored(_ files: [(name: String, data: Data)]) -> Data {
        var out = Data(), directory = Data()
        func put16(_ v: Int, _ d: inout Data) { d.append(contentsOf: [UInt8(v & 0xff), UInt8(v >> 8 & 0xff)]) }
        func put32(_ v: Int, _ d: inout Data) { put16(v & 0xffff, &d); put16(v >> 16 & 0xffff, &d) }
        for file in files {
            let name = Data(file.name.utf8), at = out.count
            var fields = Data()
            // Version, flags (UTF-8 names), method (stored), time, date, checksum, sizes, name's length, no extra.
            for v in [20, 0x800, 0, 0, 0x21] { put16(v, &fields) }
            put32(Int(crc32(file.data)), &fields)
            put32(file.data.count, &fields)
            put32(file.data.count, &fields)
            put16(name.count, &fields)
            put16(0, &fields)
            put32(0x0403_4b50, &out)
            out.append(fields)
            out.append(name)
            out.append(file.data)
            put32(0x0201_4b50, &directory)
            put16(20, &directory)
            directory.append(fields)
            // No comment, disk 0, no attributes, and where the file starts.
            for _ in 0..<3 { put16(0, &directory) }
            put32(0, &directory)
            put32(at, &directory)
            directory.append(name)
        }
        let start = out.count
        out.append(directory)
        put32(0x0605_4b50, &out)
        for v in [0, 0, files.count, files.count] { put16(v, &out) }
        put32(directory.count, &out)
        put32(start, &out)
        put16(0, &out)
        return out
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xffff_ffff
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = crc & 1 == 1 ? crc >> 1 ^ 0xedb8_8320 : crc >> 1 }
        }
        return ~crc
    }
}
