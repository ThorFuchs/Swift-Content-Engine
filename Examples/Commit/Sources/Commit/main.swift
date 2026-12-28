import ContentEngine
import ContentEngineGit
import Foundation

// Loads the project beside this example as a commit contains it, whatever the working directory looks like.
//
//   swift run --package-path Examples/Commit Commit [COMMIT]      a branch, a tag or the name of a commit; by default HEAD
let repository = URL(fileURLWithPath: #filePath).appendingPathComponent("../../../../..").standardizedFileURL
let source = GitContentSource(id: "git", repository: repository, commit: CommandLine.arguments.dropFirst().first ?? "HEAD",
                              directory: "Examples/Commit/project")

let publication = try await ContentClient(sources: [source]).refresh()
print("commit \(publication.revisions["git"]!)")
for book in try publication.snapshot.records("books") {
    print("\(book.id ?? "-")  \(publication.origin(of: book)?.description ?? "-")")
}
