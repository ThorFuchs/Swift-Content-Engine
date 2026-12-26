# Architecture

Swift Content Engine sits above Swift Content Collections. Content Collections owns schemas, validation, references and snapshots and knows neither databases nor networks. The engine captures sources, compares their revisions, merges their files and publishes once.

```mermaid
flowchart LR
    F["FileSource"] --> S["SourceState: revision, files, record origins"]
    D["SQLiteContentSource"] --> S
    S --> R["revisionCheck of the app"]
    R --> M["merge: paths and limits"]
    M --> L["ContentStore.reload(files:)"]
    L --> P["ContentPublication: snapshot, revisions, origins"]
```

## One refresh

1. **Capture** every source, one after the other. Each has closed its files or its transaction before the next one starts.
2. **Check the revisions** with the rule of the app.
3. **Merge** the files. The paths are checked before one of them becomes a dictionary key.
4. **Load** once with `ContentStore.reload(files:)`. After that, the snapshot and its origins become current together.

These steps are one unit. `ContentClient` is an actor, but that alone would let a second refresh enter while the first one awaits a capture. So every refresh waits for the end of the one before. The client owns its `ContentStore`, and nobody else can reload it.

A cancelled or failed unit publishes nothing. Cancelling a refresh that is still waiting does not touch the running one; it reports the cancellation once its turn comes.

## Source contract

`SnapshotSource` has one method, `capture(limits:)`. Its result is plain memory: a revision and a list of files with path and bytes. Generated files also carry one origin per item, which turns the item index in `ContentEntry.location` into a table and key. A spreadsheet row (`SheetOrigin`) is possible as well; no source for spreadsheets exists yet.

The contract has no writing, browsing or credentials. A source that cannot offer a fixed state with a revision does not fit it. Data that is large or changes all the time should be queried directly instead.

Timeouts work by cancellation. A source that ignores cancellation delays the refresh, but its late state is refused. A load that has already published when its timeout ends counts as a success.

## Releases

`ContentRelease` is a small JSON file in which a producer names the revisions that belong together. `ContentRelease.check(at:)` reads it after all captures and accepts exactly these sources and revisions. If the producer replaces the file during a capture, the comparison is with the new release, so a mixture is refused. An app with another rule passes a closure of its own.

## SQLite

One read transaction returns the revision marker and all rows, so a concurrent commit is completely in the state or not at all. The producer has to change the marker in the same transaction as the content; the engine trusts it. A connection opened by the source may read only the declared tables. Swift-SQLite is used without its `SwiftJSON` trait, so Content Collections alone decides the Swift-JSON version.

The capture started as a copy of `Examples/SQLite` in Content Collections. Differences:

- It returns files instead of a finished `ContentMemoryFileTree`, whose files cannot be taken out again.
- Every query names its table and key, and two rows with the same key are refused.
- Files stored as BLOBs and files supplied by the host are left out. Files come from other sources.

## Errors

Content Collections quotes values in some messages, such as the ID of a dangling reference. The engine replaces those messages by a fixed text and keeps code, origin and JSON Pointer. Of a foreign error it repeats only the type. The key of a row is part of its origin and does appear in errors, so do not use a secret as a key.

## Known limits

- A directory that is written during a capture can be copied in a mixed state. See the README for the safe way.
- An empty directory is not captured, because a state holds files only. Declare a source that may become empty with `"optional": true` in the manifest; otherwise Content Collections reports `fileNotFound`, on disk as well.
- A publication keeps the bytes of all its files in memory.
- Names that start with a dot are left out. Symbolic links and special files are refused.
- Content Collections has no public digest. `ContentEngine` therefore contains a small SHA-256 instead of depending on Swift-JSON directly.
- There is no observation of changes, no writing and no source for key-value stores or HTTP yet.
