import CoreGraphics
import Foundation

/// A fixed-layout book of eight pages, made here and never in the app: each page is one picture-like page of 600 x 800
/// (`rendition:layout` pre-paginated) with its number large on a dark plate, a line of words, and a paper of its own
/// colour, so a screenshot says which pages are on screen, on which side and how large, whatever the reader itself
/// reports. Held sideways the pages pair up: 1 alone, then 2-3, 4-5, 6-7, and 8 alone.
enum FixedLayoutBook {
    static let title = "Eight Painted Pages"
    static let pages = 8

    /// Each page's paper, far enough apart to tell in a screenshot.
    static let papers: [(red: Int, green: Int, blue: Int)] = [
        (225, 70, 60), (240, 150, 40), (235, 215, 70), (90, 185, 90),
        (60, 185, 200), (70, 110, 225), (150, 85, 205), (230, 125, 185),
    ]
    static let numerals = ["One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight"]
    static let lines = [
        "A red door at the end of the lane.", "An orange cat asleep on the wall.",
        "A yellow kite above the chimneys.", "A green boat tied to the jetty.",
        "A teal lamp in the harbour window.", "A blue bicycle leaning on a gate.",
        "A purple hat left on the bench.", "A pink cloud going home to bed.",
    ]

    /// The pages Contents lists: 3 and 5 are right-hand pages.
    static let listed = [1, 3, 5, 6, 8]
    static func contentsTitle(_ page: Int) -> String { "Picture \(numerals[page - 1])" }

    /// The pages on screen together with `page`, left to right.
    static func spread(of page: Int) -> [Int] {
        page == 1 || page == pages ? [page] : page % 2 == 0 ? [page, page + 1] : [page - 1, page]
    }

    /// `rightToLeft`: a book read as manga is, page 2 on the right of page 3.
    static func epub(rightToLeft: Bool = false) -> Data {
        var files: [(name: String, text: String)] = [
            ("mimetype", "application/epub+zip"),
            ("META-INF/container.xml", """
            <?xml version="1.0" encoding="UTF-8"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles>
            <rootfile full-path="OEBPS/book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
            """),
        ]
        let numbers = 1...pages
        let items = numbers.map { #"<item id="p\#($0)" href="page\#($0).xhtml" media-type="application/xhtml+xml"/>"# }
        // Page 1 is a cover: it names no side, as many covers don't.
        let spine = numbers.map { n in
            n == 1 ? #"<itemref idref="p1"/>"#
                : #"<itemref idref="p\#(n)" properties="page-spread-\#((n % 2 == 0) != rightToLeft ? "left" : "right")"/>"#
        }
        files.append(("OEBPS/book.opf", """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id" prefix="rendition: http://www.idpf.org/vocab/rendition/#">
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
        <dc:identifier id="id">urn:uuid:5b0f1c1e-7a55-4a75-9d75-000000000075</dc:identifier>
        <dc:title>\(title)</dc:title><dc:creator>Anyhoo's own tests</dc:creator><dc:language>en</dc:language>
        <meta property="dcterms:modified">2026-12-26T00:00:00Z</meta>
        <meta property="rendition:layout">pre-paginated</meta>
        <meta property="rendition:orientation">auto</meta>
        <meta property="rendition:spread">landscape</meta>
        </metadata>
        <manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
        \(items.joined(separator: "\n"))</manifest>
        <spine page-progression-direction="\(rightToLeft ? "rtl" : "ltr")">\(spine.joined(separator: "\n"))</spine></package>
        """))
        files.append(("OEBPS/nav.xhtml", """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Contents</title></head>
        <body><nav epub:type="toc"><ol>
        \(listed.map { #"<li><a href="page\#($0).xhtml">\#(contentsTitle($0))</a></li>"# }.joined(separator: "\n"))
        </ol></nav></body></html>
        """))
        for n in numbers {
            let paper = papers[n - 1]
            files.append(("OEBPS/page\(n).xhtml", """
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Page \(n)</title>
            <meta name="viewport" content="width=600, height=800"/>
            <style>
            html, body { margin: 0; width: 600px; height: 800px; background: rgb(\(paper.red), \(paper.green), \(paper.blue)); }
            .plate { position: absolute; left: 180px; top: 240px; width: 240px; height: 240px; background: #10101c;
              color: #fff; font: bold 180px/240px Helvetica, sans-serif; text-align: center; }
            p { position: absolute; left: 40px; top: 580px; width: 520px; margin: 0; color: #fff;
              font: 28px/36px Helvetica, sans-serif; text-align: center; }
            </style></head>
            <body><div class="plate">\(n)</div><p id="words">\(lines[n - 1])</p></body></html>
            """))
        }
        return zip(files)
    }

    /// A zip with nothing compressed, which is all an EPUB needs.
    private static func zip(_ files: [(name: String, text: String)]) -> Data {
        var out = Data(), directory = Data()
        func put16(_ v: Int, _ to: inout Data) { to.append(contentsOf: [UInt8(v & 0xff), UInt8(v >> 8 & 0xff)]) }
        func put32(_ v: Int, _ to: inout Data) { put16(v & 0xffff, &to); put16(v >> 16 & 0xffff, &to) }
        for file in files {
            let name = Data(file.name.utf8), bytes = Data(file.text.utf8), at = out.count
            // Version, flags, method (stored), time, date (1 January 2026), checksum, sizes, name, no extra field.
            var fields = Data()
            for v in [20, 0, 0, 0, (2026 - 1980) << 9 | 1 << 5 | 1] { put16(v, &fields) }
            put32(Int(crc32(bytes)), &fields)
            put32(bytes.count, &fields)
            put32(bytes.count, &fields)
            put16(name.count, &fields)
            put16(0, &fields)
            put32(0x0403_4b50, &out)
            out += fields + name + bytes
            put32(0x0201_4b50, &directory)
            put16(20, &directory)
            directory += fields
            for _ in 0..<3 { put16(0, &directory) } // comment, disk, internal attributes
            put32(0, &directory)
            put32(at, &directory)
            directory += name
        }
        let start = out.count
        out += directory
        put32(0x0605_4b50, &out)
        for v in [0, 0, files.count, files.count] { put16(v, &out) }
        put32(directory.count, &out)
        put32(start, &out)
        put16(0, &out)
        return out
    }

    private static func crc32(_ data: Data) -> UInt32 {
        ~data.reduce(~UInt32(0)) { sum, byte in
            (0..<8).reduce(sum ^ UInt32(byte)) { s, _ in s & 1 == 1 ? s >> 1 ^ 0xedb8_8320 : s >> 1 }
        }
    }
}
