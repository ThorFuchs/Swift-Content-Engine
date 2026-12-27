import ContentCollections

/// One published state: a validated snapshot, the revisions it was made of, and the way back to its sources.
public struct ContentPublication: Sendable {
    public let snapshot: ContentSnapshot
    public let revisions: [SourceID: String]
    /// The files the snapshot was loaded from, with the manifest and the schemas. They stay in memory with the publication.
    public let files: ContentFiles
    let origins: OriginIndex

    /// Where an entry of this publication's snapshot came from: source, file and line, or source, table and key.
    ///
    /// Pass only entries of ``snapshot``. The same position can mean another row in another snapshot.
    public func origin(of entry: ContentEntry) -> ContentOrigin? { origins.origin(of: entry.location) }
}

/// Loads content from several sources into one validated snapshot.
///
/// ``refresh()`` captures every source, checks the revisions, merges the files and loads them once. Only a refresh that
/// passes every step replaces ``current``. The way through the client always yields a validated snapshot; live queries
/// against a database are not part of it. ``LiveContent`` decides when to refresh.
public actor ContentClient {
    private let sources: [any SnapshotSource]
    private let revisionCheck: RevisionCheck?
    private let limits: CaptureLimits
    private let loadTimeout: Duration
    private let store: ContentStore
    /// Ends when the last admitted refresh has ended.
    private var tail: Task<Void, Never>?
    /// How many refreshes have entered the queue. Tests use it to order calls without waiting times.
    private(set) var admitted = 0

    /// The most recent publication, or nil before the first successful refresh.
    public private(set) var current: ContentPublication?

    /// Creates a client whose configuration is a manifest that one of the sources supplies.
    ///
    /// - Parameters:
    ///   - sources: At least one, each with a name of its own.
    ///   - manifest: The path of the manifest among the merged files.
    ///   - formats: The formats that the manifest may name.
    ///   - limits: The bounds for each capture and for all sources together.
    ///   - revisionCheck: Decides whether the captured revisions belong together. Required for more than one source.
    ///   - loadTimeout: Wall-clock time for validating the merged files, at most one day.
    public init(sources: [any SnapshotSource], manifest: String = "content.json", formats: ContentFormatRegistry = .standard,
                limits: CaptureLimits = CaptureLimits(), loadTimeout: Duration = .seconds(60),
                revisionCheck: RevisionCheck? = nil) throws {
        try self.init(sources, limits, loadTimeout, revisionCheck,
                      ContentStore(files: ContentMemoryFileTree([:]), manifest: manifest, formats: formats))
    }

    /// Creates a client with a fixed configuration.
    public init(sources: [any SnapshotSource], configuration: ContentConfiguration, limits: CaptureLimits = CaptureLimits(),
                loadTimeout: Duration = .seconds(60), revisionCheck: RevisionCheck? = nil) throws {
        try self.init(sources, limits, loadTimeout, revisionCheck,
                      ContentStore(files: ContentMemoryFileTree([:]), configuration: configuration))
    }

    private init(_ sources: [any SnapshotSource], _ limits: CaptureLimits, _ loadTimeout: Duration,
                 _ revisionCheck: RevisionCheck?, _ store: ContentStore) throws {
        func failure(_ message: String) -> ContentEngineError {
            ContentEngineError(.configuration, [ContentProblem(.configuration, message)])
        }
        guard !sources.isEmpty else { throw failure("a client needs at least one source") }
        guard !sources.contains(where: { $0.id.name.isEmpty }), Set(sources.map(\.id)).count == sources.count else {
            throw failure("every source needs a name of its own")
        }
        guard sources.count == 1 || revisionCheck != nil else {
            throw failure("several sources need a rule that says which revisions belong together")
        }
        guard limits.isValid, CaptureLimits.isValid(loadTimeout) else {
            throw failure("every limit must be positive, and a timeout at most one day")
        }
        self.sources = sources; self.limits = limits; self.loadTimeout = loadTimeout
        self.revisionCheck = revisionCheck; self.store = store
    }

    /// Captures all sources and publishes the result, or throws and leaves ``current`` as it is.
    ///
    /// Overlapping calls run one after the other, in the order in which they reach the client. A later one starts to
    /// capture only after the earlier one has ended, so an older state is never published last.
    ///
    /// If all files are the same as in ``current``, its snapshot is kept and nothing is validated again.
    ///
    /// - Throws: ``ContentEngineError``, or `CancellationError` if the calling task was cancelled before the publication.
    @discardableResult
    public func refresh() async throws -> ContentPublication {
        // An actor alone does not order this: another call can enter while this one awaits a capture.
        let previous = tail
        let unit = Task {
            await previous?.value
            return try await self.run()
        }
        tail = Task { _ = await unit.result }
        admitted += 1
        return try await withTaskCancellationHandler { try await unit.value } onCancel: { unit.cancel() }
    }

    private func run() async throws -> ContentPublication {
        var states: [(source: SourceID, state: SourceState)] = []
        for source in sources {
            try Task.checkCancellation()
            states.append((source.id, try await capture(source)))
        }
        let revisions = Dictionary(uniqueKeysWithValues: states.map { ($0.source, $0.state.revision) })
        do { try revisionCheck?(revisions) } catch {
            throw ContentEngineError(.revisions, [ContentProblem(.configuration, "the captured revisions do not belong together")],
                                     revisionError: error)
        }
        let (files, origins) = try merge(states)
        let snapshot: ContentSnapshot
        // The same files give the same snapshot, so a check that finds nothing new costs no validation.
        if let current, current.files.hasSameContent(as: files) {
            try Task.checkCancellation()
            snapshot = current.snapshot
        } else {
            snapshot = try await load(files, origins)
        }
        // No suspension from here on: the snapshot and its origins change together.
        let publication = ContentPublication(snapshot: snapshot, revisions: revisions, files: files, origins: origins)
        current = publication
        return publication
    }

    private func capture(_ source: any SnapshotSource) async throws -> SourceState {
        func failure(_ code: ContentError.Code, _ message: String) -> ContentEngineError {
            ContentEngineError(.capture, [ContentProblem(code, message, source: source.id)])
        }
        let state: SourceState, start = ContinuousClock.now
        do {
            let limits = limits
            state = try await withDeadline(limits.timeout) { try await source.capture(limits: limits) }
        } catch {
            try Task.checkCancellation()
            switch error {
            case let error as CaptureError:
                throw ContentEngineError(.capture, [ContentProblem(error, source: source.id)])
            case is DeadlineExceeded:
                throw failure(.limitExceeded, "the capture took longer than its timeout")
            default:
                throw failure(.readFailed, "the capture failed with \(type(of: error))")
            }
        }
        try Task.checkCancellation()
        // A source that ignores the cancellation can still return a state, but too late.
        guard start.duration(to: .now) <= limits.timeout else { throw failure(.limitExceeded, "the capture took longer than its timeout") }
        guard !state.revision.isEmpty else { throw failure(.readFailed, "the source returned no revision") }
        return state
    }

    /// Combines the files of all sources, in the order of the sources, and checks paths and limits.
    private func merge(_ states: [(source: SourceID, state: SourceState)]) throws -> (ContentFiles, OriginIndex) {
        var paths = PathSet(), files: [String: [UInt8]] = [:], origins = OriginIndex()
        var bytes = 0, records = 0
        for (source, state) in states {
            func failure(_ message: String) -> ContentEngineError {
                ContentEngineError(.merge, [ContentProblem(.limitExceeded, message, source: source)])
            }
            for file in state.files.sorted(by: { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }) {
                try Task.checkCancellation()
                do { try paths.insert(file.path, source: source) } catch {
                    throw ContentEngineError(.merge, [ContentProblem(error, source: source)])
                }
                bytes += file.path.utf8.count + file.bytes.count
                records += file.origins?.count ?? 0
                guard file.bytes.count <= limits.maxFileBytes || file.origins != nil else { throw failure("a file is larger than \(limits.maxFileBytes) bytes") }
                guard bytes <= limits.maxTotalBytes else { throw failure("all sources together exceed \(limits.maxTotalBytes) bytes") }
                guard records <= limits.maxRecords else { throw failure("all sources together have more than \(limits.maxRecords) records") }
                files[file.path] = file.bytes
                guard files.count <= limits.maxFiles else { throw failure("all sources together have more than \(limits.maxFiles) files") }
                origins.add(file, from: source)
            }
        }
        do { return (try ContentFiles(files), origins) } catch {
            throw ContentEngineError(.merge, [ContentProblem(error, origins: origins)])
        }
    }

    private func load(_ files: ContentFiles, _ origins: OriginIndex) async throws -> ContentSnapshot {
        do {
            let store = store
            return try await withDeadline(loadTimeout) { try await store.reload(files: files) }
        } catch {
            try Task.checkCancellation()
            switch error {
            case let failure as ContentLoadFailure:
                throw ContentEngineError(.load, failure.errors.map { ContentProblem($0, origins: origins) }, truncated: failure.truncated)
            case let error as ContentError:
                throw ContentEngineError(.load, [ContentProblem(error, origins: origins)])
            case is DeadlineExceeded:
                throw ContentEngineError(.load, [ContentProblem(.limitExceeded, "the load took longer than its timeout")])
            default:
                throw ContentEngineError(.load, [ContentProblem(.readFailed, "the load failed with \(type(of: error))")])
            }
        }
    }
}

extension ContentProblem {
    init(_ error: CaptureError, source: SourceID) {
        self.init(error.code, error.message, source: source, origin: error.place.map { ContentOrigin(source: source, place: $0) },
                  pointer: error.pointer)
    }
}
