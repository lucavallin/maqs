@testable import MaqsTerrain

/// Lets a test hold a provider's loads until it opens the gate.
actor LoadGate {
    private var isOpen = false
    private var blocked = false
    private var loaders: [CheckedContinuation<Void, Never>] = []
    private var watchers: [UInt64: CheckedContinuation<Void, any Error>] = [:]
    private var nextID: UInt64 = 0

    /// Holds a load until `open()`. It ignores cancellation on purpose: it stands in for a local load that finishes after
    /// its caller gave up, and the tests of a call cancelled while its tiles load need that to reach the check in
    /// `Terrain.load` after the load. A cancellable wait would let them pass with the check deleted.
    func pass() async {
        guard !isOpen else { return }
        blocked = true
        watchers.values.forEach { $0.resume() }
        watchers = [:]
        await withCheckedContinuation { loaders.append($0) }
    }

    /// Returns once a load waits at the gate. Throws `CancellationError` when the waiting task is cancelled, so a time
    /// limit ends a test whose call never reaches the gate instead of hanging the run.
    func waitUntilBlocked() async throws {
        try Task.checkCancellation()
        guard !blocked else { return }
        let id = nextID
        nextID &+= 1
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { watchers[id] = $0 }
        } onCancel: {
            // Runs after the continuation is stored: the actor is busy until the waiter suspends.
            Task { await self.cancelWatcher(id) }
        }
    }

    func open() {
        isOpen = true
        loaders.forEach { $0.resume() }
        loaders = []
    }

    private func cancelWatcher(_ id: UInt64) {
        watchers.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }
}

/// A local `SyntheticTerrain` whose loads wait at a `LoadGate`.
final class GatedTerrain: TileProvider {
    private let inner: SyntheticTerrain
    private let gate: LoadGate

    init(gate: LoadGate, tileSize: Int = 512, elevation: @escaping @Sendable (Double, Double) -> Double = { _, _ in 0 }) {
        self.gate = gate
        self.inner = SyntheticTerrain(tileSize: tileSize, zoomRange: 0...12, elevation: elevation)
    }

    var zoomRange: ClosedRange<Int> { inner.zoomRange }
    var tileSize: Int { inner.tileSize }
    var isOnline: Bool { false }
    func covers(_ key: TileKey) throws -> Bool { try inner.covers(key) }
    func load(_ key: TileKey) async throws -> TileLoad {
        await gate.pass()
        return try await inner.load(key)
    }
}
