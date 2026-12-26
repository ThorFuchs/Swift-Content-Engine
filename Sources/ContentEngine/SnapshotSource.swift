/// The name of a source, unique within one client. It appears in errors and in the origin of every entry.
public struct SourceID: Sendable, Hashable, CustomStringConvertible, ExpressibleByStringLiteral {
    public let name: String
    public init(_ name: String) { self.name = name }
    public init(stringLiteral name: String) { self.name = name }
    public var description: String { name }
}

/// Something that can hand out one complete, consistent state of its content.
///
/// A source has exactly one task. It returns a whole state together with its revision, or it throws. There are no
/// partial results. Writing, browsing and credentials are not part of the contract; an app configures them on the
/// concrete source.
///
/// A capture runs in a task of the client and has to react to cancellation. It must not call the client's `refresh()`,
/// which would wait for the capture itself. To report where a problem is, throw a ``CaptureError``. Of any other error
/// the client repeats only the type, because its text could contain values or absolute paths.
public protocol SnapshotSource: Sendable {
    var id: SourceID { get }
    /// Copies the current state within `limits`. When this returns, nothing of the source may still be open.
    func capture(limits: CaptureLimits) async throws -> SourceState
}

/// One consistent state of a source: plain memory, independent of where it came from.
public struct SourceState: Sendable {
    /// The source's own name for this state, such as a digest, a commit or a marker in a database. Not empty.
    public let revision: String
    /// The files, in any order. Paths are relative to the merged project and separated by `/`.
    public let files: [SourceFile]

    public init(revision: String, files: [SourceFile]) { self.revision = revision; self.files = files }
}

/// One captured file.
///
/// Files are a list and not a dictionary, because a Swift dictionary treats two Unicode spellings of a path as one key
/// and would silently drop a file.
public struct SourceFile: Sendable, Hashable {
    public let path: String
    public let bytes: [UInt8]
    /// For a file that the source generated: the place behind each item, in the order of the items. Nil for a real file.
    public let origins: [ContentOrigin.Place]?

    /// A file that exists as such in the source.
    public init(path: String, bytes: [UInt8]) { self.init(path: path, bytes: bytes, origins: nil) }

    /// A file made from database rows.
    public init(path: String, bytes: [UInt8], records: [RecordOrigin]) {
        self.init(path: path, bytes: bytes, origins: records.map(ContentOrigin.Place.record))
    }

    /// A generated file with a place for each item.
    public init(path: String, bytes: [UInt8], origins: [ContentOrigin.Place]?) {
        self.path = path; self.bytes = bytes; self.origins = origins
    }
}

/// The bounds of one refresh. All are finite; exceeding any of them rejects the refresh.
///
/// Every source gets the same limits. The client checks them again for all sources together, except for `timeout`,
/// which applies to each capture.
public struct CaptureLimits: Sendable, Hashable {
    public var maxFiles: Int
    public var maxDirectories: Int
    public var maxFileBytes: Int
    /// The bytes of all paths and files.
    public var maxTotalBytes: Int
    /// The items of all generated files, such as database rows.
    public var maxRecords: Int
    /// Wall-clock time for the capture of one source, at most one day. It ends a capture by cancelling its task.
    public var timeout: Duration

    public init(maxFiles: Int = 10_000, maxDirectories: Int = 10_000, maxFileBytes: Int = 1 << 20,
                maxTotalBytes: Int = 16 << 20, maxRecords: Int = 50_000, timeout: Duration = .seconds(30)) {
        self.maxFiles = maxFiles; self.maxDirectories = maxDirectories; self.maxFileBytes = maxFileBytes
        self.maxTotalBytes = maxTotalBytes; self.maxRecords = maxRecords; self.timeout = timeout
    }

    var isValid: Bool {
        [maxFiles, maxDirectories, maxFileBytes, maxTotalBytes, maxRecords].allSatisfy { $0 > 0 } && Self.isValid(timeout)
    }

    static func isValid(_ timeout: Duration) -> Bool { timeout > .zero && timeout <= .seconds(86_400) }
}

/// Decides whether captured revisions belong together. It throws if they do not.
///
/// Only the app can know this. Valid references do not show it, because two revisions often use the same IDs.
public typealias RevisionCheck = @Sendable (_ revisions: [SourceID: String]) throws -> Void
