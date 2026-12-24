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

/// Where something came from: the source, and the place in it.
public struct ContentOrigin: Sendable, Hashable, CustomStringConvertible {
    public enum Place: Sendable, Hashable, CustomStringConvertible {
        /// A file with the line and item index, where the format provides them.
        case file(ContentLocation)
        case record(RecordOrigin)

        public var description: String {
            switch self {
            case .file(let location): location.description
            case .record(let record): record.description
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
        let records: [RecordOrigin]?
    }
    private var files: [String: File] = [:]

    mutating func add(_ file: SourceFile, from source: SourceID) {
        files[file.path] = File(source: source, records: file.records)
    }

    /// Nil if no source supplied the file, for example because it is missing.
    func origin(of location: ContentLocation) -> ContentOrigin? {
        guard let file = files[location.file] else { return nil }
        if let index = location.index, let records = file.records, records.indices.contains(index) {
            return ContentOrigin(source: file.source, place: .record(records[index]))
        }
        return ContentOrigin(source: file.source, place: .file(location))
    }
}
