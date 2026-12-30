import Foundation

/// "9 pages left in chapter": counted to where the contents say the next chapter starts. A file can hold many chapters,
/// and a chapter many files, so a file's end says nothing about a chapter's (anyhoo#1712).
extension ScreenPageMap {
    /// The chapter's pages after the screen in view (a blank page not counted); nil when they aren't known, or when the
    /// contents put the page before the first chapter.
    ///
    /// - Parameters:
    ///   - contents: the book's contents, with the back matter as an entry of its own.
    ///   - opensFile: whether the entry at an index in `contents`, one inside another file, is known to start on that
    ///     file's first page (`FragmentPlace.opener`); nil while the files haven't been read.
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
            if entry.fragment == nil { starts.append((i, .init(column: blank, isPartway: false))); continue }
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
                let underItsPart = opensPage && current.map {
                    let above = starts[$0].entry
                    return entries[entry].level > entries[above].level || contents.kind(of: above) == .part
                } == true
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
        // Words at the top of the file that can be the end of the chapter before or the start of this one.
        if current == nil, earlier != nil, starts.first?.start.isUnsure == true { return nil }
        guard let reading = current.map({ starts[$0].entry }) ?? earlier else { return nil }

        // Each level the chapter can be at. Where the contents leave more than one, only an answer they share is known.
        var answers = contents.chapterLevels(of: reading).map { level in
            pagesLeft(before: { entries[$0].level <= level }, starts: starts[(current.map { $0 + 1 } ?? 0)...], later: later,
                      contents: contents, file: file, lastShown: lastShown, restOfFile: restOfFile, opensFile: opensFile)
        }[...]
        guard let answer = answers.popFirst(), answers.allSatisfy({ $0 == answer }) else { return nil }
        return answer
    }

    private func pagesLeft(before ends: (Int) -> Bool, starts: ArraySlice<(entry: Int, start: ScreenPageGeometry.ChapterStart)>, later: [Int],
                           contents: ContentsIndex, file: Int, lastShown: Int, restOfFile: Int, opensFile: (Int) -> Bool?) -> Int? {
        let entries = contents.entries
        if let next = starts.first(where: { ends($0.entry) }) {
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
    enum Kind { case part, chapter, unsure }

    /// The levels at which an entry can end the chapter `index` is in: one where the contents show what is a chapter, more
    /// where they don't, none on a page of a part's own or on one that may be.
    ///
    /// A chapter keeps its sections, and a part, a volume or the book itself holds chapters and isn't one. So the chapter is
    /// the outermost entry above `index` that isn't a part.
    func chapterLevels(of index: Int) -> [Int] {
        guard kind(of: index) == .chapter else { return [] }
        var line = [index]
        for i in stride(from: index - 1, through: 0, by: -1) where entries[i].level < entries[line[0]].level { line.insert(i, at: 0) }
        var levels: [Int] = []
        for i in line {
            let what = kind(of: i)
            if what != .part { levels.append(entries[i].level) }
            if what == .chapter { break }
        }
        return levels
    }

    /// What an entry is, by what its title and those under it say, then by how the book is cut into files. The number under
    /// it says nothing: a chapter can have twenty sections, and a part two chapters.
    func kind(of index: Int) -> Kind {
        let entry = entries[index]
        func says(_ title: String, _ pattern: String) -> Bool { title.range(of: "(?i)^(\(pattern))", options: .regularExpression) != nil }
        let part = #"(book|part|volume)\b"#, chapter = #"(chapter|letter|stave|canto|prologue|epilogue|preface|foreword|introduction)\b"#
        let number = #"(\d+|[ivxlcdm]+)([.:)]|\s|$)"#
        let within = entries[(index + 1)...].prefix { $0.level > entry.level }
        let top = within.map(\.level).min()
        let children = within.filter { $0.level == top }

        guard !children.isEmpty else {
            // Contents with no levels: "VOLUME I", then "CHAPTER I".
            guard says(entry.title, part), index + 1 < entries.count, entries[index + 1].level == entry.level else { return .chapter }
            let next = entries[index + 1].title
            return says(next, part) || says(next, #"(epilogue|afterword|appendix|notes)\b"#) || BookEnd.isBackMatter(next) ? .chapter : .part
        }
        if says(entry.title, part) { return .part }
        if says(entry.title, chapter) { return .chapter }
        if children.contains(where: { says($0.title, part) || says($0.title, #"(chapter|letter|stave|canto)\b"#) }) { return .part }
        let peers = entries.indices.filter { $0 != index && entries[$0].level == entry.level && !BookEnd.isBackMatter(entries[$0].title) }
        // The one entry over all the others is the book ("1984").
        if peers.isEmpty, !entries[..<index].contains(where: { $0.level < entry.level }) { return .part }
        if children.allSatisfy({ says($0.title, #"\d+\.\d"#) }) { return .chapter }
        if !says(entry.title, number), children.contains(where: { says($0.title, number) }) { return .part }

        let haveFiles = children.allSatisfy { $0.href != entry.href } && Set(children.map(\.href)).count == children.count
        if haveFiles { return says(entry.title, number) ? .unsure : .part }
        if says(entry.title, #"\d+[.:)]\s*\S"#) { return .chapter }
        // A book cut into its chapters: these are one file's sections.
        if !peers.isEmpty, children.allSatisfy({ $0.href == entry.href }), peers.allSatisfy({ entries[$0].href != entry.href }) { return .chapter }
        return .unsure
    }
}
