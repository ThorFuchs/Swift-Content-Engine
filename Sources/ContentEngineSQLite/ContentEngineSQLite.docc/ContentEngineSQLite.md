# ``ContentEngineSQLite``

Turn rows of a SQLite database into records, all read in one transaction.

## Overview

A ``SQLiteContentSource`` reads a revision and any number of queries. A commit that happens meanwhile is either
completely in the result or not at all.

```swift
let source = SQLiteContentSource(
    id: "database", path: databasePath,
    revision: RevisionQuery(sql: "SELECT value FROM meta WHERE key = 'revision'", tables: ["meta"]),
    queries: [
        RecordQuery(file: "records/authors.json", table: "authors", key: ["slug"],
                    sql: "SELECT slug, name FROM authors ORDER BY slug",
                    columns: [.init("slug", .text), .init("name", .text)]),
    ])
```

Each query becomes one JSON array file, which the manifest declares like any other file. The writer of the database has
to change the revision in the same transaction as the content.

[Examples/Magazine](https://github.com/ThorFuchs/Swift-Content-Engine/tree/main/Examples/Magazine) is the complete
program: Markdown files and rows of one release, the way from an entry back to its row, and what is refused.

The source opens the file read-only, and its connection may read only the tables and call only the functions that the
queries declare.

## Topics

### Reading rows

- <doc:ReadingAnotherAppsDatabase>
- <doc:MovingFromTheSample>
- ``SQLiteContentSource``
- ``RevisionQuery``
- ``RecordQuery``
- ``RecordColumn``
