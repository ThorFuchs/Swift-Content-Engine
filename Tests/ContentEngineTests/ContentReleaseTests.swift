@testable import ContentEngine
import Foundation
import Testing

@Suite struct ContentReleaseTests {
    static let release = ContentRelease(name: "one", revisions: ["files": "sha256:1", "database": "rows-1"])

    @Test("a release accepts exactly its sources and revisions")
    func check() throws {
        try Self.release.check(["database": "rows-1", "files": "sha256:1"])
        #expect(throws: ContentReleaseError.mismatch(["database"])) { try Self.release.check(["files": "sha256:1", "database": "rows-2"]) }
        #expect(throws: ContentReleaseError.mismatch(["files"])) { try Self.release.check(["database": "rows-1"]) }
        #expect(throws: ContentReleaseError.mismatch(["other"])) {
            try Self.release.check(["files": "sha256:1", "database": "rows-1", "other": "x"])
        }
    }

    @Test("a release file is read back, and a missing, invalid or endless one is refused")
    func file() throws {
        let scratch = try Scratch(), file = scratch.url.appendingPathComponent("release.json")
        #expect(throws: ContentReleaseError.unreadable) { try ContentRelease(contentsOf: file) }
        try Self.release.write(to: file)
        #expect(try ContentRelease(contentsOf: file) == Self.release)
        try scratch.write(["release.json": #"{"name":"one"}"#])
        #expect(throws: ContentReleaseError.unreadable) { try ContentRelease(contentsOf: file) }
        try scratch.write(["release.json": #"{"name":"one","revisions":{}}"# + String(repeating: " ", count: 1 << 20)])
        #expect(throws: ContentReleaseError.unreadable) { try ContentRelease(contentsOf: file) }
    }

    @Test("a release that is replaced during a capture is compared in its new form")
    func replaced() async throws {
        let scratch = try Scratch(), file = scratch.url.appendingPathComponent("release.json")
        let client = try ContentClient(sources: [ScriptedSource("notes") { number in
            if number == 2 { try ContentRelease(name: "r3", revisions: ["notes": "r3"]).write(to: file) }
            return Notes.state("r\(number)", "n\(number)")
        }], revisionCheck: ContentRelease.check(at: file))
        try ContentRelease(name: "r1", revisions: ["notes": "r1"]).write(to: file)
        try await client.refresh()
        let error = await engineError { try await client.refresh() }
        #expect(error?.stage == .revisions && error?.revisionError as? ContentReleaseError == .mismatch(["notes"]))
        #expect(await client.current?.revisions == ["notes": "r1"])
        #expect(try await client.refresh().noteIDs == ["n3"])
    }
}
