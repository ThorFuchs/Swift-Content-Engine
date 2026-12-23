import ContentCollections
import ContentEngine
@testable import ContentEngineSQLite
import Foundation
import SQLiteSwift
import Testing

/// The acceptance of the first slice, by number. 5 to 7 are in `ContentClientTests`, 10 is `Scripts/check-files-only.sh`.
@Suite struct AcceptanceTests {
    @Test("1: Markdown posts and author rows form one snapshot with a resolved reference and a way back")
    func oneSnapshot() async throws {
        let magazine = try await Magazine()
        let publication = try await magazine.client().refresh()
        let post = try #require(try publication.snapshot.entry("posts", id: "hello"))
        let ann = try #require(try publication.snapshot.resolve(post, at: "/author"))
        #expect(ann.id == "ann" && post.body?.markdown.contains("First post.") == true)
        #expect(publication.revisions["database"] == "db1")
        #expect(publication.origin(of: ann) == author("ann"))
        guard case .file(let location)? = publication.origin(of: post)?.place else { Issue.record("expected a file"); return }
        #expect(publication.origin(of: post)?.source == "files" && location.file == "posts/hello.md" && location.line != nil)
        for entry in try publication.snapshot.records("authors") { #expect(publication.origin(of: entry) == author(try #require(entry.id))) }
    }

    @Test("2: revisions that do not belong together are refused although every reference is valid")
    func revisions() async throws {
        let magazine = try await Magazine(), client = try magazine.client()
        let first = try await client.refresh()
        try await magazine.commit("db2", ["UPDATE authors SET name = 'Ann Two' WHERE slug = 'ann'"])
        let error = await engineError { try await client.refresh() }
        #expect(error?.stage == .revisions && error?.revisionError is Magazine.Mismatch)
        #expect(await client.current?.snapshot === first.snapshot)
        // The same rows are valid as soon as they are announced, so only the revisions were the reason.
        try magazine.announce("db2")
        #expect(try await client.refresh().revisions["database"] == "db2")
    }

    @Test("3: a broken row is reported with table and key, without its value", arguments: [
        ("CAST(271828.5 AS REAL)", "271828"), ("x'5345'", "SE"), ("271828", "271828"),
    ])
    func brokenRow(_ value: String, _ secret: String) async throws {
        let magazine = try await Magazine(), client = try magazine.client()
        let first = try await client.refresh()
        try await magazine.commit("db1", ["UPDATE authors SET name = \(value) WHERE slug = 'bo'"])
        let error = await engineError { try await client.refresh() }
        #expect(error?.stage == .capture)
        #expect(error?.problems.map(\.origin) == [author("bo")])
        #expect(error?.problems.first?.pointer == "/name" && error?.problems.first?.code == .decode)
        let text = try #require(error.map { "\($0)" })
        #expect(!text.contains(secret) && !text.contains(magazine.root.path))
        #expect(await client.current?.snapshot === first.snapshot)
    }

    @Test("3: a row that violates the schema is reported with table and key as well")
    func invalidRow() async throws {
        let magazine = try await Magazine(), client = try magazine.client()
        try await magazine.commit("db1", ["UPDATE authors SET name = '' WHERE slug = 'bo'"])
        let error = await engineError { try await client.refresh() }
        #expect(error?.stage == .load && error?.problems.map(\.code) == [.schemaViolation])
        #expect(error?.problems.first?.origin == author("bo") && error?.problems.first?.pointer == "/name")
    }

    @Test("4: a missing author is reported at the post, and no row disappears silently")
    func missingAuthor() async throws {
        let magazine = try await Magazine(), client = try magazine.client()
        let first = try await client.refresh()
        try await magazine.commit("db1", ["DELETE FROM authors WHERE slug = 'ann'"])
        let error = await engineError { try await client.refresh() }
        let problem = try #require(error?.problems.first)
        #expect(error?.stage == .load && error?.problems.count == 1 && problem.code == .danglingReference)
        #expect(problem.location?.file == "posts/hello.md" && problem.origin?.source == "files" && problem.pointer == "/author")
        #expect(await client.current?.snapshot === first.snapshot)
        #expect(try first.snapshot.records("authors").count == 2)
    }

    @Test("8: a commit during the capture is completely in the state or not at all")
    func concurrentCommit() async throws {
        let magazine = try await Magazine()
        let started = Signal(), committed = Signal()
        var source = magazine.databaseSource()
        source.afterFirstRead = { started.raise(); #expect(committed.wait()) }
        let paused = source
        let capture = Task { try await paused.capture(limits: CaptureLimits(timeout: .seconds(60))) }
        // The source has read revision db1 and not yet the authors.
        await Task.detached { #expect(started.wait()) }.value
        try await magazine.commit("db2", ["DELETE FROM authors", "INSERT INTO authors VALUES ('cy', 'Cy')"])
        committed.raise()
        let old = try await capture.value, new = try await magazine.databaseSource().capture(limits: CaptureLimits())
        #expect(old.revision == "db1" && old.files[0].records?.map(\.key.first?.value) == ["ann", "bo"])
        #expect(new.revision == "db2" && new.files[0].records?.map(\.key.first?.value) == ["cy"])
    }

    @Test("9: equal content has the same generation, whatever the order of the sources")
    func generation() async throws {
        let magazine = try await Magazine()
        let one = try await magazine.client([magazine.fileSource, magazine.databaseSource()]).refresh()
        let two = try await magazine.client([magazine.databaseSource(), magazine.fileSource]).refresh()
        #expect(one.snapshot.generation == two.snapshot.generation)
        try await magazine.commit("db1", ["INSERT INTO authors VALUES ('cy', 'Cy')"])
        #expect(try await magazine.client().refresh().snapshot.generation != one.snapshot.generation)
    }
}
