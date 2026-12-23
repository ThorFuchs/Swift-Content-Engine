import ContentEngine
import Foundation

// Loads a directory of JSON files. One source needs no rule for its revisions.
let root = FileManager.default.temporaryDirectory.appendingPathComponent("files-only-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }
let files = [
    "content.json": #"""
        {"version":1,"collections":{"books":{"mode":"records","sources":[{"file":"books.json"}],
         "format":{"json":{"layout":"array"}},"schema":"book.schema.json","id":{"field":"/id"}}}}
        """#,
    "book.schema.json": #"""
        {"$schema":"https://json-schema.org/draft/2020-12/schema","type":"object","required":["id"],
         "properties":{"id":{"type":"string"}},"additionalProperties":false}
        """#,
    "books.json": #"[{"id":"b1"},{"id":"b2"}]"#,
]
for (path, text) in files { try Data(text.utf8).write(to: root.appendingPathComponent(path)) }

let publication = try await ContentClient(sources: [FileSource(id: "files", directory: root)]).refresh()
for book in try publication.snapshot.records("books") {
    print("\(book.id ?? "-")  \(publication.origin(of: book)?.description ?? "-")")
}
