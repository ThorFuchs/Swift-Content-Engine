# Swift Content Engine

Loads content from several sources into one validated snapshot. It reads Markdown and other files from a directory or a Git commit, rows from a SQLite database and tables from an Excel workbook, checks that they belong together, and publishes them as one [`ContentSnapshot`](https://github.com/ThorFuchs/Swift-Content-Collections). Every entry leads back to its file and line, its table and key, or its sheet and row.

**Status:** stable. Only a new major version breaks code. The public enums can get new cases, so a `switch` needs `@unknown default`. See the [changelog](CHANGELOG.md).

```swift
.package(url: "https://github.com/ThorFuchs/Swift-Content-Engine.git", from: "1.1.1")
```

| Product | Contains | Links |
|---|---|---|
| `ContentEngine` | client, live refresh, source contract, merging, publication, origins, file source | Content Collections |
| `ContentEngineGit` | source for a commit of a local repository | `ContentEngine`, Swift-Git |
| `ContentEngineSQLite` | SQLite source and its change signal | `ContentEngine`, Swift-SQLite, Swift-JSON |
| `ContentEngineXLSX` | Excel source | `ContentEngine`, Swift-XLSX, Swift-JSON |

An app links only the products it uses. SwiftPM still downloads all packages of the graph.

## Which package do I need?

| You want to | Use |
|---|---|
| load one directory, or files that you already have in memory, into a validated snapshot | [Swift Content Collections](https://thorfuchs.github.io/Swift-Content-Collections/) alone |
| load from SQLite, Excel or a Git commit, combine several sources, know where an entry came from, or refresh by itself | Swift Content Engine |
| search, filter or page through many rows while somebody types | a query against a database of your app, with [Swift-SQLite](https://github.com/ThorFuchs/Swift-SQLite) |

The engine uses Content Collections and does not replace it: Content Collections decodes the files, checks schemas and references, and builds the [snapshot, its views and prepared collections](https://thorfuchs.github.io/Swift-Content-Collections/ContentCollections/documentation/contentcollections/preparedcollectionsandviews/). The engine decides which files it gets. A view is computed when content is loaded and is the same for every reader. A search with changing filters is a query. [Swift-SQL](https://github.com/ThorFuchs/Swift-SQL) can build its statement and bindings; Swift-SQLite runs it in a transaction. Editing content and deciding what is published stay with your app.

Content in a SQLite database? Start with [Examples/Magazine](Examples/Magazine).

## Use

```swift
let client = try ContentClient(
    sources: [
        FileSource(id: "files", directory: export),
        SQLiteContentSource(
            id: "database", path: databasePath,
            revision: RevisionQuery(sql: "SELECT value FROM meta WHERE key = 'revision'", tables: ["meta"]),
            queries: [RecordQuery(file: "records/authors.json", table: "authors", key: ["slug"],
                                  sql: "SELECT slug, name FROM authors ORDER BY slug",
                                  columns: [.init("slug", .text), .init("name", .text)])]),
    ],
    formats: .standard.registeringMarkdown(frontmatter: ["yaml": .yaml]),
    // The producer's release file says which revisions belong together. A closure of your own works as well.
    revisionCheck: ContentRelease.check(at: releaseFile))

let publication = try await client.refresh()
let post = try publication.snapshot.entry("posts", id: "hello")!
let author = try publication.snapshot.resolve(post, at: "/author")!
print(publication.origin(of: author)!)   // database: authors[slug="ann"]
```

`publication.files` contains everything the snapshot was loaded from, also the manifest and the schemas: `publication.files["schemas/author.schema.json"]`.

The project's manifest, `content.json`, comes from one of the sources. It declares `records/authors.json` like any other file.

A revision names a state of a source; it does not identify the content. A new commit that leaves the chosen directory alone gives a new publication with the same snapshot. To find out whether content changed, compare `publication.snapshot.generation`.

If a refresh fails or is cancelled, `client.current` stays as it was. The error names the source and the file and line, or the table and key. It contains no other values and no absolute paths.

## Excel

```swift
XLSXContentSource(id: "excel", workbook: workbookURL, tables: [
    SheetTable(file: "records/authors.json", sheet: "Authors", columns: [
        SheetColumn("Slug", as: "slug", .text),
        SheetColumn("Born", as: "born", .date, ifBlank: .omit),
        SheetColumn("Fee", as: "fee", .roundedNumber),
    ]),
])
```

The first row holds the headers, unless `headerRow` says otherwise. What a cell contains must match its column:

| In the sheet | Result |
|---|---|
| `0017` typed as a number | refused in a `.text` column, because the file only contains `17` |
| `68.4`, stored by Excel as `68.400000000000006` | `.number` keeps the stored digits, `.roundedNumber` gives `68.4` |
| Date | `.date` gives ISO 8601 text such as `2026-12-26` |
| Formula | refused, unless the column has `acceptsFormulas: true`; then the stored result counts |
| Error value such as `#N/A`, merged cells | refused |
| Column that is not declared | ignored |
| Row in which every declared column is blank | no record; with `endsAtBlankRow: true` the table ends there |

Apple Numbers changes content when it exports: `#N/A` becomes the number 0. The engine cannot notice that.

## Git

```swift
GitContentSource(id: "git", repository: folder, commit: "main", directory: "site")
```

Reads the committed files of a local repository, without a checkout and without the `git` program. The revision is the name of the commit, so the state is always consistent. Changes that are not committed are not visible. A symbolic link, a submodule or a file in Git LFS is refused, because its content would be missing. `commit` can also be a shortened name or an expression such as `main~1`. Repositories with `reftable` references work as well.

Every refresh reads all files of the directory at that commit and keeps them in memory with the publication. Nothing is loaded blob by blob.

## Stay current

`LiveContent` refreshes the client when something gives a reason, and hands out each new state:

```swift
let live = try LiveContent(client, following: [databaseSource.changes(in: modelStore)])
let task = Task { await live.run() }          // until it is cancelled

for await state in live.states() {
    if let publication = state.publication { show(publication) }
    if let error = state.error { report(error) }   // the last valid publication stays
}
```

| Change | Noticed by |
|---|---|
| Commit through this `SQLiteModelStore` that changes the revision | `changes(in:)` |
| Raw SQL, another store or another process | `modelStore.requestResync()` or `live.check()`, otherwise the timer |
| File, workbook, release file or new commit on a branch | `live.check()`, for example from a file watcher of the app, otherwise the timer |

The timer checks 60 seconds after the last success, see `RefreshPolicy`. A check reads the sources again but validates only if a file differs. Changes that follow each other quickly are published together. The engine itself watches no directory.

## Rules

- A source returns a complete state with a revision, or an error.
- Several sources need a `revisionCheck`. Without one, the client refuses to start.
- The same path in two sources is an error. So are a path that is both file and directory, and two Unicode spellings of one path.
- Overlapping refreshes run one after the other.
- All limits are finite, see `CaptureLimits`.
- A directory that may become empty needs `"optional": true` in the manifest, or deleting its last file rejects the refresh.
- REAL and BLOB columns are refused. Store a decimal as TEXT and declare it `.json`.

## A directory is not a transaction

`FileSource` copies all files into memory and computes the revision from the copied bytes. If something writes to the directory meanwhile, the copy can mix two states. The safe way is an export that never changes after it was written:

1. Write the export into a new directory.
2. Compute its revision with `FileSource.revision(of: directory)`.
3. Write a `ContentRelease` with the name of the export, its revision and the database revision. `write(to:)` replaces the file atomically.
4. Let the source follow the release file, and pass `ContentRelease.check(at:)` as `revisionCheck`.

[Examples/Magazine](Examples/Magazine) does exactly this.

## Examples and tests

```bash
swift run --package-path Examples/Magazine    # posts as files, authors as rows, and what gets refused
swift run --package-path Examples/Workbook    # posts as files, authors from Excel, and a broken cell
swift run --package-path Examples/Commit      # a project as the last commit contains it
swift run --package-path Examples/FilesOnly   # one directory, no SQLite
swift test
bash Scripts/check-files-only.sh              # clients link only what they use
bash Scripts/build-docs.sh docs-out           # the DocC archives of the four products
```

Requires Swift 6.4, macOS 15 or iOS 18, or Linux. On Linux, `ContentEngineGit` and `ContentEngineXLSX` need `zlib1g-dev`. [Documentation/Architecture.md](Documentation/Architecture.md) explains the design and its limits. The DocC articles in `Sources` show how to choose a package, combine sources, follow changes, read another app's database, move from the former `SQLiteContent` sample and write a source of your own.

To release, merge a pull request that changes `VERSION` and adds the section to `CHANGELOG.md`. The workflow *Release* then creates the tag and the GitHub release. Tags are never moved or deleted.

## License

Apache-2.0. Parts are copied from Swift Content Collections, see [NOTICE](NOTICE).
