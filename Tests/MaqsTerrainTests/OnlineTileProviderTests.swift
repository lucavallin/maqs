import CoreLocation
import Foundation
import MaqsPMTiles
import MaqsTestSupport
import Synchronization
import Testing
@testable import MaqsTerrain

/// A clock the test moves by hand.
private final class TestClock: Sendable {
    private let instant = Mutex(ContinuousClock.now)
    var now: ContinuousClock.Instant { instant.withLock { $0 } }
    func advance(by duration: Duration) { instant.withLock { $0 += duration } }
}

/// Counts the requests a route has answered.
private final class Counter: Sendable {
    private let value = Mutex(0)
    func next() -> Int { value.withLock { $0 += 1; return $0 } }
}

/// Collects what the provider reports through its log sink.
private final class LogRecorder: Sendable {
    private let recorded = Mutex<[TerrainLogEvent]>([])
    var events: [TerrainLogEvent] { recorded.withLock { $0 } }
    func record(_ event: TerrainLogEvent) { recorded.withLock { $0.append(event) } }
}

@Suite(.timeLimit(.minutes(1))) struct OnlineTileProviderTests {
    private static let template = "https://tiles.example.org/{z}/{x}/{y}"
    private static let userAgent = "Test/1 Maqs/0.1.0"
    /// The fixture's eastern z12 tile, served online by the stub.
    private static let key = TileKey(z: 12, x: 2187, y: 1455)

    private let server = StubServer()

    private static func url(of key: TileKey) throws -> URL {
        try #require(URL(string: "https://tiles.example.org/\(key.z)/\(key.x)/\(key.y)"))
    }

    private func provider(clock: TestClock = TestClock(), tileSize: Int = 512, configuration: URLSessionConfiguration? = nil,
                          cacheDirectory: URL? = nil, log: LogRecorder? = nil) throws -> OnlineTileProvider {
        let source = try OnlineTerrainSource(tiles: Self.template, format: "webp", tileSize: tileSize, minZoom: 0, maxZoom: 12)
        return OnlineTileProvider(source: source, userAgent: Self.userAgent, sessionConfiguration: configuration ?? server.configuration,
                                  cacheDirectory: cacheDirectory, diskCacheBytes: 1 << 20, now: { clock.now },
                                  logSink: { log?.record($0) })
    }

    private static func fixtureTile() throws -> Data {
        let archive = try PMTilesArchive(url: Fixtures.url("test/test-terrain.v1.pmtiles"))
        return try #require(try archive.tile(z: key.z, x: key.x, y: key.y))
    }

    /// The centre of a 512 px tile.
    private static func centre(of key: TileKey) -> CLLocationCoordinate2D {
        let place = SyntheticTerrain.lonLat(key: key, pixelX: 256, pixelY: 256, tileSize: 512)
        return CLLocationCoordinate2D(latitude: place.lat, longitude: place.lon)
    }

    private static func sample(_ terrain: Terrain, at coordinate: CLLocationCoordinate2D) async throws -> ElevationSample {
        try await terrain.samples(at: [coordinate], zoomLimits: [12])[0]
    }

    private static func isElevation(_ sample: ElevationSample) -> Bool {
        if case .elevation = sample { true } else { false }
    }

    /// Waits until `condition` holds, polling rather than sleeping; the cancellation check lets the suite's time limit
    /// end the wait should the condition never come true.
    private static func waitUntil(_ condition: () async -> Bool) async throws {
        while !(await condition()) {
            try Task.checkCancellation()
            await Task.yield()
        }
    }

    @Test func onlineSamplesEqualTheLocalOnes() async throws {
        server.route(try Self.url(of: Self.key), body: try Self.fixtureTile())
        let golden = try Golden.load()
        let coordinates = golden.points
            .filter { WebMercator.position(longitude: $0.lon, latitude: $0.lat, zoom: 12, tileSize: 512)?.key == Self.key }
            .map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
        #expect(coordinates.count > 10)
        let limits = coordinates.map { _ in 12 }
        let online = Terrain(providers: [try provider()], memoryCacheBytes: 64 << 20)
        let local = Terrain(providers: [try LocalTileProvider(url: Fixtures.url("test/test-terrain.v1.pmtiles"))], memoryCacheBytes: 64 << 20)
        let onlineSamples = try await online.samples(at: coordinates, zoomLimits: limits)
        let localSamples = try await local.samples(at: coordinates, zoomLimits: limits)
        #expect(onlineSamples == localSamples)
        #expect(onlineSamples.allSatisfy(Self.isElevation))
        #expect(server.requests.count == 1)
    }

    @Test func everyRequestCarriesTheUserAgentAndNoCacheHeader() async throws {
        server.route(try Self.url(of: Self.key), body: try Self.fixtureTile())
        let terrain = Terrain(providers: [try provider()], memoryCacheBytes: 64 << 20)
        let other = TileKey(z: 12, x: 2186, y: 1455)
        _ = try await terrain.samples(at: [Self.centre(of: Self.key), Self.centre(of: other)], zoomLimits: [12, 12])
        #expect(server.requests.count == 2)
        for request in server.requests {
            #expect(request.value(forHTTPHeaderField: "User-Agent") == Self.userAgent)
            #expect(request.value(forHTTPHeaderField: "Cache-Control") == nil)
            #expect(request.value(forHTTPHeaderField: "Pragma") == nil)
            #expect(request.cachePolicy == .useProtocolCachePolicy)
        }
    }

    @Test func theGivenConfigurationIsCopiedNotChanged() throws {
        let configuration = server.configuration
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let originalCache = configuration.urlCache
        let directory = try TemporaryDirectory()
        let provider = try provider(configuration: configuration, cacheDirectory: directory.url)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(configuration.urlCache === originalCache)
        #expect(configuration.httpAdditionalHeaders?["User-Agent"] == nil)
        let used = provider.session.configuration
        #expect(used.requestCachePolicy == .useProtocolCachePolicy)
        #expect(used.urlCache?.diskCapacity == 1 << 20)
        #expect(used.urlCache?.memoryCapacity == 0)
        #expect(used.httpAdditionalHeaders?["X-Maqs-Stub"] as? String == server.id)
        #expect(used.httpAdditionalHeaders?["User-Agent"] as? String == Self.userAgent)
        #expect(used.timeoutIntervalForResource == 60)
        #expect(provider.session.delegate is SameOriginRedirects)
    }

    // MARK: Redirects and body size

    @Test(arguments: [
        "https://elsewhere.example.net/12/2187/1455",
        "http://tiles.example.org/12/2187/1455",
        "https://tiles.example.org:8443/12/2187/1455",
    ])
    func aRedirectToAnotherOriginIsRefused(target: String) async throws {
        let targetURL = try #require(URL(string: target))
        server.route(try Self.url(of: Self.key), status: 302, headers: ["Location": target], body: Data())
        server.route(targetURL, body: try Self.fixtureTile())
        let terrain = Terrain(providers: [try provider()], memoryCacheBytes: 64 << 20)
        #expect(try await Self.sample(terrain, at: Self.centre(of: Self.key)) == .missing(.networkFailure))
        #expect(server.requests.count == 1)
        #expect(!server.requests.contains { $0.url == targetURL })
    }

    @Test func aRedirectOnTheSameOriginIsFollowed() async throws {
        let moved = try #require(URL(string: "https://tiles.example.org/moved/12/2187/1455"))
        server.route(try Self.url(of: Self.key), status: 301, headers: ["Location": moved.absoluteString], body: Data())
        server.route(moved, body: try Self.fixtureTile())
        let terrain = Terrain(providers: [try provider()], memoryCacheBytes: 64 << 20)
        #expect(Self.isElevation(try await Self.sample(terrain, at: Self.centre(of: Self.key))))
        #expect(server.requests.count == 2)
        #expect(server.requests.last?.url == moved)
        #expect(server.requests.last?.value(forHTTPHeaderField: "User-Agent") == Self.userAgent)
    }

    /// The fixture tile with zeros after it decodes as the tile (the WebP header gives its own length), so only the cap
    /// keeps this body from being decoded.
    @Test func aBodyOverTheCapIsDroppedUndecoded() async throws {
        var body = try Self.fixtureTile()
        body.append(Data(count: OnlineTileProvider.maxTileBytes + 1 - body.count))
        server.route(try Self.url(of: Self.key), body: body)
        let terrain = Terrain(providers: [try provider()], memoryCacheBytes: 64 << 20)
        #expect(try await Self.sample(terrain, at: Self.centre(of: Self.key)) == .missing(.networkFailure))
        #expect(server.requests.count == 1)
    }

    /// Reads `count` bytes as URLSession delivers a body, one at a time. A declared length of -1 is none: then only the
    /// running count can refuse the body, as for one URLSession inflates beyond its declared length.
    private static func read(_ count: Int, declaring declared: Int64 = -1, limit: Int = 8) async throws -> Data? {
        let body = AsyncStream<UInt8> { continuation in
            for byte in 0..<count { continuation.yield(UInt8(truncatingIfNeeded: byte)) }
            continuation.finish()
        }
        return try await OnlineTileProvider.read(body, declaredLength: declared, limit: limit)
    }

    @Test func readKeepsABodyOfExactlyTheLimit() async throws {
        #expect(try await Self.read(8) == Data(0..<8))
        #expect(try await Self.read(8, declaring: 8) == Data(0..<8))
    }

    @Test func readDropsAnUndeclaredBodyOneByteOverTheLimit() async throws {
        #expect(try await Self.read(9) == nil)
    }

    @Test func readRefusesADeclaredLengthOverTheLimitBeforeReading() async throws {
        #expect(try await Self.read(0, declaring: 9) == nil)
    }

    @Test func a404IsNoData() async throws {
        let terrain = Terrain(providers: [try provider()], memoryCacheBytes: 64 << 20)
        #expect(try await Self.sample(terrain, at: Self.centre(of: Self.key)) == .missing(.noData))
        #expect(server.requests.count == 1)
    }

    @Test func a500IsNetworkFailure() async throws {
        server.route(try Self.url(of: Self.key), status: 500, body: Data("busy".utf8))
        let terrain = Terrain(providers: [try provider()], memoryCacheBytes: 64 << 20)
        #expect(try await Self.sample(terrain, at: Self.centre(of: Self.key)) == .missing(.networkFailure))
    }

    @Test func aTransportErrorIsNetworkFailure() async throws {
        server.route(try Self.url(of: Self.key)) { _ in StubResponse(transportError: .notConnectedToInternet) }
        let terrain = Terrain(providers: [try provider()], memoryCacheBytes: 64 << 20)
        #expect(try await Self.sample(terrain, at: Self.centre(of: Self.key)) == .missing(.networkFailure))
    }

    /// Offline, every tile of a call fails the same way; only the change of state is persisted.
    @Test func aRunOfTransportErrorsPersistsOneLineUntilAnAnswerArrives() async throws {
        let failing = TileKey(z: 12, x: 2186, y: 1455)
        server.route(try Self.url(of: failing)) { _ in StubResponse(transportError: .notConnectedToInternet) }
        server.route(try Self.url(of: Self.key), body: try Self.fixtureTile())
        let log = LogRecorder()
        let terrain = Terrain(providers: [try provider(log: log)], memoryCacheBytes: 64 << 20)
        for _ in 0..<3 {
            #expect(try await Self.sample(terrain, at: Self.centre(of: failing)) == .missing(.networkFailure))
        }
        let failed = TerrainLogEvent.transportFailing(code: URLError.Code.notConnectedToInternet.rawValue)
        #expect(log.events == [failed])
        #expect(Self.isElevation(try await Self.sample(terrain, at: Self.centre(of: Self.key))))
        #expect(try await Self.sample(terrain, at: Self.centre(of: failing)) == .missing(.networkFailure))
        #expect(log.events == [failed, failed])
        #expect(server.requests.count == 5)
    }

    @Test func garbageIsNetworkFailure() async throws {
        server.route(try Self.url(of: Self.key), body: Data("not a tile".utf8))
        let terrain = Terrain(providers: [try provider()], memoryCacheBytes: 64 << 20)
        #expect(try await Self.sample(terrain, at: Self.centre(of: Self.key)) == .missing(.networkFailure))
    }

    @Test func aTileOfAnotherSizeIsNetworkFailure() async throws {
        server.route(try Self.url(of: Self.key), body: try Self.fixtureTile())
        let terrain = Terrain(providers: [try provider(tileSize: 256)], memoryCacheBytes: 64 << 20)
        #expect(try await Self.sample(terrain, at: Self.centre(of: Self.key)) == .missing(.networkFailure))
    }

    @Test func a429StartsTheCoolDown() async throws {
        let tile = try Self.fixtureTile()
        let counter = Counter()
        server.route(try Self.url(of: Self.key)) { _ in
            counter.next() == 1 ? StubResponse(status: 429) : StubResponse(status: 200, body: tile)
        }
        let clock = TestClock()
        let terrain = Terrain(providers: [try provider(clock: clock)], memoryCacheBytes: 64 << 20)
        let point = Self.centre(of: Self.key)
        #expect(try await Self.sample(terrain, at: point) == .missing(.rateLimited))
        #expect(server.requests.count == 1)
        clock.advance(by: .seconds(30))
        #expect(try await Self.sample(terrain, at: point) == .missing(.rateLimited))
        #expect(server.requests.count == 1)
        clock.advance(by: .seconds(31))
        #expect(Self.isElevation(try await Self.sample(terrain, at: point)))
        #expect(server.requests.count == 2)
    }

    /// A burst of 429s is one cool-down, so it persists one start line, and its end one more.
    @Test func aCoolDownPersistsItsStartAndItsEndOnce() async throws {
        let gate = StubGate()
        defer { gate.release() }
        let keys = (0..<4).map { TileKey(z: 12, x: 2000 + $0, y: 1400) }
        for key in keys { server.route(try Self.url(of: key)) { _ in StubResponse(status: 429, gate: gate) } }
        let clock = TestClock()
        let log = LogRecorder()
        let terrain = Terrain(providers: [try provider(clock: clock, log: log)], memoryCacheBytes: 64 << 20)
        let burst = Task { try await terrain.samples(at: keys.map(Self.centre), zoomLimits: keys.map { _ in 12 }) }
        // All four requests are out before any 429 comes back.
        try await Self.waitUntil { server.requests.count >= 4 }
        gate.release()
        #expect(try await burst.value.allSatisfy { $0 == .missing(.rateLimited) })
        #expect(log.events == [.coolDownStarted(seconds: 60)])
        clock.advance(by: .seconds(61))
        #expect(try await Self.sample(terrain, at: Self.centre(of: Self.key)) == .missing(.noData))
        #expect(log.events == [.coolDownStarted(seconds: 60), .coolDownEnded])
    }

    /// A 200 for a request sent before the 429 came back says nothing about the server's limit now.
    @Test func aTileFromTheSameBurstDoesNotUndoTheDoubling() async throws {
        let limited = TileKey(z: 12, x: 2186, y: 1455)
        let limitedGate = StubGate()
        let tileGate = StubGate()
        defer {
            limitedGate.release()
            tileGate.release()
        }
        server.route(try Self.url(of: limited)) { _ in StubResponse(status: 429, gate: limitedGate) }
        let tile = try Self.fixtureTile()
        server.route(try Self.url(of: Self.key)) { _ in StubResponse(status: 200, body: tile, gate: tileGate) }
        let clock = TestClock()
        let provider = try provider(clock: clock)
        let terrain = Terrain(providers: [provider], memoryCacheBytes: 64 << 20)
        let points = [Self.centre(of: limited), Self.centre(of: Self.key)]
        let burst = Task { try await terrain.samples(at: points, zoomLimits: [12, 12]) }
        // Both requests are out before either answer: one burst.
        try await Self.waitUntil { server.requests.count >= 2 }
        limitedGate.release()
        // The 429 is settled once its flight has ended, so the tile let through next arrives during the pause.
        try await Self.waitUntil { !(await provider.isFetching(limited)) }
        tileGate.release()
        let samples = try await burst.value
        #expect(server.requests.count == 2)
        #expect(samples[0] == .missing(.rateLimited))
        #expect(Self.isElevation(samples[1]))
        clock.advance(by: .seconds(61))
        #expect(try await Self.sample(terrain, at: Self.centre(of: limited)) == .missing(.rateLimited))
        #expect(server.requests.count == 3)
        // That second 429 starts a 120 s pause, not 60 s.
        clock.advance(by: .seconds(119))
        #expect(try await Self.sample(terrain, at: Self.centre(of: limited)) == .missing(.rateLimited))
        #expect(server.requests.count == 3)
        clock.advance(by: .seconds(2))
        _ = try await Self.sample(terrain, at: Self.centre(of: limited))
        #expect(server.requests.count == 4)
    }

    @Test func requestsQueuedBehindA429AreNotSent() async throws {
        let keys = (0..<12).map { TileKey(z: 12, x: 2000 + $0, y: 1400) }
        for key in keys { server.route(try Self.url(of: key), status: 429, body: Data()) }
        let terrain = Terrain(providers: [try provider()], memoryCacheBytes: 64 << 20)
        let samples = try await terrain.samples(at: keys.map(Self.centre), zoomLimits: keys.map { _ in 12 })
        #expect(samples.allSatisfy { $0 == .missing(.rateLimited) })
        // At most the four already past the limiter when the first 429 arrived.
        #expect(server.requests.count <= 4)
    }

    @Test func oneRequestForATileManyCallersWant() async throws {
        let gate = StubGate()
        defer { gate.release() }
        let tile = try Self.fixtureTile()
        server.route(try Self.url(of: Self.key)) { _ in StubResponse(status: 200, body: tile, gate: gate) }
        let provider = try provider()
        let terrain = Terrain(providers: [provider], memoryCacheBytes: 64 << 20)
        let point = Self.centre(of: Self.key)
        async let first = Self.sample(terrain, at: point)
        async let second = Self.sample(terrain, at: point)
        // Both callers wait on the one fetch before its answer is let through.
        try await Self.waitUntil { await provider.waiters(for: Self.key) >= 2 }
        gate.release()
        let (one, two) = try await (first, second)
        #expect(Self.isElevation(one))
        #expect(one == two)
        #expect(server.requests.count == 1)
    }

    /// Review Focus 5.
    @Test func aCancelledWaiterLeavesTheFetchForTheOthers() async throws {
        let gate = StubGate()
        defer { gate.release() }
        let tile = try Self.fixtureTile()
        server.route(try Self.url(of: Self.key)) { _ in StubResponse(status: 200, body: tile, gate: gate) }
        let provider = try provider()
        let terrain = Terrain(providers: [provider], memoryCacheBytes: 64 << 20)
        let point = Self.centre(of: Self.key)
        let callers = (0..<3).map { _ in Task { try await Self.sample(terrain, at: point) } }
        // All three wait on one fetch whose request is out and held by the gate.
        try await Self.waitUntil { await provider.waiters(for: Self.key) >= 3 && !server.requests.isEmpty }
        callers[1].cancel()
        await #expect(throws: CancellationError.self) { try await callers[1].value }
        gate.release()
        let first = try await callers[0].value
        let third = try await callers[2].value
        #expect(Self.isElevation(first))
        #expect(third == first)
        #expect(server.requests.count == 1)
        #expect(await provider.waiters(for: Self.key) == 0)
        // A fresh Terrain has an empty cache, so the provider is asked again and must not find a stuck fetch.
        let later = Terrain(providers: [provider], memoryCacheBytes: 64 << 20)
        #expect(try await Self.sample(later, at: point) == first)
        #expect(server.requests.count <= 2)
    }

    /// Ruling R7: a queued fetch whose callers have all left sends no request, and a later caller starts afresh.
    @Test func aTileNobodyWaitsForAnyMoreIsNotRequested() async throws {
        // Four tiles whose answers the gate holds keep every limiter slot until the test releases them.
        let gate = StubGate()
        defer { gate.release() }
        let blockers = (0..<4).map { TileKey(z: 12, x: 2000 + $0, y: 1400) }
        for key in blockers { server.route(try Self.url(of: key)) { _ in StubResponse(status: 404, gate: gate) } }
        let tileURL = try Self.url(of: Self.key)
        server.route(tileURL, body: try Self.fixtureTile())
        let provider = try provider()
        let terrain = Terrain(providers: [provider], memoryCacheBytes: 64 << 20)
        let holding = Task { try await terrain.samples(at: blockers.map(Self.centre), zoomLimits: blockers.map { _ in 12 }) }
        try await Self.waitUntil { server.requests.count >= 4 }
        let abandoned = Task { try await Self.sample(terrain, at: Self.centre(of: Self.key)) }
        try await Self.waitUntil { await provider.waiters(for: Self.key) >= 1 }
        abandoned.cancel()
        await #expect(throws: CancellationError.self) { try await abandoned.value }
        gate.release()
        _ = try await holding.value
        // The slots are free now; the abandoned fetch gets its turn and ends without a request.
        try await Self.waitUntil { !(await provider.isFetching(Self.key)) }
        #expect(!server.requests.contains { $0.url == tileURL })
        // A caller arriving afterwards starts a fresh flight and gets the tile.
        #expect(Self.isElevation(try await Self.sample(terrain, at: Self.centre(of: Self.key))))
        #expect(server.requests.filter { $0.url == tileURL }.count == 1)
    }

    @Test func thePerCallCapIs128() async throws {
        let terrain = Terrain(providers: [try provider()], memoryCacheBytes: 64 << 20)
        let coordinates = (0..<129).map { Self.centre(of: TileKey(z: 12, x: 2000 + $0, y: 1400)) }
        let samples = try await terrain.samples(at: coordinates, zoomLimits: coordinates.map { _ in 12 })
        #expect(server.requests.count == 128)
        #expect(samples.filter { $0 == .missing(.noData) }.count == 128)
        #expect(samples.filter { $0 == .missing(.requestCap) }.count == 1)
    }
}
