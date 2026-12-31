import Foundation

enum TimeLimit {
    /// Runs `work` for at most `limit`. Past it, cancels the work and throws `BackendError.timedOut`
    /// at once: a task group would wait for the work to notice, and a model that never ends may not.
    static func run<T: Sendable>(_ limit: Duration?, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        guard let limit else { return try await work() }
        let first = First<T>()
        let task = Task { await first.settle(await Result.of(work)) }
        let clock = Task {
            guard (try? await Task.sleep(for: limit)) != nil else { return }
            await first.settle(.failure(BackendError.timedOut))
        }
        defer {
            task.cancel()
            clock.cancel()
        }
        return try await withTaskCancellationHandler {
            try await first.value()
        } onCancel: {
            task.cancel()
            Task { await first.settle(.failure(CancellationError())) }
        }
    }

    /// Keeps the first result it gets and ignores the rest.
    private actor First<T: Sendable> {
        private var result: Result<T, any Error>?
        private var waiting: CheckedContinuation<T, any Error>?

        func settle(_ new: Result<T, any Error>) {
            guard result == nil else { return }
            result = new
            waiting?.resume(with: new)
            waiting = nil
        }

        func value() async throws -> T {
            if let result { return try result.get() }
            return try await withCheckedThrowingContinuation { waiting = $0 }
        }
    }
}

extension Result where Failure == any Error, Success: Sendable {
    fileprivate static func of(_ work: @Sendable () async throws -> Success) async -> Self {
        do { return .success(try await work()) } catch { return .failure(error) }
    }
}
