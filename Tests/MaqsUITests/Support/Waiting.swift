import Observation
import Synchronization

/// Suspends until `condition` holds, checking it again after every change to the observable state it reads, never on
/// a timer. Cancellation resumes the wait and makes it throw, so the suite's time limit ends a wait whose condition
/// never comes true instead of hanging the run.
@MainActor
func waitUntil(_ condition: @escaping @MainActor () -> Bool) async throws {
    while !condition() {
        try Task.checkCancellation()
        let wake = Wake()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                wake.arm(continuation)
                withObservationTracking {
                    _ = condition()
                } onChange: {
                    wake.fire()
                }
            }
        } onCancel: {
            wake.fire()
        }
    }
}

/// The value `start` hands the completion it is given, as `withCheckedContinuation` would return it. Cancellation
/// before the completion throws `CancellationError` instead, so the suite's time limit ends a wait whose completion is
/// never called instead of hanging the run; a completion called after that is ignored. `start` runs at once, in the
/// caller's isolation.
func waitForCallback<Value: Sendable>(
    isolation: isolated (any Actor)? = #isolation, _ start: (@escaping @Sendable (Value) -> Void) -> Void
) async throws -> Value {
    let once = ResumeOnce<Value>()
    // `start` is called here, where this function is isolated to `isolation`, not in the closure below: with Swift 6.3's
    // `withTaskCancellationHandler` (Xcode 26.6) that closure runs on the global executor, so `start` ran on a thread of
    // the cooperative pool. MapLibre's `preload` hands its completion to the run loop of the thread that called it,
    // which a pool thread never runs, and the completion never came (CI, 2026-12-09). Swift 6.4's overloads are
    // `nonisolated(nonsending)`, which hid this locally. `ResumeOnce` keeps a result that comes before `arm`.
    start { once.resume(with: .success($0)) }
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            once.arm(continuation)
        }
    } onCancel: {
        once.resume(with: .failure(CancellationError()))
    }
}

/// Resumes a continuation once, with whichever result comes first, before or after it is armed.
private final class ResumeOnce<Value: Sendable>: Sendable {
    private enum State {
        case waiting(CheckedContinuation<Value, any Error>?)
        case done(Result<Value, any Error>)
        case resumed
    }

    private let state = Mutex(State.waiting(nil))

    func arm(_ continuation: CheckedContinuation<Value, any Error>) {
        let result = state.withLock { state -> Result<Value, any Error>? in
            guard case .done(let result) = state else {
                state = .waiting(continuation)
                return nil
            }
            state = .resumed
            return result
        }
        if let result { continuation.resume(with: result) }
    }

    func resume(with result: Result<Value, any Error>) {
        let continuation = state.withLock { state -> CheckedContinuation<Value, any Error>? in
            switch state {
            case .waiting(let continuation?):
                state = .resumed
                return continuation
            case .waiting(nil):
                state = .done(result)
                return nil
            case .done, .resumed:
                return nil
            }
        }
        continuation?.resume(with: result)
    }
}

/// Resumes a continuation once, whichever comes first: a change or a cancellation, before or after it is armed.
private final class Wake: Sendable {
    private enum State {
        case waiting(CheckedContinuation<Void, Never>?)
        case fired
    }

    private let state = Mutex(State.waiting(nil))

    func arm(_ continuation: CheckedContinuation<Void, Never>) {
        let firedAlready = state.withLock { state in
            if case .fired = state { return true }
            state = .waiting(continuation)
            return false
        }
        if firedAlready { continuation.resume() }
    }

    func fire() {
        let continuation = state.withLock { state -> CheckedContinuation<Void, Never>? in
            defer { state = .fired }
            if case .waiting(let continuation) = state { return continuation }
            return nil
        }
        continuation?.resume()
    }
}
