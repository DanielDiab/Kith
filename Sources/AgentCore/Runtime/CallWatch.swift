import Foundation

/// When to stop waiting for a model. For a backend that says what it writes as it writes it.
public struct CallLimits: Sendable, Equatable {
    /// The whole call, tools included.
    public var total: Duration
    /// Without new text or a tool call.
    public var silence: Duration
    /// Added to `silence` for each token the model has just been given, because it reads before it
    /// writes: 40 events take the on-device model 18 s, and nothing shows meanwhile.
    public var readingPerToken: Duration

    public init(total: Duration, silence: Duration, readingPerToken: Duration = .zero) {
        self.total = total
        self.silence = silence
        self.readingPerToken = readingPerToken
    }
}

/// Text that goes round in circles.
enum Repetition {
    /// Whether the text ends in one piece repeated over and over: "¿¿¿¿…", or the same sentence
    /// again and again.
    ///
    /// In 131 real answers no repeated stretch passed 7 characters. A line of dashes, a table rule
    /// or a reminder that is there five times are legitimate, so a piece with letters, digits or
    /// rule marks has to fill 240 characters; anything else, 60.
    static func isStuck(_ text: String) -> Bool {
        let tail = Array(text.suffix(1_300))
        guard tail.count >= 60 else { return false }
        for size in 1...400 where size * 3 <= tail.count {
            var same = 0
            var i = tail.count - 1
            while i >= size, tail[i] == tail[i - size] { same += 1; i -= 1 }
            guard same >= size * 2 else { continue }
            let piece = tail[(tail.count - size)...]
            let says = piece.contains { $0.isLetter || $0.isNumber || "-=_*|:·.".contains($0) }
            if same + size >= (says ? 240 : 60) { return true }
        }
        return false
    }
}

/// Follows one call to a model and ends it when it stops getting anywhere. The text it is given is
/// only looked at here: nobody sees it before the output guard has passed the whole answer.
public actor CallWatch {
    private let limits: CallLimits
    private let started = ContinuousClock.now
    private var lastSign = ContinuousClock.now
    private var allowance: Duration
    private var toolsRunning = 0
    private var length = 0
    private var ended = false
    private var end: (@Sendable (BackendError) async -> Void)?

    /// `reading` is what the call starts with: instructions, tools and conversation, in tokens.
    public init(_ limits: CallLimits, reading tokens: Int = 0) {
        self.limits = limits
        allowance = limits.silence + limits.readingPerToken * tokens
    }

    /// All the text so far.
    public func wrote(_ text: String) async {
        guard !ended, text.count != length else { return }
        length = text.count
        sign(reading: 0)
        if Repetition.isStuck(text) { await cut(.repeating) }
    }

    func toolStarted() {
        toolsRunning += 1
        sign(reading: 0)
    }

    /// The model reads `tokens` of result next.
    func toolEnded(reading tokens: Int) {
        toolsRunning -= 1
        sign(reading: tokens)
    }

    private func sign(reading tokens: Int) {
        lastSign = .now
        allowance = limits.silence + limits.readingPerToken * tokens
    }

    private func cut(_ reason: BackendError) async {
        guard !ended else { return }
        ended = true
        await end?(reason)
    }

    fileprivate func onEnd(_ end: @escaping @Sendable (BackendError) async -> Void) { self.end = end }

    /// Ends the call when one of its limits passes. A tool that is running isn't silence.
    fileprivate func keepTime() async {
        while !ended, !Task.isCancelled {
            let now = ContinuousClock.now
            let left = started + limits.total - now
            if left <= .zero { return await cut(.timedOut) }
            let quiet = toolsRunning > 0 ? limits.silence : lastSign + allowance - now
            if quiet <= .zero { return await cut(.silent) }
            try? await Task.sleep(for: min(left, quiet))
        }
    }

    /// Runs `work` until it ends or the watch ends it. Then cancels the work and throws at once: a
    /// task group would wait for the work to notice, and a model that never ends may not.
    static func run<T: Sendable>(_ watch: CallWatch?, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        guard let watch else { return try await work() }
        let first = First<T>()
        await watch.onEnd { await first.settle(.failure($0)) }
        let task = Task { await first.settle(await Result.of(work)) }
        let clock = Task { await watch.keepTime() }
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
