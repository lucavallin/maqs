import Foundation
internal import Synchronization

/// Answers MapLibre's tile requests: from an installed region's archive, from the network through the gateway's own
/// session, or, when the network cannot answer, from the ring round an installed region or from a base pack.
/// ``GatewayState`` makes every decision; this class is the URL loading system's side of it.
///
/// It goes first in MapLibre's own session configuration, before the first map view exists, and is never registered
/// globally with `URLProtocol.registerClass`. It accepts only requests that parse as tiles of the current templates;
/// anything else passes it by untouched.
///
/// The URL loading system creates one instance per request and calls `startLoading` and `stopLoading` on one loading
/// thread. Local answers are given synchronously in `startLoading`. An online answer arrives in the completion that
/// `GatewayState.send` takes, called from the data task's delegate on another thread, and is handed back to the loading
/// thread, so the client is only ever called there, and never after `stopLoading`, which runs on that thread too.
///
/// `@unchecked Sendable` because that completion is `@Sendable` and has to reach this instance, while
/// `URLProtocol` is not Sendable. What the class inherits, `request` and `client`, is set at initialisation and never
/// changes, and `client` is itself Sendable. Its own mutable state is in `loading`, behind a lock.
final class TileGateway: URLProtocol, @unchecked Sendable {
    private struct Loading {
        var task: URLSessionDataTask?
        /// Set when a still picture asks: its number, and the tile unless it asks for glyphs.
        var picture: Int?
        var tile: SnapshotTile?
        /// The tile, when it was routed to the network.
        var online: OnlineTile?
        var stopped = false
        /// The run loop of the thread that called `startLoading`, and the modes the answer may run in: the default one
        /// and the one that thread was running in. The client is called there.
        var runLoop: CFRunLoop?
        var modes: [CFRunLoopMode] = []
        /// An online answer handed to the loading thread and not delivered yet.
        var pending: TileAnswer?
    }

    private let loading = Mutex(Loading())

    override class func canInit(with request: URLRequest) -> Bool {
        GatewayState.shared.isTile(request) || SnapshotGlyphs.isGlyphs(request)
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    /// A load that was neither answered nor stopped must not count as under way for good.
    deinit { GatewayState.shared.loadEnded(self) }

    override func startLoading() {
        GatewayState.shared.loadBegan(self)
        let picture = SnapshotTiles.shared.asked(request)
        loading.withLock { $0.picture = picture }
        if let glyphs = SnapshotGlyphs.answer(to: request) {
            deliver(glyphs)
            return
        }
        let gateway = GatewayState.shared
        let tile = SnapshotTiles.shared.tile(for: request)
        loading.withLock { $0.tile = tile }
        switch gateway.start(tile?.request ?? request) {
        case .answer(let answer):
            deliver(answer)
        case .online(let online) where tile?.isLate == true:
            deliver(gateway.answerWithoutNetwork(online))
        case .online(let online):
            // Recorded before the task exists: its answer can arrive before `send` returns.
            loading.withLock { loading in
                let runLoop = CFRunLoopGetCurrent()
                loading.online = online
                loading.runLoop = runLoop
                loading.modes = [.defaultMode]
                if let current = CFRunLoopCopyCurrentMode(runLoop), current != .defaultMode {
                    loading.modes.append(current)
                }
            }
            switch gateway.send(online, completion: { answer in self.handOver(answer) }) {
            case .sent(let task):
                loading.withLock { $0.task = task }
                tile?.isWaiting(for: task)
            case .answer(let answer):
                deliver(answer)
            }
        }
    }

    override func stopLoading() {
        let task = loading.withLock { loading in
            loading.stopped = true
            loading.pending = nil
            return loading.task
        }
        task?.cancel()
        GatewayState.shared.loadEnded(self)
    }

    /// Queues an online answer on the loading thread's run loop, unless the load was stopped: then the answer is
    /// dropped and the gateway told so, outside this lock. The Core Foundation calls are the thread-safe way in
    /// (`RunLoop`'s methods are for the run loop's own thread); they only queue the block and wake the loop, so nothing
    /// re-enters the lock.
    private func handOver(_ answer: TileAnswer) {
        let queued = loading.withLock { loading in
            guard !loading.stopped, let runLoop = loading.runLoop else { return false }
            loading.pending = answer
            let modes = loading.modes.map(\.rawValue) as CFArray
            // `@Sendable` keeps the block out of this caller's region; it captures only this Sendable instance.
            CFRunLoopPerformBlock(runLoop, modes) { @Sendable in self.deliverPending() }
            CFRunLoopWakeUp(runLoop)
            return true
        }
        if !queued { GatewayState.shared.answerDropped() }
    }

    /// Runs on the loading thread, where `stopLoading` runs too, so a stopped load is never answered.
    private func deliverPending() {
        let answer: TileAnswer? = loading.withLock { loading in
            guard !loading.stopped else { return nil }
            defer { loading.pending = nil }
            return loading.pending
        }
        if let answer { deliver(answer) }
    }

    private func deliver(_ answer: TileAnswer) {
        if let picture = loading.withLock({ $0.picture }) { SnapshotTiles.shared.answered(picture) }
        switch forPicture(answer) ?? answer {
        case .response(let response, let body):
            // MapLibre's session has no URL cache; its ambient cache stores what it receives on its own.
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
            client?.urlProtocolDidFinishLoading(self)
        case .hole(let response):
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        }
        GatewayState.shared.loadEnded(self)
    }

    /// What a still picture is told instead of `answer`; nil when a map asks. A request that was cancelled while its
    /// load goes on is one the picture stopped waiting for: what is on the phone answers, as when the network fails.
    private func forPicture(_ answer: TileAnswer) -> TileAnswer? {
        let (tile, online) = loading.withLock { ($0.tile, $0.online) }
        guard let tile else { return nil }
        if let online, case .failure(let error as URLError) = answer, error.code == .cancelled {
            return tile.answer(GatewayState.shared.answerWithoutNetwork(online))
        }
        return tile.answer(answer)
    }
}
