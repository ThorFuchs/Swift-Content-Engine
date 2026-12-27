// Based on Swift-Content-Collections, Examples/SQLite/Sources/SQLiteContent/ContentCapture.swift,
// commit b6562873b2de949a94735323ec0b196b26134ed4 (Apache-2.0).
// Changed: it returns the files instead of a finished tree, keeps the origin of every row and reads record queries
// only. Files stored as rows and files of the host are left out; other sources supply files.

import ContentCollections
import ContentEngine
import SQLiteSwift

/// The statement that reads the revision: one row with one TEXT that is not empty.
///
/// The producer has to change it in the same transaction as the content. The marker is trusted, not computed.
public struct RevisionQuery: Sendable {
    public let sql: String
    public let tables: Set<String>
    public let functions: Set<String>

    public init(sql: String, tables: Set<String>, functions: Set<String> = []) {
        self.sql = sql; self.tables = tables; self.functions = functions
    }
}

/// Rows of a SQLite database as record files.
///
/// A capture reads the revision and all queries in one read transaction. A commit that happens meanwhile is either
/// completely in the result or not at all. The rows are checked after the transaction has ended, and nothing of the
/// database is open when the capture returns. The first problem rejects the whole capture.
public struct SQLiteContentSource: SnapshotSource {
    private enum Access: Sendable {
        case file(path: String, mode: SQLiteSourceMode)
        case database(SQLiteDatabase)
    }

    public let id: SourceID
    private let access: Access
    let revision: RevisionQuery
    private let queries: [RecordQuery]
    let maxInstructions: Int
    /// Runs inside the read transaction, after its first statement. For tests of concurrent commits.
    var afterFirstRead: (@Sendable () -> Void)?

    /// Opens the database file read-only for every capture and closes it again. The connection may read only the tables
    /// and call only the functions that `revision` and `queries` declare.
    ///
    /// - Parameters:
    ///   - id: The name of the source, unique within the client.
    ///   - path: The database file.
    ///   - revision: The statement that names the state of the database.
    ///   - queries: One for each file of records.
    ///   - mode: Use `.immutable` only for a sealed file that nothing writes any more. SQLite does not lock it.
    ///   - maxInstructions: SQLite virtual-machine instructions for one capture.
    public init(id: SourceID, path: String, mode: SQLiteSourceMode = .live, revision: RevisionQuery, queries: [RecordQuery],
                maxInstructions: Int = 50_000_000) {
        self.init(id, .file(path: path, mode: mode), revision, queries, maxInstructions)
    }

    /// Reads from a database that the app keeps open.
    public init(id: SourceID, database: SQLiteDatabase, revision: RevisionQuery, queries: [RecordQuery],
                maxInstructions: Int = 50_000_000) {
        self.init(id, .database(database), revision, queries, maxInstructions)
    }

    private init(_ id: SourceID, _ access: Access, _ revision: RevisionQuery, _ queries: [RecordQuery], _ maxInstructions: Int) {
        self.id = id; self.access = access; self.revision = revision; self.queries = queries; self.maxInstructions = maxInstructions
    }

    public func capture(limits: CaptureLimits) async throws -> SourceState {
        guard maxInstructions > 0 else { throw CaptureError(.configuration, "maxInstructions must be positive") }
        for query in queries { try query.validate() }
        let rows: Rows
        do throws(SQLiteError) { rows = try await read(limits) } catch { throw Self.captureError(error) }
        return try state(from: rows, limits)
    }

    // MARK: Inside the read transaction

    /// The unchecked result of one read transaction.
    private struct Rows: Sendable {
        var revision: [SQLiteRawRow] = []
        /// One result per query, in the order of `queries`.
        var records: [[SQLiteRawRow]] = []
        /// The query that failed. Its error is kept, because the transaction can only throw SQLite errors.
        var failure: (query: RecordQuery, error: SQLiteError)?
    }

    private func read(_ limits: CaptureLimits) async throws(SQLiteError) -> Rows {
        let operation = SQLiteOperationLimits(timeout: limits.timeout, maxInstructions: maxInstructions)
        switch access {
        case .database(let database):
            return try await database.read(limits: operation) { (tx) throws(SQLiteError) in try read(tx, limits) }
        case .file(let path, let mode):
            var configuration = SQLiteSourceConfiguration(path: path, mode: mode)
            configuration.confinement = SQLiteConfinement(
                tables: .only(queries.reduce(revision.tables) { $0.union($1.otherTables).union([$1.table]) }),
                functions: queries.reduce(revision.functions) { $0.union($1.functions) })
            configuration.operationLimits = operation
            // The hard limit also bounds statements and single rows, so it has a floor. `read` applies the exact total.
            let hardLimit = max(limits.maxTotalBytes, 1 << 16)
            configuration.limits = SQLiteLimits(defaultMaxResultBytes: min(1 << 20, hardLimit), hardMaxResultBytes: hardLimit)
            let source = try await SQLiteSource.open(configuration)
            do throws(SQLiteError) {
                let rows = try await source.read { (tx) throws(SQLiteError) in try read(tx, limits) }
                await source.close()
                return rows
            } catch {
                await source.close()
                throw error
            }
        }
    }

    private func read(_ transaction: SQLiteTransaction, _ limits: CaptureLimits) throws(SQLiteError) -> Rows {
        var rows = Rows()
        let hardLimit = transaction.limits.hardMaxResultBytes
        rows.revision = try transaction.queryRaw(revision.sql, limits: SQLiteQueryLimits(maxRows: 2, maxBytes: min(1024, hardLimit)))
        afterFirstRead?()
        // Every query gets what the ones before it left. SQLiteSwift wants at least 1; `state` checks the sums.
        var bytes = limits.maxTotalBytes, records = limits.maxRecords
        for query in queries {
            do throws(SQLiteError) {
                let result = try transaction.queryRaw(query.sql, query.bindings, limits: SQLiteQueryLimits(
                    maxRows: max(1, records), maxBytes: min(max(1, bytes), hardLimit)))
                bytes -= Self.byteCount(result); records -= result.count
                rows.records.append(result)
            } catch {
                rows.failure = (query, error)
                return rows
            }
        }
        return rows
    }

    private static func byteCount(_ rows: [SQLiteRawRow]) -> Int {
        rows.reduce(0) { $1.values.reduce($0) { $0 + $1.byteCount } }
    }

    // MARK: After the read transaction

    private func state(from rows: Rows, _ limits: CaptureLimits) throws -> SourceState {
        if let failure = rows.failure { throw Self.captureError(failure.error, query: failure.query) }
        guard rows.revision.count == 1, rows.revision[0].values.count == 1, case .text(let marker) = rows.revision[0].values[0],
              let revision = String(validating: marker, as: UTF8.self), !revision.isEmpty else {
            throw CaptureError(.readFailed, "the database has no single text revision")
        }
        guard rows.records.reduce(0, { $0 + $1.count }) <= limits.maxRecords else {
            throw CaptureError(.limitExceeded, "the queries return more than \(limits.maxRecords) rows")
        }
        guard rows.records.reduce(0, { $0 + Self.byteCount($1) }) <= limits.maxTotalBytes else {
            throw CaptureError(.limitExceeded, "the queries return more than \(limits.maxTotalBytes) bytes")
        }
        var files: [SourceFile] = [], total = 0
        for (query, records) in zip(queries, rows.records) {
            let file = try query.project(records, maxBytes: limits.maxTotalBytes - total)
            total += file.bytes.count
            files.append(file)
        }
        return SourceState(revision: revision, files: files)
    }

    /// An error that names only the code of a database error. SQLite's own messages can contain statements, values and
    /// absolute paths. A cancelled task gets `CancellationError`, as it does from the loader.
    private static func captureError(_ error: SQLiteError, query: RecordQuery? = nil) -> any Error {
        if error.code == .interrupted, Task.isCancelled { return CancellationError() }
        let isLimit = [.deadlineExceeded, .instructionLimitExceeded, .resultTooLarge, .rowLimitExceeded, .tooBig].contains(error.code)
        let code: ContentError.Code = isLimit ? .limitExceeded : .readFailed, message = "the database read failed: \(error.code)"
        return query.map { $0.error(code, message) } ?? CaptureError(code, message)
    }
}
