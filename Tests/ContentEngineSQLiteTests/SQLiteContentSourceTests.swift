import ContentCollections
import ContentEngine
@testable import ContentEngineSQLite
import Foundation
import SQLiteSwift
import Testing

@Suite struct SQLiteContentSourceTests {
    private func captureError(_ source: SQLiteContentSource, _ limits: CaptureLimits = CaptureLimits()) async -> CaptureError? {
        await #expect(throws: CaptureError.self) { try await source.capture(limits: limits) }
    }

    @Test("a database that the app keeps open gives the same state as its file")
    func openDatabase() async throws {
        let magazine = try await Magazine()
        let owned = SQLiteContentSource(id: "database", database: magazine.database, revision: Magazine.revision, queries: [Magazine.authors])
        let one = try await owned.capture(limits: CaptureLimits()), two = try await magazine.databaseSource().capture(limits: CaptureLimits())
        #expect(one.files == two.files && one.revision == two.revision)
    }

    @Test("values are kept exactly, NULL is null or absent, and a key can have several columns")
    func projection() async throws {
        let magazine = try await Magazine()
        try await magazine.commit("db1", ["CREATE TABLE price (region, id, amount, active, note)",
                                          "INSERT INTO price VALUES ('eu', 9007199254740993, '12.00', 1, NULL), ('us', 1, '0.10', 0, '007')"])
        let query = RecordQuery(file: "p.json", table: "price", key: ["region", "id"],
                                sql: "SELECT region, id, amount, active, note FROM price ORDER BY region, id",
                                columns: [.init("region", .text), .init("id", .integer), .init("amount", .json), .init("active", .boolean),
                                          .init("note", .text, ifNull: .omit)])
        let file = try #require(try await magazine.databaseSource([query]).capture(limits: CaptureLimits()).files.first)
        #expect(String(decoding: file.bytes, as: UTF8.self) == #"""
            [
            {"region":"eu","id":9007199254740993,"amount":12.00,"active":true},
            {"region":"us","id":1,"amount":0.10,"active":false,"note":"007"}
            ]

            """#)
        #expect(file.records?.map(\.description) == [#"price[region="eu", id="9007199254740993"]"#, #"price[region="us", id="1"]"#])
    }

    @Test("no rows are an empty array")
    func noRows() async throws {
        let magazine = try await Magazine()
        try await magazine.commit("db1", ["DELETE FROM authors"])
        let state = try await magazine.databaseSource().capture(limits: CaptureLimits())
        #expect(state.files == [SourceFile(path: "records/authors.json", bytes: Array("[]\n".utf8), records: [])])
    }

    @Test("an unreadable or repeated key is refused", arguments: [
        ("INSERT INTO authors VALUES (NULL, 'x')", ContentError.Code.decode), ("INSERT INTO authors VALUES (1.5, 'x')", .decode),
        ("INSERT INTO authors VALUES ('ann', 'x')", .configuration),
    ])
    func badKey(_ sql: String, _ code: ContentError.Code) async throws {
        let magazine = try await Magazine()
        try await magazine.commit("db1", [sql])
        let error = await captureError(magazine.databaseSource())
        #expect(error?.code == code)
        guard case .record(let record)? = error?.place else { Issue.record("expected a record"); return }
        #expect(record.table == "authors")
    }

    @Test("a wrong declaration is refused")
    func declaration() async throws {
        let magazine = try await Magazine()
        func query(key: [String], _ columns: [RecordColumn]) -> SQLiteContentSource {
            magazine.databaseSource([RecordQuery(file: "a.json", table: "authors", key: key, sql: "SELECT slug, name FROM authors", columns: columns)])
        }
        let slug = RecordColumn("slug", .text), name = RecordColumn("name", .text)
        for source in [query(key: [], [slug, name]), query(key: ["id"], [slug, name]), query(key: ["name"], [slug, .init("name", .json)]),
                       query(key: ["slug"], [slug, slug]), query(key: ["slug"], [name, slug])] {
            #expect(await captureError(source)?.code == .configuration)
        }
    }

    @Test("a missing, repeated, empty or non-text revision is refused", arguments: [
        [], ["INSERT INTO meta VALUES ('revision', 'a'), ('revision', 'b')"], ["INSERT INTO meta VALUES ('revision', '')"],
        ["INSERT INTO meta VALUES ('revision', 7)"],
    ])
    func revision(_ statements: [String]) async throws {
        let magazine = try await Magazine()
        try await magazine.database.write { (tx) throws(SQLiteError) in
            try tx.execute("DELETE FROM meta")
            for sql in statements { try tx.execute(sql) }
        }
        #expect(await captureError(magazine.databaseSource())?.code == .readFailed)
    }

    @Test("limits for rows, bytes and instructions reject the capture")
    func limits() async throws {
        let magazine = try await Magazine()
        #expect(await captureError(magazine.databaseSource(), CaptureLimits(maxRecords: 1))?.code == .limitExceeded)
        #expect(await captureError(magazine.databaseSource(), CaptureLimits(maxTotalBytes: 20))?.code == .limitExceeded)
        let endless = RecordQuery(file: "n.json", table: "n", key: ["i"],
                                  sql: "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n) SELECT i FROM n WHERE i < 0",
                                  columns: [.init("i", .integer)])
        let source = SQLiteContentSource(id: "database", path: magazine.databasePath, revision: Magazine.revision, queries: [endless],
                                         maxInstructions: 100_000)
        #expect(await captureError(source, CaptureLimits(timeout: .seconds(60)))?.code == .limitExceeded)
    }

    @Test("a query reads only the tables it declares, and a database error reveals no path or statement")
    func confinement() async throws {
        let magazine = try await Magazine()
        try await magazine.commit("db1", ["CREATE TABLE private (slug, name)"])
        let query = RecordQuery(file: "a.json", table: "authors", key: ["slug"], sql: "SELECT slug, name FROM private",
                                columns: [.init("slug", .text), .init("name", .text)])
        let denied = await captureError(magazine.databaseSource([query]))
        #expect(denied?.code == .readFailed && denied?.description.contains("private") == false)
        let missing = SQLiteContentSource(id: "database", path: magazine.root.path + "/missing.sqlite", revision: Magazine.revision, queries: [])
        #expect(await captureError(missing)?.description.contains(magazine.root.path) == false)
    }

    @Test("a cancelled capture throws CancellationError")
    func cancelled() async throws {
        let magazine = try await Magazine()
        let source = magazine.databaseSource()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await source.capture(limits: CaptureLimits())
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
