import Foundation

/// The book's table of contents, keyed for "which chapter is this page in?". The contents name chapters
/// the way the publisher meant; a heading scraped from the page can be a caption or a quotation.
public struct ContentsIndex: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var title: String
        /// The resource, without a fragment or leading slash.
        public var href: String
        /// The element id the entry points at, when it points inside the resource.
        public var fragment: String?
        public var level: Int

        public init(title: String, href: String, fragment: String?, level: Int) {
            self.title = title
            self.href = ContentsIndex.normalize(href)
            self.fragment = fragment.flatMap { $0.isEmpty ? nil : $0 }
            self.level = level
        }
    }

    public let entries: [Entry]
    let order: [String: Int]

    public init(entries: [Entry], readingOrder: [String]) {
        self.entries = entries
        var order: [String: Int] = [:]
        for (i, href) in readingOrder.enumerated() where order[Self.normalize(href)] == nil { order[Self.normalize(href)] = i }
        self.order = order
    }

    /// The anchors in `href` the contents point at, for the web view to look for above the first line.
    public func fragments(in href: String) -> [String] {
        let key = Self.normalize(href)
        return entries.filter { $0.href == key }.compactMap(\.fragment)
    }

    /// Whether an entry is `href` itself, not a spot in it.
    public func lists(_ href: String) -> Bool {
        let key = Self.normalize(href)
        return entries.contains { $0.href == key && $0.fragment == nil }
    }

    /// The chapter the page is in. `precedingFragment` is the last contents anchor at or above the
    /// first line on screen (nil when none of the file's anchors are above it).
    public func title(href: String, precedingFragment: String?) -> String? {
        let key = Self.normalize(href)
        if let fragment = precedingFragment, let entry = entries.last(where: { $0.href == key && $0.fragment == fragment }) {
            return entry.title
        }
        if let whole = entries.first(where: { $0.href == key && $0.fragment == nil }) {
            return whole.title
        }
        // Above the file's first chapter anchor: still in whatever chapter came before.
        guard let here = order[key] else { return nil }
        let before = entries.enumerated().filter { _, e in order[e.href].map { $0 < here } ?? false }
        guard let latestFile = before.map({ order[$0.element.href]! }).max() else { return nil }
        return before.last { order[$0.element.href] == latestFile }?.element.title
    }

    /// Whether two hrefs name the same resource (ignoring a leading slash, fragment and escaping).
    public static func sameResource(_ a: String, _ b: String) -> Bool { normalize(a) == normalize(b) }

    static func normalize(_ href: String) -> String {
        var s = href
        if let hash = s.firstIndex(of: "#") { s = String(s[..<hash]) }
        s = s.removingPercentEncoding ?? s
        return String(s.drop(while: { $0 == "/" }))
    }
}

/// Converts "this far into this resource" into "this far into the book" on Readium's scale, so a
/// place from another device compares fairly with ours.
public enum ReadingScale {
    /// `resourceStarts[i]` is the total progression where resource `i` begins.
    public static func totalProgression(resourceIndex: Int, progression: Double, resourceStarts: [Double]) -> Double? {
        guard resourceStarts.indices.contains(resourceIndex) else { return nil }
        let start = resourceStarts[resourceIndex]
        let end = resourceIndex + 1 < resourceStarts.count ? resourceStarts[resourceIndex + 1] : 1
        return start + min(1, max(0, progression)) * max(0, end - start)
    }
}

/// Titles as a shelf shows them: Gutenberg-style subtitles ("Frankenstein; or, The Modern
/// Prometheus") are the book's business, not the shelf's.
public enum BookTitle {
    public static func short(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let cut = trimmed.firstIndex(where: { $0 == ";" || $0 == ":" }) else { return trimmed }
        let head = trimmed[..<cut].trimmingCharacters(in: .whitespaces)
        // A one-letter main title ("Q: …") says too little on its own.
        return head.count >= 3 ? head : trimmed
    }
}

/// Where a `#fragment` starts inside its file. Readium spaces a book's positions by the bytes of each
/// file, so a chapter that begins partway through a file begins that fraction of the way through the
/// file's pages; several chapters sharing one file no longer share its first page.
public enum FragmentPlace {
    /// The fraction (0..<1) of `data` before the element whose `id` (or old-style `name`) is `fragment`.
    public static func fraction(of fragment: String, in data: Data) -> Double? {
        guard !fragment.isEmpty, !data.isEmpty else { return nil }
        for attribute in ["id", "name"] {
            for quote in ["\"", "'"] {
                guard let needle = "\(attribute)=\(quote)\(fragment)\(quote)".data(using: .utf8),
                      let found = data.range(of: needle) else { continue }
                // Back to the start of the element, so a heading's own tag counts as the chapter's.
                var start = found.lowerBound
                while start > data.startIndex, data[start] != UInt8(ascii: "<") { start -= 1 }
                return Double(start - data.startIndex) / Double(data.count)
            }
        }
        return nil
    }

    /// The one of a file's anchors that starts on the file's first page: the earliest, with nothing before it but what the
    /// book shows to be a chapter's opening (a label, a picture, a marked epigraph, a printed page's number). Nil when other
    /// words come first: they can be the end of the chapter before, and nothing says how many pages of it they are.
    public static func opener(of fragments: [String], in data: Data) -> String? {
        guard let first = fragments.compactMap({ id in fraction(of: id, in: data).map { (id, $0) } }).min(by: { $0.1 < $1.1 }) else { return nil }
        let end = data.startIndex + Int((first.1 * Double(data.count)).rounded())
        var before = data[data.startIndex..<end]
        if let body = before.range(of: Data("<body".utf8)) { before = before[body.lowerBound...] }
        // Past this there are more words than an opening has, whatever the markup.
        guard before.count < 200_000 else { return nil }
        return isOpening(String(decoding: before, as: UTF8.self)) ? first.0 : nil
    }

    /// Whether markup from a file's start up to an anchor is all a chapter's opening.
    static func isOpening(_ markup: String) -> Bool {
        var rest = markup.replacingOccurrences(of: #"(?s)<!--.*?-->"#, with: "", options: .regularExpression)
        // The anchor's own tag, cut short.
        if let cut = rest.range(of: #"<[^>]*$"#, options: .regularExpression) { rest.removeSubrange(cut) }
        if let box = rest.range(of: #"(?i)<(section|div|article)\b[^>]*(class="([^"]*\s)?chapter[\s"]|epub:type="([^"]*\s)?chapter[\s"]|role="doc-chapter")[^>]*>"#,
                                options: .regularExpression),
           words(String(rest[..<box.lowerBound])).isEmpty, isInside(String(rest[box])) { return true }
        func isInside(_ tag: String) -> Bool {
            guard let name = tag.dropFirst().split(whereSeparator: { !$0.isLetter }).first,
                  let box = rest.range(of: tag) else { return false }
            let after = String(rest[box.upperBound...])
            func count(_ pattern: String) -> Int {
                (try? NSRegularExpression(pattern: pattern))?.numberOfMatches(in: after, range: NSRange(after.startIndex..., in: after)) ?? 0
            }
            return count("(?i)</\(name)\\s*>") <= count("(?i)<\(name)\\b(?:[^>]*[^/>])?>")
        }
        for apart in [#"(?is)<(blockquote|header|hgroup|figure|figcaption|svg)\b.*?</\1\s*>"#,
                      #"(?is)<(\w+)\b[^>]*(class|epub:type)="[^"]*(epigraph|caption|pagenum|pageno|figcenter)[^"]*"[^>]*>.*?</\1\s*>"#] {
            rest = rest.replacingOccurrences(of: apart, with: "", options: .regularExpression)
        }
        // A heading is a label, whatever it says.
        rest = rest.replacingOccurrences(of: #"(?is)<h([1-6])\b.*?</h\1\s*>"#, with: "", options: .regularExpression)
        if words(rest).range(of: #"(?i)^\W*(this is the )?(end of|start: full license).{0,40}gutenberg"#, options: .regularExpression) != nil { return true }
        let blocks = rest.replacingOccurrences(of: #"(?i)</?(p|div|section|article|h[1-6]|li|ul|ol|table|tr|td|center|body)\b[^>]*>"#, with: "\u{1}", options: .regularExpression)
            .split(separator: "\u{1}").map { words(String($0)) }.filter { !$0.isEmpty }
        return blocks.count <= 3 && blocks.allSatisfy(isLabel)
    }

    private static func words(_ markup: String) -> String {
        markup.replacingOccurrences(of: #"<[^>]*>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"&#?\w+;"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)[\[({]\s*(pg|page|p)?\.?\s*\d+\s*[\])}]|\b(pg|page|p)\.?\s*\d+\b"#, with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// "Chapter 4", "IV", "PART ONE": the same as `ReaderJS.chapterStarts`' labels, without those only the layout shows.
    private static func isLabel(_ words: String) -> Bool {
        func matches(_ pattern: String) -> Bool { words.range(of: pattern, options: .regularExpression) != nil }
        guard words.count <= 80 else { return false }
        if matches(#"(?i)^((chapter|letter|book|part|volume|stave|canto)\s+(the\s+)?)?([ivxlcdm]+|\d+)\.?$"#) || matches(#"(?i)^chapter\b.{0,30}$"#) { return true }
        if matches(#"[.!?…,;:"”'’]$"#), matches(#"\p{Ll}"#) { return false }
        return matches(#"(?i)^(letter|book|part|volume|stave|canto)\b"#)
    }

    /// Where a Project Gutenberg licence starts, above the heading the contents point to.
    public static let licence = "pg-footer"

    /// Whether an element's `id` is `fragment`: Readium goes to a spot by its `id` alone, never by an old-style `name`.
    public static func isID(_ fragment: String, in data: Data) -> Bool {
        guard !fragment.isEmpty else { return false }
        return ["\"", "'"].contains { quote in
            var rest = data[...]
            while let found = rest.range(of: Data("id=\(quote)\(fragment)\(quote)".utf8)) {
                // Its own attribute, not the end of another's name (`data-id`).
                if found.lowerBound > data.startIndex, [0x20, 0x09, 0x0A, 0x0D].contains(data[found.lowerBound - 1]) { return true }
                rest = data[found.upperBound...]
            }
            return false
        }
    }

    /// The book's progression where the fragment starts, given its file's span of the book.
    public static func progression(fileStart: Double, fileEnd: Double, fraction: Double) -> Double {
        fileStart + max(0, min(1, fraction)) * max(0, fileEnd - fileStart)
    }
}
