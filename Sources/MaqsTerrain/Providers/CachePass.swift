import Foundation
internal import Synchronization

/// The clears of a terrain's tile caches. Each call of the terrain gets a pass to keep tiles, which the next clear ends.
final class CacheClears: Sendable {
    private struct State {
        var begun = 0
        var ended = 0
        /// The requests whose answer URLSession may store and which have not ended.
        var storing: Set<ObjectIdentifier> = []
        /// The clears that wait for those requests.
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    /// The pass of a call that begins now; while a clear runs it is one that has ended.
    func pass() -> CachePass {
        CachePass(clears: self, number: state.withLock { $0.ended == $0.begun ? $0.begun : nil })
    }

    /// Ends every pass given so far, and those given until ``end()``. Then waits for the requests whose answer was let into
    /// the cache just before: URLSession stores it a moment after it asked, and a reset in between does not catch it (seen on
    /// macOS). All their bytes have come, so this takes no network.
    func begin() async {
        await withCheckedContinuation { continuation in
            let isStoring = state.withLock { state in
                state.begun += 1
                if !state.storing.isEmpty { state.waiting.append(continuation) }
                return !state.storing.isEmpty
            }
            if !isStoring { continuation.resume() }
        }
    }

    /// Calls that begin from now on may keep their tiles.
    func end() { state.withLock { $0.ended += 1 } }

    fileprivate func isValid(_ number: Int?) -> Bool { state.withLock { $0.begun == number } }

    /// Whether the answer of `request` may be stored under the pass with `number`. If so, a clear waits for
    /// ``requestEnded(_:)``.
    fileprivate func letIn(_ request: CachePassCheck, number: Int?) -> Bool {
        state.withLock { state in
            guard state.begun == number else { return false }
            state.storing.insert(ObjectIdentifier(request))
            return true
        }
    }

    fileprivate func requestEnded(_ request: CachePassCheck) {
        let done = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.storing.remove(ObjectIdentifier(request))
            guard state.storing.isEmpty else { return [] }
            defer { state.waiting = [] }
            return state.waiting
        }
        for clear in done { clear.resume() }
    }
}

/// Lets the tiles of one call into the caches until a clear ends it. A clear cannot recall the requests a call has sent,
/// or keep it from sending more, so it is asked for when a tile is about to be kept.
struct CachePass: Sendable {
    fileprivate let clears: CacheClears
    /// How many clears had begun; nil for a pass that was never valid.
    fileprivate let number: Int?

    var isValid: Bool { clears.isValid(number) }
}

/// The delegate of one tile request: URLSession asks it before it stores the answer in its disk cache, and the session's
/// own delegate about everything else. Whoever sends the request says when it is over, with ``requestEnded()``.
final class CachePassCheck: NSObject, URLSessionDataDelegate, Sendable {
    private let pass: CachePass
    private let hasEnded = Mutex(false)

    init(_ pass: CachePass) {
        self.pass = pass
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, willCacheResponse proposed: CachedURLResponse,
                    completionHandler: @escaping @Sendable (CachedURLResponse?) -> Void) {
        // An answer let in after the request has ended would keep a clear waiting for good.
        let isLetIn = hasEnded.withLock { !$0 && pass.clears.letIn(self, number: pass.number) }
        completionHandler(isLetIn ? proposed : nil)
    }

    /// The request is over: its answer has been read to the end, or given up.
    func requestEnded() {
        hasEnded.withLock { $0 = true }
        pass.clears.requestEnded(self)
    }
}
