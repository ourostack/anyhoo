import Testing
@testable import GatefoldCore

/// One shelf: a book that comes in a second time, from anywhere, is the book already there.
@Suite struct ShelfMatchTests {
    let incoming = ShelfMatch.Fingerprint(sha256: "aaa", md5Base64: "bW Q1", bytes: 1200)

    @Test func newBytesAreANewBook() {
        let shelf = [ShelfMatch.Candidate(id: "local-1", sha256: "zzz", isOnDevice: true)]
        #expect(ShelfMatch.match(incoming, on: shelf) == .new)
        #expect(ShelfMatch.match(incoming, on: []) == .new)
    }

    @Test func theSameBytesOnTheShelfAreTheSameBook() {
        let shelf = [
            ShelfMatch.Candidate(id: "local-1", sha256: "zzz", isOnDevice: true),
            ShelfMatch.Candidate(id: "local-2", sha256: "aaa", isOnDevice: true),
        ]
        #expect(ShelfMatch.match(incoming, on: shelf) == .alreadyHere("local-2"))
    }

    @Test func aDownloadedPocketBookBookWithTheSameBytesIsTheSameBook() {
        let shelf = [ShelfMatch.Candidate(id: "fast-hash-1", sha256: "aaa", cloudMD5: "bW Q1", cloudBytes: 1200, isOnDevice: true)]
        #expect(ShelfMatch.match(incoming, on: shelf) == .alreadyHere("fast-hash-1"))
    }

    @Test func aPocketBookBookStillInTheCloudTakesTheFile() {
        // Its place keeps syncing with the e-reader, and the file need not be downloaded again.
        let shelf = [ShelfMatch.Candidate(id: "fast-hash-1", cloudMD5: "bW Q1", cloudBytes: 1200, isOnDevice: false)]
        #expect(ShelfMatch.match(incoming, on: shelf) == .takeCloudBook("fast-hash-1"))
    }

    @Test func aCloudChecksumWithADifferentSizeIsNotTrusted() {
        let shelf = [ShelfMatch.Candidate(id: "fast-hash-1", cloudMD5: "bW Q1", cloudBytes: 999, isOnDevice: false)]
        #expect(ShelfMatch.match(incoming, on: shelf) == .new)
    }

    @Test func aCloudBookAlreadyOnDeviceWithMatchingChecksumIsAlreadyHere() {
        // Downloaded before Gatefold kept digests: its checksum still says it is this file.
        let shelf = [ShelfMatch.Candidate(id: "fast-hash-1", cloudMD5: "bW Q1", cloudBytes: 1200, isOnDevice: true)]
        #expect(ShelfMatch.match(incoming, on: shelf) == .alreadyHere("fast-hash-1"))
    }

    /// The Cloud lists its fast_hash where the checksum was (gatefold#368): the same size and title are the same book.
    @Test func aCloudBookWithNoRealChecksumIsToldByItsSizeAndTitle() {
        let titled = ShelfMatch.Fingerprint(sha256: "aaa", md5Base64: "bW Q1", bytes: 1200, title: "emma")
        func cloud(bytes: Int64 = 1200, title: String = "emma", sha256: String? = nil, here: Bool = false) -> [ShelfMatch.Candidate] {
            [ShelfMatch.Candidate(id: "fast-hash-1", sha256: sha256, cloudBytes: bytes, cloudTitle: title, isOnDevice: here)]
        }
        #expect(ShelfMatch.match(titled, on: cloud()) == .takeCloudBook("fast-hash-1"))
        #expect(ShelfMatch.match(titled, on: cloud(here: true)) == .alreadyHere("fast-hash-1"))
        #expect(ShelfMatch.match(titled, on: cloud(bytes: 1201)) == .new)
        #expect(ShelfMatch.match(titled, on: cloud(title: "persuasion")) == .new)
        #expect(ShelfMatch.match(titled, on: cloud(sha256: "zzz", here: true)) == .new, "its own file is another")
        #expect(ShelfMatch.match(incoming, on: cloud()) == .new, "a file whose title isn't known yet")
    }

    @Test func aRealChecksumThatDiffersIsAnotherBookWhateverItsTitle() {
        let titled = ShelfMatch.Fingerprint(sha256: "aaa", md5Base64: "bW Q1", bytes: 1200, title: "emma")
        let shelf = [ShelfMatch.Candidate(id: "fast-hash-1", cloudMD5: "other", cloudBytes: 1200, cloudTitle: "emma", isOnDevice: false)]
        #expect(ShelfMatch.match(titled, on: shelf) == .new)
    }

    @Test func noChecksumMatchesNothing() {
        let bare = ShelfMatch.Fingerprint(sha256: nil, md5Base64: nil, bytes: 1200)
        let shelf = [ShelfMatch.Candidate(id: "a", sha256: nil, cloudMD5: nil, cloudBytes: 1200, isOnDevice: false)]
        #expect(ShelfMatch.match(bare, on: shelf) == .new)
    }
}
