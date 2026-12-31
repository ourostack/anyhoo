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
        try await withReader(language: "ar", direction: "rtl") { model, host in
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

        let cases: [(language: String?, direction: String?, progression: ReadiumShared.ReadingProgression, vertical: Bool)] = [
            ("ja", "rtl", .rtl, true),
            ("ja-JP", "rtl", .rtl, true),
            ("ko-KR", "rtl", .rtl, true),
            ("zh", "rtl", .rtl, true),
            ("zh-Hant", nil, .rtl, true),
            ("ja", "ltr", .ltr, false),
            ("zh-Hant", "ltr", .ltr, false),
            ("ja", nil, .ltr, false),
            (nil, nil, .ltr, false),
            (nil, "rtl", .rtl, false),
        ]
        for testCase in cases {
            try await withReader(language: testCase.language, direction: testCase.direction, paragraphs: 8) { model, host in
                let deadline = ContinuousClock.now + .seconds(120)
                while !model.pageReady, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
                try #require(model.pageReady, "the reader finished opening its first page")
                #expect(model.publication.metadata.language?.code.bcp47 == testCase.language)
                let metadataProgression: ReadiumShared.ReadingProgression = testCase.direction == "rtl" ? .rtl
                    : testCase.direction == "ltr" ? .ltr : .auto
                #expect(model.publication.metadata.readingProgression == metadataProgression)
                #expect(host.navigator.settings.readingProgression == testCase.progression)
                #expect(host.navigator.settings.verticalText == testCase.vertical)
                #expect(host.navigator.settings.scroll == testCase.vertical)
                #expect(model.pageTurn == (testCase.vertical ? .scroll : model.preferences.effectivePageTurn(reduceMotion: model.reduceMotion)))
                #expect((model.screenLayout == nil) == testCase.vertical)
                if testCase.language == nil, testCase.direction == nil {
                    #expect(host.navigator.settings.language == Language(code: .bcp47("en")))
                    #expect(host.navigator.settings.hyphens == true)
                }
            }
        }
    }

    private func withReader(language: String?, direction: String?,
                            paragraphs: Int = 120,
                            check: @MainActor (ReaderModel, ReaderHostController) async throws -> Void) async throws {
        let publication = try await BookOpener.shared.open(try RightToLeftBook.write(language: language, direction: direction, paragraphs: paragraphs))
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 466, height: 678)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }
        let app = AppModel(sync: FakeSyncService(), libraryRoot: URL.temporaryDirectory.appending(path: "rtl-\(UUID().uuidString)"))
        let id = UUID().uuidString
        await app.library.merge([CloudBook(fastHash: id, name: "rtl.epub", title: "Right to left")])
        let entry = try #require(app.library.book(id))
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
        try await check(model, host)
    }
}

/// A synthetic one-chapter book, written as an EPUB with nothing compressed.
enum RightToLeftBook {
    static func write(language: String? = "ar", direction: String? = "rtl", paragraphs: Int = 120) throws -> URL {
        let words = "كان الكتاب على الطاولة قرب النافذة وكانت الصفحات تنتظر من يقرأها في هدوء المساء "
        let text = language == nil ? "Extraordinarily incomprehensible words should be hyphenated at the narrow page width. " : words
        let chapter = (1...paragraphs).map { "<p>\($0). \(String(repeating: text, count: 4))</p>" }.joined()
        let languageMetadata = language.map { "<dc:language>\($0)</dc:language>" } ?? ""
        let progression = direction.map { " page-progression-direction=\"\($0)\"" } ?? ""
        let files: [(String, String)] = [
            ("mimetype", "application/epub+zip"),
            ("META-INF/container.xml", """
            <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles>\
            <rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
            """),
            ("book.opf", """
            <?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">\
            <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">anyhoo-rtl</dc:identifier>\
            <dc:title>Right to left</dc:title>\(languageMetadata)<meta property="dcterms:modified">2026-01-01T00:00:00Z</meta></metadata>\
            <manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>\
            <item id="c1" href="one.xhtml" media-type="application/xhtml+xml"/></manifest>\
            <spine\(progression)><itemref idref="c1"/></spine></package>
            """),
            ("nav.xhtml", page("<nav epub:type=\"toc\"><ol><li><a href=\"one.xhtml\">One</a></li></ol></nav>")),
            ("one.xhtml", page(chapter, language: language)),
        ]
        let url = URL.temporaryDirectory.appending(path: "rtl-\(UUID().uuidString).epub")
        try stored(files.map { ($0.0, Data($0.1.utf8)) }).write(to: url)
        return url
    }

    private static func page(_ body: String, language: String? = nil) -> String {
        let languageAttributes = language.map { " xml:lang=\"\($0)\" lang=\"\($0)\"" } ?? ""
        return """
        <?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" \
        \(languageAttributes)><head><title>One</title></head><body>\(body)</body></html>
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
