import Foundation

/// Says which revisions of the sources belong together.
///
/// The producer writes it as a small JSON file after everything it names, and replaces that file atomically. The client
/// compares it with what was captured:
///
/// ```swift
/// // Producer
/// try ContentRelease(name: "one", revisions: ["files": filesRevision, "database": "rows-1"]).write(to: file)
/// // Client
/// let client = try ContentClient(
///     sources: [FileSource(id: "files") { exports.appendingPathComponent(try ContentRelease(contentsOf: file).name) }, database],
///     revisionCheck: ContentRelease.check(at: file))
/// ```
///
/// If the file is replaced during a capture, the check sees the new release. Then either everything that was captured
/// also belongs to it, or the refresh is refused.
public struct ContentRelease: Sendable, Hashable {
    /// The producer's name for this release, for example the directory of an export.
    public let name: String
    /// The revision of every source.
    public let revisions: [SourceID: String]

    public init(name: String, revisions: [SourceID: String]) { self.name = name; self.revisions = revisions }

    /// Accepts exactly the sources and revisions of this release.
    public func check(_ captured: [SourceID: String]) throws(ContentReleaseError) {
        let different = Set(revisions.keys).union(captured.keys).filter { revisions[$0] != captured[$0] }
        guard different.isEmpty else {
            throw .mismatch(different.sorted { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) })
        }
    }

    /// A rule that reads the release file anew for every refresh, after all sources were captured.
    public static func check(at file: URL) -> RevisionCheck {
        { revisions in try ContentRelease(contentsOf: file).check(revisions) }
    }
}

/// Why a release was not accepted. The app finds it in ``ContentEngineError/revisionError``.
@nonexhaustive
public enum ContentReleaseError: Error, Sendable, Hashable, CustomStringConvertible {
    /// The release file is missing, too large or not valid.
    case unreadable
    /// These sources have another revision than the release says, or only one side knows them.
    case mismatch([SourceID])

    public var description: String {
        switch self {
        case .unreadable: "the release file cannot be read"
        case .mismatch(let sources): "not the announced revision: \(sources.map(\.name).joined(separator: ", "))"
        }
    }
}

extension ContentRelease {
    /// The JSON form: `{"name":"one","revisions":{"database":"rows-1","files":"sha256:…"}}`.
    private struct File: Codable {
        let name: String
        let revisions: [String: String]
    }

    private static let maxFileBytes = 1 << 20

    /// Reads a release file of at most 1 MiB.
    public init(contentsOf file: URL) throws(ContentReleaseError) {
        guard let bytes = try? FileSource.read(file, atMost: Self.maxFileBytes + 1), bytes.count <= Self.maxFileBytes,
              let content = try? JSONDecoder().decode(File.self, from: Data(bytes)) else { throw .unreadable }
        self.init(name: content.name, revisions: Dictionary(uniqueKeysWithValues: content.revisions.map { (SourceID($0), $1) }))
    }

    /// Writes the release file and replaces an earlier one atomically.
    public func write(to file: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let content = File(name: name, revisions: Dictionary(uniqueKeysWithValues: revisions.map { ($0.name, $1) }))
        try encoder.encode(content).write(to: file, options: .atomic)
    }
}
