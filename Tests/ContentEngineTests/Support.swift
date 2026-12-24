import ContentCollections
@testable import ContentEngine
import Foundation
import Testing

/// A directory that is removed when the test ends.
final class Scratch: Sendable {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("content-engine-\(UUID().uuidString)")
    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }

    func write(_ files: [String: String]) throws {
        for (path, text) in files {
            let file = url.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
    }
}

/// Opens once. Waiting ignores cancellation, so a test decides alone when something continues.
actor Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func open() { isOpen = true; waiting.forEach { $0.resume() }; waiting = [] }
    func wait() async { if !isOpen { await withCheckedContinuation { waiting.append($0) } } }
}

/// A source whose behaviour the test supplies. It receives the number of the capture, from 1.
actor ScriptedSource: SnapshotSource {
    nonisolated let id: SourceID
    private let script: @Sendable (Int) async throws -> SourceState
    private(set) var captures = 0
    init(_ id: SourceID, _ script: @escaping @Sendable (Int) async throws -> SourceState) { self.id = id; self.script = script }
    func capture(limits: CaptureLimits) async throws -> SourceState { captures += 1; return try await script(captures) }
}

/// A project with one collection `notes`, a JSON array with IDs and texts.
enum Notes {
    static let manifest = SourceFile(path: "content.json", bytes: Array(#"""
        {"version":1,"collections":{"notes":{"mode":"records","sources":[{"file":"notes.json"}],
         "format":{"json":{"layout":"array"}},"schema":"note.schema.json","id":{"field":"/id"}}}}
        """#.utf8))
    static let schema = SourceFile(path: "note.schema.json", bytes: Array(#"""
        {"$schema":"https://json-schema.org/draft/2020-12/schema","type":"object","required":["id"],
         "properties":{"id":{"type":"string"}},"additionalProperties":false}
        """#.utf8))
    static func file(_ ids: String...) -> SourceFile {
        SourceFile(path: "notes.json", bytes: Array("[\(ids.map { #"{"id":"\#($0)"}"# }.joined(separator: ","))]".utf8))
    }
    static func state(_ revision: String, _ ids: String...) -> SourceState {
        SourceState(revision: revision, files: [manifest, schema, SourceFile(path: "notes.json", bytes: Array("[\(ids.map { #"{"id":"\#($0)"}"# }.joined(separator: ","))]".utf8))])
    }
}

extension ContentPublication {
    var noteIDs: [String?] { get throws { try snapshot.records("notes").map(\.id) } }
}

/// The engine error that `body` throws; any other outcome is recorded as a failure.
func engineError(_ body: () async throws -> Void) async -> ContentEngineError? {
    do { try await body(); Issue.record("expected an error"); return nil }
    catch let error as ContentEngineError { return error }
    catch { Issue.record("unexpected error \(error)"); return nil }
}
