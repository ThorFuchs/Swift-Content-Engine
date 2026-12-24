import ContentCollections
import ContentCollectionsMarkdown
import ContentCollectionsYAML
import ContentEngine
import ContentEngineSQLite
import Foundation
import SQLiteSwift

// Posts are Markdown files, authors are rows. The client loads both into one validated snapshot, follows the reference
// from a post to its author, and finds the way back from the author to the row.

// MARK: The producer

/// Says which export of the files and which revision of the database belong together. The producer writes it last and
/// replaces it atomically.
struct Release: Codable {
    let export: String
    let filesRevision: String
    let databaseRevision: String

    static func read(_ root: URL) throws -> Release {
        try JSONDecoder().decode(Release.self, from: Data(contentsOf: root.appendingPathComponent("release.json")))
    }
}

/// Writes exports that never change afterwards, and announces releases.
struct Producer {
    let root: URL
    let database: SQLiteDatabase

    func export(_ name: String, from project: URL) throws {
        let exports = root.appendingPathComponent("exports")
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: project, to: exports.appendingPathComponent(name))
    }

    func commit(_ revision: String, _ statements: [String]) async throws {
        try await database.write { (tx) throws(SQLiteError) in
            for sql in statements { try tx.execute(sql) }
            try tx.execute("INSERT OR REPLACE INTO meta VALUES ('revision', ?)", [.text(revision)])
        }
    }

    func announce(export: String, databaseRevision: String) throws {
        let files = try FileSource.copy(root.appendingPathComponent("exports").appendingPathComponent(export))
        let release = Release(export: export, filesRevision: try FileSource.revision(of: files), databaseRevision: databaseRevision)
        try JSONEncoder().encode(release).write(to: root.appendingPathComponent("release.json"), options: .atomic)
    }
}

// MARK: The client

enum ReleaseError: Error { case mixedRevisions }

func makeClient(_ root: URL, database path: String) throws -> ContentClient {
    try ContentClient(
        sources: [
            // Follows the announced export. The export itself is never written again.
            FileSource(id: "files") { root.appendingPathComponent("exports").appendingPathComponent(try Release.read(root).export) },
            SQLiteContentSource(
                id: "database", path: path,
                revision: RevisionQuery(sql: "SELECT value FROM meta WHERE key = 'revision'", tables: ["meta"]),
                queries: [RecordQuery(file: "records/authors.json", table: "authors", key: ["slug"],
                                      sql: "SELECT slug, name FROM authors ORDER BY slug",
                                      columns: [.init("slug", .text), .init("name", .text)])]),
        ],
        formats: .standard.registeringMarkdown(frontmatter: ["yaml": .yaml]),
        // Only the app knows what belongs together.
        revisionCheck: { revisions in
            let release = try Release.read(root)
            guard revisions == ["files": release.filesRevision, "database": release.databaseRevision] else { throw ReleaseError.mixedRevisions }
        })
}

/// Refreshes and prints the way from every post to its author and back to the row.
func show(_ step: String, _ client: ContentClient, _ database: SQLiteDatabase) async throws {
    print("\n\(step)")
    do { try await client.refresh() } catch let error as ContentEngineError { print("refused: \(error)") }
    guard let publication = await client.current else { return }
    print("current: \(publication.revisions["database"] ?? "-")")
    for post in try publication.snapshot.records("posts") {
        guard let author = try publication.snapshot.resolve(post, at: "/author"),
              let postOrigin = publication.origin(of: post), let authorOrigin = publication.origin(of: author) else { continue }
        print("  \(post.id ?? "-")  \(postOrigin)")
        print("    -> \(author.id ?? "-")  \(authorOrigin)")
        // The origin is enough to find the row again.
        guard case .record(let record) = authorOrigin.place, record.table == "authors", let slug = record.key.first?.value else { continue }
        let rows = try await database.read { (tx) throws(SQLiteError) in
            try tx.queryRaw("SELECT rowid, name FROM authors WHERE slug = ?", [.text(Array(slug.utf8))])
        }
        if let row = rows.first, case .integer(let id) = row.values[0], case .text(let name) = row.values[1] {
            print("    -> row \(id) in the database now: \(String(decoding: name, as: UTF8.self))")
        }
    }
}

// MARK: The story

let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("project")
let root = FileManager.default.temporaryDirectory.appendingPathComponent("magazine-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }

let path = root.appendingPathComponent("magazine.sqlite").path
let database = try await SQLiteDatabase.open(SQLiteConfiguration(path: path), migrations: [
    SQLiteMigration(version: 1, name: "magazine", sql: """
        CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        CREATE TABLE authors (slug TEXT PRIMARY KEY, name);
        """),
])
let producer = Producer(root: root, database: database)
let client = try makeClient(root, database: path)

try producer.export("one", from: project)
try await producer.commit("rows-1", ["INSERT INTO authors VALUES ('ann', 'Ann Example'), ('bo', 'Bo Sample')"])
try producer.announce(export: "one", databaseRevision: "rows-1")
try await show("Release 1", client, database)

try await producer.commit("rows-2", ["UPDATE authors SET name = 'Bo B. Sample' WHERE slug = 'bo'"])
try await show("The rows are newer than the announced release", client, database)

try producer.announce(export: "one", databaseRevision: "rows-2")
try await show("Release 2", client, database)

try await producer.commit("rows-3", ["UPDATE authors SET name = 1.5 WHERE slug = 'bo'"])
try producer.announce(export: "one", databaseRevision: "rows-3")
try await show("Release 3 has a broken row", client, database)

try await producer.commit("rows-4", ["DELETE FROM authors WHERE slug = 'bo'"])
try producer.announce(export: "one", databaseRevision: "rows-4")
try await show("Release 4 lacks an author", client, database)
await database.close()
