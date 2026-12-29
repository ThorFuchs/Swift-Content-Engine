# ``ContentEngine``

Load content from several sources into one validated snapshot.

## Overview

A ``ContentClient`` captures its sources, checks that their revisions belong together, merges their files and lets
[Swift Content Collections](https://github.com/ThorFuchs/Swift-Content-Collections) validate them once. The result is a
``ContentPublication``: a snapshot, the revisions it was made of, and the way from every entry back to its file and line,
its table and key, or its sheet and row. If anything fails, the last valid publication stays.

```swift
import ContentEngine

let client = try ContentClient(sources: [FileSource(id: "files", directory: contentFolder)])
let publication = try await client.refresh()
for author in try publication.snapshot.records("authors") {
    print(author.id ?? "?", publication.origin(of: author)!)
}
```

This module reads directories and links neither SQLite nor a reader for Excel or Git. The products
`ContentEngineSQLite`, `ContentEngineXLSX` and `ContentEngineGit` add those sources. If your app loads one directory and
decides itself when to do so, Content Collections alone is enough: see <doc:ChoosingAPackage>.

## Topics

### Essentials

- <doc:ChoosingAPackage>
- <doc:CombiningSources>
- ``ContentClient``
- ``ContentPublication``
- ``ContentFiles``

### Keeping content current

- <doc:FollowingChanges>
- ``LiveContent``
- ``ContentSignal``
- ``RefreshPolicy``

### Revisions that belong together

- ``RevisionCheck``
- ``ContentRelease``
- ``ContentReleaseError``

### Sources

- <doc:WritingASource>
- ``FileSource``
- ``SnapshotSource``
- ``SourceID``
- ``SourceState``
- ``SourceFile``
- ``CaptureLimits``

### Where an entry came from

- ``ContentOrigin``
- ``RecordOrigin``
- ``SheetOrigin``

### Errors

- ``ContentEngineError``
- ``ContentProblem``
- ``CaptureError``
