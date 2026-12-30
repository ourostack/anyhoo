import Foundation

/// "9 pages left in chapter": counted to where the contents say the next chapter starts. A file can hold many chapters,
/// and a chapter many files, so a file's end says nothing about a chapter's (anyhoo#1712).
extension ScreenPageMap {
    /// The chapter's pages after the screen in view (a blank page not counted); nil when they aren't known, or when the
    /// contents put the page before the first chapter.
    ///
    /// - Parameters:
    ///   - contents: the book's contents, with the back matter as an entry of its own.
    ///   - opensFile: whether the entry at an index in `contents`, one inside a file, starts on that file's first page
    ///     (`FragmentPlace.opener`); nil while the files haven't been read.
    public func pagesLeftInChapter(href: String, geometry: ScreenPageGeometry, contents: ContentsIndex,
                                   opensFile: (Int) -> Bool?) -> Int? {
        guard let counted = columns[href] else { return nil }
        let per = layout.columnsPerScreen
        let blank = geometry.verso ? 1 : 0
        let first = geometry.column / per * per
        let lastShown = first + per - 1
        // The page with the screen's first words: the right one beside the unfold's blank page.
        let top = max(first, blank)
        // A column started at his sentence lays the file out a little longer; the columns laid out now are its pages.
        let fileEnd = geometry.pinned ? geometry.columns - 1 : counted - 1 + blank
        let restOfFile = max(0, fileEnd - lastShown)

        let entries = contents.entries
        // With no contents, a file is all there is to call a chapter.
        guard !entries.isEmpty else { return restOfFile }
        let here = ContentsIndex.normalize(href)
        guard let file = contents.order[here] else { return nil }

        var starts: [(entry: Int, start: ScreenPageGeometry.ChapterStart)] = []
        for (i, entry) in entries.enumerated() where entry.href == here {
            var opens = true
            if entry.fragment != nil {
                guard let known = opensFile(i) else { return nil }
                opens = known
            }
            if opens { starts.append((i, .init(column: blank, isPartway: false))); continue }
            // An anchor the page doesn't have starts a chapter nobody can say where.
            guard let start = entry.fragment.flatMap({ geometry.starts[$0] }) else { return nil }
            starts.append((i, start))
        }
        starts.sort { ($0.start.column, $0.entry) < ($1.start.column, $1.entry) }

        // The chapter the screen's first words are in. One that starts partway down the page has the last chapter's words
        // above it, unless they are its own part's title ("VOLUME I", then "CHAPTER I").
        var current: Int?
        var opensPage = false
        for (k, (entry, start)) in starts.enumerated() {
            guard start.column <= top else { break }
            if start.column == top {
                let underItsPart = opensPage && current.map { entries[entry].level > entries[starts[$0].entry].level } == true
                guard !start.isPartway || underItsPart else { break }
                opensPage = true
            }
            current = k
        }
        let later = entries.indices.filter { (contents.order[entries[$0].href] ?? -1) > file }
            .sorted { (contents.order[entries[$0].href]!, $0) < (contents.order[entries[$1].href]!, $1) }
        let earlier = entries.indices.filter { contents.order[entries[$0].href].map { $0 < file } ?? false }
            .max { (contents.order[entries[$0].href]!, $0) < (contents.order[entries[$1].href]!, $1) }
        // Front matter with no entry, and a first chapter on the same page: that chapter is the one he is starting.
        if current == nil, earlier == nil, let opening = starts.first, opening.start.column <= lastShown { current = 0 }
        guard let reading = current.map({ starts[$0].entry }) ?? earlier else { return nil }

        let level = contents.chapterLevel(of: reading)
        let ends = { (i: Int) in level.map { entries[i].level <= $0 } ?? true }

        if let next = starts[(current.map { $0 + 1 } ?? 0)...].first(where: { ends($0.entry) }) {
            return max(0, (next.start.isPartway ? next.start.column : next.start.column - 1) - lastShown)
        }
        guard let next = later.first(where: ends) else {
            // Nothing says whether the files after the last entry are still its chapter.
            return file == readingOrder.count - 1 ? restOfFile : nil
        }
        guard entries[next].fragment == nil || opensFile(next) == true else { return nil }
        var left = restOfFile
        for between in readingOrder[(file + 1)..<contents.order[entries[next].href]!] {
            guard let pages = columns[between] else { return nil }
            left += pages
        }
        return left
    }
}

extension ContentsIndex {
    /// The level at or above which an entry ends the chapter `index` is in; nil when the very next entry does.
    ///
    /// A chapter keeps its sections, and a part, a volume or the book itself holds chapters and isn't one. So the chapter
    /// is the outermost entry above `index` that is titled as one ("Chapter 4", "IV"), or else the outermost that isn't a
    /// part.
    func chapterLevel(of index: Int) -> Int? {
        var line = [index]
        for i in stride(from: index - 1, through: 0, by: -1) where entries[i].level < entries[line[0]].level { line.insert(i, at: 0) }
        let chapters = line.filter { !isPart($0) }
        return (chapters.first { ContentsCleaner.isChapterLike(entries[$0].title) } ?? chapters.first).map { entries[$0].level }
    }

    private func isPart(_ index: Int) -> Bool {
        let entry = entries[index]
        func begins(_ title: String, _ words: String) -> Bool {
            title.range(of: "(?i)^(\(words))\\b", options: .regularExpression) != nil
        }
        if begins(entry.title, "book|part|volume") { return true }
        let within = entries[(index + 1)...].prefix { $0.level > entry.level }
        guard !within.isEmpty else { return false }
        // "I" over "Chapter 1".
        if within.contains(where: { begins($0.title, "chapter|letter|stave|canto") }) { return true }
        if begins(entry.title, "chapter|letter|stave|canto") { return false }
        // The one entry over all the others is the book ("1984"), and so is one with far more under it than beside it.
        let peers = entries.indices.filter { $0 != index && entries[$0].level == entry.level && !BookEnd.isBackMatter(entries[$0].title) }.count
        let top = within.map(\.level).min()
        let children = within.filter { $0.level == top }.count
        return (peers == 0 && !entries[..<index].contains { $0.level < entry.level }) || children > 2 * max(1, peers)
    }
}
