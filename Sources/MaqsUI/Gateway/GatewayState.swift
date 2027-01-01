import Foundation
internal import MaqsPMTiles
internal import Synchronization
import os

/// What the gateway needs from the map: the online tile templates, whether it may use them, and how to reach them.
struct GatewayConfiguration: Sendable {
    /// The gateway's online request timeout. A tile that takes longer is answered as if there were no network.
    static let requestTimeout: TimeInterval = 15
    /// The most bytes one online tile body may have, after URLSession has inflated it. An archive on disk, verified
    /// against the manifest, may hold tiles up to 64 MiB; a body from the network is untrusted, and MapLibre keeps many
    /// tile requests in flight, each body held by the gateway and again by MapLibre's session, so the cap is lower. It
    /// is still hundreds of times the average basemap tile (about 13 KB gzipped in the Veneto archive, ADR 0009) and
    /// over seventy times the largest fixture terrain tile (215 KB, ADR 0015); no provider's largest tile is measured.
    static let maxTileBytes = 16 << 20

    var templates: TileTemplates
    /// `MaqsConfiguration.onlineTiles`, and an online source exists.
    var onlineAllowed: Bool
    /// `MaqsConfiguration.fullUserAgent`, sent with every online request.
    var userAgent: String
    /// The base of the gateway's own session. It is copied, never changed; the gateway removes its cache, sets the
    /// timeout and adds the User-Agent to the copy. Tests pass a stub server's configuration here.
    var sessionConfiguration: URLSessionConfiguration = .ephemeral
}

/// How the gateway answered since the state was last reset; in memory only.
struct GatewayCounters: Sendable, Equatable {
    /// Tiles served from an installed region's archive, those of the ring round it included.
    var local = 0
    /// Those of `local` and `base` answered 304: the copy MapLibre has is the archive's tile.
    var unchanged = 0
    /// 204s: an installed region or a base pack covers the tile and has nothing for it.
    var empty = 0
    /// Responses from the network, passed back to MapLibre.
    var online = 0
    /// Tiles served from a base pack because the network could not answer.
    var base = 0
    /// Requests that got no tile because something failed: an archive that cannot be read (answered 204), a network
    /// error that is not a connection failure (a body over the cap among them), or no network answer and nothing
    /// installed that answers instead (answered as not connected).
    var failed = 0
    /// Requests the gateway claims but cannot serve because their template is stale: a tile of a retired template whose
    /// layer the current templates lack, outside every installed pack, or a request that matches no template any more
    /// when it starts. Each is failed as not connected; the gateway sends none of them.
    var passedThrough = 0
}

/// What the gateway tells MapLibre for one request.
enum TileAnswer: Sendable {
    case response(HTTPURLResponse, Data)
    /// A 204 for a tile nothing could answer for, though there may be one: a base pack covers it and lacks it, or the
    /// installed region it is in has no archive for it, or none that can be read. A map draws a hole there; a still
    /// picture counts it as missing.
    case hole(HTTPURLResponse)
    case failure(any Error)
}

/// A line the gateway logs, reported to the test seam of ``GatewayState/resetForTesting(now:logSink:)`` next to the
/// `os.Logger` call, so tests check what is logged without reading the log store, which lags on the simulator.
enum GatewayLogEvent: Sendable, Equatable {
    /// An archive cannot be read: its file name and the `PMTilesReadError` case. Logged once per archive.
    case archiveUnreadable(file: String, error: String)
    /// A tile came back 429.
    case rateLimited
    /// A pause began, with its length.
    case pauseStarted(seconds: Int64)
    /// A pause was seen over.
    case pauseEnded
    /// An online answer, the cancelled one `stopLoading` causes included, arrived after `stopLoading` and was dropped.
    case answerDropped
}

/// What `TileGateway` does with a request it accepted.
enum TileStart: Sendable {
    /// Answer at once.
    case answer(TileAnswer)
    /// Ask the network: hand it to ``GatewayState/send(_:completion:)``.
    case online(OnlineTile)
}

/// A tile request routed to the network. It names no session: ``GatewayState/send(_:completion:)`` takes the one
/// current when the request goes out.
struct OnlineTile: Sendable {
    let tile: TileRequest
    /// MapLibre's request URL: the answer is for it.
    let url: URL
    /// MapLibre's request as it came, its conditional headers included.
    let request: URLRequest
}

/// What ``GatewayState/send(_:completion:)`` did.
enum TileSend: Sendable {
    /// The request is on its way; the completion gets the answer.
    case sent(URLSessionDataTask)
    /// The network may no longer be asked, so this is the answer; the completion is never called.
    case answer(TileAnswer)
}

/// The state every `TileGateway` instance reads: the templates, the installed archives, the network state and the
/// pause after a 429. MapLibre calls the gateway on a background thread, so all of it sits behind one lock; archive and
/// network I/O happen outside it.
///
/// The decisions are made here, the URL loading system's plumbing is in `TileGateway`:
/// - Inside an installed region, the first of the regions' archives that has the tile answers: 200 with its inflated
///   bytes, 304 when MapLibre has them already, or 204 when none has it.
/// - Outside every region, the network answers through the gateway's own session, unless the device is offline, a pause
///   runs or online tiles are off.
/// - When the network cannot answer (one of those three, a 429, a connection failure or a timeout), an installed region
///   whose archive holds the tile in the ring round its box answers, then a base pack that covers the tile; with
///   neither, the request fails as not connected, which MapLibre retries with backoff while it shows what it has cached.
final class GatewayState: Sendable {
    static let shared = GatewayState()

    /// URLError codes that mean the network could not be reached: the fallback answers instead. The TLS failures
    /// count too, because a captive portal, such as a hotel's, answers HTTPS with its own certificate or breaks the
    /// handshake; without them such a network would draw blank tiles.
    private static let connectionFailures: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
        .timedOut, .internationalRoamingOff, .callIsActive, .dataNotAllowed,
        .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
        .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
    ]

    /// What `configure` set.
    private struct Online {
        let templates: TileTemplates
        let allowed: Bool
        let userAgent: String
        let session: URLSession
    }

    private struct State {
        var online: Online?
        /// Every other template set `configure` was given in this process, newest first. A style of this process may
        /// still name one, so their tiles stay claimed.
        var retired: [TileTemplates] = []
        var table = RoutingTable(regions: [], basePacks: [])
        var offline = false
        var pause = RateLimitPause()
        /// Whether a pause has started whose end is not logged yet.
        var pauseRunning = false
        var counters = GatewayCounters()
        /// The archives opened so far, by URL; only listed ones are kept.
        var archives: [URL: PMTilesArchive] = [:]
        /// The archives whose read error has been logged, so each is logged once.
        var reported: Set<URL> = []
        var now: @Sendable () -> ContinuousClock.Instant
        /// The `TileGateway`s whose load has begun and not ended, and how many loads have begun.
        var loads: Set<ObjectIdentifier> = []
        var loadsBegun = 0
        /// Tests only: told of every line logged. Called with the lock held, so it must not call back into the gateway.
        var logSink: (@Sendable (GatewayLogEvent) -> Void)?

        func report(_ event: GatewayLogEvent) {
            logSink?(event)
        }

        /// Whether a pause runs; logs the end of one the first time it is seen over.
        mutating func pauseIsActive() -> Bool {
            let active = pause.isActive(at: now())
            if !active && pauseRunning {
                pauseRunning = false
                logger.notice("map online tiles resumed: the pause after a 429 is over")
                report(.pauseEnded)
            }
            return active
        }

        /// The online configuration when the network may be asked now; nil when online tiles are off, the device is
        /// offline or a pause runs.
        mutating func reachable() -> Online? {
            guard let online, online.allowed, !offline, !pauseIsActive() else { return nil }
            return online
        }

        /// The tile `url` asks for under the current templates or a retired set; nil when it is no tile of any.
        func tile(for url: URL) -> TileRequest? {
            guard let online else { return nil }
            return online.templates.request(for: url) ?? retired.lazy.compactMap { $0.request(for: url) }.first
        }

        /// The tile `url` asks for and where it goes; nil when it is no tile of the current or a retired template.
        mutating func decide(_ url: URL) -> (TileRequest, Decision)? {
            guard let tile = tile(for: url) else { return nil }
            switch TileRouter.route(tile, in: table) {
            case .local(let archives):
                return (tile, .local(archives))
            case .empty:
                return (tile, .empty)
            case .online:
                guard let current = reachable() else { return (tile, .fallback) }
                return (tile, current.templates.url(for: tile) == nil ? .stale : .online)
            }
        }
    }

    /// Where a tile goes, decided under the lock.
    private enum Decision {
        case local([URL])
        case empty
        case online
        case fallback
        /// A retired template's tile whose layer the current templates lack: the fallback, or a stale-template failure.
        case stale
    }

    private let state: Mutex<State>

    private init() {
        state = Mutex(State(now: { .now }))
    }

    // MARK: Set by the map

    /// Replaces the templates, the online switch, the User-Agent and the session; the pause, the table and the counters
    /// stay. Requests already sent finish on the old session, which is invalidated once they have.
    ///
    /// The templates replaced are retired, not forgotten: a style of this process may still name them, and a tile URL
    /// the gateway does not claim goes straight to the network, inside installed regions and with online tiles off too.
    /// A retired template's tile is served like a current one: from an installed pack by its tile id, and online only
    /// through the current template.
    func configure(_ configuration: GatewayConfiguration) {
        let online = Online(templates: configuration.templates, allowed: configuration.onlineAllowed,
                            userAgent: configuration.userAgent, session: Self.session(for: configuration))
        let replaced = state.withLock { state in
            let old = state.online
            if let previous = old?.templates, previous != online.templates {
                state.retired.removeAll { $0 == previous }
                state.retired.insert(previous, at: 0)
            }
            state.retired.removeAll { $0 == online.templates }
            state.online = online
            return old?.session
        }
        replaced?.finishTasksAndInvalidate()
    }

    /// Replaces what is installed. Archives the new table no longer lists are dropped; one still answering a request
    /// closes when that request is done.
    func setTable(_ table: RoutingTable) {
        let listed = table.archiveURLs
        state.withLock { state in
            state.table = table
            state.archives = state.archives.filter { listed.contains($0.key) }
            state.reported.formIntersection(listed)
        }
    }

    /// While offline, tiles outside the installed regions skip the network and go to the fallback at once.
    func setOffline(_ offline: Bool) {
        state.withLock { $0.offline = offline }
    }

    /// Whether online tiles are paused after a 429.
    var isPaused: Bool {
        state.withLock { $0.pauseIsActive() }
    }

    var counters: GatewayCounters {
        state.withLock { $0.counters }
    }

    /// Back to the state of a fresh process, with `now` as the clock and `logSink` told of every line logged (none by
    /// default). Tests share ``shared`` and call this first.
    func resetForTesting(now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
                         logSink: (@Sendable (GatewayLogEvent) -> Void)? = nil) {
        let replaced = state.withLock { state in
            let old = state.online?.session
            state = State(now: now, logSink: logSink)
            return old
        }
        replaced?.invalidateAndCancel()
    }

    // MARK: Loads under way

    /// MapLibre has handed `gateway` a request. It is under way until ``loadEnded(_:)``.
    func loadBegan(_ gateway: TileGateway) {
        state.withLock { state in
            state.loadsBegun += 1
            state.loads.insert(ObjectIdentifier(gateway))
        }
    }

    /// `gateway` has its answer, or MapLibre has stopped it. Saying so again changes nothing.
    func loadEnded(_ gateway: TileGateway) {
        state.withLock { _ = $0.loads.remove(ObjectIdentifier(gateway)) }
    }

    /// How many loads are under way, and how many have begun in this process.
    var loads: (underWay: Int, begun: Int) {
        state.withLock { ($0.loads.count, $0.loadsBegun) }
    }

    // MARK: Read by TileGateway

    /// Whether `request` asks for a tile of the current templates or of a retired set, for a map or a still picture.
    func isTile(_ request: URLRequest) -> Bool {
        guard let url = (SnapshotTiles.unmarked(request) ?? request).url else { return false }
        return state.withLock { $0.tile(for: url) } != nil
    }

    /// Decides what a request gets: an answer at once, or a trip to the network.
    func start(_ request: URLRequest) -> TileStart {
        guard let url = request.url, case let (tile, decision)? = state.withLock({ $0.decide(url) }) else {
            count(\.passedThrough)
            return .answer(.failure(URLError(.notConnectedToInternet)))
        }
        switch decision {
        case .local(let archives):
            return .answer(read(tile, from: archives, for: request))
        case .empty:
            count(\.empty)
            return .answer(Self.hole(for: request))
        case .fallback:
            return .answer(fallback(tile, for: request))
        case .stale:
            return .answer(fallback(tile, for: request, stale: true))
        case .online:
            return .online(OnlineTile(tile: tile, url: url, request: request))
        }
    }

    /// Sends a tile ``start(_:)`` routed online, on the session current now, and hands the answer to `completion`.
    ///
    /// The task is created and resumed under the lock, so `configure` cannot invalidate the session in between: a task
    /// created on an invalidated session raises an Objective-C exception, which Swift cannot catch. A later
    /// `finishTasksAndInvalidate` lets the task finish. `configure` may have run since ``start(_:)``, so the current
    /// configuration applies, and when it no longer lets the network be asked (online tiles turned off, offline, a
    /// pause) the fallback answers instead.
    ///
    /// The request keeps MapLibre's headers, the conditional ones included, except `User-Agent`: that is always the
    /// configured one, whatever MapLibre's session was given. It goes to the current template: a retired template's
    /// tile is fetched from the current one, and fails as a stale template when no current template has its layer.
    ///
    /// The body is read by the task's ``TileBodyCollector``, up to ``GatewayConfiguration/maxTileBytes``.
    func send(_ online: OnlineTile, completion: @escaping @Sendable (TileAnswer) -> Void) -> TileSend {
        enum Outcome { case sent(URLSessionDataTask), unreachable, stale }
        let outcome: Outcome = state.withLock { state in
            guard let current = state.reachable() else { return .unreachable }
            guard var outbound = Self.outbound(online, through: current.templates) else { return .stale }
            outbound.setValue(current.userAgent, forHTTPHeaderField: "User-Agent")
            // There is no cache to ignore; the policy only says so. MapLibre's ambient cache is the cache.
            outbound.cachePolicy = .reloadIgnoringLocalCacheData
            outbound.timeoutInterval = GatewayConfiguration.requestTimeout
            let task = current.session.dataTask(with: outbound)
            // A task's delegate cannot change once it is resumed.
            task.delegate = TileBodyCollector(limit: GatewayConfiguration.maxTileBytes) { data, response, error in
                completion(self.finish(online, data: data, response: response, error: error))
            }
            task.resume()
            return .sent(task)
        }
        switch outcome {
        case .sent(let task): return .sent(task)
        case .unreachable: return .answer(fallback(online.tile, for: online.request))
        case .stale: return .answer(fallback(online.tile, for: online.request, stale: true))
        }
    }

    /// The answer for a tile ``start(_:)`` routed online that is not to wait for the network: what is on the phone.
    func answerWithoutNetwork(_ online: OnlineTile) -> TileAnswer {
        fallback(online.tile, for: online.request)
    }

    /// What goes out for `online` under `templates`: MapLibre's request as it came when its URL is a tile of those
    /// templates; for a tile of a retired template, the same request on the current template's URL. The validators of a
    /// copy that is not that URL's stay behind: those kept for the old URL, and those of a copy the gateway made itself.
    /// The date goes too, as a precaution: MapLibre sends one only when it has no tag. Nil when the current templates have
    /// no template for the tile's layer.
    private static func outbound(_ online: OnlineTile, through templates: TileTemplates) -> URLRequest? {
        let isCurrent = templates.request(for: online.url) == online.tile
        if isCurrent, !TileTag.isOurs(online.request) { return online.request }
        guard let url = isCurrent ? online.url : templates.url(for: online.tile) else { return nil }
        var request = online.request
        request.url = url
        request.setValue(nil, forHTTPHeaderField: "If-None-Match")
        request.setValue(nil, forHTTPHeaderField: "If-Modified-Since")
        return request
    }

    /// `TileGateway` dropped an online answer because its load was stopped. MapLibre cancels tiles that leave the view
    /// all the time, so the line is debug (memory only).
    func answerDropped() {
        logger.debug("map tile answer dropped: its load was stopped")
        state.withLock { $0.report(.answerDropped) }
    }

    /// The configuration of the gateway's current session (a copy), for tests.
    var sessionConfigurationForTesting: URLSessionConfiguration? {
        state.withLock { $0.online?.session.configuration }
    }

    /// Settles what the network answered: the pause, the counters and what MapLibre gets. A cancelled request is
    /// answered with its error and not counted: `stopLoading` cancelled it, and the answer is dropped, or a still picture
    /// stopped waiting for it and takes ``answerWithoutNetwork(_:)`` instead. A body over the cap arrives as
    /// `dataLengthExceedsMaximum`, not as cancelled: it is counted as a failure and answered with that error, and nothing
    /// installed answers it, because the network did answer.
    private func finish(_ online: OnlineTile, data: Data?, response: URLResponse?, error: (any Error)?) -> TileAnswer {
        if let error {
            let code = (error as? URLError)?.code
            if code == .cancelled { return .failure(error) }
            if let code, Self.connectionFailures.contains(code) { return fallback(online.tile, for: online.request) }
            if code == .dataLengthExceedsMaximum {
                logger.error("map tile \(Self.describe(online.tile), privacy: .private): body over \(GatewayConfiguration.maxTileBytes, privacy: .public) bytes, dropped")
            }
            count(\.failed)
            return .failure(error)
        }
        guard let http = response as? HTTPURLResponse else {
            count(\.failed)
            return .failure(URLError(.badServerResponse))
        }
        if http.statusCode == 429 {
            rateLimited(online.tile)
            return fallback(online.tile, for: online.request)
        }
        if (200..<300).contains(http.statusCode) || http.statusCode == 304 { succeeded() }
        count(\.online)
        return .response(Self.decoded(http, for: online), data ?? Data())
    }

    // MARK: Routing

    /// The answer when the network cannot give one: the tile from the first archive of the fallback that holds it. When
    /// none does, a base pack that covers the tile answers 204; a region answers for no tile outside its box, so with
    /// no base pack it is a connection error.
    /// `stale`: the tile is a retired template's whose layer no current template serves, so finding nothing is a
    /// stale-template failure rather than a network one.
    private func fallback(_ tile: TileRequest, for request: URLRequest, stale: Bool = false) -> TileAnswer {
        var covered = false
        var unreadable = false
        for archive in state.withLock({ TileRouter.fallback(tile, in: $0.table) }) {
            var counter = \GatewayCounters.local
            if case .base = archive.pack {
                covered = true
                counter = \.base
            }
            switch stored(tile, in: archive.url) {
            case .tile(let data):
                count(counter)
                return answer(data, for: request)
            case .absent: continue
            case .unreadable: unreadable = true
            }
        }
        guard covered else {
            count(stale ? \.passedThrough : \.failed)
            return .failure(URLError(.notConnectedToInternet))
        }
        count(unreadable ? \.failed : \.empty)
        return Self.hole(for: request)
    }

    // MARK: Archives

    /// What an archive has for a tile.
    private enum Stored {
        case tile(Data)
        case absent
        case unreadable
    }

    /// The tile from the first of the regions' `archives` that has it: 200 with its bytes, or 204 when none does. One
    /// that cannot be read may have had it, so without the tile that is a hole.
    private func read(_ tile: TileRequest, from archives: [URL], for request: URLRequest) -> TileAnswer {
        var unreadable = false
        for archive in archives {
            switch stored(tile, in: archive) {
            case .tile(let data):
                count(\.local)
                return answer(data, for: request)
            case .absent: continue
            case .unreadable: unreadable = true
            }
        }
        count(unreadable ? \.failed : \.empty)
        return unreadable ? Self.hole(for: request) : Self.localAnswer(204, tag: TileTag.unconfirmed, for: request)
    }

    /// Looks a tile up in an archive; a read error is logged once per archive.
    private func stored(_ tile: TileRequest, in archive: URL) -> Stored {
        do {
            guard let data = try opened(archive).tile(z: tile.z, x: tile.x, y: tile.y) else { return .absent }
            return .tile(data)
        } catch {
            reportOnce(error, archive: archive)
            return .unreadable
        }
    }

    /// The archive at `url`, opened on first use and kept while the table lists it. An open archive keeps answering
    /// after its file is removed: its descriptor stays open.
    private func opened(_ url: URL) throws(PMTilesReadError) -> PMTilesArchive {
        if let archive = state.withLock({ $0.archives[url] }) { return archive }
        let archive = try PMTilesArchive(url: url)
        return state.withLock { state in
            if let first = state.archives[url] { return first }
            // The table may have changed while the file was opened; an archive it no longer lists answers this
            // request and is not kept.
            if state.table.archiveURLs.contains(url) { state.archives[url] = archive }
            return archive
        }
    }

    private func reportOnce(_ error: PMTilesReadError, archive: URL) {
        let first = state.withLock { state in
            let first = state.reported.insert(archive).inserted
            if first {
                state.report(.archiveUnreadable(file: archive.lastPathComponent, error: String(describing: error)))
            }
            return first
        }
        guard first else { return }
        logger.error("map archive \(archive.lastPathComponent, privacy: .private) cannot be read (\(String(describing: error), privacy: .public)): its tiles are left out")
    }

    // MARK: The pause

    private func rateLimited(_ tile: TileRequest) {
        // Per tile, so debug (memory only); the pause it starts is logged as a notice below.
        logger.debug("map tile \(Self.describe(tile), privacy: .private): status 429")
        let seconds: Int64? = state.withLock { state in
            state.report(.rateLimited)
            // A 429 during a pause answers a request sent before it began: the same burst, ignored.
            guard !state.pauseIsActive() else { return nil }
            let now = state.now()
            state.pause.rateLimited(at: now)
            state.pauseRunning = true
            let seconds = state.pause.end.map { ($0 - now).components.seconds } ?? 0
            state.report(.pauseStarted(seconds: seconds))
            return seconds
        }
        if let seconds {
            logger.notice("map online tiles paused for \(seconds, privacy: .public) s after a 429")
        }
    }

    /// A tile came back. One that arrives during a pause answers a request sent before the 429, so it says nothing
    /// about the server's limit now and must not undo the doubling.
    private func succeeded() {
        state.withLock { state in
            if !state.pauseIsActive() { state.pause.succeeded() }
        }
    }

    // MARK: Answers

    private func count(_ counter: WritableKeyPath<GatewayCounters, Int>) {
        state.withLock { $0.counters[keyPath: counter] += 1 }
    }

    /// A tile from an archive: 200 with its bytes, or 304 with none when `request` names their tag. Only that tag alone,
    /// as the gateway gave it and MapLibre sends it back, gets a 304; the tile is the right answer to anything else.
    private func answer(_ data: Data, for request: URLRequest) -> TileAnswer {
        let tag = TileTag.tag(of: data)
        guard request.value(forHTTPHeaderField: "If-None-Match") == tag else {
            return Self.localAnswer(200, data, tag: tag, for: request)
        }
        count(\.unchanged)
        return Self.localAnswer(304, tag: tag, for: request)
    }

    /// An answer the gateway makes itself, with its ``TileTag``.
    ///
    /// The bytes are inflated and carry no `Content-Encoding`: MapLibre parses what it is given and would fail on gzip.
    /// There is no `Cache-Control` and no `Expires`: MapLibre turns an expiry already past into one in the future (it
    /// takes it for clock skew). With none, it asks on every load and never on a timer, and still draws its copy offline.
    private static func localAnswer(_ status: Int, _ body: Data = Data(), tag: String,
                                    for request: URLRequest) -> TileAnswer {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                             headerFields: ["ETag": tag])
        else { return .failure(URLError(.badURL)) }
        return .response(response, body)
    }

    private static func hole(for request: URLRequest) -> TileAnswer {
        if case .response(let response, _) = localAnswer(204, tag: TileTag.unconfirmed, for: request) {
            return .hole(response)
        }
        return .failure(URLError(.badURL))
    }

    /// The network's response for MapLibre's URL. URLSession has already decoded the body but keeps
    /// `Content-Encoding` and the encoded `Content-Length`, which would describe bytes MapLibre never sees, so those
    /// two go; the status and every other header, the caching ones included, stay as the provider sent them. An answer
    /// without a tag gets one when MapLibre's copy is the gateway's, whose tag it would inherit (``TileTag``).
    private static func decoded(_ response: HTTPURLResponse, for online: OnlineTile) -> HTTPURLResponse {
        var headers: [String: String] = [:]
        for case let (name as String, value as String) in response.allHeaderFields {
            let lowercased = name.lowercased()
            guard lowercased != "content-encoding", lowercased != "content-length" else { continue }
            headers[name] = value
        }
        if TileTag.isOurs(online.request), response.value(forHTTPHeaderField: "ETag") == nil {
            headers["ETag"] = TileTag.provided
        }
        return HTTPURLResponse(
            url: online.url, statusCode: response.statusCode, httpVersion: "HTTP/1.1", headerFields: headers) ?? response
    }

    /// The gateway's own session: a copy of the configuration given, with no cache (MapLibre's ambient cache is the
    /// only one; MapLibre sends its own conditional headers), the gateway's timeout and the app's User-Agent, which
    /// ``send(_:completion:)`` also sets on each request. Nothing that disables caching is added. `TileGateway` is taken
    /// out of the copy's protocols, so the gateway's requests never come back to it, and redirects are followed only on
    /// the same host.
    private static func session(for configuration: GatewayConfiguration) -> URLSession {
        // `copy()` of a URLSessionConfiguration always returns one; the fallback exists only to satisfy the cast.
        let copy = configuration.sessionConfiguration.copy() as? URLSessionConfiguration ?? .ephemeral
        var headers = copy.httpAdditionalHeaders ?? [:]
        headers["User-Agent"] = configuration.userAgent
        copy.httpAdditionalHeaders = headers
        copy.urlCache = nil
        copy.requestCachePolicy = .reloadIgnoringLocalCacheData
        copy.timeoutIntervalForRequest = GatewayConfiguration.requestTimeout
        let gateway = ObjectIdentifier(TileGateway.self)
        copy.protocolClasses = copy.protocolClasses?.filter { ObjectIdentifier($0) != gateway }
        return URLSession(configuration: copy, delegate: SameOriginRedirects(), delegateQueue: nil)
    }

    private static func describe(_ tile: TileRequest) -> String {
        "\(tile.z)/\(tile.x)/\(tile.y)"
    }
}

/// Follows a redirect only to the scheme, host and port of the request it answers: the gateway talks only to the hosts
/// its templates name, which come from `sources.json`. A redirect anywhere else is refused, and the 3xx goes back to
/// MapLibre as the response. MapLibre counts any 3xx as an error of `Reason::Other` (`http_file_source.mm`, the same
/// at `ios-v6.31.0` and `ios-v7.1.0`), for which `errorRetryTimeout` (`http_timeout.cpp`) sets no retry: it asks for
/// the tile again only when the answer's `Cache-Control` or `Expires` runs out, or when it requests the tile anew.
private final class SameOriginRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let from = task.originalRequest?.url, let to = request.url, Self.sameOrigin(from, to) else {
            logger.notice("map tile redirect to another host refused: status \(response.statusCode, privacy: .public)")
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    private static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        a.scheme?.lowercased() == b.scheme?.lowercased() && a.host?.lowercased() == b.host?.lowercased()
            && a.port == b.port
    }
}

/// The delegate of one online tile's data task: it collects the body up to `limit` bytes and hands it to `completion`
/// when the task ends, as a completion handler would. A declared length over the limit cancels the task before any
/// byte is read. The bytes are counted as they arrive too, because URLSession inflates a `Content-Encoding: gzip` body
/// itself, so what it delivers can be many times the length declared. A body over the limit is dropped, its download
/// cancelled, and the task ends with `URLError(.dataLengthExceedsMaximum)` instead of as cancelled.
///
/// It does not implement the redirect callback, so the session's `SameOriginRedirects` still decides redirects. The task
/// holds it until it completes. Its callbacks arrive on the session's serial delegate queue; the lock makes it Sendable.
final class TileBodyCollector: NSObject, URLSessionDataDelegate, Sendable {
    private struct Body {
        var data = Data()
        var tooLarge = false
    }

    private let limit: Int
    private let body = Mutex(Body())
    private let completion: @Sendable (Data?, URLResponse?, (any Error)?) -> Void

    init(limit: Int, completion: @escaping @Sendable (Data?, URLResponse?, (any Error)?) -> Void) {
        self.limit = limit
        self.completion = completion
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard response.expectedContentLength <= Int64(limit) else {
            body.withLock { $0.tooLarge = true }
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let over = body.withLock { body in
            guard !body.tooLarge else { return false }
            // Never below zero: the body is never kept past the limit.
            guard data.count <= limit - body.data.count else {
                body = Body(tooLarge: true)
                return true
            }
            body.data.append(data)
            return false
        }
        if over { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (data, tooLarge) = body.withLock { ($0.data, $0.tooLarge) }
        if tooLarge {
            completion(nil, task.response, URLError(.dataLengthExceedsMaximum))
        } else {
            completion(error == nil ? data : nil, task.response, error)
        }
    }
}

private extension RoutingTable {
    /// Every archive the table names.
    var archiveURLs: Set<URL> {
        Set(regions.flatMap { $0.archives.map(\.url) } + basePacks.map(\.url))
    }
}
