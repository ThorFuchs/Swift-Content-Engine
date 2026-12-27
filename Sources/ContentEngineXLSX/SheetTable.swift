import ContentCollections
import ContentEngine
import Foundation
import JSON
import XLSX

/// One column of a ``SheetTable``: its header in the sheet, the member it becomes and the only cells it accepts.
public struct SheetColumn: Sendable, Hashable {
    @nonexhaustive
    public enum Kind: Sendable, Hashable {
        /// A text cell, kept as it is. A number is refused: `0017` typed as a number is stored as `17`.
        case text
        /// A number with exactly the digits in the file. Excel can store an entered `68.4` as `68.400000000000006`.
        case number
        /// A number with at most 15 significant digits, as many as Excel shows. `68.400000000000006` becomes `68.4`.
        /// This also changes whole numbers with more digits.
        case roundedNumber
        /// A boolean. LibreOffice stores one as the formula `TRUE()` or `FALSE()`, which is accepted as well.
        case boolean
        /// A date, a time or a duration, as ISO 8601 text such as `2026-12-26`. A workbook has no time zone.
        case date
    }

    /// What a record contains where the cell is blank.
    @nonexhaustive
    public enum BlankRule: Sendable, Hashable { case null, omit }

    /// The text in the header row, compared exactly.
    public let header: String
    /// The member of the record.
    public let name: String
    public let kind: Kind
    public let ifBlank: BlankRule
    /// Whether a formula is accepted with the result that the last program stored. The result can be out of date;
    /// nothing is calculated here. A formula without a stored result is always refused.
    public let acceptsFormulas: Bool

    /// A column whose member has the name `name`, or that of the header if it is nil.
    public init(_ header: String, as name: String? = nil, _ kind: Kind, ifBlank: BlankRule = .null, acceptsFormulas: Bool = false) {
        self.header = header; self.name = name ?? header; self.kind = kind
        self.ifBlank = ifBlank; self.acceptsFormulas = acceptsFormulas
    }
}

/// A table in a sheet whose rows become one JSON array file of the merged project.
///
/// The header row names the columns, so their order in the sheet does not matter. Columns that are not declared are
/// ignored, like columns that a SQL query does not select. A row in which every declared column is blank is no record.
/// Hidden rows are read like all others.
///
/// An error value such as `#N/A` is refused, and so is a merged range that touches what is read, because only its first
/// cell has a value.
public struct SheetTable: Sendable {
    /// Where the manifest finds the records, for example `records/authors.json`.
    public let file: String
    /// The name of the sheet. Letter case counts.
    public let sheet: String
    /// The number of the header row, from 1. The records start below it.
    public let headerRow: Int
    /// Whether the table ends at the first row in which every declared column is blank. Without this, everything down
    /// to the end of the sheet is read, and a remark below the table is refused or becomes a record.
    public let endsAtBlankRow: Bool
    public let columns: [SheetColumn]

    public init(file: String, sheet: String, headerRow: Int = 1, endsAtBlankRow: Bool = false, columns: [SheetColumn]) {
        self.file = file; self.sheet = sheet; self.headerRow = headerRow; self.endsAtBlankRow = endsAtBlankRow
        self.columns = columns
    }

    /// Finds mistakes in the declaration, before the workbook is opened.
    func validate() throws(CaptureError) {
        func unique(_ names: [String]) -> Bool { !names.contains("") && Set(names).count == names.count }
        guard !columns.isEmpty, unique(columns.map(\.name)), unique(columns.map(\.header)) else {
            throw CaptureError(.configuration, "a table needs columns, each with a header and a name of its own")
        }
        guard headerRow >= 1 else { throw CaptureError(.configuration, "rows are counted from 1") }
    }

    /// Turns the rows into the bytes of `file`: one object per line, with members in the order of `columns`.
    func project(_ workbook: XLSXWorkbook, named workbookName: String, maxBytes: Int, maxRecords: Int) throws -> SourceFile {
        func failure(_ code: ContentError.Code, _ message: String, row: Int, column: String? = nil, member: String? = nil) -> CaptureError {
            CaptureError(code, message, place: .sheet(SheetOrigin(file: workbookName, sheet: sheet, row: row, column: column)),
                         pointer: member.map { "/" + $0.replacing("~", with: "~0").replacing("/", with: "~1") })
        }
        guard let content = workbook.sheet(named: sheet) else {
            throw CaptureError(.configuration, "the workbook has no sheet named \(sheet.debugDescription)", place: .file(ContentLocation(file: workbookName)))
        }
        let positions = try columns.map { column in
            let found = content.rows.first { $0.number == headerRow }?.cells.filter {
                if case .text(let text) = $0.value { text.unicodeScalars.elementsEqual(column.header.unicodeScalars) } else { false }
            } ?? []
            guard let cell = found.first else { throw failure(.configuration, "there is no column with the header \(column.header.debugDescription)", row: headerRow) }
            guard found.count == 1 else { throw failure(.configuration, "two columns have the header \(column.header.debugDescription)", row: headerRow) }
            return cell.reference.column
        }

        let writer = JSONWriter(options: JSONWritingOptions(numberStyle: .preserved))
        var output = Array("[".utf8), origins: [ContentOrigin.Place] = [], previous = headerRow, last = headerRow
        for row in content.rows where row.number > headerRow {
            try Task.checkCancellation()
            // Rows without cells can be missing in the file.
            if endsAtBlankRow, row.number > previous + 1 { break }
            previous = row.number
            let cells = Dictionary(uniqueKeysWithValues: row.cells.map { ($0.reference.column, $0) })
            let values = positions.map { cells[$0].flatMap { $0.value == .empty ? nil : $0 } }
            guard values.contains(where: { $0 != nil }) else {
                if endsAtBlankRow { break }
                continue
            }
            guard origins.count < maxRecords else { throw failure(.limitExceeded, "the tables have more records than the limit of the capture", row: row.number) }
            var members: [JSONMember] = []
            for (column, cell) in zip(columns, values) {
                guard let cell else {
                    if column.ifBlank == .null { members.append(JSONMember(column.name, value: .null)) }
                    continue
                }
                switch column.value(of: cell.value, in: workbook.dateSystem) {
                case .success(let value): members.append(JSONMember(column.name, value: value))
                case .failure(let problem): throw failure(.decode, problem.message, row: row.number, column: cell.reference.columnName, member: column.name)
                }
            }
            output += Array((origins.isEmpty ? "\n" : ",\n").utf8)
            output += try writer.write(.object(try JSONObject(members: members)))
            guard output.count <= maxBytes - 3 else { throw failure(.limitExceeded, "the records exceed the limit for all bytes", row: row.number) }
            origins.append(.sheet(SheetOrigin(file: workbookName, sheet: sheet, row: row.number)))
            last = row.number
        }
        for range in content.mergedRanges where range.first.row <= last && range.last.row >= headerRow {
            guard let position = positions.first(where: { range.first.column...range.last.column ~= $0 }),
                  let cell = XLSXCellReference(row: max(range.first.row, headerRow), column: position) else { continue }
            throw failure(.decode, "the cell belongs to a merged range", row: cell.row, column: cell.columnName)
        }
        return SourceFile(path: file, bytes: output + Array((origins.isEmpty ? "]\n" : "\n]\n").utf8), origins: origins)
    }
}

extension SheetColumn {
    /// Says what is wrong with a cell, without its value.
    struct Problem: Error { let message: String }

    func value(of cell: XLSXValue, in dateSystem: XLSXDateSystem) -> Result<JSON, Problem> {
        func refused(_ message: String) -> Result<JSON, Problem> { .failure(Problem(message: message)) }
        switch (kind, cell) {
        case (_, .error):
            return refused("the cell contains an error value")
        case (_, .formula(let formula)):
            let isConstant = kind == .boolean && (formula.expression == "TRUE()" && formula.cachedValue == .boolean(true)
                || formula.expression == "FALSE()" && formula.cachedValue == .boolean(false))
            guard acceptsFormulas || isConstant else { return refused("the cell contains a formula") }
            guard let result = formula.cachedValue, result != .empty else { return refused("the formula has no stored result") }
            if case .formula = result { return refused("the formula has no stored result") }
            return value(of: result, in: dateSystem)
        case (.text, .text(let text)):
            return .success(.string(text))
        case (.number, .number(let number)):
            return json(number)
        case (.roundedNumber, .number(let number)):
            return json(number.roundedTo15Digits())
        case (.boolean, .boolean(let flag)):
            return .success(.boolean(flag))
        case (.date, .date(let date)):
            guard let text = date.iso8601(in: dateSystem) else { return refused("the number is not a date") }
            return .success(.string(text))
        default:
            return refused("expected \(kind), found \(Self.name(of: cell))")
        }
    }

    private func json(_ number: XLSXNumber) -> Result<JSON, Problem> {
        guard let value = try? JSONParser().parse(Data(number.jsonText.utf8)) else { return .failure(Problem(message: "the number is out of range")) }
        return .success(value)
    }

    private static func name(of cell: XLSXValue) -> String {
        switch cell {
        case .empty: "nothing"
        case .text: "text"
        case .number: "number"
        case .date: "date"
        case .boolean: "boolean"
        case .error: "error value"
        case .formula: "formula"
        }
    }
}
