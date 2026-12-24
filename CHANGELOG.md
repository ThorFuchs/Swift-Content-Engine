# Changelog

## 0.1.0

First release. Content from several sources becomes one validated snapshot.

- `ContentClient` captures every source, merges them and publishes a `ContentSnapshot`. If a refresh fails or is cancelled, the last publication stays.
- `FileSource` reads a directory and computes its revision from the bytes.
- `SQLiteContentSource`, in the product `ContentEngineSQLite`, reads rows in one read transaction.
- Every entry leads back to its file and line, or to its table and key.
- An app that uses only `ContentEngine` links no SQLite.

Requires Swift-SQLite 1.8.0 and Swift-Content-Collections 1.1.1. The API can still change in a minor version before 1.0.
