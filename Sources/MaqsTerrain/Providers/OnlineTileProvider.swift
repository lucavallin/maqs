import Foundation

/// Elevation tiles from an online terrarium source, with the etiquette a free demo server needs: an identifying
/// User-Agent, the HTTP cache honoured, at most four requests at once, one request per tile however many callers want
/// it, none for a tile nobody waits for any more, and none at all during a 429 cool-down. Redirects are followed only on
/// the same origin (`SameOriginRedirects`) and a body is read up to `maxTileBytes`. Every failure is a
/// `TileLoad.missing` value, never thrown.
///
/// Each tile's outcome is logged at `debug`, which stays in memory, because one call can fetch 128 tiles. Changes of
/// state are persisted: a cool-down starting or ending (`notice`), and transport errors starting (`error`).
actor OnlineTileProvider: TileProvider {
    private static let concurrentRequests = 4
    /// The most bytes one response body may have. `OnlineTerrainSource` takes tiles of at most 512 px, whose raw RGBA
    /// pixels are 1 MiB and whose lossless WebP is a few hundred KB, so no honest tile comes near 4 MiB; the four
    /// requests at once hold about 16 MiB of bodies at most, whatever a provider sends.
    static let maxTileBytes = 4 << 20
    /// The most seconds one tile may take from request to last byte. The `.default` configuration allows seven days, so
    /// a body that trickles in could keep one of the four request slots that long.
    private static let resourceTimeout: TimeInterval = 60

    /// What one request came back with, worked out off the actor (the decode is the expensive part).
    private enum Response: Sendable {
        case tile(ElevationTile, bytes: Int)
        case undecodable(bytes: Int)
        /// A body over `maxTileBytes`, dropped unread past that point.
        case oversized(status: Int)
        case status(Int, bytes: Int)
        case transportFailure(code: Int?)

        /// Whether the server's answer arrived, whatever its status: everything but a transport failure.
        var arrived: Bool {
            if case .transportFailure = self { false } else { true }
        }
    }

    /// One fetch of one tile and the callers waiting for it, by waiter id. The id tells a fetch its own flight from a
    /// later one for the same tile.
    private struct Flight {
        let id: UInt64
        var waiters: [UInt64: CheckedContinuation<TileLoad, any Error>]
    }

    /// What a fetch does when its limiter slot comes up.
    private enum Turn {
        case send
        case coolingDown
        /// Every caller left while the fetch waited; the flight has ended.
        case abandoned
    }

    nonisolated let zoomRange: ClosedRange<Int>
    nonisolated let tileSize: Int
    nonisolated let isOnline = true
    /// Built from a copy of the configuration given, so the caller's object is never changed.
    nonisolated let session: URLSession
    private let source: OnlineTerrainSource
    private let userAgent: String
    private let now: @Sendable () -> ContinuousClock.Instant
    /// Told of each change of state persisted; nil unless a test passes one.
    private let logSink: (@Sendable (TerrainLogEvent) -> Void)?
    private let limiter = AsyncLimiter(limit: concurrentRequests)
    private var coolDown = CoolDown()
    /// Whether a cool-down has started whose end is not logged yet.
    private var coolDownRunning = false
    /// Whether a transport error has been persisted since the last answer arrived, so the next ones are not.
    private var transportFailureLogged = false
    /// The flight of each tile being fetched. A key is present from the first caller until its fetch ends or is abandoned.
    private var flights: [TileKey: Flight] = [:]
    /// Source of waiter and flight ids.
    private var nextID: UInt64 = 0

    /// `userAgent` is sent as given, so it already carries the package token; it goes on the session and again on each
    /// request. `cacheDirectory` nil keeps the configuration's own `urlCache`, which `clearCache` then empties: a test
    /// seam only, since every `Terrain` the public API makes names a directory.
    init(source: OnlineTerrainSource, userAgent: String, sessionConfiguration: URLSessionConfiguration,
         cacheDirectory: URL?, diskCacheBytes: Int, now: @escaping @Sendable () -> ContinuousClock.Instant,
         logSink: (@Sendable (TerrainLogEvent) -> Void)? = nil) {
        // `copy()` of a URLSessionConfiguration always returns one; the fallback exists only to satisfy the cast.
        let configuration = sessionConfiguration.copy() as? URLSessionConfiguration ?? .default
        var headers = configuration.httpAdditionalHeaders ?? [:]
        headers["User-Agent"] = userAgent
        configuration.httpAdditionalHeaders = headers
        if let cacheDirectory {
            configuration.urlCache = URLCache(memoryCapacity: 0, diskCapacity: diskCacheBytes, directory: cacheDirectory)
        }
        Self.dropCookiesAndCredentials(configuration)
        // The server's Cache-Control decides: a repeated look within its lifetime costs no request.
        configuration.requestCachePolicy = .useProtocolCachePolicy
        configuration.timeoutIntervalForResource = Self.resourceTimeout
        // The session keeps its delegate until `deinit` invalidates it.
        self.session = URLSession(configuration: configuration, delegate: SameOriginRedirects(), delegateQueue: nil)
        self.source = source
        self.userAgent = userAgent
        self.now = now
        self.logSink = logSink
        self.zoomRange = source.minZoom...source.maxZoom
        self.tileSize = source.tileSize
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    /// Tile requests need no cookie and no credential, and `URLSession.reset`, which `clearCache` runs, empties a
    /// session's cookie and credential stores along with its cache: by default the app's shared ones.
    private static func dropCookiesAndCredentials(_ configuration: URLSessionConfiguration) {
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
    }

    /// Empties the session's HTTP cache. When it returns, the cache answers nothing and its database names no tile;
    /// URLSession has moved the stored bodies aside (into `fsCachedData_remove`, seen on macOS and the iOS Simulator)
    /// and deletes them on its own thread a moment later, or, while every thread of Swift's cooperative pool is busy,
    /// once one is free (seen on the iOS Simulator). A request already sent stores its tile when it arrives,
    /// unless its ``CachePass`` has ended.
    nonisolated func clearCache() async {
        await session.reset()
    }

    /// Empties the HTTP cache at `directory` that no provider of the process holds, such as one an earlier launch with
    /// an online source left, through a session opened on it for this and invalidated after. Where no cache directory
    /// exists, nothing is created.
    static func clearCache(at directory: URL, diskCacheBytes: Int) async {
        guard FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) else { return }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = URLCache(memoryCapacity: 0, diskCapacity: diskCacheBytes, directory: directory)
        dropCookiesAndCredentials(configuration)
        let session = URLSession(configuration: configuration)
        await session.reset()
        session.finishTasksAndInvalidate()
    }

    nonisolated func covers(_ key: TileKey) -> Bool {
        zoomRange.contains(key.z)
    }

    /// Joins the fetch of `key` already running, or starts one. A cancelled caller throws `CancellationError` at once;
    /// the fetch carries on for the other callers, and sends no request if none is left when its turn comes.
    func load(_ key: TileKey) async throws -> TileLoad {
        try await load(key, pass: CacheClears().pass())
    }

    /// As ``load(_:)``. The pass of the caller that starts a fetch decides for those that join it.
    func load(_ key: TileKey, pass: CachePass) async throws -> TileLoad {
        try Task.checkCancellation()
        guard !isCoolingDown(at: now()) else { return .missing(.rateLimited) }
        let waiter = takeID()
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if flights[key] == nil {
                    let flight = takeID()
                    flights[key] = Flight(id: flight, waiters: [waiter: continuation])
                    // Unstructured on purpose: cancelling the caller that started it must not cancel it.
                    Task { await self.fetch(key, flight: flight, pass: pass) }
                } else {
                    flights[key]?.waiters[waiter] = continuation
                }
            }
        } onCancel: {
            // Runs after the continuation is stored: the actor is busy until the caller suspends.
            Task { await self.leave(key, waiter: waiter) }
        }
        // The result can arrive before the cancellation handler's task runs.
        try Task.checkCancellation()
        return result
    }

    /// Callers waiting on the fetch of `key`, for tests; 0 when none runs.
    func waiters(for key: TileKey) -> Int {
        flights[key]?.waiters.count ?? 0
    }

    /// Whether a flight for `key` exists, for tests.
    func isFetching(_ key: TileKey) -> Bool {
        flights[key] != nil
    }

    private func takeID() -> UInt64 {
        defer { nextID &+= 1 }
        return nextID
    }

    private func leave(_ key: TileKey, waiter: UInt64) {
        flights[key]?.waiters.removeValue(forKey: waiter)?.resume(throwing: CancellationError())
    }

    /// Fetches one tile through the limiter, then hands the result to every caller still waiting and ends the flight.
    /// A request already sent completes even when nobody waits any more; its result is dropped.
    private func fetch(_ key: TileKey, flight: UInt64, pass: CachePass) async {
        let result: TileLoad
        if let url = source.url(for: key) {
            var request = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy)
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            let (session, tileSize) = (session, tileSize)
            let outcome: TileLoad?
            do {
                outcome = try await limiter.run { [request] () async -> TileLoad? in
                    switch await self.turn(of: key, flight: flight) {
                    case .abandoned: return nil
                    case .coolingDown: return .missing(.rateLimited)
                    case .send: break
                    }
                    let response = await Self.perform(request, on: session, pass: pass, tileSize: tileSize)
                    // Settled before the slot is given back, so a request queued behind a 429 sees the cool-down.
                    return await self.settle(response, for: key)
                }
            } catch {
                // The limiter throws only on cancellation, and nothing cancels this task.
                outcome = .missing(.networkFailure)
            }
            // An abandoned flight was ended in `turn`; the key may belong to a newer flight by now.
            guard let outcome else { return }
            result = outcome
        } else {
            logger.error("online terrain template gave no URL for tile \(Self.describe(key), privacy: .private)")
            result = .missing(.networkFailure)
        }
        guard let ended = flights[key], ended.id == flight else { return }
        flights[key] = nil
        for continuation in ended.waiters.values {
            continuation.resume(returning: result)
        }
    }

    /// Decides, when the fetch's limiter slot comes up, whether its request goes out. A flight nobody waits for any more
    /// ends here, in the same actor step as the check, so a caller arriving later starts a fresh flight instead of
    /// joining one that will never send.
    private func turn(of key: TileKey, flight: UInt64) -> Turn {
        guard let current = flights[key], current.id == flight, !current.waiters.isEmpty else {
            if flights[key]?.id == flight { flights[key] = nil }
            logger.debug("online terrain tile \(Self.describe(key), privacy: .private): not requested, nobody waits for it")
            return .abandoned
        }
        // A 429 may have arrived while this request waited for its turn.
        return isCoolingDown(at: now()) ? .coolingDown : .send
    }

    /// Sends one request and reads its body up to `maxTileBytes`; a longer body is dropped, its download cancelled, and
    /// never decoded. A 2xx read this way is still stored in and served from the session's `URLCache`, unless `pass` has
    /// ended by then.
    /// `@concurrent`, so the decode never runs on the limiter's actor, which would make the four slots decode one at a
    /// time.
    @concurrent private static func perform(
        _ request: URLRequest, on session: URLSession, pass: CachePass, tileSize: Int
    ) async -> Response {
        let body: URLSession.AsyncBytes
        let response: URLResponse
        let received: Data?
        let check = CachePassCheck(pass)
        defer { check.requestEnded() }
        do {
            (body, response) = try await session.bytes(for: request, delegate: check)
            received = try await read(body, declaredLength: response.expectedContentLength, limit: maxTileBytes)
        } catch {
            return .transportFailure(code: (error as? URLError)?.code.rawValue)
        }
        // Stops the download of whatever is left of an oversized body.
        if received == nil { body.task.cancel() }
        guard let http = response as? HTTPURLResponse else { return .transportFailure(code: nil) }
        guard let data = received else { return .oversized(status: http.statusCode) }
        guard http.statusCode == 200 else { return .status(http.statusCode, bytes: data.count) }
        do {
            return .tile(try TerrariumDecoder.decode(data, expectedSize: tileSize), bytes: data.count)
        } catch {
            return .undecodable(bytes: data.count)
        }
    }

    /// The body of one response, or `nil` when it has more than `limit` bytes. A declared length over the limit is
    /// refused before any byte is read. The count is checked as the bytes arrive too, because URLSession inflates a
    /// `Content-Encoding: gzip` body itself, so what it delivers can be many times what it declared.
    static func read<Body: AsyncSequence>(_ body: Body, declaredLength: Int64, limit: Int) async throws -> Data?
        where Body.Element == UInt8 {
        guard declaredLength <= Int64(limit) else { return nil }
        var data = Data(capacity: max(Int(declaredLength), 0))
        for try await byte in body {
            guard data.count < limit else { return nil }
            data.append(byte)
        }
        return data
    }

    /// Logs the outcome, updates the cool-down and turns the response into a tile load.
    private func settle(_ response: Response, for key: TileKey) -> TileLoad {
        let tile = Self.describe(key)
        // An answer shows the transport works, so the next transport error is a change of state again.
        if response.arrived { transportFailureLogged = false }
        switch response {
        case .tile(let decoded, let bytes):
            logger.debug("online terrain tile \(tile, privacy: .private): status 200, \(bytes, privacy: .public) bytes")
            // A tile that arrives during a pause answers a request sent before the 429 (it usually trails the 429,
            // having a body to carry), so it says nothing about the server's limit now and must not undo the doubling.
            if !isCoolingDown(at: now()) { coolDown.succeeded() }
            return .tile(decoded)
        case .undecodable(let bytes):
            logger.debug("online terrain tile \(tile, privacy: .private): status 200, \(bytes, privacy: .public) bytes that are not a \(self.tileSize, privacy: .public) px terrarium tile")
            return .missing(.networkFailure)
        case .oversized(let status):
            logger.debug("online terrain tile \(tile, privacy: .private): status \(status, privacy: .public), body over \(Self.maxTileBytes, privacy: .public) bytes, dropped")
            return .missing(.networkFailure)
        case .status(404, let bytes):
            logger.debug("online terrain tile \(tile, privacy: .private): status 404, \(bytes, privacy: .public) bytes")
            return .missing(.noData)
        case .status(429, let bytes):
            logger.debug("online terrain tile \(tile, privacy: .private): status 429, \(bytes, privacy: .public) bytes")
            startCoolDown()
            return .missing(.rateLimited)
        case .status(let status, let bytes):
            logger.debug("online terrain tile \(tile, privacy: .private): status \(status, privacy: .public), \(bytes, privacy: .public) bytes")
            return .missing(.networkFailure)
        case .transportFailure(let code):
            logger.debug("online terrain tile \(tile, privacy: .private): transport error \(code ?? 0, privacy: .public)")
            noteTransportFailure(code: code)
            return .missing(.networkFailure)
        }
    }

    /// Persists the first transport error since an answer arrived; offline, one call would otherwise persist a line for
    /// each of its 128 tiles.
    private func noteTransportFailure(code: Int?) {
        guard !transportFailureLogged else { return }
        transportFailureLogged = true
        logger.error("online terrain requests failing: transport error \(code ?? 0, privacy: .public); further ones are logged at debug until an answer arrives")
        logSink?(.transportFailing(code: code))
    }

    private func startCoolDown() {
        let instant = now()
        // A 429 during a cool-down answers a request sent before it began; CoolDown ignores it and so does the log.
        guard !isCoolingDown(at: instant) else { return }
        coolDown.rateLimited(at: instant)
        coolDownRunning = true
        let seconds = coolDown.end.map { ($0 - instant).components.seconds } ?? 0
        logger.notice("online terrain cool-down started: no requests for \(seconds, privacy: .public) s")
        logSink?(.coolDownStarted(seconds: seconds))
    }

    /// Whether a cool-down is running; logs the end of one the first time it is seen over.
    private func isCoolingDown(at instant: ContinuousClock.Instant) -> Bool {
        let active = coolDown.isActive(at: instant)
        if !active && coolDownRunning {
            coolDownRunning = false
            logger.notice("online terrain cool-down ended")
            logSink?(.coolDownEnded)
        }
        return active
    }

    private static func describe(_ key: TileKey) -> String {
        "\(key.z)/\(key.x)/\(key.y)"
    }
}
