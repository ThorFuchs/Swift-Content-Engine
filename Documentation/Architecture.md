# Architecture

Swift Content Engine sits above Swift Content Collections. Content Collections decodes files, owns schemas, validation, references, views and snapshots, and knows neither databases nor networks. The engine captures sources, compares their revisions, merges their files and publishes once.

| Task | Owner |
|---|---|
| Decode Markdown, YAML and other formats; check schemas, IDs and references; build views and the snapshot | Content Collections |
| Capture bounded states with a revision, combine them, remember origins, keep the last good publication | Content Engine |
| Build SQL statements and their bindings | the app, by hand or with Swift-SQL |
| Transactions and execution | Swift-SQLite |
| Which revisions belong together, edits, permissions, what is published, search and paging while somebody types | the app |

Content Collections has [a website](https://thorfuchs.github.io/Swift-Content-Collections/) with its guides and API reference.

```mermaid
flowchart LR
    F["FileSource"] --> S["SourceState: revision, files, record origins"]
    D["SQLiteContentSource"] --> S
    X["XLSXContentSource"] --> S
    G["GitContentSource"] --> S
    S --> R["revisionCheck of the app"]
    R --> M["merge: paths and limits"]
    M --> L["ContentStore.reload(files:)"]
    L --> P["ContentPublication: snapshot, revisions, origins"]
```

## One refresh

1. **Capture** every source, one after the other. Each has closed its files or its transaction before the next one starts.
2. **Check the revisions** with the rule of the app.
3. **Merge** the files. The paths are checked before one of them becomes a dictionary key.
4. **Load** once with `ContentStore.reload(files:)`. If all files are the same as in the current publication, its snapshot is kept instead. After that, the snapshot and its origins become current together.

These steps are one unit. `ContentClient` is an actor, but that alone would let a second refresh enter while the first one awaits a capture. So every refresh waits for the end of the one before. The client owns its `ContentStore`, and nobody else can reload it.

A cancelled or failed unit publishes nothing. Cancelling a refresh that is still waiting does not touch the running one; it reports the cancellation once its turn comes.

## Revision, generation, publication

- A **revision** is the source's own name for a state, such as a commit or a marker in a database.
- A **generation** identifies the validated content: Content Collections computes it from the configuration and all bytes that were read. Equal content has an equal generation.
- A **publication** is what one refresh made current: a snapshot with the revisions, files and origins it came from.

The first two can differ. A commit outside the chosen directory is a new revision with the same files, so the new publication carries the new revision and reuses the snapshot.

## Source contract

`SnapshotSource` has one method, `capture(limits:)`. Its result is plain memory: a revision and a list of files with path and bytes. Generated files also carry one origin per item, which turns the item index in `ContentEntry.location` into a table and key. For a workbook it is the sheet and row (`SheetOrigin`).

The contract has no writing, browsing or credentials. A source that cannot offer a fixed state with a revision does not fit it. Data that is large or changes all the time should be queried directly instead.

Timeouts work by cancellation. A source that ignores cancellation delays the refresh, but its late state is refused. A load that has already published when its timeout ends counts as a success.

## Live content

`LiveContent` decides when to refresh; what a refresh reads and accepts stays with the client. A signal is only a reason to look and carries no state. All signals that arrive during a refresh become one further refresh, because the running one may have read too early.

`run()` owns all work: following the signals, the timer and the refreshes. It ends with its task and leaves nothing running. A signal that throws leads to a refresh and is followed again after the same growing delay as a failed refresh.

A state always contains the last valid publication and, if the newest refresh failed, its error. So a consumer that is too slow can skip states without missing something that still matters.

`SQLiteContentSource.changes(in:)` compares the revision before it signals. A commit that forgets to change the revision is not signalled. The next refresh finds it, because it compares the files and not the revisions.

The control flow comes from the former `Examples/LiveReader` in Content Collections.

## Releases

`ContentRelease` is a small JSON file in which a producer names the revisions that belong together. `ContentRelease.check(at:)` reads it after all captures and accepts exactly these sources and revisions. If the producer replaces the file during a capture, the comparison is with the new release, so a mixture is refused. An app with another rule passes a closure of its own.

## SQLite

One read transaction returns the revision marker and all rows, so a concurrent commit is completely in the state or not at all. The producer has to change the marker in the same transaction as the content; the engine trusts it. A connection opened by the source may read only the declared tables. Swift-SQLite is used without its `SwiftJSON` trait, so Content Collections alone decides the Swift-JSON version.

The capture started as a copy of `Examples/SQLite` in Content Collections, a sample that is retired there. This is now the maintained implementation. Differences:

- It returns files instead of a finished `ContentMemoryFileTree`, whose files cannot be taken out again.
- Every query names its table and key, and two rows with the same key are refused.
- Files stored as BLOBs and files supplied by the host are left out. Files come from other sources. For stored files the app writes a small source of its own; `StoredFilesTests` contains one, and the article *Moving from the SQLiteContent sample* explains it.

## Excel

`XLSXContentSource` copies the workbook into memory and computes the revision from the bytes. Swift-XLSX reads all of it or refuses it. The declared columns then decide what is accepted, and nothing is converted silently. The tables are found by the name of their sheet and their headers and not as Excel tables, because Numbers drops those when it exports.

Swift-XLSX is below 1.0, so none of its types appear in the public API. `FileSource` and `XLSXContentSource` can read the same directory: a workbook that lies beside the content is then also part of `ContentPublication.files`.

## Git

`GitContentSource` reads the files of one commit with Swift-Git. The commit is resolved once per capture, and its full name is the revision. A commit never changes, so the source needs no release file to be consistent. The rules for names, links and limits are those of `FileSource`. Swift-Git compares every object with its name.

A revision changes with every commit, also with one that leaves the directory alone. The client then keeps its snapshot, because it compares the files. A refresh reads all files of the directory again; there is no incremental refresh by blob.

Swift-Git is below 1.0, so none of its types appear in the public API.

## Errors

Content Collections quotes values in some messages, such as the ID of a dangling reference. The engine replaces those messages by a fixed text and keeps code, origin and JSON Pointer. Of a foreign error it repeats only the type. The key of a row is part of its origin and does appear in errors, so do not use a secret as a key.

## Known limits

- A directory that is written during a capture can be copied in a mixed state. See the README for the safe way.
- An empty directory is not captured, because a state holds files only. Declare a source that may become empty with `"optional": true` in the manifest; otherwise Content Collections reports `fileNotFound`, on disk as well.
- A publication keeps the bytes of all its files in memory.
- Names that start with a dot are left out. Symbolic links and special files are refused.
- Content Collections has no public digest. `ContentEngine` therefore contains a small SHA-256 instead of depending on Swift-JSON directly.
- The engine watches no directory. An app reports file changes with `LiveContent.check()` or relies on the timer.
- There is no writing and no source for key-value stores or HTTP yet.
