# ``ContentEngineGit``

Load content from a commit of a local Git repository.

## Overview

A directory can change while it is read. A commit can't: a ``GitContentSource`` always returns one consistent state, and
its revision is the name of the commit.

```swift
let source = GitContentSource(id: "git", repository: folder, commit: "main", directory: "site")
let client = try ContentClient(sources: [source])
let publication = try await client.refresh()
print(publication.revisions["git"]!)   // the full name of the commit
```

| In the commit | Result |
|---|---|
| File | its bytes as committed, without the line endings of a checkout |
| Change that is not committed | not visible |
| Name that starts with a dot | left out |
| Symbolic link, submodule, pointer to Git LFS | refused, because content would be missing without notice |

### Revision and content

A commit that changes nothing in `directory` is still a new revision. The client compares the files, so the new publication
carries the new commit and reuses the snapshot. Every refresh reads all files of the directory, and the publication
keeps them in memory; unchanged blobs are not skipped.

### Following a branch

[Examples/Commit](https://github.com/ThorFuchs/Swift-Content-Engine/tree/main/Examples/Commit) shows a project as its last
commit contains it.

With a branch as `commit`, every refresh reads its newest commit. Nothing signals a new one: call `LiveContent.check()`
when your app learns of it, or rely on the timer. Give the full name of a commit to stay with it. An
expression such as `main~1` moves with its branch.

### What is needed

The `git` program is not. In the App Sandbox, the app needs access to the repository, and for a linked worktree also to
the repository that it belongs to. Repositories with `reftable` references can be read as well. On Linux this
product needs `zlib1g-dev`.

## Topics

### Reading a commit

- ``GitContentSource``
