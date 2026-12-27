import ContentCollections
@testable import ContentEngine
import Foundation
import Synchronization
import Testing

/// Values that tests wait for. No sleeps: `wait` returns when a matching value has been recorded.
actor Log<Value: Sendable> {
    private(set) var values: [Value] = []
    private var waiters: [(matches: @Sendable ([Value]) -> Bool, continuation: CheckedContinuation<Void, Never>)] = []
    func record(_ value: Value) {
        values.append(value)
        let ready = waiters.filter { $0.matches(values) }
        waiters.removeAll { $0.matches(values) }
        for waiter in ready { waiter.continuation.resume() }
    }
    func wait(_ matches: @escaping @Sendable ([Value]) -> Bool) async {
        if !matches(values) { await withCheckedContinuation { waiters.append((matches, $0)) } }
    }
    func count(_ count: Int) async { await wait { $0.count >= count } }
}

/// A sleep that ends when the test says so, or when it is cancelled.
final class ManualClock: Sendable {
    let requests = Log<Duration>()
    private let sleeping = Mutex<[Int: AsyncStream<Void>.Continuation]>([:]), next = Mutex(0)
    func sleep(_ duration: Duration) async throws {
        let id = next.withLock { $0 += 1; return $0 }
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        sleeping.withLock { $0[id] = continuation }
        await requests.record(duration)
        for await _ in stream { break }
        sleeping.withLock { $0[id] = nil }
        try Task.checkCancellation()
    }
    func fire() { sleeping.withLock { $0.values.forEach { $0.yield() } } }
    var count: Int { sleeping.withLock { $0.count } }
}

/// A running `LiveContent` over one source whose newest state the test sets.
private final class Live: Sendable {
    let captures = Log<Int>(), states = Log<LiveContent.State>(), clock = ManualClock()
    let content: LiveContent, client: ContentClient
    let task: Task<Void, Never>, reader: Task<Void, Never>

    init(_ first: SourceState, following signals: [ContentSignal] = [], policy: RefreshPolicy = .init(maximumAge: nil)) async throws {
        let box = Box(first)
        self.box = box
        let source = ScriptedSource("notes") { [captures] number in
            let (state, gate) = box.value.withLock { $0 }
            await captures.record(number)
            await gate?.wait()
            return state
        }
        client = try ContentClient(sources: [source])
        let content = try LiveContent(client, following: signals, policy: policy, sleep: { [clock] in try await clock.sleep($0) })
        self.content = content
        reader = Task { [states] in for await state in content.states() { await states.record(state) } }
        task = Task { await content.run() }
        await states.count(1)
    }

    final class Box: Sendable {
        let value: Mutex<(SourceState, Gate?)>
        init(_ state: SourceState) { value = Mutex((state, nil)) }
    }
    private let box: Box

    /// What the next capture finds. With a gate, the capture reads the state and then waits.
    func set(_ state: SourceState, held gate: Gate? = nil) { box.value.withLock { $0 = (state, gate) } }

    func finish() async {
        task.cancel()
        await task.value
        #expect(clock.count == 0)
        reader.cancel()
        await reader.value
    }
}

private let invalid = SourceState(revision: "broken", files: [Notes.manifest, Notes.schema, SourceFile(path: "notes.json", bytes: Array("[{}]".utf8))])

@Suite(.timeLimit(.minutes(1))) struct LiveContentTests {
    @Test("a run loads at once, and every signal leads to the newest state")
    func signals() async throws {
        let (changes, change) = AsyncStream.makeStream(of: Int.self)
        let live = try await Live(Notes.state("r1", "a"), following: [ContentSignal(changes)])
        #expect(try await live.states.values[0].publication?.noteIDs == ["a"])
        live.set(Notes.state("r2", "b"))
        change.yield(1)
        await live.states.count(2)
        live.set(Notes.state("r3", "c"))
        live.content.check()
        await live.states.count(3)
        #expect(await live.states.values.map { $0.publication?.revisions["notes"] } == ["r1", "r2", "r3"])
        #expect(live.content.state?.publication?.revisions == ["notes": "r3"])
        await live.finish()
    }

    @Test("signals during a refresh become one further refresh")
    func burst() async throws {
        let live = try await Live(Notes.state("r1", "a")), gate = Gate()
        live.set(Notes.state("r2", "b"), held: gate)
        live.content.check()
        await live.captures.count(2)
        // The refresh has read r2 and is held.
        live.set(Notes.state("r9", "z"))
        for _ in 1...100 { live.content.check() }
        await gate.open()
        await live.states.wait { $0.last?.publication?.revisions["notes"] == "r9" }
        live.set(Notes.state("r10", "end"))
        live.content.check()
        await live.states.wait { $0.last?.publication?.revisions["notes"] == "r10" }
        #expect(await live.captures.values.count == 4)
        await live.finish()
    }

    @Test("an invalid state is reported and the last valid publication stays; the next valid one replaces it")
    func failure() async throws {
        let live = try await Live(Notes.state("r1", "a"))
        live.set(invalid)
        live.content.check()
        await live.states.count(2)
        let failed = await live.states.values[1]
        #expect(failed.error?.stage == .load)
        #expect(try failed.publication?.noteIDs == ["a"])
        // Back to the first state: nothing new, but the error is gone.
        live.set(Notes.state("r1", "a"))
        live.content.check()
        await live.states.count(3)
        #expect(await live.states.values[2].error == nil)
        #expect(try await live.states.values[2].publication?.noteIDs == ["a"])
        await live.finish()
    }

    @Test("without a first valid state there is an error and no publication")
    func invalidStart() async throws {
        let live = try await Live(invalid)
        #expect(live.content.state?.publication == nil)
        #expect(live.content.state?.error != nil)
        await live.finish()
    }

    @Test("a refresh that finds nothing new keeps the snapshot and is not reported; a new revision is")
    func unchanged() async throws {
        let live = try await Live(Notes.state("r1", "a"), policy: .init(maximumAge: .seconds(60)))
        let first = try #require(await live.client.current?.snapshot.generation)
        await live.clock.requests.count(1)
        live.clock.fire()
        await live.clock.requests.count(2)
        #expect(await live.captures.values.count == 2)
        #expect(await live.states.values.count == 1)
        live.set(Notes.state("r2", "a"))
        live.clock.fire()
        await live.states.count(2)
        #expect(await live.states.values[1].publication?.revisions == ["notes": "r2"])
        #expect(await live.states.values[1].publication?.snapshot.generation == first)
        await live.finish()
    }

    @Test("the timer finds what nobody signals, and after failures it waits longer up to the limit")
    func timer() async throws {
        let live = try await Live(Notes.state("r1", "a"), policy: .init(maximumAge: .seconds(60), firstRetry: .seconds(1), longestRetry: .seconds(3)))
        live.set(invalid)
        for count in 1...4 {
            await live.clock.requests.count(count)
            live.clock.fire()
            await live.states.count(count + 1)
        }
        await live.clock.requests.count(5)
        live.set(Notes.state("r2", "b"))
        live.clock.fire()
        await live.clock.requests.count(6)
        #expect(await live.clock.requests.values == [60, 1, 2, 3, 3, 60].map { .seconds($0) })
        // The reader may not have got this state yet, but the object has it before it asks for the next timer.
        #expect(try live.content.state?.publication?.noteIDs == ["b"])
        await live.finish()
    }

    /// Fails once and then follows the stream.
    private struct Unreliable: AsyncSequence, Sendable {
        struct Lost: Error {}
        final class Attempts: Sendable { let value = Mutex(0) }
        let attempts = Attempts(), stream: AsyncStream<Int>
        struct Iterator: AsyncIteratorProtocol {
            let fails: Bool
            var base: AsyncStream<Int>.Iterator
            mutating func next() async throws -> Int? { if fails { throw Lost() }; return await base.next() }
        }
        func makeAsyncIterator() -> Iterator {
            Iterator(fails: attempts.value.withLock { $0 += 1; return $0 == 1 }, base: stream.makeAsyncIterator())
        }
    }

    @Test("a signal that fails is followed again, and one that ends leaves the others working")
    func brokenSignals() async throws {
        let (changes, change) = AsyncStream.makeStream(of: Int.self), ended = AsyncStream<Int> { $0.finish() }
        let live = try await Live(Notes.state("r1", "a"), following: [ContentSignal(ended), ContentSignal(Unreliable(stream: changes))],
                                  policy: .init(maximumAge: nil, firstRetry: .seconds(1)))
        await live.clock.requests.count(1)
        live.clock.fire()
        live.set(Notes.state("r2", "b"))
        change.yield(1)
        await live.states.wait { $0.last?.publication?.revisions["notes"] == "r2" }
        await live.finish()
    }

    @Test("cancelling a run during a refresh ends it, publishes nothing, and a later run continues")
    func cancellation() async throws {
        let live = try await Live(Notes.state("r1", "a")), gate = Gate()
        live.set(Notes.state("r2", "b"), held: gate)
        live.content.check()
        await live.captures.count(2)
        live.task.cancel()
        await gate.open()
        await live.task.value
        #expect(live.content.state?.publication?.revisions == ["notes": "r1"])
        live.content.check()
        let again = Task { [content = live.content] in await content.run() }
        await live.states.count(2)
        #expect(live.content.state?.publication?.revisions == ["notes": "r2"])
        again.cancel()
        await again.value
        await live.finish()
    }

    @Test("a late reader gets the current state first, and its sequence ends with the object")
    func lateReader() async throws {
        let client = try ContentClient(sources: [ScriptedSource("notes") { _ in Notes.state("r1", "a") }])
        var content: LiveContent? = try LiveContent(client, policy: .init(maximumAge: nil))
        let task = Task { [content] in await content?.run() }
        var early = try #require(content).states().makeAsyncIterator()
        _ = await early.next()
        var late = try #require(content).states().makeAsyncIterator()
        #expect(await late.next()?.publication?.revisions == ["notes": "r1"])
        task.cancel()
        await task.value
        content = nil
        #expect(await late.next() == nil)
    }

    @Test("a policy that would never wait is refused", arguments: [
        RefreshPolicy(maximumAge: .zero), RefreshPolicy(firstRetry: .zero), RefreshPolicy(firstRetry: .seconds(2), longestRetry: .seconds(1)),
    ])
    func policy(_ policy: RefreshPolicy) async throws {
        let client = try ContentClient(sources: [ScriptedSource("notes") { _ in Notes.state("r1") }])
        #expect(await engineError { _ = try LiveContent(client, policy: policy) }?.stage == .configuration)
    }

    @Test("the delays double up to the limit", arguments: [(0, 60), (1, 1), (2, 2), (3, 4), (4, 5), (1_000_000, 5)])
    func delays(failures: Int, seconds: Int) {
        let policy = RefreshPolicy(maximumAge: .seconds(60), firstRetry: .seconds(1), longestRetry: .seconds(5))
        #expect(policy.delay(afterFailures: failures) == .seconds(seconds))
    }
}
