// Copied from Swift-Content-Collections, Examples/SQLite/Sources/SQLiteContent/RecordQuery.swift,
// commit b6562873b2de949a94735323ec0b196b26134ed4 (Apache-2.0).
// Changed: a query names its table and key, and the projection returns the row behind every record.

import ContentCollections
import ContentEngine
import Foundation
import JSON
import SQLiteSwift

/// One column of a record query: the member it becomes and the only storage class it accepts.
public struct RecordColumn: Sendable, Hashable {
    @nonexhaustive
    public enum Kind: Sendable, Hashable {
        /// INTEGER, kept exactly over the whole `Int64` range.
        case integer
        /// INTEGER 0 or 1.
        case boolean
        /// TEXT, kept as a string. `007` stays `"007"`.
        case text
        /// TEXT that holds one JSON value. Numbers keep their digits: `12.00` stays `12.00`.
        case json
    }

    /// What a record contains where SQL has NULL.
    @nonexhaustive
    public enum NullRule: Sendable, Hashable { case null, omit }

    public let name: String
    public let kind: Kind
    public let ifNull: NullRule

    public init(_ name: String, _ kind: Kind, ifNull: NullRule = .null) {
        self.name = name; self.kind = kind; self.ifNull = ifNull
    }
}

/// A query whose rows become one JSON array file of the merged project.
///
/// The app writes the SQL; it never comes from content. Values are bound, not inserted into the text. Select every
/// column by name and end `ORDER BY` with something unique, or the same content could load in another order.
///
/// REAL and BLOB are always refused. A decimal belongs in a TEXT column that is declared as `.json`.
///
/// Do not join a required relation. An inner join drops a row whose partner is missing, and nobody would notice. Select
/// the ID and declare a reference, so that the load reports it.
public struct RecordQuery: Sendable {
    /// Where the manifest finds the records, for example `records/authors.json`.
    public let file: String
    /// The table whose rows become the records.
    public let table: String
    /// The columns that identify a row. They have to be declared as `.text` or `.integer`.
    public let key: [String]
    public let sql: String
    public let bindings: [SQLiteRawValue]
    public let columns: [RecordColumn]
    /// The other tables the statement reads. A database file opened by the source permits no more than these.
    public let otherTables: Set<String>
    /// The SQL functions the statement calls.
    public let functions: Set<String>

    public init(file: String, table: String, key: [String], sql: String, bindings: [SQLiteRawValue] = [],
                columns: [RecordColumn], otherTables: Set<String> = [], functions: Set<String> = []) {
        self.file = file; self.table = table; self.key = key; self.sql = sql; self.bindings = bindings
        self.columns = columns; self.otherTables = otherTables; self.functions = functions
    }

    /// Finds mistakes in the declaration, before the database is opened.
    func validate() throws(CaptureError) {
        var names = Set<String>()
        for column in columns where column.name.isEmpty || !names.insert(column.name).inserted {
            throw error(.configuration, "the query declares a column twice or without a name")
        }
        let keyable = Set(columns.filter { $0.kind == .text || $0.kind == .integer }.map(\.name))
        guard !key.isEmpty, Set(key).count == key.count, key.allSatisfy(keyable.contains) else {
            throw error(.configuration, "the key must name different text or integer columns of the query")
        }
    }

    /// Turns the rows into the bytes of `file`: one object per line, with members in column order.
    ///
    /// No rows are `[]`. They also carry no column labels, so a wrong declaration shows only once there is a row.
    func project(_ rows: [SQLiteRawRow], maxBytes: Int) throws -> SourceFile {
        let writer = JSONWriter(options: JSONWritingOptions(numberStyle: .preserved))
        let labels = columns.map { Array($0.name.utf8) }
        let keyPositions = key.compactMap { name in columns.firstIndex { $0.name == name } }
        var output = Array("[".utf8), origins: [RecordOrigin] = [], seen = Set<[[UInt8]]>()
        for (index, row) in rows.enumerated() {
            try Task.checkCancellation()
            // Rows are read by position. The labels must match, so a changed SELECT list cannot shift the values.
            guard row.columnNames.map({ Array($0.utf8) }) == labels else {
                throw error(.configuration, "the query returns other columns than it declares")
            }
            let origin = try origin(of: row, at: keyPositions, index: index)
            // Compared as bytes, like SQLite does, and not as Swift strings.
            guard seen.insert(origin.key.map { Array($0.value.utf8) }).inserted else {
                throw error(.configuration, "the query returns two rows with this key", origin)
            }
            var members: [JSONMember] = []
            for (column, value) in zip(columns, row.values) {
                if case .null = value {
                    if column.ifNull == .null { members.append(JSONMember(column.name, value: .null)) }
                } else {
                    members.append(JSONMember(column.name, value: try member(value, column, origin)))
                }
            }
            output += Array((index == 0 ? "\n" : ",\n").utf8)
            output += try writer.write(.object(try JSONObject(members: members)))
            guard output.count <= maxBytes - 3 else { throw error(.limitExceeded, "the records exceed the limit for all bytes", origin) }
            origins.append(origin)
        }
        return SourceFile(path: file, bytes: output + Array((rows.isEmpty ? "]\n" : "\n]\n").utf8), origins: origins.map(ContentOrigin.Place.record))
    }

    private func origin(of row: SQLiteRawRow, at positions: [Int], index: Int) throws(CaptureError) -> RecordOrigin {
        var parts: [RecordOrigin.KeyColumn] = []
        for position in positions {
            let name = columns[position].name
            switch row.values[position] {
            case .integer(let number):
                parts.append(.init(name, String(number)))
            case .text(let bytes):
                guard let text = String(validating: bytes, as: UTF8.self) else {
                    throw error(.decode, "the key of row \(index + 1) is not valid UTF-8", column: name)
                }
                parts.append(.init(name, text))
            case let value:
                throw error(.decode, "the key of row \(index + 1) is \(value.kind)", column: name)
            }
        }
        return RecordOrigin(table: table, key: parts)
    }

    private func member(_ value: SQLiteRawValue, _ column: RecordColumn, _ origin: RecordOrigin) throws -> JSON {
        switch (column.kind, value) {
        case (.integer, .integer(let number)):
            return .number(JSONNumber(integer: number))
        case (.boolean, .integer(let number)) where number == 0 || number == 1:
            return .boolean(number == 1)
        case (.text, .text(let bytes)):
            guard let text = String(validating: bytes, as: UTF8.self) else {
                throw error(.decode, "invalid UTF-8", origin, column: column.name)
            }
            return .string(text)
        case (.json, .text(let bytes)):
            do { return try JSONParser().parse(Data(bytes)) } catch let failure {
                if failure.isCancellation { throw CancellationError() }
                let code: ContentError.Code = failure.category == .resource ? .limitExceeded : .decode
                throw error(code, "invalid JSON (\(failure.code))", origin, column: column.name)
            }
        default:
            // The kind only. The value could be private.
            throw error(.decode, "expected \(column.kind), found \(value.kind)", origin, column: column.name)
        }
    }

    func error(_ code: ContentError.Code, _ message: String, _ origin: RecordOrigin? = nil, column: String? = nil) -> CaptureError {
        CaptureError(code, message, place: .record(origin ?? RecordOrigin(table: table, key: [])),
                     pointer: column.map { "/" + $0.replacing("~", with: "~0").replacing("/", with: "~1") })
    }
}
