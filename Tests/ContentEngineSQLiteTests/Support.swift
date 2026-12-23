import ContentCollections
import ContentCollectionsMarkdown
import ContentCollectionsYAML
import ContentEngine
@testable import ContentEngineSQLite
import Foundation
import SQLiteSwift
import Synchronization
import Testing

/// Posts as Markdown files and authors as rows. Both live in one scratch directory, which is removed with the fixture.
final class Magazine: Sendable {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("content-engine-\(UUID().uuidString)")
    let database: SQLiteDatabase
    /// The database revision that belongs to each file revision, as the publisher announced it.
    let pairs = Mutex<[String: String]>([:])
    var files: URL { root.appendingPathComponent("files") }
    var databasePath: String { root.appendingPathComponent("authors.sqlite").path }

    static let project = [
        "content.json": #"""
            {"version":1,"collections":{
              "posts":{"mode":"records","sources":[{"directory":"posts","matching":"*.md"}],
                "format":{"markdown":{"frontmatter":"yaml"}},"schema":"schemas/post.json","id":"fileStem","references":{"/author":"authors"}},
              "authors":{"mode":"records","sources":[{"file":"records/authors.json"}],
                "format":{"json":{"layout":"array"}},"schema":"schemas/author.json","id":{"field":"/slug"}}}}
            """#,
        "schemas/post.json": #"""
            {"$schema":"https://json-schema.org/draft/2020-12/schema","type":"object","required":["title","author"],
             "properties":{"title":{"type":"string"},"author":{"type":"string"}},"additionalProperties":false}
            """#,
        "schemas/author.json": #"""
            {"$schema":"https://json-schema.org/draft/2020-12/schema","type":"object","required":["slug","name"],
             "properties":{"slug":{"type":"string"},"name":{"type":"string","minLength":1}},"additionalProperties":false}
            """#,
        "posts/hello.md": "---\ntitle: Hello\nauthor: ann\n---\nFirst post.\n",
    ]
    static let revision = RevisionQuery(sql: "SELECT value FROM meta WHERE key = 'revision'", tables: ["meta"])
    static let authors = RecordQuery(file: "records/authors.json", table: "authors", key: ["slug"],
                                     sql: "SELECT slug, name FROM authors ORDER BY slug",
                                     columns: [.init("slug", .text), .init("name", .text)])

    init() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // No STRICT and no foreign key: a producer can be wrong, and the engine has to notice.
        database = try await SQLiteDatabase.open(SQLiteConfiguration(path: root.appendingPathComponent("authors.sqlite").path), migrations: [
            SQLiteMigration(version: 1, name: "authors", sql: "CREATE TABLE meta (key, value); CREATE TABLE authors (slug, name);"),
        ])
        try write(Self.project)
        try await commit("db1", ["INSERT INTO authors VALUES ('ann', 'Ann'), ('bo', 'Bo')"])
        try announce("db1")
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func write(_ files: [String: String]) throws {
        for (path, text) in files {
            let file = self.files.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
    }

    func commit(_ revision: String, _ statements: [String] = []) async throws {
        try await database.write { (tx) throws(SQLiteError) in
            for sql in statements { try tx.execute(sql) }
            try tx.execute("DELETE FROM meta")
            try tx.execute("INSERT INTO meta VALUES ('revision', ?)", [.text(revision)])
        }
    }

    /// Says that the files as they are now belong to this database revision.
    func announce(_ databaseRevision: String) throws {
        let revision = try FileSource.revision(of: FileSource.copy(files))
        pairs.withLock { $0[revision] = databaseRevision }
    }

    struct Mismatch: Error, Equatable {}
    var check: RevisionCheck {
        { [self] revisions in
            guard let files = revisions["files"], pairs.withLock({ $0[files] }) == revisions["database"] else { throw Mismatch() }
        }
    }

    var fileSource: FileSource { FileSource(id: "files", directory: files) }
    func databaseSource(_ queries: [RecordQuery] = [authors], revision: RevisionQuery = revision) -> SQLiteContentSource {
        SQLiteContentSource(id: "database", path: databasePath, revision: revision, queries: queries)
    }

    func client(_ sources: [any SnapshotSource]? = nil, limits: CaptureLimits = CaptureLimits()) throws -> ContentClient {
        try ContentClient(sources: sources ?? [fileSource, databaseSource()],
                          formats: .standard.registeringMarkdown(frontmatter: ["yaml": .yaml]), limits: limits, revisionCheck: check)
    }
}

/// Lets a test act at a fixed point inside a synchronous read transaction.
final class Signal: Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    func raise() { semaphore.signal() }
    func wait() -> Bool { semaphore.wait(timeout: .now() + 20) == .success }
}

/// The engine error that `body` throws; any other outcome is recorded as a failure.
func engineError(_ body: () async throws -> Void) async -> ContentEngineError? {
    do { try await body(); Issue.record("expected an error"); return nil }
    catch let error as ContentEngineError { return error }
    catch { Issue.record("unexpected error \(error)"); return nil }
}

func author(_ slug: String) -> ContentOrigin {
    ContentOrigin(source: "database", place: .record(RecordOrigin(table: "authors", key: [.init("slug", slug)])))
}
