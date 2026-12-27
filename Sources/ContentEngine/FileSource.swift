import ContentCollections
import Foundation

/// The files below a directory.
///
/// A capture first copies all files into memory and then computes the revision from the copied bytes, so the revision
/// always describes exactly what is loaded.
///
/// **A directory is not a transaction.** If something writes while the copy is made, the copy can mix two states and
/// gets a revision that no one published. Two ways are safe: point the source at an export that is never changed after
/// it was written, and switch to the next export as a whole; or let the ``RevisionCheck`` compare the revision with one
/// that the producer computed with ``revision(of:limits:)``.
///
/// Entries whose name starts with a dot are left out, as Content Collections' patterns do. A symbolic link or special
/// file rejects the capture, because leaving it out would lose content silently.
public struct FileSource: SnapshotSource {
    public let id: SourceID
    private let directory: @Sendable () throws -> URL

    public init(id: SourceID, directory: URL) { self.init(id: id) { directory } }

    /// Asks for the directory once at the start of every capture, for example to follow the current export.
    public init(id: SourceID, directory: @escaping @Sendable () throws -> URL) { self.id = id; self.directory = directory }

    public func capture(limits: CaptureLimits) async throws -> SourceState {
        let root: URL
        do { root = try directory() } catch { throw CaptureError(.fileNotFound, "the directory of the source could not be determined") }
        let files = try Self.copy(root, limits: limits)
        return SourceState(revision: try Self.revision(of: files), files: files)
    }

    /// The revision that a capture of this directory has, for example to announce an export in a ``ContentRelease``.
    public static func revision(of directory: URL, limits: CaptureLimits = CaptureLimits()) throws -> String {
        try revision(of: copy(directory, limits: limits))
    }

    /// Copies the files without a revision.
    public static func copy(_ root: URL, limits: CaptureLimits = CaptureLimits()) throws -> [SourceFile] {
        var files: [SourceFile] = []
        var pending = [(url: root, path: "")]
        var total = 0, directories = 0
        while let (url, path) = pending.popLast() {
            try Task.checkCancellation()
            func failure(_ code: ContentError.Code, _ message: String, _ file: String) -> CaptureError {
                CaptureError(code, message, place: .file(ContentLocation(file: file.isEmpty ? "." : file)))
            }
            directories += 1
            guard directories <= limits.maxDirectories else { throw failure(.limitExceeded, "there are more than \(limits.maxDirectories) directories", path) }
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else {
                throw failure(.readFailed, "the directory cannot be listed", path)
            }
            for name in names.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) where !name.hasPrefix(".") {
                try Task.checkCancellation()
                let child = path.isEmpty ? name : path + "/" + name
                let item = url.appendingPathComponent(name)
                // Does not follow a symbolic link.
                switch (try? FileManager.default.attributesOfItem(atPath: item.path))?[.type] as? FileAttributeType {
                case .typeDirectory?:
                    pending.append((item, child))
                case .typeRegular?:
                    guard files.count < limits.maxFiles else { throw failure(.limitExceeded, "there are more than \(limits.maxFiles) files", child) }
                    guard let bytes = try? read(item, atMost: limits.maxFileBytes + 1) else { throw failure(.readFailed, "the file cannot be read", child) }
                    guard bytes.count <= limits.maxFileBytes else { throw failure(.limitExceeded, "the file is larger than \(limits.maxFileBytes) bytes", child) }
                    total += child.utf8.count + bytes.count
                    guard total <= limits.maxTotalBytes else { throw failure(.limitExceeded, "the files exceed \(limits.maxTotalBytes) bytes in total", child) }
                    files.append(SourceFile(path: child, bytes: bytes))
                case nil:
                    throw failure(.readFailed, "the entry disappeared or cannot be read", child)
                default:
                    throw failure(.readFailed, "the entry is a symbolic link or a special file", child)
                }
            }
        }
        return files
    }

    /// The revision of these files: a SHA-256 over all paths and bytes, independent of their order.
    public static func revision(of files: [SourceFile]) throws -> String {
        var digest = SHA256()
        // The lengths keep a path and its bytes apart from the next ones.
        func length(_ count: Int) -> [UInt8] { withUnsafeBytes(of: UInt64(count).bigEndian) { Array($0) } }
        for file in files.sorted(by: { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }) {
            try Task.checkCancellation()
            let path = Array(file.path.utf8)
            digest.update(length(path.count) + path + length(file.bytes.count))
            digest.update(file.bytes)
        }
        return "sha256:" + digest.finish()
    }

    /// Reads at most `count` bytes, so a file that keeps growing stays bounded.
    package static func read(_ url: URL, atMost count: Int) throws -> [UInt8] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var bytes: [UInt8] = []
        while bytes.count < count, let chunk = try handle.read(upToCount: min(count - bytes.count, 1 << 20)), !chunk.isEmpty {
            bytes += chunk
        }
        return bytes
    }
}
