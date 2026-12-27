import ContentCollections
@testable import ContentEngine
import Foundation
import Testing

@Suite struct FileSourceTests {
    @Test("the revision depends on paths and bytes only")
    func revision() async throws {
        let one = try Scratch(), two = try Scratch()
        try one.write(["a.txt": "1", "dir/b.txt": "2"])
        try two.write(["dir/b.txt": "2", "a.txt": "1", ".hidden": "x", ".git/config": "x"])
        let first = try await FileSource(id: "one", directory: one.url).capture(limits: CaptureLimits())
        let second = try await FileSource(id: "two", directory: two.url).capture(limits: CaptureLimits())
        #expect(Set(first.files.map(\.path)) == ["a.txt", "dir/b.txt"])
        #expect(first.revision == second.revision && first.revision.hasPrefix("sha256:"))
        #expect(try FileSource.revision(of: first.files.reversed()) == first.revision)
        #expect(try FileSource.revision(of: one.url) == first.revision)
        try two.write(["a.txt": "3"])
        #expect(try await FileSource(id: "two", directory: two.url).capture(limits: CaptureLimits()).revision != first.revision)
        // Moving a byte from the content to the path is another state.
        #expect(try FileSource.revision(of: [SourceFile(path: "ab", bytes: Array("c".utf8))])
                != FileSource.revision(of: [SourceFile(path: "a", bytes: Array("bc".utf8))]))
    }

    @Test("a captured state does not change with the directory")
    func independent() async throws {
        let scratch = try Scratch()
        try scratch.write(["a.txt": "1"])
        let state = try await FileSource(id: "files", directory: scratch.url).capture(limits: CaptureLimits())
        try FileManager.default.removeItem(at: scratch.url)
        #expect(state.files == [SourceFile(path: "a.txt", bytes: Array("1".utf8))])
    }

    @Test("every limit rejects the capture and names a relative path", arguments: [
        CaptureLimits(maxFiles: 1), CaptureLimits(maxDirectories: 1), CaptureLimits(maxFileBytes: 3), CaptureLimits(maxTotalBytes: 12),
    ])
    func limits(_ limits: CaptureLimits) async throws {
        let scratch = try Scratch()
        try scratch.write(["a.txt": "1234", "dir/b.txt": "1234"])
        let error = await #expect(throws: CaptureError.self) { try await FileSource(id: "files", directory: scratch.url).capture(limits: limits) }
        #expect(error?.code == .limitExceeded && error?.place != nil)
        #expect(error?.description.contains(scratch.url.path) == false)
    }

    @Test("a symbolic link and a missing directory are refused, not left out")
    func refused() async throws {
        let scratch = try Scratch()
        try scratch.write(["a.txt": "1"])
        try FileManager.default.createSymbolicLink(at: scratch.url.appendingPathComponent("link.txt"),
                                                   withDestinationURL: scratch.url.appendingPathComponent("a.txt"))
        let link = await #expect(throws: CaptureError.self) { try await FileSource(id: "f", directory: scratch.url).capture(limits: CaptureLimits()) }
        #expect(link?.place == .file(ContentLocation(file: "link.txt")))
        let missing = scratch.url.appendingPathComponent("missing")
        let error = await #expect(throws: CaptureError.self) { try await FileSource(id: "f", directory: missing).capture(limits: CaptureLimits()) }
        #expect(error?.code == .readFailed && error?.description.contains(missing.path) == false)
    }

    @Test("SHA-256 matches the published examples and does not depend on how the bytes are split")
    func digest() {
        func hex(_ parts: [UInt8]...) -> String { var digest = SHA256(); parts.forEach { digest.update($0) }; return digest.finish() }
        #expect(hex([]) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(hex(Array("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(hex(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))
                == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        for count in 50...140 {
            let bytes = (0..<count).map { UInt8($0) }
            #expect(hex(bytes) == hex(Array(bytes[..<(count / 3)]), Array(bytes[(count / 3)...])))
        }
    }
}
