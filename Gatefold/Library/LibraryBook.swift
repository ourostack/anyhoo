import Foundation
import ReadiumShared
import GatefoldCore
import UIKit

/// A book on this device's shelf: from the Cloud, imported from Files, or both.
struct LibraryBook: Identifiable, Codable, Equatable {
    enum Origin: String, Codable {
        case cloud
        case imported
    }

    /// Where a book that isn't from the Cloud came in, for the shelf's "From Files" and the counts-only telemetry.
    enum Source: String, Codable, CaseIterable {
        /// Chosen in Files from the shelf's Add menu.
        case files
        /// Handed over by another app: Open in, the share sheet, a tapped attachment.
        case shared
        /// Dropped on the shelf (iPad, or a Mac).
        case dropped
        /// Got from an OPDS catalog (`CatalogsView`).
        case catalog
        /// Found in the folder the reader asked Gatefold to watch (`WatchedFolder`).
        case folder
        /// One of the classics that ship in the app, from the empty shelf's Try a Few Classics.
        case sample
    }

    var id: String
    var title: String
    var author: String
    var origin: Origin
    /// How an imported book came in. Nil for Cloud books and for books imported before Gatefold kept it.
    var source: Source?
    /// Hex SHA-256 of the file kept here, so the same book coming in again is spotted (`ShelfMatch`).
    var digest: String?
    /// The Cloud's record, for Cloud books.
    var cloud: CloudBook?
    /// File name under the app's Books folder, once the book is on this device.
    var fileName: String?
    /// The Readium locator JSON of the last place read here.
    var locatorJSON: String?
    /// The place he picked on the spread `locatorJSON` begins: the one shown when the book opens on one page.
    var picked: PickedOnSpread?
    var totalProgression: Double = 0
    var lastOpened: Date?
    /// The other device's place, as last seen.
    var remote: ReadingPosition?
    var added: Date
    var bookmarks = BookmarkList()
    /// When the reader turned past the last page of the story here.
    var finished: Date?
    /// The first time the book was opened here, and how many times since, for the end leaf.
    var started: Date?
    var sessions: Int?
    /// When he first turned a page here, and in how many opens he turned one: what the lines about a finished book count.
    var readingBegan: Date?
    var sittings: Int?
    /// Whether `readingBegan` and `sittings` tell the whole read. Nil until the book is first opened; false for one already
    /// being read before they were kept, or read in Anyhoo on another device of his, whose days and sittings aren't known.
    var countsReading: Bool?
    /// The earliest sign that another device (the InkPad) was reading this book, and which, for the
    /// end leaf's "Started on your e-reader, finished here…" line.
    var otherSince: Date?
    var otherDevice: String?
    /// Whether that place was surely `otherDevice`'s. An InkPad's place and one this app sent from another device of his can
    /// come back from the Cloud alike, and a place kept by an earlier version says nothing about it (nil).
    var otherIsKnown: Bool?
    /// Set when the reader landed on a Cloud place the Cloud counts further on than Readium does.
    var cloudScale: CloudScale?

    var isOnDevice: Bool { fileName != nil }

    /// The shelf's word for a book not yet opened: where it came from.
    var arrivalLabel: String {
        guard origin == .imported else { return "New" }
        switch source {
        case .files: return "From Files"
        case .catalog: return "From a catalog"
        case .folder: return "From your folder"
        case .shared, .dropped, .sample, nil: return "Added"
        }
    }
    /// Opened here at least once, or read on another of his devices.
    var wasOpenedHere: Bool { lastOpened != nil || started != nil || (sessions ?? 0) > 0 }
    /// The shelf's word where there's no progress to draw: where a book came from until it is opened, then how far he is,
    /// as for any opened book. "New" there said he had never opened it (anyhoo#1712).
    var unreadLabel: String { wasOpenedHere ? "\(displayPercent)%" : arrivalLabel }
    /// A book from the fake Cloud's bundled demo shelf.
    var isDemo: Bool { id.hasPrefix("gutenberg-") }
    var isFinished: Bool { finished != nil || cloud?.readStatus == "read" }

    /// On the Cloud's scale once he has landed on a Cloud place (`cloudScale`), so the shelf agrees with the InkPad.
    /// The other device's place counts where the reader would offer it or open on it: on a book not opened here, and on one
    /// read further there since (anyhoo#1712). An older place, one behind, or this app's own never moves it.
    var displayProgression: Double {
        let own = cloudScale?.onCloudScale(totalProgression) ?? totalProgression
        guard let remote else { return own }
        guard let lastOpened else { return max(own, remote.totalProgression) }
        let isOffered = remote.source != .gatefold && remote.updated > lastOpened
            && JumpSuggestion.isAhead(remote: remote.totalProgression, percentOnly: true, local: own)
        return isOffered ? remote.totalProgression : own
    }

    /// The shelf's "percent read": the same whole percent PocketBook's readers show for this place.
    var displayPercent: Int { ReadingPercent.whole(displayProgression) }

    var shelfItem: ShelfItem {
        ShelfItem(id: id, progression: displayProgression, lastOpened: lastOpened, remoteUpdated: remote?.updated)
    }

    /// Remembers the earliest place another device left, so the end leaf can tell where the read began.
    mutating func noteOtherDevice(_ position: ReadingPosition?) {
        guard let position, position.source != .gatefold else { return }
        // On the first pages he may have only looked in, or begun again: neither says the read began there, or that it didn't.
        // The Cloud rounds up, so its 1% is anywhere on them. A book never opened there has no place at all.
        guard ReadingPercent.whole(position.totalProgression) > 1 else { countsReading = false; return }
        // An earlier version kept the date alone, of a place that can have been on the first pages.
        let isEarlier = otherIsKnown == nil || otherSince.map { position.updated < $0 } ?? true
        if isEarlier || (position.updated == otherSince && position.isSurelyNotOurs) {
            otherSince = position.updated
            otherDevice = position.source == .pocketBookWeb ? "web reader" : "e-reader"
            otherIsKnown = position.isSurelyNotOurs
        }
    }

    /// Decides, once, whether this book's reading is counted from its start (`countsReading`).
    mutating func decideCountsReading() {
        guard countsReading == nil else { return }
        countsReading = lastOpened == nil
        noteOtherDevice(remote)
    }

    /// He read it in Anyhoo on another device: what is counted here may not be the whole read, even when that place is from
    /// after he finished here, because it is only the last one.
    mutating func noteReadElsewhere() { countsReading = false }

    /// When reading began here, as far as is known: the first page turned, or the first open of a book whose reading isn't
    /// counted, which can only be early.
    private var beganHere: Date? { countsReading == true ? readingBegan : started }
    @MainActor private static var here: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "phone" }

    /// What the lines about the read are told from.
    private var whatWasRead: (device: String?, since: Date?, counted: Bool) {
        // Nothing says when a place with no time was left, or how far in one was that an earlier version noted.
        guard otherSince != .distantPast, otherSince == nil || otherIsKnown != nil else { return (nil, nil, false) }
        let isNamed = otherIsKnown == true || otherDevice == "web reader"
        return (otherDevice.map { isNamed ? $0 : ReadStory.unnamed }, otherSince, countsReading == true)
    }

    /// The end leaf's line about the read, without the other device.
    func finishLine(at now: Date) -> String {
        let end = finished ?? now, read = whatWasRead
        return FinishLine.text(started: read.counted && read.since == nil ? readingBegan : nil, finished: end, sessions: sittings ?? 0)
    }

    /// The end leaf's line about the read, and the Finished shelf's: one story, from one count.
    @MainActor func endLeafStory(at now: Date) -> String {
        let end = finished ?? now, read = whatWasRead
        return ReadStory.text(otherDevice: read.device, otherSince: read.since, started: beganHere, finished: end,
                              sessions: sittings ?? 0, here: Self.here, counted: read.counted)
    }
    @MainActor var shelfStory: String? {
        guard let finished else { return nil }
        let read = whatWasRead
        return ReadStory.shelfLine(otherDevice: read.device, otherSince: read.since, started: beganHere, finished: finished,
                                   sessions: sittings ?? 0, counted: read.counted)
    }

    var localSnapshot: ProgressSnapshot? {
        guard let lastOpened else { return nil }
        return ProgressSnapshot(totalProgression: totalProgression, updated: lastOpened, device: "iPhone")
    }
}

/// A heading, a search result or a highlight he jumped to with two pages showing, and hasn't moved on from. His place is
/// the left page's words, and one page of them can be the page before what he picked.
struct PickedOnSpread: Codable, Equatable {
    /// The left page: its file, its first words and where they are.
    var href: String
    var words: String
    var progression: Double
    /// What he picked, with its first words.
    var locatorJSON: String

    /// `place` is still that left page's.
    func isBeside(_ place: String?) -> Bool {
        guard let place = place.flatMap({ try? Locator(jsonString: $0) }), place.href.string == href else { return false }
        if let highlight = place.text.highlight { return ReaderJS.normalize(highlight) == words }
        return abs((place.locations.progression ?? -1) - progression) < 0.000_1
    }
}

enum DownloadState: Equatable {
    case cloudOnly
    case downloading
    case onDevice
    case failed(String)
}
