#if os(macOS) || os(Linux)
import ContentCollections
import ContentEngine
import ContentEngineGit
import Foundation
import Testing

@Suite struct GitContentSourceTests {
    @Test("captures the committed files of a directory, with the commit as the revision")
    func capture() async throws {
        let repository = try Repository()
        let source = GitContentSource(id: "git", repository: repository.url, commit: "main", directory: "site")
        try repository.write("not committed", to: "site/posts/a.md")
        let state = try await source.capture(limits: CaptureLimits())
        #expect(try state.revision == repository.git("rev-parse", "HEAD"))
        #expect(state.files.map(\.path) == ["content.json", "posts/a.md"])
        #expect(state.files[1].bytes == Array("one".utf8))

        try repository.commit()
        let next = try await source.capture(limits: CaptureLimits())
        #expect(next.revision != state.revision)
        #expect(next.files[1].bytes == Array("not committed".utf8))
        // The old commit stays what it was, however it is named.
        for name in [state.revision, String(state.revision.prefix(12)), "main~1"] {
            let old = try await GitContentSource(id: "git", repository: repository.url, commit: name, directory: "site").capture(limits: CaptureLimits())
            #expect(old.revision == state.revision)
            #expect(old.files == state.files)
        }
    }

    @Test("a client publishes a commit and keeps it if the next one is not valid")
    func client() async throws {
        let repository = try Repository()
        try repository.write("""
            {"version":1,"collections":{"notes":{"mode":"records","sources":[{"file":"notes.json"}],
             "format":{"json":{"layout":"array"}},"schema":"note.schema.json","id":{"field":"/id"}}}}
            """, to: "project/content.json")
        try repository.write(#"{"$schema":"https://json-schema.org/draft/2020-12/schema","type":"object","required":["id"]}"#, to: "project/note.schema.json")
        try repository.write(#"[{"id":"a"}]"#, to: "project/notes.json")
        try repository.commit()
        let client = try ContentClient(sources: [GitContentSource(id: "git", repository: repository.url, commit: "main", directory: "project")])
        let first = try await client.refresh()
        #expect(try first.revisions["git"] == repository.git("rev-parse", "main"))
        #expect(try first.snapshot.records("notes").map(\.id) == ["a"])
        try repository.write("[{}]", to: "project/notes.json")
        try repository.commit()
        await #expect(throws: (any Error).self) { try await client.refresh() }
        #expect(await client.current?.revisions == first.revisions)
    }

    @Test("content that would be missing without notice rejects the capture", arguments: ["link", "submodule", "lfs"])
    func incomplete(kind: String) async throws {
        let repository = try Repository()
        switch kind {
        case "link": try FileManager.default.createSymbolicLink(atPath: repository.url.appendingPathComponent("site/x").path, withDestinationPath: "content.json")
        case "lfs": try repository.write("version https://git-lfs.github.com/spec/v1\noid sha256:00\nsize 1\n", to: "site/x")
        default: break
        }
        try repository.git("add", "-A")
        if kind == "submodule" { try repository.git("update-index", "--add", "--cacheinfo", "160000,\(String(repeating: "1", count: 40)),site/x") }
        try repository.git("commit", "-q", "-m", kind)
        let error = await #expect(throws: CaptureError.self) {
            try await GitContentSource(id: "git", repository: repository.url, directory: "site").capture(limits: CaptureLimits())
        }
        #expect(error?.place == .file(ContentLocation(file: "x")))
    }

    @Test("limits")
    func limits() async throws {
        let repository = try Repository(), source = GitContentSource(id: "git", repository: repository.url, directory: "site")
        for limits in [CaptureLimits(maxFiles: 1), CaptureLimits(maxDirectories: 1), CaptureLimits(maxFileBytes: 1), CaptureLimits(maxTotalBytes: 20)] {
            let error = await #expect(throws: CaptureError.self) { try await source.capture(limits: limits) }
            #expect(error?.code == .limitExceeded)
        }
        #expect(try await source.capture(limits: CaptureLimits(maxFiles: 2, maxDirectories: 2)).files.count == 2)
    }

    @Test("a wrong repository, commit or directory is named without an absolute path")
    func missing() async throws {
        let repository = try Repository(), nowhere = repository.url.appendingPathComponent("nowhere")
        for source in [
            GitContentSource(id: "git", repository: nowhere),
            GitContentSource(id: "git", repository: repository.url, commit: "nowhere"),
            GitContentSource(id: "git", repository: repository.url, directory: "nowhere"),
        ] {
            let error = await #expect(throws: CaptureError.self) { try await source.capture(limits: CaptureLimits()) }
            #expect(error?.code == .fileNotFound)
            #expect(error.map { "\($0)".contains(repository.url.path) } == false)
        }
    }
}

/// A repository made with the `git` program, which the source itself never uses.
private final class Repository {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("content-engine-git-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try git("init", "-q", "-b", "main")
        try write("{}", to: "site/content.json")
        try write("one", to: "site/posts/a.md")
        try write("hidden", to: "site/.hidden/file")
        try write("elsewhere", to: "README.md")
        try commit()
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    func write(_ text: String, to path: String) throws {
        let file = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
    func commit() throws { try git("add", "-A"); try git("commit", "-q", "-m", "change") }

    @discardableResult func git(_ arguments: String...) throws -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git", "-c", "user.name=Test", "-c", "user.email=test@example.com"] + arguments
        process.currentDirectoryURL = url
        process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
            .merging(["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"]) { $1 }
        process.standardOutput = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
        return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .newlines)
    }
}
#endif
