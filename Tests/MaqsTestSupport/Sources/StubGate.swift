import Synchronization

/// Holds back the responses that name it until the test calls `release()`, so a test can keep a request in flight
/// for exactly as long as it needs instead of guessing a delay. Release it in a `defer`, so a failing test does not
/// leave requests waiting.
public final class StubGate: Sendable {
    private let released = Mutex(false)

    /// Creates a gate that holds responses until `release()`.
    public init() {}

    /// Lets every held response through, and every later one at once.
    public func release() { released.withLock { $0 = true } }

    /// Whether `release()` has been called.
    public var isReleased: Bool { released.withLock { $0 } }
}
