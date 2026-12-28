import ContentCollections
import ContentEngine
import Foundation
import Git

/// The files of a commit in a local Git repository.
///
/// Unlike a directory, a commit never changes. A capture is always one consistent state, and its revision is the full
/// name of the commit. Work that nobody committed is not part of it, so an app should show which commit it presents.
///
/// If `commit` is a branch, every capture reads its newest commit. The `git` program is not needed, nothing is written,
/// and nothing that the repository configures is run.
///
/// Entries whose name starts with a dot are left out, as in `FileSource`. A symbolic link, a submodule
/// or a file whose content is in Git LFS rejects the capture, because the content would be missing without notice.
public struct GitContentSource: SnapshotSource {
    public let id: SourceID
    private let repository: URL, commit: String, directory: String

    /// - Parameters:
    ///   - id: The name of this source in revisions, origins and errors.
    ///   - repository: The top level of a working directory or worktree, or a bare repository.
    ///   - commit: A branch, a tag, `HEAD`, the full or shortened name of a commit, or an expression such as `main~1`.
    ///   - directory: The directory inside the commit whose files are read. Their paths are relative to it.
    public init(id: SourceID, repository: URL, commit: String = "HEAD", directory: String = "") {
        self.id = id; self.repository = repository; self.commit = commit; self.directory = directory
    }

    public func capture(limits: CaptureLimits) async throws -> SourceState {
        do { return try read(limits) } catch let error as GitError { throw Self.failure(error, at: nil) }
    }

    private func read(_ limits: CaptureLimits) throws -> SourceState {
        let git = try GitRepository(at: repository), commit = try git.commit(commit)
        let entries = try git.files(of: commit, in: directory).filter { !$0.path.split(separator: "/").contains { $0.hasPrefix(".") } }

        var directories: Set<Substring> = [""]
        for entry in entries {
            var path = entry.path[...]
            while let slash = path.lastIndex(of: "/"), directories.insert(path[..<slash]).inserted { path = path[..<slash] }
        }
        guard directories.count <= limits.maxDirectories else { throw CaptureError(.limitExceeded, "there are more than \(limits.maxDirectories) directories") }
        guard entries.count <= limits.maxFiles else { throw CaptureError(.limitExceeded, "there are more than \(limits.maxFiles) files") }

        var files: [SourceFile] = [], total = 0
        for entry in entries {
            try Task.checkCancellation()
            func failure(_ code: ContentError.Code, _ message: String) -> CaptureError {
                CaptureError(code, message, place: .file(ContentLocation(file: entry.path)))
            }
            switch entry.kind {
            case .regular, .executable: break
            case .symbolicLink: throw failure(.readFailed, "the entry is a symbolic link")
            case .submodule: throw failure(.readFailed, "the entry is a submodule")
            @unknown default: throw failure(.readFailed, "the entry is not a file")
            }
            let bytes: [UInt8]
            do { bytes = try git.contents(of: entry, maximum: limits.maxFileBytes) } catch GitError.tooLarge {
                throw failure(.limitExceeded, "the file is larger than \(limits.maxFileBytes) bytes")
            } catch let error as GitError { throw Self.failure(error, at: entry.path) }
            guard !bytes.starts(with: Self.pointer) else { throw failure(.readFailed, "the commit contains only a pointer to Git LFS") }
            total += entry.path.utf8.count + bytes.count
            guard total <= limits.maxTotalBytes else { throw failure(.limitExceeded, "the files exceed \(limits.maxTotalBytes) bytes in total") }
            files.append(SourceFile(path: entry.path, bytes: bytes))
        }
        return SourceState(revision: commit.id.description, files: files)
    }

    private static let pointer = Array("version https://git-lfs.github.com/spec/".utf8)

    private static func failure(_ error: GitError, at path: String?) -> CaptureError {
        let code: ContentError.Code = switch error {
        case .notARepository, .unknownRevision, .directoryNotFound: .fileNotFound
        case .tooLarge: .limitExceeded
        default: .readFailed
        }
        return CaptureError(code, error.description, place: path.map { .file(ContentLocation(file: $0)) })
    }
}
