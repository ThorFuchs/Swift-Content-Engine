import ContentCollections
import ContentEngine
import ContentEngineSQLite
import Foundation
import SQLiteSwift
import Testing

/// A source of the host for files that are stored as rows. The article MovingFromTheSample shows this code.
struct StoredFiles: SnapshotSource {
    let id: SourceID = "stored"
    let path: String
    /// For the test of a commit between two captures.
    var afterCapture: (@Sendable () async throws -> Void)?

    func capture(limits: CaptureLimits) async throws -> SourceState {
        var configuration = SQLiteSourceConfiguration(path: path, mode: .live)
        configuration.confinement = SQLiteConfinement(tables: .only(["meta", "resources"]), functions: [])
        configuration.operationLimits = SQLiteOperationLimits(timeout: limits.timeout, maxInstructions: 50_000_000)
        let bytes = max(limits.maxTotalBytes, 1 << 16)
        configuration.limits = SQLiteLimits(defaultMaxResultBytes: min(1 << 20, bytes), hardMaxResultBytes: bytes)

        // One transaction for the revision and all files. It has ended before a row is checked.
        let source = try await SQLiteSource.open(configuration)
        let result: Result<([SQLiteRawRow], [SQLiteRawRow]), SQLiteError>
        do throws(SQLiteError) {
            result = .success(try await source.read { (tx) throws(SQLiteError) in
                (try tx.queryRaw("SELECT value FROM meta WHERE key = 'revision'"),
                 try tx.queryRaw("SELECT path, bytes FROM resources WHERE published = 1 ORDER BY path",
                                 limits: SQLiteQueryLimits(maxRows: limits.maxFiles, maxBytes: bytes)))
            })
        } catch { result = .failure(error) }
        await source.close()
        let (marker, rows) = try result.get()

        guard marker.count == 1, case .text(let text) = marker[0].values[0], let revision = String(validating: text, as: UTF8.self) else {
            throw CaptureError(.readFailed, "the database has no single text revision")
        }
        let files = try rows.enumerated().map { index, row in
            guard case .text(let name) = row.values[0], let path = String(validating: name, as: UTF8.self),
                  case .blob(let bytes) = row.values[1] else {
                throw CaptureError(.decode, "stored file \(index + 1) needs a text path and BLOB bytes")
            }
            return SourceFile(path: path, bytes: bytes)   // the client checks the path and the size
        }
        try await afterCapture?()
        return SourceState(revision: revision, files: files)
    }
}

@Suite struct StoredFilesTests {
    struct Mismatch: Error {}

    /// Puts the project of the fixture into the table `resources`.
    private func stored(_ magazine: Magazine) async throws {
        try await magazine.database.write { (tx) throws(SQLiteError) in
            try tx.execute("CREATE TABLE resources (path, bytes, published)")
            for (path, text) in Magazine.project {
                try tx.execute("INSERT INTO resources VALUES (?, ?, 1)", [.text(path), .blob(Array(text.utf8))])
            }
        }
    }

    private func client(_ magazine: Magazine, _ files: StoredFiles) throws -> ContentClient {
        try ContentClient(sources: [files, magazine.databaseSource()], formats: .standard.registeringMarkdown(frontmatter: ["yaml": .yaml])) {
            // Two captures, two transactions: only equal revisions belong together.
            guard $0["stored"] == $0["database"] else { throw Mismatch() }
        }
    }

    @Test("files and records of one database give the same content as a directory and the records")
    func sameContent() async throws {
        let magazine = try await Magazine()
        try await stored(magazine)
        let publication = try await client(magazine, StoredFiles(path: magazine.databasePath)).refresh()
        #expect(try await publication.snapshot.generation == magazine.client().refresh().snapshot.generation)
        #expect(publication.revisions == ["stored": "db1", "database": "db1"])
    }

    @Test("a commit between the two captures is refused, and the next refresh gets the new state")
    func commitBetweenCaptures() async throws {
        let magazine = try await Magazine()
        try await stored(magazine)
        var files = StoredFiles(path: magazine.databasePath)
        files.afterCapture = { [magazine] in
            // The first refresh sees db2 for the records only.
            guard try await magazine.database.read({ (tx) throws(SQLiteError) in try tx.queryRaw("SELECT 1 FROM authors WHERE slug = 'cy'").isEmpty })
            else { return }
            try await magazine.commit("db2", ["INSERT INTO authors VALUES ('cy', 'Cy')"])
        }
        let client = try client(magazine, files)
        let error = await engineError { try await client.refresh() }
        #expect(error?.stage == .revisions && error?.revisionError is Mismatch)
        #expect(await client.current == nil)
        #expect(try await client.refresh().snapshot.records("authors").count == 3)
    }

    @Test("a stored path or value that is no file is refused, and the last publication stays", arguments: [
        "INSERT INTO resources VALUES ('../outside.json', x'7B7D', 1)", "INSERT INTO resources VALUES ('records/authors.json', x'5B5D', 1)",
        "INSERT INTO resources VALUES ('note.txt', 'text', 1)",
    ])
    func refused(_ insert: String) async throws {
        let magazine = try await Magazine()
        try await stored(magazine)
        let client = try client(magazine, StoredFiles(path: magazine.databasePath)), first = try await client.refresh()
        try await magazine.commit("db2", [insert])
        #expect(await engineError { try await client.refresh() } != nil)
        #expect(await client.current?.snapshot === first.snapshot)
    }
}
