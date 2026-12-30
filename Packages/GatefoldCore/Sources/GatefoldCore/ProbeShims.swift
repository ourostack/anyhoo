import Foundation
// Probe only (#1712): the new tests' names over main's old behaviour.
extension ScreenPageMap {
    public func pagesLeftInChapter(href: String, geometry: ScreenPageGeometry, contents: ContentsIndex, opensFile: (Int) -> Bool) -> Int? {
        pagesLeft(href: href, column: geometry.column - (geometry.verso ? 1 : 0))
    }
}
extension FragmentPlace { public static func opensFile(_ fragment: String, in data: Data) -> Bool { false } }
extension ScreenPageGeometry {
    public struct ChapterStart: Equatable, Sendable {
        public var column: Int; public var isPartway: Bool
        public init(column: Int, isPartway: Bool) { self.column = column; self.isPartway = isPartway }
    }
    public struct MeasuredStart: Equatable, Sendable {
        public var at: Double; public var after: Double?
        public init(at: Double, after: Double?) { self.at = at; self.after = after }
    }
    public var starts: [String: ChapterStart] { [:] }
    public init(scrollWidth: Double, scrollLeft: Double, viewportWidth: Double, columnsPerScreen: Int,
                verso: Bool = false, pinned: Bool = false, starts: [String: MeasuredStart]) {
        self.init(scrollWidth: scrollWidth, scrollLeft: scrollLeft, viewportWidth: viewportWidth, columnsPerScreen: columnsPerScreen, verso: verso, pinned: pinned)
    }
}
extension ReadStory {
    public static func text(otherDevice: String?, otherSince: Date?, started: Date?, finished: Date, sessions: Int,
                            here: String, counted: Bool, calendar: Calendar = .current) -> String {
        text(otherDevice: otherDevice, otherSince: otherSince, started: started, finished: finished, sessions: sessions, here: here, calendar: calendar)
    }
    public static func shelfLine(otherDevice: String?, otherSince: Date?, started: Date?, finished: Date, sessions: Int,
                                 here: String, counted: Bool, calendar: Calendar = .current) -> String? {
        shelfLine(otherDevice: otherDevice, otherSince: otherSince, started: started, finished: finished, sessions: sessions, here: here, calendar: calendar)
    }
}
