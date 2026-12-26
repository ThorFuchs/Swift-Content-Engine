import ContentEngine
@testable import ContentEngineSQLite
import Foundation
import SQLiteSwift
import SQLiteSwiftModels
import Testing

/// The tables of an app that writes through a model store. `release` holds the revision.
private struct Release: SQLiteRecord {
    var id: Int64 = 1
    var label: String
    static let idColumn = SQLiteColumn("release_id", \Self.id, .integer), labelColumn = SQLiteColumn("label", \Self.label, .text)
    static let descriptor = SQLiteRecordDescriptor(table: "release", key: idColumn, columns: labelColumn) { row throws(SQLiteError) in
        Release(id: try row.value(idColumn), label: try row.value(labelColumn))
    }
}

private struct Note: SQLiteRecord {
    var id: String
    static let idColumn = SQLiteColumn("note_id", \Self.id, .text)
    static let descriptor = SQLiteRecordDescriptor(table: "note", key: idColumn) { row throws(SQLiteError) in Note(id: try row.value(idColumn)) }
}

private struct Visit: SQLiteRecord {
    var id: String
    static let idColumn = SQLiteColumn("visit_id", \Self.id, .text)
    static let descriptor = SQLiteRecordDescriptor(table: "visit", key: idColumn) { row throws(SQLiteError) in Visit(id: try row.value(idColumn)) }
}

@Suite(.timeLimit(.minutes(1))) struct LiveDatabaseTests {
    /// Supplies the manifest and the schema; the rows come from the database.
    private struct Project: SnapshotSource {
        let id: SourceID = "project"
        func capture(limits: CaptureLimits) async throws -> SourceState {
            SourceState(revision: "1", files: [
                SourceFile(path: "content.json", bytes: Array(#"""
                    {"version":1,"collections":{"notes":{"mode":"records","sources":[{"file":"notes.json"}],
                     "format":{"json":{"layout":"array"}},"schema":"note.schema.json","id":{"field":"/note_id"}}}}
                    """#.utf8)),
                SourceFile(path: "note.schema.json", bytes: Array(#"""
                    {"$schema":"https://json-schema.org/draft/2020-12/schema","type":"object","properties":{"note_id":{"type":"string","minLength":1}}}
                    """#.utf8)),
            ])
        }
    }

    @Test("a commit is published without a call, a broken one keeps the last state, and a foreign write needs a resync")
    func commits() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("content-engine-\(UUID().uuidString).sqlite").path
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
        let table = { (name: String, columns: String) in
            "CREATE TABLE \(name) (\(columns), revision INTEGER NOT NULL CHECK (revision >= 1), incarnation BLOB NOT NULL) STRICT;"
        }
        let database = try await SQLiteDatabase.open(SQLiteConfiguration(path: path), migrations: [
            SQLiteModelSchema.migration(version: 1),
            SQLiteMigration(version: 2, name: "notes", sql: table("release", "release_id INTEGER PRIMARY KEY, label TEXT NOT NULL")
                + table("note", "note_id TEXT PRIMARY KEY") + table("visit", "visit_id TEXT PRIMARY KEY")),
        ])
        let store = SQLiteModelStore(database: database)
        func commit(_ label: String, _ writes: [SQLiteRecordWrite]) async throws {
            let current = try await database.read { (tx) throws(SQLiteError) in try tx.fetchAll(Release.self).first }
            let release = Release(label: label)
            try await store.writeRecords(writes + [current.map { .update(release, expecting: $0.version) } ?? .insert(release)])
        }
        try await commit("r1", [.insert(Note(id: "a"))])

        let source = SQLiteContentSource(
            id: "database", path: path, revision: RevisionQuery(sql: "SELECT label FROM release", tables: ["release"]),
            queries: [RecordQuery(file: "notes.json", table: "note", key: ["note_id"], sql: "SELECT note_id FROM note ORDER BY note_id",
                                  columns: [.init("note_id", .text)])])
        let client = try ContentClient(sources: [Project(), source], revisionCheck: { _ in })
        let live = try LiveContent(client, following: [source.changes(in: store)], policy: RefreshPolicy(maximumAge: nil, firstRetry: .seconds(3600), longestRetry: .seconds(3600)))
        let task = Task { await live.run() }
        var states = live.states().makeAsyncIterator()
        func revision(_ state: LiveContent.State?) -> String? { state?.publication?.revisions["database"] }

        #expect(revision(await states.next()) == "r1")
        try await store.writeRecords([.insert(Visit(id: "one"))])
        try await commit("r2", [.insert(Note(id: "b"))])
        let second = await states.next()
        #expect(revision(second) == "r2")
        #expect(try second?.publication?.snapshot.records("notes").map(\.id) == ["a", "b"])

        // An empty ID violates the schema.
        try await commit("r3", [.insert(Note(id: ""))])
        let broken = await states.next()
        #expect(broken?.error?.stage == .load)
        #expect(revision(broken) == "r2")

        try await database.write { (tx) throws(SQLiteError) in
            try tx.execute("DELETE FROM note WHERE note_id = ''")
            try tx.execute("UPDATE release SET label = 'r4'")
        }
        store.requestResync()
        // Two signals can fall on the broken state, so it may be reported once more.
        var repaired = await states.next()
        while repaired?.error != nil { repaired = await states.next() }
        #expect(revision(repaired) == "r4")

        task.cancel()
        await task.value
        await store.close()
    }
}
