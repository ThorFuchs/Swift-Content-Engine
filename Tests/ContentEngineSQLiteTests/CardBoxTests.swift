import ContentCollections
import ContentEngine
import ContentEngineSQLite
import Foundation
import SQLiteSwift
import Testing

/// The database of another app: cards of several types with their fields in one JSON column, references between cards,
/// and pictures that stay outside the engine. The app decides which cards are released.
@Suite struct CardBoxTests {
    private static let released = "id IN (SELECT card FROM released) AND trashed = 0"

    /// The fields of the type `book`. References are cut down to released cards, or one missing card would refuse the load.
    private static let books = RecordQuery(
        file: "records/type-book.json", table: "cards", key: ["id"],
        sql: """
            SELECT id, (SELECT json_group_array(one.value ->> '$.card') FROM json_each(cards.fields, '$.authors') AS one
                        WHERE one.value ->> '$.card' IN (SELECT id FROM cards WHERE \(released))) AS authors,
                   fields -> '$.price' AS price
            FROM cards WHERE type = 'book' AND \(released) ORDER BY id
            """,
        columns: [.init("id", .text), .init("authors", .json), .init("price", .json, ifNull: .omit)],
        otherTables: ["released", "json_each"], functions: ["->", "->>", "json_group_array"])

    private static let cards = RecordQuery(
        file: "records/cards.json", table: "cards", key: ["id"],
        sql: "SELECT id, title, lower(hex(picture)) AS picture FROM cards WHERE \(released) ORDER BY id",
        columns: [.init("id", .text), .init("title", .text), .init("picture", .text)],
        otherTables: ["released"], functions: ["lower", "hex"])

    private static let project = [
        "content.json": #"""
            {"version":1,"collections":{
              "cards":{"mode":"records","sources":[{"file":"records/cards.json"}],"format":{"json":{"layout":"array"}},
                "schema":"schemas/any.json","id":{"field":"/id"}},
              "type-book":{"mode":"records","sources":[{"file":"records/type-book.json"}],"format":{"json":{"layout":"array"}},
                "schema":"schemas/any.json","id":{"field":"/id"},"references":{"/id":"cards","/authors/*":"cards"}}}}
            """#,
        "schemas/any.json": #"{"$schema":"https://json-schema.org/draft/2020-12/schema","type":"object","required":["id"]}"#,
    ]

    @Test("a box with typed cards loads with exact numbers and checked references, and only what is released")
    func box() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("card-box-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("project"), path = root.appendingPathComponent("box.sqlite").path
        try FileManager.default.createDirectory(at: project.appendingPathComponent("schemas"), withIntermediateDirectories: true)
        for (file, text) in Self.project { try Data(text.utf8).write(to: project.appendingPathComponent(file)) }
        let database = try await SQLiteDatabase.open(SQLiteConfiguration(path: path), migrations: [
            SQLiteMigration(version: 1, name: "box", sql: """
                CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL) STRICT;
                CREATE TABLE cards (id TEXT PRIMARY KEY, type TEXT, title TEXT NOT NULL, fields TEXT NOT NULL,
                                    picture BLOB NOT NULL DEFAULT x'', trashed INTEGER NOT NULL DEFAULT 0) STRICT;
                CREATE TABLE released (card TEXT PRIMARY KEY) STRICT;
                INSERT INTO meta VALUES ('box', 'b1'), ('revision', '7');
                INSERT INTO cards VALUES
                    ('ann', 'person', 'Ann', '{}', x'', 0), ('bo', 'person', 'Bo', '{}', x'', 1), ('cy', 'person', 'Cy', '{}', x'', 0),
                    ('tide', 'book', 'The Tide', '{"authors":[{"card":"ann"},{"card":"bo"},{"card":"cy"}],"price":19.90}', x'00FF', 0);
                INSERT INTO released VALUES ('ann'), ('bo'), ('tide');
                """),
        ])
        let source = SQLiteContentSource(
            id: "box", path: path,
            // Two boxes can both be at revision 7.
            revision: RevisionQuery(sql: """
                SELECT (SELECT value FROM meta WHERE key = 'box') || ':' || (SELECT value FROM meta WHERE key = 'revision')
                """, tables: ["meta"]),
            queries: [Self.cards, Self.books])
        let release = root.appendingPathComponent("release.json")
        try ContentRelease(name: "one", revisions: ["project": try FileSource.revision(of: project), "box": "b1:7"]).write(to: release)
        let client = try ContentClient(sources: [FileSource(id: "project", directory: project), source],
                                       revisionCheck: ContentRelease.check(at: release))
        let publication = try await client.refresh()
        await database.close()

        #expect(try publication.snapshot.records("cards").compactMap(\.id) == ["ann", "tide"])
        let tide = try #require(try publication.snapshot.entry("type-book", id: "tide"))
        // Bo is in the trash and Cy is not released.
        #expect(try publication.snapshot.resolveAll(tide, at: "/authors/*").compactMap(\.id) == ["ann"])
        #expect(publication.origin(of: tide)?.description == #"box: cards[id="tide"]"#)
        let text = try #require(publication.files["records/type-book.json"].map { String(decoding: $0, as: UTF8.self) })
        #expect(text.contains(#""price":19.90"#))
        // The app finds the picture under this name in its own directory.
        #expect(publication.files["records/cards.json"].map { String(decoding: $0, as: UTF8.self) }?.contains(#""picture":"00ff""#) == true)
    }
}
