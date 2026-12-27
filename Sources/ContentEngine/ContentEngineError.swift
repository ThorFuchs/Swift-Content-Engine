import ContentCollections

/// What a source throws to say where its capture failed. The client adds the source.
public struct CaptureError: Error, Sendable, Hashable, CustomStringConvertible {
    public let code: ContentError.Code
    /// Must not contain values or absolute paths.
    public let message: String
    public let place: ContentOrigin.Place?
    /// The JSON Pointer of the affected member, such as `/name` for a column.
    public let pointer: String?

    public init(_ code: ContentError.Code, _ message: String, place: ContentOrigin.Place? = nil, pointer: String? = nil) {
        self.code = code; self.message = message; self.place = place; self.pointer = pointer
    }

    public var description: String {
        "\(place.map { "\($0): " } ?? "")\(code): \(message)\(pointer.map { " (at \($0))" } ?? "")"
    }
}

/// One reason why a refresh was refused.
public struct ContentProblem: Sendable, Hashable, CustomStringConvertible {
    public let code: ContentError.Code
    /// Describes the kind of problem. It contains no values from the content and no absolute paths.
    public let message: String
    /// The source, if one is responsible.
    public let source: SourceID?
    /// The file and line or the database row, if known.
    public let origin: ContentOrigin?
    /// The place in the merged project. For rows this is the generated file.
    public let location: ContentLocation?
    public let collection: String?
    /// The JSON Pointer of the affected member.
    public let pointer: String?

    init(_ code: ContentError.Code, _ message: String, source: SourceID? = nil, origin: ContentOrigin? = nil,
         location: ContentLocation? = nil, collection: String? = nil, pointer: String? = nil) {
        self.code = code; self.message = message; self.source = source ?? origin?.source; self.origin = origin
        self.location = location; self.collection = collection; self.pointer = pointer
    }

    public var description: String {
        let place = origin?.description ?? location?.description ?? source?.description
        return "\(place.map { "\($0): " } ?? "")\(code): \(message)\(pointer.map { " (at \($0.isEmpty ? "/" : $0))" } ?? "")"
    }
}

/// A refresh that published nothing. The previous publication is still current.
public struct ContentEngineError: Error, Sendable, CustomStringConvertible {
    /// The step that failed. The steps run in this order.
    @nonexhaustive
    public enum Stage: String, Sendable, Hashable {
        /// The client was set up incorrectly.
        case configuration
        case capture
        case revisions
        case merge
        case load
    }

    public let stage: Stage
    /// At least one, in a deterministic order.
    public let problems: [ContentProblem]
    /// True if there were more problems than the load collects.
    public let truncated: Bool
    /// The error of the app's own ``RevisionCheck``. Nil at every other stage.
    public let revisionError: (any Error)?

    init(_ stage: Stage, _ problems: [ContentProblem], truncated: Bool = false, revisionError: (any Error)? = nil) {
        self.stage = stage; self.problems = problems; self.truncated = truncated; self.revisionError = revisionError
    }

    public var description: String {
        (["content refresh failed (\(stage.rawValue))"] + problems.map { "  - \($0)" }
            + (truncated ? ["  (further problems omitted)"] : [])).joined(separator: "\n")
    }
}

extension ContentProblem {
    /// Translates a load error to its origin.
    init(_ error: ContentError, origins: OriginIndex) {
        self.init(error.code, Self.message(for: error), origin: error.location.flatMap(origins.origin(of:)),
                  location: error.location, collection: error.collection, pointer: error.pointer)
    }

    /// Content Collections quotes values in some messages, such as the ID of a dangling reference. Those are replaced
    /// by a fixed text. The messages that remain describe the configuration, a schema keyword or a limit.
    private static func message(for error: ContentError) -> String {
        switch error.code {
        case .configuration, .fileNotFound, .pathOutsideRoot, .invalidSchema, .schemaViolation, .limitExceeded: error.message
        case .danglingReference: "the referenced entry does not exist"
        case .duplicateID: "the ID is already used in this collection"
        case .decode: "the content is not valid for the format of the collection"
        case .invalidReference: "the reference is not an ID"
        case .missingID: "the entry has no ID"
        case .invalidID: "the ID has the wrong kind"
        default: "the content could not be loaded"
        }
    }
}
