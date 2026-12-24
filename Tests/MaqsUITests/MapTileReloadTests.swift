#if canImport(MapLibre)
import Foundation
import MapLibre
import MaqsPMTiles
import MaqsTestSupport
import Synchronization
import Testing

@testable import MaqsCore
@testable import MaqsUI

/// A vector tile that says who made it: one polygon over the whole tile in the basemap's `ocean` layer, which the style
/// draws at every zoom, with the attribute `from`.
private func vectorTile(from maker: String) -> Data {
    func field(_ number: UInt64, _ bytes: [UInt8]) -> [UInt8] {
        PMTilesWriter.varint(number << 3 | 2) + PMTilesWriter.varint(UInt64(bytes.count)) + bytes
    }
    func field(_ number: UInt64, _ value: UInt64) -> [UInt8] {
        PMTilesWriter.varint(number << 3) + PMTilesWriter.varint(value)
    }
    // Move to 0,0, then a line right, down and left by 4,096, then close, as zigzag deltas.
    let square = [9, 0, 0, 26, 8192, 0, 0, 8192, 8191, 0, 15].flatMap { PMTilesWriter.varint($0) }
    let feature = field(2, [0, 0]) + field(3, 3) + field(4, square)
    let layer = field(15, 2) + field(1, Array("ocean".utf8)) + field(2, feature) + field(3, Array("from".utf8))
        + field(4, field(1, Array(maker.utf8))) + field(5, 4096)
    return Data(field(3, layer))
}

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

        /// Shows a new map of `maqs` over the `test` region until `isDone`, which gets the gateway's counters from before
        /// this map and who made the features the map shows: `region`, or the name in the tile. MapLibre draws its own copy
        /// of a tile first, so it is asked again after every frame that leaves nothing to load.
        ///
        /// No test replaces a tile that has labels by one without: when the new one comes before the labels' glyphs, MapLibre
        /// 7.1.0 never draws it and never becomes idle (`GeometryTileWorker::symbolDependenciesChanged`).
        private func show(_ maqs: Maqs, _ connectivity: Connectivity, keepsTileCache: Bool = true,
                          until isDone: (_ before: GatewayCounters, _ makers: Set<String>) -> Bool) async throws {
            let before = counters
            let session = provider.configuration
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: MapSeams(
                gatewaySession: session, connectivity: { AsyncStream { $0.yield(connectivity) } }))
            let host = try await MapHost.show(map, keepsTileCache: keepsTileCache)
            defer { host.close() }
            host.mapView.setCenter(TestRegion.center, zoomLevel: 13, animated: false)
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
