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
        // Where the book doesn't show whose the words above a chapter's title are, only a count true of both is known.
        let latest = pagesLeft(href: href, geometry: geometry, contents: contents, atEarliest: false, opensFile: opensFile)
        guard geometry.starts.values.contains(where: { $0.earliest != nil }) else { return latest }
        return latest == pagesLeft(href: href, geometry: geometry, contents: contents, atEarliest: true, opensFile: opensFile) ? latest : nil
    }

    private func pagesLeft(href: String, geometry: ScreenPageGeometry, contents: ContentsIndex, atEarliest: Bool,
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
            starts.append((i, atEarliest ? start.atItsEarliest : start))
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

    /// What an entry is, where its title or those under it say so in as many words ("Chapter 4", "PART ONE"). How many are
    /// under it, how the book is cut into files and what a title sounds like can be the same for either, so they say nothing.
    func kind(of index: Int) -> Kind {
        let entry = entries[index]
        func says(_ title: String, _ pattern: String) -> Bool { title.range(of: "(?i)^\\s*(\(pattern))", options: .regularExpression) != nil }
        let count = #"(\d+|[ivxlcdm]+|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|(thir|four|fif|six|seven|eigh|nine)teen|(twen|thir|for|fif|six|seven|eigh|nine)t(y|ieth)([- ](one|two|three|four|five|six|seven|eight|nine|first|second|third|fourth|fifth|sixth|seventh|eighth|ninth))?|first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|last)\b"#
        let part = #"(book|part|volume|vol\.?)\s+(the\s+)?"# + count
        let chapter = #"chapter\b|(letter|stave|canto)\s+(the\s+)?"# + count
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
        if says(entry.title, chapter + #"|(prologue|epilogue|preface|foreword|introduction)\b"#) { return .chapter }
        // A chapter can have parts, and never holds chapters or books: "Chapter 1" alone, or nothing but ones
        // with a number and a name each. Others can be pieces: "Cell Walls", "Chapter 3 Summary" and "Chapter 4 Preview", under
        // "3. Cells", or "Chapter 1 Review" and "Chapter 2 Problems".
        let numbered = #"(?i)^\s*(chapter|book|letter|stave|canto)\s+(the\s+)?"# + count
        let numbers = children.compactMap { child in
            child.title.range(of: numbered, options: .regularExpression).map {
                (number: child.title[$0].lowercased(), name: child.title[$0.upperBound...].lowercased().filter { $0.isLetter || $0.isNumber })
            }
        }
        let pieces = #"(?i)\b((re|pre|over)views?|summar(y|ies)|recap|wrap[- ]?up|problems?|quiz(zes)?|tests?|exams?|assessments?|exercises?|questions?|answers?|solutions?|activit(y|ies)|objectives?|key (terms|points|ideas)|notes?|references)\b"#
        let areNamed = numbers.count > 1 && numbers.count == children.count
            && !children.contains { $0.title.range(of: pieces, options: .regularExpression) != nil }
            && Set(numbers.map(\.number)).count == numbers.count && Set(numbers.map(\.name)).count == numbers.count
        if areNamed || numbers.contains(where: \.name.isEmpty) { return .part }
        // The one entry over all the others is the book ("1984").
        let peers = entries.indices.filter { $0 != index && entries[$0].level <= entry.level && !BookEnd.isBackMatter(entries[$0].title) }
        if peers.isEmpty { return .part }
        // "1", over "1.1" and "1.2".
        return children.allSatisfy { says($0.title, #"\d+\.\d"#) } ? .chapter : .unsure
    }
}
