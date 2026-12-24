struct DeadlineExceeded: Error {}

/// Cancels `operation` after `timeout` and throws `DeadlineExceeded` once it has ended.
///
/// It always waits for the operation, so nothing goes on in the background. If the operation succeeds in spite of the
/// cancellation, its result counts: a load may have published already.
func withDeadline<Value: Sendable>(_ timeout: Duration, _ operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
    try await withThrowingTaskGroup(of: Value?.self) { group in
        group.addTask { try await operation() }
        group.addTask { try? await Task.sleep(for: timeout); return nil }
        var expired = false
        do {
            while let result = try await group.next() {
                if let result { group.cancelAll(); return result }
                expired = !Task.isCancelled
                group.cancelAll()
            }
        } catch {
            if expired, !Task.isCancelled { throw DeadlineExceeded() }
            throw error
        }
        throw CancellationError()
    }
}
