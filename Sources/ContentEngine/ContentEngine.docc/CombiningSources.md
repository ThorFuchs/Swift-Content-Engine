# Combining sources

Make sure that files and a database of the same release are loaded together.

## Overview

Two sources change on their own. Each capture can be complete and the pair still wrong, for example new files with old
rows. Valid references do not show it, because both revisions often use the same IDs. So a client with more than one
source refuses to start without a ``RevisionCheck``.

### Announce a release

The producer writes a small file, a ``ContentRelease``, after everything it names:

```swift
// 1. Write the export into a new directory. It is never changed afterwards.
let export = exports.appendingPathComponent("2026-12-27")
// 2. Name the export and the revision of the database that belongs to it.
try ContentRelease(name: "2026-12-27", revisions: [
    "files": FileSource.revision(of: export),
    "database": databaseRevision,
]).write(to: releaseFile)
```

### Follow it

The client asks the release for the current export and accepts exactly the revisions it names:

```swift
let client = try ContentClient(
    sources: [
        FileSource(id: "files") { exports.appendingPathComponent(try ContentRelease(contentsOf: releaseFile).name) },
        databaseSource,
    ],
    revisionCheck: ContentRelease.check(at: releaseFile))
```

If the database is already newer than the release, the refresh fails at the stage
``ContentEngineError/Stage/revisions``, and the last publication stays until the producer announces the next release.

### Merge rules

All files end up in one project, together with the manifest `content.json` that one of the sources supplies. The same
path in two sources is an error. So are a path that is both file and directory, and two Unicode spellings of one path.

### Pictures and other large files

A publication keeps all its files in memory, and ``CaptureLimits`` allows 1 MiB for each file by default. Leave pictures
outside: put them into a directory of their own under a name that never gets other content, such as their SHA-256, and let
the records carry that name. The engine does not check that the picture exists. The app does.
