import Foundation
import GatefoldCore
// Probe only (#1712): the new tests' names over main's old behaviour.
extension LibraryBook {
    var unreadLabel: String { arrivalLabel }
    var sittings: Int? { sessions }
    var readingBegan: Date? { started }
    func finishLine(at now: Date) -> String { FinishLine.text(started: started, finished: finished ?? now, sessions: sessions ?? 1) }
    func endLeafStory(at now: Date) -> String {
        ReadStory.text(otherDevice: otherDevice, otherSince: otherSince, started: started, finished: finished ?? now, sessions: sessions ?? 1, here: "phone")
    }
    @MainActor var shelfStory: String? { FinishedColophon.journey(self) }
}
extension LibraryStore { func noteReading(_ id: String, at now: Date = Date()) {} }
extension ReaderModel {
    var chapterMarks: ContentsIndex { contents }
    var suggestionIsNearest: Bool { false }
}
extension ReaderJS { static func geometry(startsOf anchors: [String]) -> String { geometry } }
