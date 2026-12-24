#if canImport(MapLibre)
import Foundation
import MapLibre
import MaqsPMTiles
import MaqsTestSupport
import Synchronization
import Testing

@testable import MaqsCore
@testable import MaqsUI

/// An online provider whose every tile says `provider` and has one tag, which it answers 304 to.
private final class TaggingProvider: Sendable {
    private static let tag = "\"provider\""
    private let asked = Mutex(Set<String>())

    /// The tags it was asked about.
    var tags: Set<String> { asked.withLock { $0 } }

    var configuration: URLSessionConfiguration {
        AnyTileServer.configuration { request, _, _, _ in
            let tag = request.value(forHTTPHeaderField: "If-None-Match")
            if let tag { self.asked.withLock { _ = $0.insert(tag) } }
            let isKnown = tag == Self.tag
            return (isKnown ? 304 : 200, ["ETag": Self.tag], isKnown ? Data() : vectorTile(from: "provider"))
        }
    }
}

extension SharedGatewaySuite {
    /// Tiles MapLibre has in its cache when a map loads them again: each map of a test finds what the last one left.
    @MainActor @Suite(.timeLimit(.minutes(1))) struct MapTileReloadTests {
        private let server = StubServer()
        private let provider = TaggingProvider()
        private let directory: TemporaryDirectory

        init() throws {
            directory = try TemporaryDirectory()
            GatewayState.shared.resetForTesting()
            NetworkTripwire.reset()
        }

        private var counters: GatewayCounters { GatewayState.shared.counters }

        /// The middle of the tile 13/4374/2911, which at zoom 13.9 is all the map shows.
        private static let middleOfATile = CLLocationCoordinate2D(latitude: 46.0885, longitude: 12.2388)

        /// Shows a new map of `maqs` over the `test` region until `isDone`, which gets the gateway's counters from before
        /// this map and who made the features the map shows: `region`, or the name in the tile. MapLibre draws its own copy
        /// of a tile first, so it is asked again after every frame that leaves nothing to load.
        ///
        /// `table` takes the place of the one the map gave the gateway, before the map asks for a tile.
        ///
        /// No test replaces a tile that has labels by one without: when the new one comes before the labels' glyphs, MapLibre
        /// 7.1.0 never draws it and never becomes idle (`GeometryTileWorker::symbolDependenciesChanged`).
        private func show(_ maqs: Maqs, _ connectivity: Connectivity, keepsTileCache: Bool = true, table: RoutingTable? = nil,
                          until isDone: (_ before: GatewayCounters, _ makers: Set<String>) -> Bool) async throws {
            let before = counters
            let session = provider.configuration
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: MapSeams(
                gatewaySession: session, connectivity: { AsyncStream { $0.yield(connectivity) } }))
            try await waitUntil { map.styles != nil }
            if let table { GatewayState.shared.setTable(table) }
            let host = try await MapHost.show(map, keepsTileCache: keepsTileCache)
            defer { host.close() }
            host.mapView.setCenter(Self.middleOfATile, zoomLevel: 13.9, animated: false)
            try await host.waitUntilDrawn()
            while !isDone(before, makers(in: host.mapView)) {
                let coordinator = host.coordinator
                let idles = coordinator.idlesSinceStyleLoad
                host.mapView.triggerRepaint()
                try await waitUntil { coordinator.idlesSinceStyleLoad > idles }
            }
        }

        private func makers(in mapView: MLNMapView) -> Set<String> {
            Set(mapView.visibleFeatures(in: mapView.bounds).map { $0.attribute(forKey: "from") as? String ?? "region" })
        }

        /// A base pack that covers the `test` region at every zoom, with tiles that say `base` and hold what `region` has
        /// for the same place too.
        private func basePack(over region: PMTilesArchive? = nil) throws -> URL {
            let url = directory.url.appending(path: "base.pmtiles")
            let center = TestRegion.center
            var tiles: [(z: Int, x: Int, y: Int, data: Data)] = []
            for z in 0...13 {
                let side = Double(1 << z), last = (1 << z) - 1
                let x = Int((center.longitude + 180) / 360 * side)
                let y = Int((0.5 - asinh(tan(center.latitude * .pi / 180)) / (2 * .pi)) * side)
                for x in max(x - 1, 0)...min(x + 1, last) {
                    for y in max(y - 1, 0)...min(y + 1, last) {
                        let data = try region?.tile(z: z, x: x, y: y) ?? Data()
                        tiles.append((z: z, x: x, y: y, data: vectorTile(from: "base") + data))
                    }
                }
            }
            try PMTilesWriter.write(tiles: tiles, to: url, tileType: 1, metadata: [:])
            var archive = try Data(contentsOf: url)
            // The writer's box ends west of the region: west, south, east and north in the header, in 1e-7 degrees.
            for (index, degrees) in [10, 45, 14, 47].enumerated() {
                let value = withUnsafeBytes(of: Int32(degrees * 10_000_000).littleEndian) { Data($0) }
                archive.replaceSubrange(102 + 4 * index ..< 106 + 4 * index, with: value)
            }
            try archive.write(to: url)
            return url
        }

        /// MapLibre has the tiles, so none is sent a second time, which would cost the hillshade its smooth borders.
        @Test func aRegionsTilesAreNotSentAgain() async throws {
            let maqs = try await TestRegion.install(on: server, layers: [.basemap, .terrain], in: directory)
            try await show(maqs, .offline, keepsTileCache: false) { before, makers in
                counters.local > before.local && makers == ["region"]
            }
            #expect(counters.unchanged == 0)

            try await show(maqs, .offline) { before, makers in
                counters.unchanged > 0 && counters.unchanged == counters.local - before.local && makers == ["region"]
            }
        }

        /// Offline the base pack's tile takes the place of the provider's in MapLibre's cache. Were it filed there under
        /// the provider's tag, the provider would confirm it once online, and it would stay.
        @Test func aBasePacksTileGivesWayOnceOnlineIsBack() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            try await maqs.registerBundledBasePack(id: "base", basemap: try basePack())
            try await show(maqs, .online, keepsTileCache: false) { _, makers in makers == ["provider"] }
            try await show(maqs, .offline) { _, makers in makers == ["base"] }

            try await show(maqs, .online) { _, makers in makers == ["provider"] }

            #expect(provider.tags.isSubset(of: ["\"provider\""]))
        }

        /// The same for a tile of the ring round a region. The fixture's archive holds none, so the region here has the base
        /// pack's file, and a box in the tile west of the one the map shows.
        @Test func aRingsTileGivesWayOnceOnlineIsBack() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let middle = Self.middleOfATile
            let box = BoundingBox(minLon: middle.longitude - 0.05, minLat: middle.latitude - 0.001,
                                  maxLon: middle.longitude - 0.04, maxLat: middle.latitude + 0.001)
            let archive = LocalArchive(pack: .region("ring"), layer: .basemap, url: try basePack(), minZoom: 0, maxZoom: 13,
                                       bounds: box, dataDate: nil)
            let table = RoutingTable(regions: [InstalledRegion(id: "ring", bbox: box, archives: [archive])], basePacks: [])
            try await show(maqs, .online, keepsTileCache: false, table: table) { _, makers in makers == ["provider"] }
            try await show(maqs, .offline, table: table) { _, makers in makers == ["base"] }

            try await show(maqs, .online, table: table) { _, makers in makers == ["provider"] }

            #expect(provider.tags.isSubset(of: ["\"provider\""]))
        }

        /// While the region is away a base pack answers. Were its tile filed under the tag of the region's, the gateway
        /// would confirm it once the region is back, and it would stay.
        @Test func aRegionInstalledAgainIsDrawnAgain() async throws {
            let maqs = try await TestRegion.install(on: server, layers: [.basemap], in: directory)
            let region = try PMTilesArchive(url: try Fixtures.url("test/test-basemap.v1.pmtiles"))
            try await maqs.registerBundledBasePack(id: "base", basemap: try basePack(over: region))
            try await show(maqs, .offline, keepsTileCache: false) { _, makers in makers == ["region"] }
            try await maqs.remove(TestRegion.id)
            try await show(maqs, .offline) { _, makers in makers.contains("base") }

            try await maqs.install(TestRegion.id)

            try await show(maqs, .offline) { _, makers in makers == ["region"] }
        }
    }
}
#endif
