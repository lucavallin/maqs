import CoreLocation
import Foundation
import MaqsPMTiles
import MaqsTestSupport
import Synchronization
import Testing
@testable import MaqsTerrain

/// `Terrain.clearTileCaches()` empties the online tiles' disk cache and the decoded tiles in memory, leaves the app's
/// cookies and credentials alone, and leaves both caches working.
@Suite(.timeLimit(.minutes(1))) struct ClearTileCachesTests {
    private static let template = "https://tiles.example.org/{z}/{x}/{y}"
    /// The fixture's eastern z12 tile, served online by the stub.
    private static let key = TileKey(z: 12, x: 2187, y: 1455)
    private static let tileURL = URL(string: "https://tiles.example.org/12/2187/1455")!
    /// What a cached response carries of the request: the tile's place, the bytes that tell where a look was made.
    private static let tilePath = Data("12/2187/1455".utf8)
    /// The start of every body the tests store: bytes no other file holds by chance.
    private static let marker = Data((0..<64).map { UInt8(($0 * 37 + 11) % 256) })
    /// The size of the disk caches the tests make. URLSession writes nothing to a cache of 1 MiB (probed on macOS), so
    /// the tests use the default size.
    private static let diskCacheBytes = 64 << 20

    private let server = StubServer()

    private func provider(cacheDirectory: URL?, configuration: URLSessionConfiguration? = nil) throws -> OnlineTileProvider {
        let source = try OnlineTerrainSource(tiles: Self.template, format: "webp", tileSize: 512, minZoom: 0, maxZoom: 12)
        return OnlineTileProvider(source: source, userAgent: "Test/1 Maqs/0.1.0",
                                  sessionConfiguration: configuration ?? server.configuration,
                                  cacheDirectory: cacheDirectory, diskCacheBytes: Self.diskCacheBytes, now: { .now })
    }

    private static func fixtureTile() throws -> Data {
        let archive = try PMTilesArchive(url: Fixtures.url("test/test-terrain.v1.pmtiles"))
        return try #require(try archive.tile(z: key.z, x: key.x, y: key.y))
    }

    /// The centre of the fixture tile.
    private static var centre: CLLocationCoordinate2D {
        let place = SyntheticTerrain.lonLat(key: key, pixelX: 256, pixelY: 256, tileSize: 512)
        return CLLocationCoordinate2D(latitude: place.lat, longitude: place.lon)
    }

    /// Stores a 200 KB response for the tile in `cache`, as URLSession stores one it may keep for six hours.
    private static func store(in cache: URLCache) throws {
        let response = try #require(HTTPURLResponse(
            url: tileURL, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Cache-Control": "max-age=21600"]))
        let body = marker + Data(repeating: 7, count: 200_000)
        cache.storeCachedResponse(CachedURLResponse(response: response, data: body), for: URLRequest(url: tileURL))
    }

    /// The first file under `directory` that holds `bytes`, as its folder and name, or nil. It stops at the first, so
    /// the polling waits below read as little as they can.
    private static func file(under directory: URL, holding bytes: Data) -> String? {
        guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else { return nil }
        for case let file as URL in files where (try? Data(contentsOf: file))?.range(of: bytes) != nil {
            return "\(file.deletingLastPathComponent().lastPathComponent)/\(file.lastPathComponent)"
        }
        return nil
    }

    /// Every file under `directory`, as its folder and name, marked when it holds the stored body or the tile's URL.
    private static func contents(of directory: URL) -> String {
        guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else {
            return "none"
        }
        var names: [String] = []
        for case let file as URL in files {
            let data = try? Data(contentsOf: file)
            let marks = [(marker, "body"), (tilePath, "URL")].filter { data?.range(of: $0.0) != nil }.map(\.1)
            names.append("\(file.deletingLastPathComponent().lastPathComponent)/\(file.lastPathComponent)"
                + (marks.isEmpty ? "" : " (\(marks.joined(separator: ", ")))"))
        }
        return names.isEmpty ? "none" : names.sorted().joined(separator: "; ")
    }

    /// Waits until `condition` holds, looking again every 10 ms and asleep in between. What it waits for, such as the
    /// deletion of the bodies a reset set aside, runs on URLSession's own threads, which did not run while every thread
    /// of Swift's cooperative pool was busy: a body stayed in `fsCachedData_remove` as long as one task per core spun
    /// on the pool (iOS 27 Simulator, 2026-12-09). A wait that spun with `Task.yield()` kept a pool thread busy itself,
    /// and on CI's three-core runner, beside the target's heavy terrain tests, two of these tests waited out their time
    /// limit, as they did on the simulator with all but one pool thread held, where these waits pass in about a
    /// second. The time limit ends a wait that never ends, with an issue that lists what `directory` holds.
    private static func waitUntil(listing directory: URL? = nil, sourceLocation: SourceLocation = #_sourceLocation,
                                  _ condition: () -> Bool) async throws {
        while !condition() {
            do {
                try await Task.sleep(for: .milliseconds(10))
            } catch {
                if let directory {
                    Issue.record("cancelled while waiting; the cache directory holds: \(contents(of: directory))",
                                 sourceLocation: sourceLocation)
                }
                throw error
            }
        }
    }

    /// Waits until URLCache, which writes in the background, has put the stored response's body and its request's
    /// URL in files under `directory`.
    private static func waitUntilOnDisk(under directory: URL,
                                        sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitUntil(listing: directory, sourceLocation: sourceLocation) {
            file(under: directory, holding: marker) != nil && file(under: directory, holding: tilePath) != nil
        }
    }

    /// Checks what `clearTileCaches` leaves under `directory` when it returns: no file holds the tile's URL. URLSession
    /// has moved the stored bodies aside by then and deletes them on its own thread (`fsCachedData_remove`, seen on
    /// macOS and the iOS Simulator), so the body is waited for: under load it outlives the call by a moment.
    private static func expectCleared(under directory: URL,
                                      sourceLocation: SourceLocation = #_sourceLocation) async throws {
        #expect(file(under: directory, holding: tilePath) == nil, sourceLocation: sourceLocation)
        try await waitUntil(listing: directory, sourceLocation: sourceLocation) {
            file(under: directory, holding: marker) == nil
        }
    }

    @Test func clearingEmptiesTheOnlineTilesOnDiskAndTheTilesInMemory() async throws {
        let directory = try TemporaryDirectory()
        server.route(Self.tileURL, body: try Self.fixtureTile())
        let provider = try provider(cacheDirectory: directory.url)
        let terrain = Terrain(providers: [provider], memoryCacheBytes: 64 << 20)
        _ = try await terrain.samples(at: [Self.centre], zoomLimits: [12])
        #expect(await terrain.cachedBytes > 0)
        let cache = try #require(provider.session.configuration.urlCache)
        try Self.store(in: cache)
        try await Self.waitUntilOnDisk(under: directory.url)

        await terrain.clearTileCaches()

        #expect(cache.cachedResponse(for: URLRequest(url: Self.tileURL)) == nil)
        #expect(await terrain.cachedBytes == 0)
        try await Self.expectCleared(under: directory.url)
    }

    @Test func clearingTwiceIsFineAndTheCachesFillAgain() async throws {
        let directory = try TemporaryDirectory()
        server.route(Self.tileURL, body: try Self.fixtureTile())
        let provider = try provider(cacheDirectory: directory.url)
        let terrain = Terrain(providers: [provider], memoryCacheBytes: 64 << 20)
        await terrain.clearTileCaches()
        await terrain.clearTileCaches()

        let sample = try await terrain.samples(at: [Self.centre], zoomLimits: [12])[0]
        guard case .elevation = sample else { Issue.record("expected an elevation, got \(sample)"); return }
        #expect(await terrain.cachedBytes > 0)
        let cache = try #require(provider.session.configuration.urlCache)
        try Self.store(in: cache)
        try await Self.waitUntilOnDisk(under: directory.url)

        await terrain.clearTileCaches()
        await terrain.clearTileCaches()
        #expect(await terrain.cachedBytes == 0)
        try await Self.expectCleared(under: directory.url)
        // The memory no longer has the tile, so the provider fetches it again.
        _ = try await terrain.samples(at: [Self.centre], zoomLimits: [12])
        #expect(server.requests.count == 2)
    }

    @Test func aCallRunningDuringTheClearAnswersButPutsNothingBackInMemory() async throws {
        let directory = try TemporaryDirectory()
        let gate = StubGate()
        defer { gate.release() }
        let tile = try Self.fixtureTile()
        server.route(Self.tileURL) { _ in StubResponse(status: 200, body: tile, gate: gate) }
        let terrain = Terrain(providers: [try provider(cacheDirectory: directory.url)], memoryCacheBytes: 64 << 20)
        let running = Task { try await terrain.samples(at: [Self.centre], zoomLimits: [12])[0] }
        // The tile's request is out and held.
        try await Self.waitUntil { !server.requests.isEmpty }

        await terrain.clearTileCaches()
        gate.release()

        let sample = try await running.value
        guard case .elevation = sample else { Issue.record("expected an elevation, got \(sample)"); return }
        #expect(await terrain.cachedBytes == 0)
    }

    /// The first tile's request is out when the caches are cleared; the call asks for the second only afterwards, because
    /// the memory limit makes it load one tile at a time. A later call's tile is stored, after which theirs would be too.
    @Test func aCallRunningDuringTheClearPutsNothingBackOnDisk() async throws {
        let directory = try TemporaryDirectory()
        let gate = StubGate()
        defer { gate.release() }
        let body = try Self.fixtureTile()
        let keys = [Self.key, TileKey(z: 12, x: 2186, y: 1455), TileKey(z: 12, x: 2185, y: 1455)]
        for key in keys {
            server.route(try #require(URL(string: "https://tiles.example.org/\(key.z)/\(key.x)/\(key.y)"))) { _ in
                var response = StubResponse(headers: ["Cache-Control": "max-age=21600"], body: body, gate: gate)
                response.isCacheable = true
                return response
            }
        }
        let centres = keys.map { key in
            let place = SyntheticTerrain.lonLat(key: key, pixelX: 256, pixelY: 256, tileSize: 512)
            return CLLocationCoordinate2D(latitude: place.lat, longitude: place.lon)
        }
        let terrain = Terrain(providers: [try provider(cacheDirectory: directory.url)], memoryCacheBytes: 1 << 20)
        let running = Task { try await terrain.samples(at: Array(centres[..<2]), zoomLimits: [12, 12]) }
        try await Self.waitUntil { !server.requests.isEmpty }

        await terrain.clearTileCaches()
        gate.release()

        let samples = try await running.value
        #expect(samples.allSatisfy { if case .elevation = $0 { true } else { false } }, "\(samples)")
        #expect(server.requests.count == 2)
        #expect(await terrain.cachedBytes == 0)
        _ = try await terrain.samples(at: [centres[2]], zoomLimits: [12])
        #expect(await terrain.cachedBytes > 0)
        try await Self.waitUntil(listing: directory.url) {
            Self.file(under: directory.url, holding: Data("12/2185/1455".utf8)) != nil
        }
        for key in ["12/2187/1455", "12/2186/1455"] {
            #expect(Self.file(under: directory.url, holding: Data(key.utf8)) == nil, "\(key) was stored")
        }
    }

    @Test func withoutAnOnlineSourceTheTilesAnEarlierLaunchFetchedAreCleared() async throws {
        let directory = try TemporaryDirectory()
        let cacheDirectory = directory.url.appending(path: "terrain-tiles", directoryHint: .isDirectory)
        // The cache an earlier launch's online source wrote; it stays open, unused, as no terrain holds it.
        let earlier = URLCache(memoryCapacity: 0, diskCapacity: Self.diskCacheBytes, directory: cacheDirectory)
        try Self.store(in: earlier)
        try await Self.waitUntilOnDisk(under: cacheDirectory)
        var configuration = TerrainConfiguration(archives: [try Fixtures.url("test/test-terrain.v1.pmtiles")])
        configuration.cacheDirectory = cacheDirectory
        let terrain = try Terrain(configuration: configuration)
        _ = try await terrain.elevation(at: CLLocationCoordinate2D(latitude: 46.1, longitude: 12.25))
        #expect(await terrain.cachedBytes > 0)

        await terrain.clearTileCaches()

        #expect(await terrain.cachedBytes == 0)
        try await Self.expectCleared(under: cacheDirectory)
        withExtendedLifetime(earlier) {}
    }

    /// URLSession stores an answer a moment after it asked for it, and a reset in between does not catch it. So a clear
    /// waits until a request whose answer was let in has ended, and lets in none after it has begun.
    @Test func aClearWaitsForAnAnswerThatIsBeingStored() async throws {
        let clears = CacheClears()
        let session = URLSession(configuration: server.configuration)
        defer { session.invalidateAndCancel() }
        let response = try #require(HTTPURLResponse(url: Self.tileURL, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil))
        func isStored(_ check: CachePassCheck) -> Bool {
            let answer = Mutex(false)
            check.urlSession(session, dataTask: session.dataTask(with: Self.tileURL),
                             willCacheResponse: CachedURLResponse(response: response, data: Self.marker)) { stored in
                answer.withLock { $0 = stored != nil }
            }
            return answer.withLock { $0 }
        }
        let pass = clears.pass()
        let storing = CachePassCheck(pass), late = CachePassCheck(pass)
        #expect(isStored(storing))
        let hasBegun = Mutex(false)

        async let clear: Void = {
            await clears.begin()
            hasBegun.withLock { $0 = true }
        }()
        try await Self.waitUntil { !pass.isValid }
        #expect(!isStored(late), "the clear has begun")
        #expect(!clears.pass().isValid, "it still runs")
        #expect(!hasBegun.withLock { $0 }, "it did not wait")
        storing.requestEnded()
        await clear
        clears.end()

        #expect(clears.pass().isValid && !pass.isValid)
        let over = CachePassCheck(clears.pass())
        over.requestEnded()
        #expect(!isStored(over), "nothing would end the wait for it")
    }

    /// Two terrains of an app's configuration, each with a directory of its own: a tile goes where its terrain says, and
    /// clearing one leaves the other's.
    @Test func eachTerrainKeepsItsTilesInTheDirectoryItIsGiven() async throws {
        let directories = [try TemporaryDirectory(), try TemporaryDirectory()]
        let body = try Self.fixtureTile()
        server.route(Self.tileURL) { _ in
            var response = StubResponse(headers: ["Cache-Control": "max-age=21600"], body: body)
            response.isCacheable = true
            return response
        }
        let source = try OnlineTerrainSource(tiles: Self.template, format: "webp", tileSize: 512, minZoom: 0, maxZoom: 12)
        let terrains = try directories.map { directory in
            var configuration = TerrainConfiguration(archives: [], online: source, userAgent: "Test/1")
            configuration.cacheDirectory = directory.url
            configuration.urlSessionConfiguration = server.configuration
            return try Terrain(configuration: configuration)
        }
        for (terrain, directory) in zip(terrains, directories) {
            _ = try await terrain.elevation(at: Self.centre)
            try await Self.waitUntil(listing: directory.url) { Self.file(under: directory.url, holding: Self.tilePath) != nil }
        }
        #expect(server.requests.count == 2)

        await terrains[0].clearTileCaches()

        #expect(Self.file(under: directories[0].url, holding: Self.tilePath) == nil)
        #expect(Self.file(under: directories[1].url, holding: Self.tilePath) != nil)
    }

    @Test func whereNoCacheExistsClearingCreatesNone() async throws {
        let directory = try TemporaryDirectory()
        let cacheDirectory = directory.url.appending(path: "terrain-tiles", directoryHint: .isDirectory)
        var configuration = TerrainConfiguration(archives: [])
        configuration.cacheDirectory = cacheDirectory
        let terrain = try Terrain(configuration: configuration)

        await terrain.clearTileCaches()

        #expect(!FileManager.default.fileExists(atPath: cacheDirectory.path(percentEncoded: false)))
    }

    @Test func theOnlineSessionKeepsNoCookiesOrCredentials() throws {
        let configuration = server.configuration
        configuration.httpCookieStorage = .shared
        configuration.urlCredentialStorage = .shared
        let used = try provider(cacheDirectory: nil, configuration: configuration).session.configuration
        #expect(used.httpCookieStorage == nil)
        #expect(used.urlCredentialStorage == nil)
    }

    /// `URLSession.reset` empties a session's cookie and credential stores too; for a session made from the default
    /// configuration those are the app's shared ones.
    @Test func clearingLeavesTheAppsCookiesAndCredentials() async throws {
        let domain = "maqs-tests-\(UUID().uuidString).example"
        let cookie = try #require(HTTPCookie(properties: [
            .name: "kept", .value: "1", .domain: domain, .path: "/", .expires: Date(timeIntervalSinceNow: 3600),
        ]))
        let space = URLProtectionSpace(host: domain, port: 443, protocol: "https", realm: "kept",
                                       authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
        HTTPCookieStorage.shared.setCookie(cookie)
        URLCredentialStorage.shared.set(URLCredential(user: "kept", password: "kept", persistence: .forSession), for: space)
        defer {
            HTTPCookieStorage.shared.deleteCookie(cookie)
            for credential in (URLCredentialStorage.shared.credentials(for: space) ?? [:]).values {
                URLCredentialStorage.shared.remove(credential, for: space)
            }
        }
        let configuration = server.configuration
        configuration.httpCookieStorage = .shared
        configuration.urlCredentialStorage = .shared
        let terrain = Terrain(providers: [try provider(cacheDirectory: nil, configuration: configuration)], memoryCacheBytes: 64 << 20)

        await terrain.clearTileCaches()

        let cookies = HTTPCookieStorage.shared.cookies(for: try #require(URL(string: "https://\(domain)/"))) ?? []
        #expect(cookies.map(\.name) == ["kept"])
        #expect(URLCredentialStorage.shared.credentials(for: space)?["kept"] != nil)
    }
}
