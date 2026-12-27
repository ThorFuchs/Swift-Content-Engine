import ContentCollections

/// The database row behind an entry.
public struct RecordOrigin: Sendable, Hashable, CustomStringConvertible {
    /// One column of the key.
    public struct KeyColumn: Sendable, Hashable {
        public let name: String
        /// The value as text. An integer is written in decimal.
        public let value: String
        public init(_ name: String, _ value: String) { self.name = name; self.value = value }
    }

    /// The table or a comparable container.
    public let table: String
    /// The columns that identify the row. Empty in an error if the key itself could not be read.
    public let key: [KeyColumn]

    public init(table: String, key: [KeyColumn]) { self.table = table; self.key = key }

    public var description: String {
        guard !key.isEmpty else { return table }
        return "\(table)[\(key.map { "\($0.name)=\($0.value.debugDescription)" }.joined(separator: ", "))]"
    }
}

/// The row or cell of a spreadsheet behind an entry.
public struct SheetOrigin: Sendable, Hashable, CustomStringConvertible {
    /// The workbook, as a path relative to its source.
    public let file: String
    public let sheet: String
    /// Counts from 1, as spreadsheet programs do.
    public let row: Int
    /// The letters of the column, such as `B`. Nil for the whole row.
    public let column: String?

    public init(file: String, sheet: String, row: Int, column: String? = nil) {
        self.file = file; self.sheet = sheet; self.row = row; self.column = column
    }

    public var description: String { "\(file)[\(sheet.debugDescription), \(column.map { "cell \($0)" } ?? "row ")\(row)]" }
}

/// Where something came from: the source, and the place in it.
public struct ContentOrigin: Sendable, Hashable, CustomStringConvertible {
    /// A `switch` needs `@unknown default`, because later versions can add kinds of places.
    @nonexhaustive
    public enum Place: Sendable, Hashable, CustomStringConvertible {
        /// A file with the line and item index, where the format provides them.
        case file(ContentLocation)
        case record(RecordOrigin)
        case sheet(SheetOrigin)

        public var description: String {
            switch self {
            case .file(let location): location.description
            case .record(let record): record.description
            case .sheet(let sheet): sheet.description
            }
        }
    }

    public let source: SourceID
    public let place: Place

    public init(source: SourceID, place: Place) { self.source = source; self.place = place }

    public var description: String { "\(source): \(place)" }
}

/// Finds the origin of a location in the merged project.
struct OriginIndex: Sendable {
    private struct File: Sendable {
        let source: SourceID
        let origins: [ContentOrigin.Place]?
    }
    private var files: [String: File] = [:]

    mutating func add(_ file: SourceFile, from source: SourceID) {
        files[file.path] = File(source: source, origins: file.origins)
    }

    /// Nil if no source supplied the file, for example because it is missing.
    func origin(of location: ContentLocation) -> ContentOrigin? {
        guard let file = files[location.file] else { return nil }
        if let index = location.index, let origins = file.origins, origins.indices.contains(index) {
            return ContentOrigin(source: file.source, place: origins[index])
        }
        return ContentOrigin(source: file.source, place: .file(location))
    }
}
