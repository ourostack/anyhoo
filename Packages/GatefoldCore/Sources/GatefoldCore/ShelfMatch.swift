/// Whether a book coming in (from Files, the share sheet, a folder or a catalog) is one already on the
/// shelf. One shelf, no duplicates: the same bytes are the same book, and a PocketBook Cloud book that is
/// this file takes it instead of a second copy going on the shelf.
public enum ShelfMatch: Equatable, Sendable {
    /// These bytes are already this book's file.
    case alreadyHere(String)
    /// This Cloud book, not yet on this device, is this file: it takes the file and keeps its Cloud link.
    case takeCloudBook(String)
    case new

    public struct Fingerprint: Equatable, Sendable {
        /// Hex SHA-256 of the file Gatefold keeps.
        public var sha256: String?
        /// Base64 MD5 of the same file, the checksum PocketBook Cloud lists.
        public var md5Base64: String?
        public var bytes: Int64?
        /// The book's own title, folded as `Candidate.cloudTitle` is; nil until the file has been read for it.
        public var title: String?

        public init(sha256: String?, md5Base64: String?, bytes: Int64?, title: String? = nil) {
            self.sha256 = sha256
            self.md5Base64 = md5Base64
            self.bytes = bytes
            self.title = title
        }
    }

    public struct Candidate: Equatable, Sendable {
        public var id: String
        /// The digest of the file this book has here, when Gatefold has taken it.
        public var sha256: String?
        /// The Cloud's checksum and size, only when the checksum really is an MD5 (`CloudBook.verifiableMD5`).
        public var cloudMD5: String?
        public var cloudBytes: Int64?
        /// The Cloud's title for it, folded.
        public var cloudTitle: String?
        public var isOnDevice: Bool

        public init(id: String, sha256: String? = nil, cloudMD5: String? = nil, cloudBytes: Int64? = nil, cloudTitle: String? = nil,
                    isOnDevice: Bool) {
            self.id = id
            self.sha256 = sha256
            self.cloudMD5 = cloudMD5
            self.cloudBytes = cloudBytes
            self.cloudTitle = cloudTitle
            self.isOnDevice = isOnDevice
        }
    }

    public static func match(_ incoming: Fingerprint, on shelf: [Candidate]) -> ShelfMatch {
        if let sha = incoming.sha256, let same = shelf.first(where: { $0.sha256 == sha }) {
            return .alreadyHere(same.id)
        }
        // The Cloud's checksum counts only with its size agreeing: a stray checksum alone is too thin.
        if let md5 = incoming.md5Base64, let bytes = incoming.bytes,
           let cloud = shelf.first(where: { $0.cloudMD5 == md5 && $0.cloudBytes == bytes }) {
            return cloud.isOnDevice ? .alreadyHere(cloud.id) : .takeCloudBook(cloud.id)
        }
        // With no real checksum from the Cloud (it lists the fast_hash since November 2026), the same size to the byte and
        // the same title are the same book, as when signing in meets a book already here (gatefold#368). A book whose own
        // file has been read is told by its bytes alone, above.
        if let title = incoming.title, !title.isEmpty, let bytes = incoming.bytes, bytes > 0,
           let cloud = shelf.first(where: { $0.cloudMD5 == nil && $0.sha256 == nil && $0.cloudBytes == bytes && $0.cloudTitle == title }) {
            return cloud.isOnDevice ? .alreadyHere(cloud.id) : .takeCloudBook(cloud.id)
        }
        return .new
    }
}
