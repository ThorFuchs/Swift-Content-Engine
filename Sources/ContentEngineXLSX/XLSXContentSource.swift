import ContentCollections
import ContentEngine
import Foundation
import XLSX

/// Tables of an `.xlsx` workbook as record files.
///
/// A capture copies the workbook into memory and computes the revision from the copied bytes. It is read completely or
/// refused, so a file that is just being saved is an error and not half a table. No formula is calculated, no macro
/// runs and no link is followed.
public struct XLSXContentSource: SnapshotSource {
    public let id: SourceID
    private let workbook: @Sendable () throws -> URL
    private let tables: [SheetTable]

    public init(id: SourceID, workbook: URL, tables: [SheetTable]) { self.init(id: id, tables: tables) { workbook } }

    /// Asks for the workbook once at the start of every capture, for example to follow the current export.
    public init(id: SourceID, tables: [SheetTable], workbook: @escaping @Sendable () throws -> URL) {
        self.id = id; self.tables = tables; self.workbook = workbook
    }

    /// The revision that a capture of this workbook has, for example for a ``ContentEngine/ContentRelease``. It depends
    /// on the bytes and the name of the file.
    public static func revision(of workbook: URL, limits: CaptureLimits = CaptureLimits()) throws -> String {
        try FileSource.revision(of: [copy(workbook, limits)])
    }

    /// The size of the workbook and of the generated files is bounded by `maxTotalBytes`; `maxFileBytes` does not apply.
    public func capture(limits: CaptureLimits) async throws -> SourceState {
        for table in tables { try table.validate() }
        let url: URL
        do { url = try workbook() } catch { throw CaptureError(.fileNotFound, "the workbook of the source could not be determined") }
        let copy = try Self.copy(url, limits)
        let content: XLSXWorkbook
        do throws(XLSXError) {
            content = try XLSXReader(limits: XLSXLimits(maxInputBytes: limits.maxTotalBytes)).read(copy.bytes)
        } catch {
            throw Self.captureError(error, workbook: copy.path)
        }
        var files: [SourceFile] = [], bytes = limits.maxTotalBytes, records = limits.maxRecords
        for table in tables {
            let file = try table.project(content, named: copy.path, maxBytes: bytes, maxRecords: records)
            bytes -= file.bytes.count; records -= file.origins?.count ?? 0
            files.append(file)
        }
        return SourceState(revision: try FileSource.revision(of: [copy]), files: files)
    }

    private static func copy(_ url: URL, _ limits: CaptureLimits) throws(CaptureError) -> SourceFile {
        let name = url.lastPathComponent
        func failure(_ code: ContentError.Code, _ message: String) -> CaptureError {
            CaptureError(code, message, place: .file(ContentLocation(file: name)))
        }
        guard let bytes = try? FileSource.read(url, atMost: limits.maxTotalBytes + 1) else { throw failure(.readFailed, "the workbook cannot be read") }
        guard bytes.count <= limits.maxTotalBytes else { throw failure(.limitExceeded, "the workbook is larger than \(limits.maxTotalBytes) bytes") }
        return SourceFile(path: name, bytes: bytes)
    }

    /// The messages of the reader contain neither cell values nor paths of the host.
    private static func captureError(_ error: XLSXError, workbook: String) -> any Error {
        let code: ContentError.Code
        switch error.code {
        case .cancelled: return CancellationError()
        case .limitExceeded: code = .limitExceeded
        default: code = .decode
        }
        let place: ContentOrigin.Place = if let sheet = error.sheet, let cell = error.cell {
            .sheet(SheetOrigin(file: workbook, sheet: sheet, row: cell.row, column: cell.columnName))
        } else {
            .file(ContentLocation(file: workbook))
        }
        return CaptureError(code, "the workbook was refused: \(error.message)", place: place)
    }
}
