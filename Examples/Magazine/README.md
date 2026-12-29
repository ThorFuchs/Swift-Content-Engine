# Magazine: files and SQLite rows in one snapshot

Posts are Markdown files, authors are rows of a SQLite database. This is the example to start from if your content lives in
a database.

```bash
swift run --package-path Examples/Magazine      # output: expected-output.txt
```

| In the program | What it shows |
|---|---|
| `SQLiteContentSource` with a `RevisionQuery` and a `RecordQuery` | the revision and the rows come from one read transaction |
| `ContentRelease.check(at:)` | the release file names the export and the database revision that belong together |
| `show` | `resolve` goes from a post to its author, `origin(of:)` back to file and line, or table and key |
| "The rows are newer than the announced release" | a mixed state is refused although every reference is valid |
| "Release 3" and "Release 4" | a broken row and a missing author are refused, and the last publication stays |

The database could also supply everything: see *Moving from the SQLiteContent sample* in the
[documentation of ContentEngineSQLite](../../Sources/ContentEngineSQLite/ContentEngineSQLite.docc/MovingFromTheSample.md).
To search or page through rows while somebody types, query the database directly instead of loading a snapshot.
