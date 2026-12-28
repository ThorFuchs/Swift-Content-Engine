# Changelog

## 1.1.1

- `ContentEngineGit` requires Swift-Git 0.2. So `GitContentSource` accepts shortened commit names and expressions such as `main~1`, and reads repositories with `reftable` references. The API is the same as in 1.1.0.

## 1.1.0

- New product `ContentEngineGit`: `GitContentSource` reads the files of a commit, a branch or a tag from a local Git repository, without a checkout and without the `git` program. It uses Swift-Git, which is below 1.0. No type of it is part of the public API.

## 1.0.0

The first stable version. From now on only a new major version breaks code. The API and the behavior are the same as in 1.0.0-rc.1 and 0.4.0.

- The public enums can get new cases in a minor version, so a `switch` needs `@unknown default`.
- `ContentEngineXLSX` uses Swift-XLSX, which is below 1.0. No type of it is part of the public API.

## 1.0.0-rc.1

Release candidate for 1.0. The API and the behavior are the same as in 0.4.0.

- Only apps should try a candidate. SwiftPM picks it if a requirement names one, such as `from: "1.0.0-rc.1"`.
- `ContentEngineXLSX` uses Swift-XLSX, which is below 1.0. No type of it is part of the public API.

## 0.4.0

Preparation for 1.0.

- All three products have DocC documentation, with articles about combining sources, following changes, reading another app's database and writing a source.
- `FileSource.revision(of:limits:)` computes the revision of a directory in one step.
- The tests also run on an iPhone simulator.

Breaking:

- The public enums, such as `ContentOrigin.Place` and `ContentEngineError.Stage`, are `@nonexhaustive`, so that later versions can add cases. A `switch` over them needs `@unknown default`.
- `SourceFile.init(path:bytes:records:)` is gone. Pass `origins: records.map(ContentOrigin.Place.record)` instead.

The requirements are the same as for 0.3.0.

## 0.3.0

Excel as a source, in the new product `ContentEngineXLSX`.

- `XLSXContentSource` reads tables of an `.xlsx` workbook. Every record leads back to its sheet and row, and a refused cell is named.
- Numbers keep the digits of the file; `SheetColumn.Kind.roundedNumber` rounds to the 15 digits that Excel shows. Formulas are refused unless a column accepts stored results.
- An app that does not use the product links no Excel code. On Linux the product needs `zlib1g-dev`.

Live content.

- `LiveContent` keeps a `ContentClient` current. It refreshes after signals, repeats failed refreshes with a growing delay, checks again after `RefreshPolicy.maximumAge`, and hands out every new state as an asynchronous sequence.
- `SQLiteContentSource.changes(in:)` signals the commits of a `SQLiteModelStore`.
- A refresh that finds the same files keeps the snapshot and validates nothing again.

`ContentEngineSQLite` now also links `SQLiteSwiftModels` from Swift-SQLite.

Nothing breaks for code that uses 0.2.0. New requirement: Swift-XLSX 0.1.0. Swift-SQLite 1.8.0 and Swift-Content-Collections 1.1.1 as before.

## 0.2.0

The complete state behind a publication.

- `ContentPublication.files` contains every file the snapshot was loaded from, also the manifest and the schemas.
- `ContentRelease` names the revisions that belong together. `ContentRelease.check(at:)` is a ready `revisionCheck`.
- `SheetOrigin` can name the row or cell of a spreadsheet. No source uses it yet.
- `CaptureLimits.timeout` is 30 seconds by default instead of 5, which was too short on a busy Mac.

Breaking for code that does more than load:

- `SourceFile.records` is now `origins`, an array of `ContentOrigin.Place`. The initializer with `records:` still works, but no longer accepts nil.
- `ContentOrigin.Place` has the new case `sheet`. A `switch` without `default` has to handle it.

Requires Swift-SQLite 1.8.0 and Swift-Content-Collections 1.1.1, as before.

## 0.1.0

First release. Content from several sources becomes one validated snapshot.

- `ContentClient` captures every source, merges them and publishes a `ContentSnapshot`. If a refresh fails or is cancelled, the last publication stays.
- `FileSource` reads a directory and computes its revision from the bytes.
- `SQLiteContentSource`, in the product `ContentEngineSQLite`, reads rows in one read transaction.
- Every entry leads back to its file and line, or to its table and key.
- An app that uses only `ContentEngine` links no SQLite.

Requires Swift-SQLite 1.8.0 and Swift-Content-Collections 1.1.1. The API can still change in a minor version before 1.0.
