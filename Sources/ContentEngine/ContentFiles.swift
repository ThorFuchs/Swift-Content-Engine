import ContentCollections

/// The files that a publication was loaded from: the manifest, the schemas, the entries and the files made from rows.
///
/// It is the file tree that Content Collections read, so it can be passed to
/// `ContentConfiguration.manifest(_:files:formats:)` to look at the configuration behind a snapshot.
public struct ContentFiles: ContentFileTree {
    /// The paths of all files, ordered by their UTF-8 bytes.
    public let paths: [String]
    private let tree: ContentMemoryFileTree

    init(_ files: [String: [UInt8]]) throws(ContentError) {
        tree = try ContentMemoryFileTree(files)
        paths = files.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    /// The bytes of a file, or nil if there is no file at this path.
    public subscript(path: String) -> [UInt8]? {
        try? tree.readFile(at: path.split(separator: "/", omittingEmptySubsequences: false).map(String.init), maximum: .max)
    }

    /// Compares paths by their bytes, because two Unicode spellings of a path are equal as Swift strings.
    func hasSameContent(as other: ContentFiles) -> Bool {
        paths.count == other.paths.count
            && zip(paths, other.paths).allSatisfy { $0.utf8.elementsEqual($1.utf8) && self[$0] == other[$1] }
    }

    public func entries(inDirectory path: [String], maximumEntries: Int) throws -> [ContentFileTreeEntry] {
        try tree.entries(inDirectory: path, maximumEntries: maximumEntries)
    }

    public func readFile(at path: [String], maximum: Int) throws -> [UInt8] { try tree.readFile(at: path, maximum: maximum) }
}
