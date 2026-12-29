# Moving from the SQLiteContent sample

Replace a copy of the former example in Swift Content Collections.

## Overview

Up to version 1.2, Content Collections contained `Examples/SQLite` with the target `SQLiteContent`, to be copied into an
app. ``SQLiteContentSource`` started as that copy and is the maintained implementation. It is not a drop-in replacement:
the client refreshes and publishes, and stored files need a source of your own.

| In the sample | Here |
|---|---|
| `ContentCapture(limits:layout:files:queries:)` | ``SQLiteContentSource`` with one ``RecordQuery`` for each file of records |
| `capture(contentsOf:mode:)`, then `ContentStore.reload(files:)` | `ContentClient.refresh()` |
| `capture(from:)` with an open database | ``SQLiteContentSource/init(id:database:revision:queries:maxInstructions:)`` |
| `CaptureLayout(revisionSQL:tables:)` | ``RevisionQuery`` |
| `RecordQuery("authors", file:sql:columns:tables:)` | ``RecordQuery`` with `table` and `key` instead of a name; further tables go into `otherTables` |
| `CaptureLimits(timeout:maxInstructions:)` | `CaptureLimits` of the client, and `maxInstructions` of the source |
| `files:` from the host, such as the manifest | another source, for example a `FileSource` |
| `CaptureLayout.storedFiles`, files as BLOBs | a source of your own, see below |

New is the key. It leads from every entry back to its row, and a query that returns two rows with the same key is refused.
The rules for values are the same: integers and `.json` texts keep their digits, REAL and BLOB are refused.

### Files stored in rows

A ``SQLiteContentSource`` returns records only. Read stored files with a small `SnapshotSource`:

```swift
struct StoredFiles: SnapshotSource {
    let id: SourceID = "stored"
    let path: String

    func capture(limits: CaptureLimits) async throws -> SourceState {
        // Open the file, read the revision and all paths and bytes in one transaction, close it.
        let (revision, rows) = try await readResources(path, limits)
        return SourceState(revision: revision, files: rows.map { SourceFile(path: $0.path, bytes: $0.bytes) })
    }
}
```

[StoredFilesTests](https://github.com/ThorFuchs/Swift-Content-Engine/blob/main/Tests/ContentEngineSQLiteTests/StoredFilesTests.swift)
contains it in full, with limits and tests. Your source decides which rows are files and which may be read. The client
checks the paths and sizes.

Files and records are then two captures in two transactions. Compare their revisions, so that a commit in between is
refused and not mixed in:

```swift
let client = try ContentClient(sources: [StoredFiles(path: path), records]) { revisions in
    guard revisions["stored"] == revisions["database"] else { throw Mismatch() }
}
```

### Queries built with Swift-SQL

A ``RecordQuery`` does not care who wrote its SQL. With the trait `SQLiteAdapter` of
[Swift-SQL](https://github.com/ThorFuchs/Swift-SQL), pass the text and bindings on:

```swift
let built = SQLiteQuery(try Select { p.slug; p.title }.from(p)
    .where(p.date.lessThanOrEqual(Bind(.text(last)))).orderBy { p.slug.asc() }.emit(profile: .f2c))
let posts = RecordQuery(file: "records/posts.json", table: "posts", key: ["slug"],
                        sql: built.sql, bindings: built.bindings,
                        columns: [.init("slug", .text), .init("title", .text)])
```

The engine does not depend on Swift-SQL.
