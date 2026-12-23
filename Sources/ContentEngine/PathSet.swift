// Copied from Swift-Content-Collections, Examples/SQLite/Sources/SQLiteContent/PathSet.swift,
// commit b6562873b2de949a94735323ec0b196b26134ed4 (Apache-2.0).
// Changed: it names the two sources of a conflict and takes paths that are already text.

import ContentCollections

/// The paths of all sources, checked before any of them becomes a dictionary key.
///
/// A database compares paths by their bytes. A Swift `String` also equals its canonically equivalent spellings, so two
/// files could silently become one dictionary entry. A filesystem has a third opinion. This type accepts only paths on
/// which all of them agree.
struct PathSet {
    private struct Node {
        let spelling: [UInt8]
        let isFile: Bool
        let source: SourceID
    }

    private var nodes: [String: Node] = [:]

    mutating func insert(_ text: String, source: SourceID) throws(CaptureError) {
        let path = Array(text.utf8)
        func failure(_ message: String) -> CaptureError {
            CaptureError(.configuration, message, place: .file(ContentLocation(file: text)))
        }
        // The path itself is not repeated here: it can be absolute or unprintable.
        guard !path.contains(0) else { throw CaptureError(.configuration, "a path contains a NUL byte") }
        guard !path.isEmpty, path.first != UInt8(ascii: "/"), path.first != UInt8(ascii: "~") else {
            throw CaptureError(.pathOutsideRoot, "a path must be relative to the content root")
        }
        let segments = path.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
        guard !segments.contains(where: { $0.isEmpty || $0.elementsEqual(".".utf8) || $0.elementsEqual("..".utf8) }) else {
            throw failure("a path must not have an empty, '.' or '..' segment")
        }
        // A segment that starts with a combining mark joins the "/" before it, and Swift would not split there.
        guard text.split(separator: "/", omittingEmptySubsequences: false).count == segments.count else {
            throw failure("a path segment starts with a combining character")
        }
        var end = 0
        for (depth, segment) in segments.enumerated() {
            end += segment.count + (depth == 0 ? 0 : 1)
            let isFile = depth == segments.count - 1
            let spelling = Array(path[..<end])
            let key = String(decoding: spelling, as: UTF8.self)
            guard let node = nodes[key] else {
                nodes[key] = Node(spelling: spelling, isFile: isFile, source: source)
                continue
            }
            let other = node.source == source ? "" : "; the other one comes from source '\(node.source)'"
            if node.spelling != spelling { throw failure("two paths differ only in their Unicode spelling\(other)") }
            if node.isFile, isFile { throw failure("a path is given twice\(other)") }
            if node.isFile || isFile { throw failure("a path is both a file and a directory\(other)") }
        }
    }
}
