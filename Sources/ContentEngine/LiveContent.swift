// Based on Swift-Content-Collections, Examples/LiveReader/Sources/LiveRefresh/LiveRefresh.swift,
// commit e9a2af5b602d2c3d1587af03175408d287f2e111 (Apache-2.0).
// Changed: it drives a ContentClient, accepts any number of signals and hands out the state after each refresh.

import Synchronization

/// A reason to look at the sources again, such as a commit or a file event.
///
/// A signal carries no state. The refresh reads whatever is current by then, so a signal that comes late, twice or
/// together with others does no harm.
public struct ContentSignal: Sendable {
    let observe: @Sendable (_ changed: @Sendable () -> Void) async throws -> Void

    /// Every element of `sequence` is a reason to look; its value is ignored. If the sequence throws, it is iterated
    /// again. If it ends, this signal is over, while the timer and the other signals continue.
    public init<Changes: AsyncSequence & Sendable>(_ sequence: Changes) {
        observe = { changed in for try await _ in sequence { changed() } }
    }
}

/// When ``LiveContent`` refreshes without a signal.
public struct RefreshPolicy: Sendable, Hashable {
    /// The longest time without a refresh after a success, nil for none. It limits how long a change stays unnoticed
    /// that nobody signals.
    public var maximumAge: Duration?
    /// The wait after the first failure. It doubles with each further one, up to `longestRetry`.
    public var firstRetry: Duration
    public var longestRetry: Duration

    public init(maximumAge: Duration? = .seconds(60), firstRetry: Duration = .milliseconds(200), longestRetry: Duration = .seconds(30)) {
        self.maximumAge = maximumAge; self.firstRetry = firstRetry; self.longestRetry = longestRetry
    }

    var isValid: Bool { firstRetry > .zero && longestRetry >= firstRetry && maximumAge.map { $0 > .zero } ?? true }

    func delay(afterFailures failures: Int) -> Duration? {
        guard failures > 0 else { return maximumAge }
        var delay = firstRetry
        for _ in 1..<failures where delay < longestRetry { delay *= 2 }
        return min(delay, longestRetry)
    }
}

/// Keeps a ``ContentClient`` current.
///
/// ```swift
/// let live = try LiveContent(client, following: [ContentSignal(commits)])
/// let task = Task { await live.run() }
/// for await state in live.states() {
///     if let publication = state.publication { show(publication) }
///     if let error = state.error { report(error) }     // the publication before stays
/// }
/// ```
///
/// Signals during a refresh become one further refresh. So not every change is published on its own: if C and D follow
/// B quickly, only D may ever be seen. What nobody signals is found by the timer of ``RefreshPolicy``.
public final class LiveContent: Sendable {
    /// What an app shows.
    public struct State: Sendable {
        /// The last valid publication. Nil only before the first one.
        public let publication: ContentPublication?
        /// Why the newest refresh published nothing. Nil if ``publication`` is what the newest refresh found.
        public let error: ContentEngineError?
    }

    private struct Shared {
        var state: State?
        var subscribers: [Int: AsyncStream<State>.Continuation] = [:]
        var runs: [Int: AsyncStream<Void>.Continuation] = [:]
        var nextID = 0
        mutating func id() -> Int { nextID += 1; return nextID }
    }

    private let client: ContentClient, signals: [ContentSignal], policy: RefreshPolicy
    private let sleep: @Sendable (Duration) async throws -> Void
    private let shared = Mutex(Shared())

    /// - Throws: ``ContentEngineError`` if a time of `policy` is not positive or `longestRetry` is shorter than `firstRetry`.
    public convenience init(_ client: ContentClient, following signals: [ContentSignal] = [], policy: RefreshPolicy = RefreshPolicy()) throws {
        try self.init(client, following: signals, policy: policy, sleep: { try await Task.sleep(for: $0) })
    }

    /// `sleep` waits for a time and throws if it is cancelled. Tests replace it.
    init(_ client: ContentClient, following signals: [ContentSignal], policy: RefreshPolicy,
         sleep: @escaping @Sendable (Duration) async throws -> Void) throws {
        guard policy.isValid else {
            throw ContentEngineError(.configuration, [ContentProblem(.configuration, "every time of a refresh policy must be positive, and the longest retry at least the first")])
        }
        self.client = client; self.signals = signals; self.policy = policy; self.sleep = sleep
    }

    deinit { for subscriber in shared.withLock({ $0.subscribers }).values { subscriber.finish() } }

    /// The state after the newest refresh, or nil before the first one has ended.
    public var state: State? { shared.withLock { $0.state } }

    /// The current state, if there is one, and then every new one. A slow consumer gets only the newest.
    ///
    /// A refresh that finds nothing new is not reported; a failed one always is. Each call returns a sequence of its
    /// own. It ends when its task is cancelled or this object is released, not when ``run()`` ends.
    public func states() -> AsyncStream<State> {
        let (stream, continuation) = AsyncStream.makeStream(of: State.self, bufferingPolicy: .bufferingNewest(1))
        let id = shared.withLock { shared in
            let id = shared.id()
            shared.subscribers[id] = continuation
            if let state = shared.state { continuation.yield(state) }
            return id
        }
        continuation.onTermination = { [weak self] _ in self?.shared.withLock { $0.subscribers[id] = nil } }
        return stream
    }

    /// Asks for a refresh, for example after a file has changed. If one is running, another follows it, because the
    /// running one may have read too early. Without a ``run()`` it does nothing, since every run starts with a refresh.
    ///
    /// Use this instead of ``ContentClient/refresh()``. A publication made there reaches ``states()`` only later.
    public func check() { shared.withLock { $0.runs.values.forEach { $0.yield() } } }

    /// Refreshes at once and then after every signal, until the calling task is cancelled.
    ///
    /// When it returns, nothing is left running. The last state stays, but nobody checks it any more. Call it from one
    /// task at a time; it can be called again later.
    public func run() async {
        let (wakes, wake) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let id = shared.withLock { shared in
            let id = shared.id()
            shared.runs[id] = wake
            return id
        }
        wake.yield()
        await withTaskGroup(of: Void.self) { group in
            for signal in signals { group.addTask { await self.observe(signal, wake) } }
            group.addTask { await self.follow(wakes, wake) }
        }
        shared.withLock { $0.runs[id] = nil }
    }

    private func observe(_ signal: ContentSignal, _ wake: AsyncStream<Void>.Continuation) async {
        let failures = Mutex(0)
        while !Task.isCancelled {
            do {
                try await signal.observe {
                    failures.withLock { $0 = 0 }
                    wake.yield()
                }
                return
            } catch {
                if Task.isCancelled { return }
                // Something may have been missed.
                wake.yield()
                let count = failures.withLock { $0 += 1; return $0 }
                do { try await sleep(policy.delay(afterFailures: count) ?? policy.longestRetry) } catch { return }
            }
        }
    }

    private func follow(_ wakes: AsyncStream<Void>, _ wake: AsyncStream<Void>.Continuation) async {
        var failures = 0, timer: Task<Void, Never>?
        for await _ in wakes {
            timer?.cancel()
            let error: ContentEngineError?
            do { try await client.refresh(); error = nil } catch let failure as ContentEngineError { error = failure } catch { break }
            let publication = await client.current
            if Task.isCancelled { break }
            publish(State(publication: publication, error: error))
            failures = error == nil ? 0 : failures + 1
            if let delay = policy.delay(afterFailures: failures) {
                timer = Task { [sleep] in
                    do { try await sleep(delay) } catch { return }
                    if !Task.isCancelled { wake.yield() }
                }
            }
        }
        timer?.cancel()
        await timer?.value
    }

    private func publish(_ state: State) {
        shared.withLock { shared in
            if state.error == nil, let last = shared.state, last.error == nil,
               let old = last.publication, let new = state.publication, new.isSame(as: old) { return }
            shared.state = state
            shared.subscribers.values.forEach { $0.yield(state) }
        }
    }
}

extension ContentPublication {
    /// Unchanged files keep their snapshot, so its generation says whether the content is the same.
    func isSame(as other: ContentPublication) -> Bool {
        snapshot.generation == other.snapshot.generation && revisions == other.revisions
    }
}
