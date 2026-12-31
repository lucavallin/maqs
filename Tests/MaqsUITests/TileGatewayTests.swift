import Foundation
import MaqsCore
import MaqsPMTiles
import MaqsTestSupport
import Synchronization
import Testing

@testable import MaqsUI

/// A clock the test moves by hand.
final class TestClock: Sendable {
    private let instant = Mutex(ContinuousClock.now)
    var now: ContinuousClock.Instant { instant.withLock { $0 } }
    func advance(by duration: Duration) { instant.withLock { $0 += duration } }
}

/// Collects what the gateway reports through its log seam.
final class LogRecorder: Sendable {
    private let recorded = Mutex<[GatewayLogEvent]>([])
    var events: [GatewayLogEvent] { recorded.withLock { $0 } }
    func record(_ event: GatewayLogEvent) { recorded.withLock { $0.append(event) } }
}

/// Stands in for the URL loading system when a test drives a `TileGateway` itself; records the failures it is told.
private final class RecordingClient: NSObject, URLProtocolClient, Sendable {
    private let failures = Mutex<[URLError.Code?]>([])
    private let responses = Mutex(0)

    /// The `URLError` code of each failure, nil for an error of another kind.
    var failureCodes: [URLError.Code?] { failures.withLock { $0 } }
    var responseCount: Int { responses.withLock { $0 } }

    func urlProtocol(_ protocol: URLProtocol, wasRedirectedTo request: URLRequest, redirectResponse: URLResponse) {}
    func urlProtocol(_ protocol: URLProtocol, cachedResponseIsValid cachedResponse: CachedURLResponse) {}
    func urlProtocol(_ protocol: URLProtocol, didReceive response: URLResponse,
                     cacheStoragePolicy policy: URLCache.StoragePolicy) {
        responses.withLock { $0 += 1 }
    }
    func urlProtocol(_ protocol: URLProtocol, didLoad data: Data) {}
    func urlProtocolDidFinishLoading(_ protocol: URLProtocol) {}
    func urlProtocol(_ protocol: URLProtocol, didFailWithError error: any Error) {
        failures.withLock { $0.append((error as? URLError)?.code) }
    }
    func urlProtocol(_ protocol: URLProtocol, didReceive challenge: URLAuthenticationChallenge) {}
    func urlProtocol(_ protocol: URLProtocol, didCancel challenge: URLAuthenticationChallenge) {}
}

extension SharedGatewaySuite {
    @Suite(.timeLimit(.minutes(1))) struct TileGatewayTests {
        private static let host = "tiles.gateway.invalid"
        private static let templates = TileTemplates(
            basemap: "https://\(host)/osm/{z}/{x}/{y}", terrain: "https://\(host)/elevation/{z}/{x}/{y}")
        static let userAgent = "Test/1 Maqs/0.1.0"
        /// Around Nevegal, the installed region of these tests.
        static let regionBox = BoundingBox(minLon: 12.0, minLat: 45.9, maxLon: 12.4, maxLat: 46.2)
        /// Around Paris, far from the region: a base pack's box.
        private static let baseBox = BoundingBox(minLon: 2.0, minLat: 48.5, maxLon: 2.8, maxLat: 49.0)
        static let inside = tile(lon: 12.20, lat: 46.07)
        static let insideOther = tile(lon: 12.25, lat: 46.10)
        static let outside = tile(lon: 2.35, lat: 48.85)
        static let outsideOther = tile(lon: 2.40, lat: 48.85)

        let server = StubServer()
        private let directory: TemporaryDirectory
        let clock = TestClock()
        let logged = LogRecorder()
        /// MapLibre's side: a session whose tile requests reach the gateway.
        let session: URLSession

        init() throws {
            directory = try TemporaryDirectory()
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [TileGateway.self]
            session = URLSession(configuration: configuration)
            let (clock, logged) = (clock, logged)
            GatewayState.shared.resetForTesting(now: { clock.now }, logSink: { logged.record($0) })
        }

        // MARK: Helpers

        /// The z14 tile (by default) that holds a point.
        static func tile(_ layer: TileLayer = .basemap, z: Int = 14, lon: Double, lat: Double) -> TileRequest {
            let n = Double(1 << z)
            let latitude = lat * .pi / 180
            let x = Int((lon + 180) / 360 * n)
            let y = Int((1 - log(tan(latitude) + 1 / cos(latitude)) / .pi) / 2 * n)
            return TileRequest(layer: layer, z: z, x: x, y: y)
        }

        static func url(_ tile: TileRequest) throws -> URL {
            let path = tile.layer == .basemap ? "osm" : "elevation"
            return try #require(URL(string: "https://\(host)/\(path)/\(tile.z)/\(tile.x)/\(tile.y)"))
        }

        static func archive(_ pack: PackID, _ url: URL, layer: TileLayer = .basemap,
                            bounds: BoundingBox) -> LocalArchive {
            LocalArchive(pack: pack, layer: layer, url: url, minZoom: 0, maxZoom: 14, bounds: bounds, dataDate: nil)
        }

        /// A table with one installed region, `test`, whose basemap is the archive at `url`.
        static func region(_ url: URL) -> RoutingTable {
            RoutingTable(
                regions: [InstalledRegion(id: "test", bbox: regionBox,
                                          archives: [archive(.region("test"), url, bounds: regionBox)])],
                basePacks: [])
        }

        /// A table with no region and one base pack, whose basemap is the archive at `url`.
        static func basePack(_ url: URL) -> RoutingTable {
            RoutingTable(regions: [], basePacks: [archive(.base("base-test"), url, bounds: baseBox)])
        }

        func configure(onlineAllowed: Bool = true, sessionConfiguration: URLSessionConfiguration? = nil) {
            GatewayState.shared.configure(GatewayConfiguration(
                templates: Self.templates, onlineAllowed: onlineAllowed, userAgent: Self.userAgent,
                sessionConfiguration: sessionConfiguration ?? server.configuration))
        }

        /// Writes an archive of uncompressed tiles into the test's directory.
        func writeArchive(_ name: String, _ tiles: [(TileRequest, Data)]) throws -> URL {
            let url = directory.url.appending(path: name)
            try PMTilesWriter.write(tiles: tiles.map { (z: $0.0.z, x: $0.0.x, y: $0.0.y, data: $0.1) }, to: url,
                                    metadata: [:])
            return url
        }

        func get(_ tile: TileRequest, headers: [String: String] = [:],
                 sourceLocation: SourceLocation = #_sourceLocation) async throws -> (Data, HTTPURLResponse) {
            var request = URLRequest(url: try Self.url(tile))
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            let (data, response) = try await session.data(for: request)
            return (data, try #require(response as? HTTPURLResponse, sourceLocation: sourceLocation))
        }

        /// The code of the `URLError` a tile request fails with; nil, and a recorded issue, when it does not fail so.
        func failure(_ tile: TileRequest,
                     sourceLocation: SourceLocation = #_sourceLocation) async throws -> URLError.Code? {
            let url = try Self.url(tile)
            let error = await #expect(throws: URLError.self, sourceLocation: sourceLocation) {
                _ = try await session.data(from: url)
            }
            return error?.code
        }

        var counters: GatewayCounters { GatewayState.shared.counters }

        /// Waits until `condition` holds, polling rather than sleeping; the cancellation check lets the suite's time
        /// limit end the wait should the condition never come true.
        static func waitUntil(_ condition: () -> Bool) async throws {
            while !condition() {
                try Task.checkCancellation()
                await Task.yield()
            }
        }

        // MARK: Installed regions

        @Test func aTileInsideAnInstalledRegionComesFromItsArchive() async throws {
            let tile = Data("region tile".utf8)
            configure()
            GatewayState.shared.setTable(Self.region(try writeArchive("region.pmtiles", [(Self.inside, tile)])))
            let (data, response) = try await get(Self.inside)
            #expect(response.statusCode == 200)
            #expect(data == tile)
            #expect(server.requests.isEmpty)
            #expect(counters.local == 1)
        }

        /// MapLibre parses the bytes it is given and does not inflate them. It caches local answers either way; with no
        /// expiry it asks the gateway again on every load, never on a timer, and still draws the cached copy offline.
        @Test func aLocalTileIsServedInflatedWithNoExpiry() async throws {
            let fixture = try Fixtures.url("test/test-basemap.v1.pmtiles")
            let tile = TileRequest(layer: .basemap, z: 14, x: 8749, y: 5822)
            let expected = try #require(try PMTilesArchive(url: fixture).tile(z: tile.z, x: tile.x, y: tile.y))
            configure()
            GatewayState.shared.setTable(Self.region(fixture))
            let (data, response) = try await get(tile)
            #expect(data == expected)
            #expect(!data.starts(with: [0x1F, 0x8B]))
            #expect(response.value(forHTTPHeaderField: "Content-Encoding") == nil)
            #expect(response.value(forHTTPHeaderField: "Cache-Control") == nil)
            #expect(response.value(forHTTPHeaderField: "Expires") == nil)
        }

        @Test func aMissingTileInsideARegionIsEmpty() async throws {
            configure()
            GatewayState.shared.setTable(
                Self.region(try writeArchive("region.pmtiles", [(Self.inside, Data("tile".utf8))])))
            let (data, response) = try await get(Self.insideOther)
            #expect(response.statusCode == 204)
            #expect(data.isEmpty)
            #expect(response.value(forHTTPHeaderField: "Cache-Control") == nil)
            #expect(response.value(forHTTPHeaderField: "Expires") == nil)
            #expect(server.requests.isEmpty)
            #expect(counters.empty == 1)
        }

        @Test func aLayerTheRegionLacksIsEmptyNeverOnline() async throws {
            configure()
            GatewayState.shared.setTable(
                Self.region(try writeArchive("region.pmtiles", [(Self.inside, Data("tile".utf8))])))
            let (_, response) = try await get(Self.tile(.terrain, z: 12, lon: 12.20, lat: 46.07))
            #expect(response.statusCode == 204)
            #expect(server.requests.isEmpty)
        }

        /// Two regions whose terrain ends at zoom 11, each with a second file for some of zoom 12 (ADR 0049): every tile
        /// comes from the file that has it, and where none does the answer is that there is none, not a hole.
        @Test func aTileTheFirstFileLacksComesFromTheNextOne() async throws {
            let first = Self.tile(.terrain, z: 12, lon: 12.20, lat: 46.07)
            let second = TileRequest(layer: .terrain, z: 12, x: first.x + 1, y: first.y)
            let neither = TileRequest(layer: .terrain, z: 12, x: first.x, y: first.y + 1)
            let above = Self.tile(.terrain, z: 11, lon: 12.20, lat: 46.07)
            func region(_ id: String, _ tile: TileRequest) throws -> InstalledRegion {
                let archives = try [(above, 0...11), (tile, 12...12)].map { tile, zooms in
                    let url = try writeArchive("\(id)-\(tile.z).pmtiles", [(tile, Data("\(id)-\(tile.z)".utf8))])
                    return LocalArchive(pack: .region(id), layer: .terrain, url: url, minZoom: zooms.lowerBound,
                                        maxZoom: zooms.upperBound, bounds: Self.regionBox, dataDate: nil)
                }
                return InstalledRegion(id: id, bbox: Self.regionBox, archives: archives)
            }
            configure()
            let regions = [try region("a", first), try region("b", second)]
            GatewayState.shared.setTable(RoutingTable(regions: regions, basePacks: []))
            #expect(try await get(first).0 == Data("a-12".utf8))
            #expect(try await get(second).0 == Data("b-12".utf8))
            #expect(try await get(above).0 == Data("a-11".utf8))
            let (_, response) = try await get(neither)
            #expect(response.statusCode == 204)
            #expect(counters.empty == 1 && counters.failed == 0)
            #expect(server.requests.isEmpty)
        }

        @Test func aFileThatCannotBeReadLeavesTheTileToTheNextOne() async throws {
            let corrupt = directory.url.appending(path: "corrupt.pmtiles")
            try Data(repeating: 7, count: 300).write(to: corrupt)
            let good = try writeArchive("good.pmtiles", [(Self.inside, Data("tile".utf8))])
            let regions = [("a", corrupt), ("b", good)].map { id, url in
                InstalledRegion(id: id, bbox: Self.regionBox,
                                archives: [Self.archive(.region(id), url, bounds: Self.regionBox)])
            }
            configure()
            GatewayState.shared.setTable(RoutingTable(regions: regions, basePacks: []))
            #expect(try await get(Self.inside).0 == Data("tile".utf8))
            // The good file lacks this one, and the corrupt one may have had it.
            #expect(try await get(Self.insideOther).1.statusCode == 204)
            #expect(counters.failed == 1 && counters.empty == 0)
        }

        @Test func anUnreadableArchiveAnswersEmptyAndCountsAFailure() async throws {
            let url = directory.url.appending(path: "corrupt.pmtiles")
            try Data(repeating: 7, count: 300).write(to: url)
            configure()
            GatewayState.shared.setTable(Self.region(url))
            let (data, response) = try await get(Self.inside)
            #expect(response.statusCode == 204)
            #expect(data.isEmpty)
            #expect(server.requests.isEmpty)
            #expect(counters.failed == 1)
        }

        @Test func anUnreadableArchiveIsLoggedOnce() async throws {
            let name = "corrupt.pmtiles"
            let url = directory.url.appending(path: name)
            try Data(repeating: 7, count: 300).write(to: url)
            configure()
            GatewayState.shared.setTable(Self.region(url))
            for tile in [Self.inside, Self.insideOther, Self.inside] {
                _ = try await get(tile)
            }
            #expect(counters.failed == 3)
            #expect(logged.events == [.archiveUnreadable(file: name, error: "notPMTiles")])
        }

        /// The open descriptor keeps a removed file readable.
        @Test func anArchiveDeletedAfterItWasOpenedStillAnswers() async throws {
            let first = Data("first".utf8)
            let second = Data("second".utf8)
            let url = try writeArchive("region.pmtiles", [(Self.inside, first), (Self.insideOther, second)])
            configure()
            GatewayState.shared.setTable(Self.region(url))
            #expect(try await get(Self.inside).0 == first)
            try FileManager.default.removeItem(at: url)
            #expect(try await get(Self.insideOther).0 == second)
        }

        @Test func aTableThatNoLongerListsAnArchiveClosesIt() async throws {
            let url = try writeArchive("region.pmtiles", [(Self.inside, Data("tile".utf8))])
            configure()
            GatewayState.shared.setTable(Self.region(url))
            _ = try await get(Self.inside)
            try FileManager.default.removeItem(at: url)
            GatewayState.shared.setTable(RoutingTable(regions: [], basePacks: []))
            // Listed again: the archive must be opened anew, and the file is gone.
            GatewayState.shared.setTable(Self.region(url))
            let (_, response) = try await get(Self.inside)
            #expect(response.statusCode == 204)
            #expect(counters.failed == 1)
        }

        // MARK: Which requests are the gateway's

        @Test(arguments: [
            "https://tiles.gateway.invalid/osm/23/0/0",
            "https://tiles.gateway.invalid/osm/14/16384/5850",
            "https://tiles.gateway.invalid/osm/14/8710/16384",
            "https://tiles.gateway.invalid/osm/14/-1/5850",
            "https://tiles.gateway.invalid/osm/14/8710/-1",
            "https://tiles.gateway.invalid/osm/14/1.5/5850",
            "https://tiles.gateway.invalid/osm/14/a/5850",
            "https://tiles.gateway.invalid/osm/14/8710/5850/extra",
            "https://tiles.gateway.invalid/osm/14/8710/5850?x=1",
            "https://other.invalid/osm/14/8710/5850",
            "http://tiles.gateway.invalid/osm/14/8710/5850",
        ])
        func malformedTileURLsAreNotOurs(_ string: String) throws {
            configure()
            let url = try #require(URL(string: string))
            #expect(!TileGateway.canInit(with: URLRequest(url: url)))
        }

        @Test func aTileOfTheTemplatesIsOursOnceConfigured() throws {
            let request = URLRequest(url: try Self.url(Self.inside))
            #expect(!TileGateway.canInit(with: request))
            configure()
            #expect(TileGateway.canInit(with: request))
        }

        /// Accepted while its URL was a terrain tile, started after the templates lost their terrain: nothing current
        /// can fetch it and no base pack holds terrain, so it fails as not connected and is counted as a stale template.
        @Test func aRetiredTileWhoseLayerHasNoTemplateNowFailsAsNotConnected() throws {
            configure()
            let request = URLRequest(url: try Self.url(Self.tile(.terrain, z: 12, lon: 2.35, lat: 48.85)))
            #expect(TileGateway.canInit(with: request))
            reconfigure(TileTemplates(basemap: "https://\(Self.nextHost)/osm/{z}/{x}/{y}", terrain: nil))
            let client = RecordingClient()
            let gateway = TileGateway(request: request, cachedResponse: nil, client: client)
            gateway.startLoading()
            #expect(client.failureCodes == [.notConnectedToInternet])
            #expect(client.responseCount == 0)
            #expect(server.requests.isEmpty)
            #expect(counters.passedThrough == 1)
        }

        // MARK: Retired templates

        /// The host of the templates the tests below reconfigure to; the old ones stay retired, still claimed.
        private static let nextHost = "tiles.next.invalid"
        private static let nextTemplates = TileTemplates(
            basemap: "https://\(nextHost)/osm/{z}/{x}/{y}", terrain: "https://\(nextHost)/elevation/{z}/{x}/{y}")

        private func reconfigure(_ templates: TileTemplates) {
            GatewayState.shared.configure(GatewayConfiguration(
                templates: templates, onlineAllowed: true, userAgent: Self.userAgent,
                sessionConfiguration: server.configuration))
        }

        private static func nextURL(_ tile: TileRequest) throws -> URL {
            try #require(URL(string: "https://\(nextHost)/osm/\(tile.z)/\(tile.x)/\(tile.y)"))
        }

        /// A style of this process may still name the templates the gateway had before: their tiles stay its own.
        @Test func aTileOfARetiredTemplateIsStillClaimedAndAnsweredLocally() async throws {
            let tile = Data("region tile".utf8)
            configure()
            GatewayState.shared.setTable(Self.region(try writeArchive("region.pmtiles", [(Self.inside, tile)])))
            reconfigure(Self.nextTemplates)
            #expect(TileGateway.canInit(with: URLRequest(url: try Self.url(Self.inside))))
            let (data, response) = try await get(Self.inside)
            #expect(response.statusCode == 200)
            #expect(data == tile)
            #expect(server.requests.isEmpty)
            #expect(counters.local == 1)
        }

        /// Online, a retired template's tile is fetched from the current template, without the old URL's validators.
        @Test func aTileOfARetiredTemplateGoesOnlineThroughTheCurrentTemplate() async throws {
            configure()
            reconfigure(Self.nextTemplates)
            let current = try Self.nextURL(Self.outside)
            let body = Data("current provider".utf8)
            server.route(current, body: body)
            let (data, response) = try await get(Self.outside, headers: ["If-None-Match": "\"old\""])
            #expect(response.statusCode == 200)
            #expect(data == body)
            #expect(response.url == (try Self.url(Self.outside)))
            #expect(server.requests.map(\.url) == [current])
            #expect(server.requests.first?.value(forHTTPHeaderField: "If-None-Match") == nil)
            #expect(server.requests.first?.value(forHTTPHeaderField: "User-Agent") == Self.userAgent)
            #expect(counters.online == 1)
        }

        @Test func aTileOfARetiredTemplateAsksNoNetworkWhileOffline() async throws {
            configure()
            reconfigure(Self.nextTemplates)
            GatewayState.shared.setOffline(true)
            #expect(try await failure(Self.outside) == .notConnectedToInternet)
            #expect(server.requests.isEmpty)
        }
    }
}
