/// A value that comes once, to the one task that waits for it.
@MainActor final class OneValue<Value: Sendable> {
    private var continuation: CheckedContinuation<Value?, Never>?
    private var result: Value?
    private var isSettled = false

    /// Hands `value` to the task that waits, now or later; nil when there will be none. Only the first call counts;
    /// the result says whether this was it.
    @discardableResult func settle(_ value: Value?) -> Bool {
        guard !isSettled else { return false }
        isSettled = true
        result = value
        continuation?.resume(returning: value)
        continuation = nil
        return true
    }

    /// The value, or nil when there is none or the waiting task is cancelled.
    func wait() async -> Value? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if isSettled { continuation.resume(returning: result) } else { self.continuation = continuation }
            }
        } onCancel: {
            // A short hop to the main actor, not kept: the handler runs wherever the task was cancelled.
            Task { @MainActor in self.settle(nil) }
        }
    }
}

/// Lets one still picture at a time be drawn in the process, in the order they were asked for: each takes the memory and
/// the graphics time of a map view, and ``SnapshotTiles`` counts for one.
@MainActor final class SnapshotQueue {
    static let shared = SnapshotQueue()
    /// Whether a picture has its turn.
    private(set) var isBusy = false
    private var waiting: [OneValue<Bool>] = []
    /// How many wait for a turn.
    var waitingCount: Int { waiting.count }

    /// Waits for a turn; false, and no turn, when the task is cancelled first. A turn ends with ``leave()``.
    func enter() async -> Bool {
        guard isBusy else {
            isBusy = true
            return true
        }
        let turn = OneValue<Bool>()
        waiting.append(turn)
        guard await turn.wait() == true else {
            waiting.removeAll { $0 === turn }
            return false
        }
        return true
    }

    /// Ends a turn: the picture that has waited longest is next.
    func leave() {
        while !waiting.isEmpty {
            if waiting.removeFirst().settle(true) { return }
        }
        isBusy = false
    }
}
