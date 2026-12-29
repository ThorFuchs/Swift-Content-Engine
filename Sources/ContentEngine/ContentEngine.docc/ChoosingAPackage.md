# Choosing a package

Decide between Content Collections, the engine and a query against a database.

## Overview

| You want to | Use |
|---|---|
| load one directory, or files that you already have in memory, into a validated snapshot | [Swift Content Collections](https://thorfuchs.github.io/Swift-Content-Collections/) alone |
| load from SQLite, Excel or a Git commit, combine several sources, know where an entry came from, or refresh by itself | Swift Content Engine |
| search, filter or page through many rows while somebody types | a query against a database of your app |

### What happens in a refresh

1. Every ``SnapshotSource`` captures a complete state within ``CaptureLimits`` and names it with a revision.
2. The ``ContentClient`` checks with your ``RevisionCheck`` that the revisions belong together, and merges the files.
3. Content Collections decodes the files and checks schemas, IDs and references. Its
   [guide](https://thorfuchs.github.io/Swift-Content-Collections/ContentCollections/documentation/contentcollections/gettingstarted/)
   explains how to declare them.
4. The result is a ``ContentPublication`` with the snapshot, the revisions, all captured files and the origin of every entry.

If a step fails, ``ContentClient/current`` stays the last good publication.

### Revision and content are different things

``ContentPublication/revisions`` says what was captured. The snapshot's `generation` identifies the content that was
validated. A Git commit outside the chosen directory changes the revision and not the content; the new publication then
carries the new revision and reuses the snapshot.

### Loading is not searching

A snapshot suits content that is read as a whole: pages, catalogs, reference data. Its views are computed once, when it is
loaded, and are the same for every reader. All files stay in memory with the publication, and each refresh reads its
sources completely.

For a search field, changing filters or thousands of rows in pages, query a database that your app owns, for example an
index of the snapshot's entries. [Swift-SQL](https://github.com/ThorFuchs/Swift-SQL) can build the statement and its
bindings. [Swift-SQLite](https://github.com/ThorFuchs/Swift-SQLite) owns the transaction and runs it. Editing content and
deciding what is published stay with your app in both cases.
