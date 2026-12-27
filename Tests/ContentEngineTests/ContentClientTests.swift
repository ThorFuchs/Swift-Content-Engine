import ContentCollections
@testable import ContentEngine
import Foundation
import Testing

@Suite struct ContentClientTests {
    static func source(_ id: SourceID, _ paths: String...) -> ScriptedSource {
        ScriptedSource(id) { _ in SourceState(revision: "r", files: paths.map { SourceFile(path: $0, bytes: [1]) }) }
    }

    // MARK: Acceptance 5

    @Test("the same path in two sources is refused and both sources are named")
    func samePath() async throws {
        let client = try ContentClient(sources: [Self.source("one", "a/b.json"), Self.source("two", "a/b.json")], revisionCheck: { _ in })
        let error = await engineError { try await client.refresh() }
        #expect(error?.stage == .merge)
        #expect(error?.problems.first?.origin == ContentOrigin(source: "two", place: .file(ContentLocation(file: "a/b.json"))))
        #expect(error?.problems.first?.message.contains("'one'") == true)
    }

    @Test("a path that is a file in one source and a directory in the other is refused", arguments: [("a", "a/b"), ("a/b", "a")])
    func fileAgainstDirectory(_ one: String, _ two: String) async throws {
        let client = try ContentClient(sources: [Self.source("one", one), Self.source("two", two)], revisionCheck: { _ in })
        let error = await engineError { try await client.refresh() }
        #expect(error?.stage == .merge && error?.problems.first?.message.contains("both a file and a directory") == true)
    }

    @Test("two Unicode spellings of a file or directory are refused, also within one source",
          arguments: [("caf\u{E9}.json", "cafe\u{301}.json"), ("caf\u{E9}/a.json", "cafe\u{301}/b.json")])
    func unicodeSpellings(_ one: String, _ two: String) async throws {
        for sources in [[Self.source("one", one), Self.source("two", two)], [Self.source("one", one, two)]] {
            let client = try ContentClient(sources: sources, revisionCheck: { _ in })
            let error = await engineError { try await client.refresh() }
            #expect(error?.stage == .merge && error?.problems.first?.message.contains("Unicode spelling") == true)
        }
    }

    @Test("an unsafe path is refused", arguments: ["/etc/x", "~/x", "", "a//b", "a/../b", "./a", "a\0b", "a/\u{301}b"])
    func unsafePath(_ path: String) async throws {
        let client = try ContentClient(sources: [Self.source("one", path)])
        #expect(await engineError { try await client.refresh() }?.stage == .merge)
    }

    // MARK: Acceptance 6

    @Test("of two overlapping refreshes the newer state is published last")
    func overlap() async throws {
        let captured = Gate(), release = Gate(), latest = Latest("r1")
        let source = ScriptedSource("notes") { number in
            let revision = await latest.value
            if number == 1 { await captured.open(); await release.wait() }
            return Notes.state(revision, revision)
        }
        let client = try ContentClient(sources: [source])
        let older = Task { try await client.refresh() }
        // The first refresh holds r1 and is stopped. Meanwhile r2 appears and the second refresh is requested.
        await captured.wait()
        await latest.set("r2")
        let newer = Task { try await client.refresh() }
        while await client.admitted < 2 { await Task.yield() }
        #expect(await source.captures == 1)
        await release.open()
        #expect(try await older.value.revisions["notes"] == "r1")
        #expect(try await newer.value.revisions["notes"] == "r2")
        #expect(try await client.current?.noteIDs == ["r2"])
    }

    @Test("a refresh after a failed one still runs")
    func failureDoesNotBlock() async throws {
        struct Broken: Error {}
        let client = try ContentClient(sources: [ScriptedSource("notes") { number in
            if number == 2 { throw Broken() }
            return Notes.state("r\(number)", "n\(number)")
        }])
        try await client.refresh()
        let error = await engineError { try await client.refresh() }
        #expect(error?.stage == .capture && error?.problems.first?.source == "notes")
        #expect(await client.current?.revisions == ["notes": "r1"])
        #expect(try await client.refresh().noteIDs == ["n3"])
    }

    // MARK: Acceptance 7

    @Test("cancelling during a capture changes nothing")
    func cancelCapture() async throws {
        let captured = Gate(), release = Gate()
        let client = try ContentClient(sources: [ScriptedSource("notes") { number in
            if number == 2 { await captured.open(); await release.wait() }
            return Notes.state("r\(number)", "n\(number)")
        }])
        let first = try await client.refresh()
        let second = Task { try await client.refresh() }
        await captured.wait()
        second.cancel()
        // The source ignores the cancellation and returns a complete state. It must not be published anyway.
        await release.open()
        await #expect(throws: CancellationError.self) { try await second.value }
        #expect(await client.current?.snapshot === first.snapshot)
        #expect(try await client.refresh().noteIDs == ["n3"])
    }

    @Test("cancelling during the load changes nothing")
    func cancelLoad() async throws {
        let format = PausingFormat()
        let formats = ContentFormatRegistry.standard.registering("pausing") { _ in format }
        let manifest = SourceFile(path: "content.json", bytes: Array(String(decoding: Notes.manifest.bytes, as: UTF8.self)
            .replacingOccurrences(of: #"{"json":{"layout":"array"}}"#, with: #""pausing""#).utf8))
        let client = try ContentClient(sources: [ScriptedSource("notes") { number in
            SourceState(revision: "r\(number)", files: [manifest, Notes.schema, Notes.file("n\(number)")])
        }], formats: formats)
        let first = try await client.refresh()
        format.arm()
        let second = Task { try await client.refresh() }
        await format.reached.wait()
        second.cancel()
        format.resume()
        await #expect(throws: CancellationError.self) { try await second.value }
        #expect(await client.current?.snapshot === first.snapshot)
        #expect(await client.current?.revisions == ["notes": "r1"])
    }

    @Test("cancelling a waiting refresh leaves the running one alone")
    func cancelWaiting() async throws {
        let captured = Gate(), release = Gate()
        let source = ScriptedSource("notes") { number in
            await captured.open(); await release.wait()
            return Notes.state("r\(number)", "n\(number)")
        }
        let client = try ContentClient(sources: [source])
        let first = Task { try await client.refresh() }
        await captured.wait()
        let second = Task { try await client.refresh() }
        while await client.admitted < 2 { await Task.yield() }
        second.cancel()
        await release.open()
        #expect(try await first.value.noteIDs == ["n1"])
        await #expect(throws: CancellationError.self) { try await second.value }
        #expect(await source.captures == 1)
    }

    // MARK: The complete state

    @Test("a publication contains the manifest, the schemas and generated files")
    func files() async throws {
        let client = try ContentClient(sources: [
            ScriptedSource("files") { _ in SourceState(revision: "r", files: [Notes.manifest, Notes.schema]) },
            ScriptedSource("rows") { _ in
                SourceState(revision: "r", files: [SourceFile(path: "notes.json", bytes: Notes.file("n").bytes, origins: [.record(RecordOrigin(table: "t", key: []))])])
            },
        ], revisionCheck: { _ in })
        let files = try await client.refresh().files
        #expect(files.paths == ["content.json", "note.schema.json", "notes.json"])
        #expect(files["note.schema.json"] == Notes.schema.bytes && files["notes.json"] == Notes.file("n").bytes)
        #expect(files["missing"] == nil && files[""] == nil && files["/content.json"] == nil)
        #expect(try ContentConfiguration.manifest(files: files).collections.map(\.name) == ["notes"])
    }

    @Test("after the last file of an optional directory is deleted, the collection is empty")
    func lastFileDeleted() async throws {
        @Sendable func manifest(_ optional: Bool) -> SourceFile {
            SourceFile(path: "content.json", bytes: Array(String(decoding: Notes.manifest.bytes, as: UTF8.self).replacingOccurrences(
                of: #"{"file":"notes.json"}"#, with: #"{"directory":"notes","matching":"*.json","optional":\#(optional)}"#).utf8))
        }
        for optional in [true, false] {
            let client = try ContentClient(sources: [ScriptedSource("files") { number in
                let notes = number == 1 ? [SourceFile(path: "notes/a.json", bytes: Notes.file("a").bytes)] : []
                return SourceState(revision: "r\(number)", files: [manifest(optional), Notes.schema] + notes)
            }])
            #expect(try await client.refresh().noteIDs == ["a"])
            if optional {
                #expect(try await client.refresh().noteIDs.isEmpty)
            } else {
                #expect(await engineError { try await client.refresh() }?.problems.first?.code == .fileNotFound)
                #expect(try await client.current?.noteIDs == ["a"])
            }
        }
    }

    @Test("an entry of a generated file leads to its spreadsheet row")
    func sheetOrigin() async throws {
        let place = ContentOrigin.Place.sheet(SheetOrigin(file: "notes.xlsx", sheet: "All notes", row: 7))
        let client = try ContentClient(sources: [ScriptedSource("office") { _ in
            SourceState(revision: "r", files: [Notes.manifest, Notes.schema, SourceFile(path: "notes.json", bytes: Notes.file("n").bytes, origins: [place])])
        }])
        let publication = try await client.refresh()
        let origin = publication.origin(of: try #require(try publication.snapshot.entry("notes", id: "n")))
        #expect(origin == ContentOrigin(source: "office", place: place))
        #expect(origin?.description == #"office: notes.xlsx["All notes", row 7]"#)
        #expect(SheetOrigin(file: "notes.xlsx", sheet: "A", row: 7, column: "B").description == #"notes.xlsx["A", cell B7]"#)
    }

    // MARK: Rules and limits

    @Test("a client without sources, with equal names, without a rule or without finite limits is refused")
    func configuration() async throws {
        let one = Self.source("one", "a"), two = Self.source("two", "b")
        func stage(_ body: () throws -> ContentClient) -> ContentEngineError.Stage? {
            do { _ = try body(); return nil } catch { return (error as? ContentEngineError)?.stage }
        }
        #expect(stage { try ContentClient(sources: []) } == .configuration)
        #expect(stage { try ContentClient(sources: [one, two]) } == .configuration)
        #expect(stage { try ContentClient(sources: [one, one], revisionCheck: { _ in }) } == .configuration)
        #expect(stage { try ContentClient(sources: [Self.source("", "a")]) } == .configuration)
        #expect(stage { try ContentClient(sources: [one], limits: CaptureLimits(maxFiles: 0)) } == .configuration)
        #expect(stage { try ContentClient(sources: [one], limits: CaptureLimits(timeout: .zero)) } == .configuration)
        #expect(stage { try ContentClient(sources: [one], loadTimeout: .seconds(100_000)) } == .configuration)
        #expect(stage { try ContentClient(sources: [one]) } == nil)
    }

    @Test("limits apply to all sources together", arguments: [
        CaptureLimits(maxFiles: 1), CaptureLimits(maxTotalBytes: 3), CaptureLimits(maxRecords: 1),
    ])
    func limits(_ limits: CaptureLimits) async throws {
        let sources = ["a", "b"].map { name in
            ScriptedSource(SourceID(name)) { _ in
                SourceState(revision: "r", files: [SourceFile(path: name, bytes: [1], origins: [.record(RecordOrigin(table: "t", key: []))])])
            }
        }
        let client = try ContentClient(sources: sources, limits: limits, revisionCheck: { _ in })
        let error = await engineError { try await client.refresh() }
        #expect(error?.stage == .merge && error?.problems.first?.code == .limitExceeded && error?.problems.first?.source == "b")
    }

    @Test("a capture that takes too long is cancelled and reported")
    func timeout() async throws {
        let client = try ContentClient(sources: [ScriptedSource("slow") { _ in
            try await Task.sleep(for: .seconds(3600))
            return Notes.state("r")
        }], limits: CaptureLimits(timeout: .milliseconds(20)))
        let error = await engineError { try await client.refresh() }
        #expect(error?.stage == .capture && error?.problems.first?.code == .limitExceeded)
    }

    @Test("a source that ignores its timeout and returns a state too late is refused")
    func lateState() async throws {
        let client = try ContentClient(sources: [ScriptedSource("slow") { _ in
            // Ends only after the client has cancelled the capture.
            while !Task.isCancelled { await Task.yield() }
            return Notes.state("r", "n")
        }], limits: CaptureLimits(timeout: .milliseconds(20)))
        let error = await engineError { try await client.refresh() }
        #expect(error?.stage == .capture && error?.problems.first?.code == .limitExceeded)
        #expect(await client.current == nil)
    }

    @Test("a load that takes too long publishes nothing")
    func loadTimeout() async throws {
        let formats = ContentFormatRegistry.standard.registering("json") { _ in EndlessFormat() }
        let client = try ContentClient(sources: [ScriptedSource("notes") { _ in Notes.state("r", "n") }], formats: formats,
                                       loadTimeout: .milliseconds(20))
        let error = await engineError { try await client.refresh() }
        #expect(error?.stage == .load && error?.problems.first?.code == .limitExceeded)
        #expect(await client.current == nil)
    }

    @Test("a source without a revision is refused")
    func missingRevision() async throws {
        let client = try ContentClient(sources: [ScriptedSource("notes") { _ in Notes.state("", "n") }])
        #expect(await engineError { try await client.refresh() }?.stage == .capture)
    }

    @Test("the text of a foreign error is not repeated")
    func foreignError() async throws {
        struct Leaky: Error, CustomStringConvertible { let description = "SECRET /Users/someone/db" }
        let client = try ContentClient(sources: [ScriptedSource("notes") { _ in throw Leaky() }])
        let error = await engineError { try await client.refresh() }
        #expect(error.map { "\($0)" }?.contains("SECRET") == false)
        #expect(error?.problems.first?.message.contains("Leaky") == true)
    }

    @Test("load errors do not repeat values")
    func loadErrorWithoutValues() async throws {
        let client = try ContentClient(sources: [ScriptedSource("notes") { _ in Notes.state("r", "SECRET", "SECRET") }])
        let error = await engineError { try await client.refresh() }
        #expect(error?.stage == .load && error?.problems.first?.code == .duplicateID)
        #expect(error?.problems.first?.origin?.source == "notes")
        #expect(error.map { "\($0)" }?.contains("SECRET") == false)
    }
}

actor Latest {
    private(set) var value: String
    init(_ value: String) { self.value = value }
    func set(_ value: String) { self.value = value }
}

/// Decodes until the load is cancelled.
struct EndlessFormat: ContentFormat {
    let identity = "endless/1"
    func decode(_ bytes: [UInt8], context: ContentFormatContext) throws -> [ContentDecodedItem] {
        while !Task.isCancelled { Thread.sleep(forTimeInterval: 0.001) }
        throw CancellationError()
    }
}

/// Reads a JSON array. Once armed, the next decoding stops until the test lets it continue.
final class PausingFormat: ContentFormat, @unchecked Sendable { // `armed` is guarded by the condition.
    let identity = "pausing/1"
    let reached = Gate()
    private let condition = NSCondition()
    private var armed = false

    func arm() { condition.withLock { armed = true } }
    func resume() { condition.withLock { armed = false; condition.broadcast() } }

    func decode(_ bytes: [UInt8], context: ContentFormatContext) throws -> [ContentDecodedItem] {
        condition.lock()
        if armed {
            Task { await reached.open() }
            while armed { condition.wait() }
        }
        condition.unlock()
        return try JSONContentFormat(layout: .array).decode(bytes, context: context)
    }
}
