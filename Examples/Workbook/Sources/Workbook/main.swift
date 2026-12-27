import ContentCollections
import ContentCollectionsMarkdown
import ContentCollectionsYAML
import ContentEngine
import ContentEngineXLSX
import Foundation

// Posts are Markdown files, authors are rows of an Excel workbook. The sheet "Broken" shows how a bad cell is reported.

let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("project")

func makeClient(sheet: String) throws -> ContentClient {
    try ContentClient(
        sources: [
            FileSource(id: "files", directory: project.appendingPathComponent("content")),
            XLSXContentSource(id: "excel", workbook: project.appendingPathComponent("authors.xlsx"), tables: [
                SheetTable(file: "records/authors.json", sheet: sheet, columns: [
                    SheetColumn("Slug", as: "slug", .text),
                    SheetColumn("Name", as: "name", .text),
                    SheetColumn("Born", as: "born", .date, ifBlank: .omit),
                    SheetColumn("Fee", as: "fee", .roundedNumber),
                ]),
            ]),
        ],
        formats: .standard.registeringMarkdown(frontmatter: ["yaml": .yaml]),
        // Both are edited by hand, so there is no announced pair of revisions. The references still have to fit.
        revisionCheck: { _ in })
}

let publication = try await makeClient(sheet: "Authors").refresh()
for post in try publication.snapshot.records("posts") {
    guard let author = try publication.snapshot.resolve(post, at: "/author"), let origin = publication.origin(of: author) else { continue }
    print("\(post.id ?? "-") -> \(author.id ?? "-")  \(origin)")
}

do { try await makeClient(sheet: "Broken").refresh() } catch let error as ContentEngineError { print("\nrefused: \(error)") }
