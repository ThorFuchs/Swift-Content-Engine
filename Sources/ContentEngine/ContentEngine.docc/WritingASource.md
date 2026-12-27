# Writing a source

Read content from a place that the engine does not know.

## Overview

A ``SnapshotSource`` has one task: it returns a complete state with a revision, or it throws.

```swift
struct GlossarySource: SnapshotSource {
    let id: SourceID = "glossary"
    let store: GlossaryStore

    func capture(limits: CaptureLimits) async throws -> SourceState {
        let terms = try await store.snapshot()          // one consistent state
        guard terms.rows.count <= limits.maxRecords else {
            throw CaptureError(.limitExceeded, "the glossary has too many terms")
        }
        let file = SourceFile(
            path: "records/terms.json",
            bytes: Array(try JSONEncoder().encode(terms.rows)),
            origins: terms.rows.map { .record(RecordOrigin(table: "terms", key: [.init("id", $0.id)])) })
        return SourceState(revision: terms.revision, files: [file])
    }
}
```

### Rules

- The revision names exactly the state that is returned. If the place has none of its own, use
  ``FileSource/revision(of:)`` on the captured files.
- Nothing of the source is open when the capture returns.
- React to cancellation. The client ends a capture that takes too long by cancelling it.
- A generated file is a JSON array, with one origin for each item in the same order. That is how
  ``ContentPublication/origin(of:)`` finds the way back.
- Throw a ``CaptureError`` to say where a problem is, without values and absolute paths. Of any other error the client
  repeats only the type.

Data that is large or changes all the time does not fit this contract. Query it directly instead.
