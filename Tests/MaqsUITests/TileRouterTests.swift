import Foundation
import MaqsCore
import Testing

@testable import MaqsUI

@Suite struct TileRouterTests {
    // Nevegal is at about 12.20 E, 46.07 N.
    private static let nevegal = (lon: 12.20, lat: 46.07)
    private static let box = BoundingBox(minLon: 12.0, minLat: 45.9, maxLon: 12.4, maxLat: 46.2)

    private func tile(_ layer: TileLayer = .basemap, z: Int, lon: Double, lat: Double) -> TileRequest {
        let n = Double(1 << z)
        let x = Int((lon + 180) / 360 * n)
        let latRad = lat * .pi / 180
        let y = Int((1 - log(tan(latRad) + 1 / cos(latRad)) / .pi) / 2 * n)
        return TileRequest(layer: layer, z: z, x: x, y: y)
    }

    private func archive(
        _ pack: PackID, _ layer: TileLayer = .basemap, name: String, zooms: ClosedRange<Int> = 0...14,
        bounds: BoundingBox = box, date: Date? = nil
    ) -> LocalArchive {
        LocalArchive(
            pack: pack, layer: layer, url: URL(fileURLWithPath: "/packs/\(name).pmtiles"),
            minZoom: zooms.lowerBound, maxZoom: zooms.upperBound, bounds: bounds, dataDate: date)
    }

    private func region(_ id: String, bbox: BoundingBox = box, _ archives: [LocalArchive]) -> InstalledRegion {
        InstalledRegion(id: id, bbox: bbox, archives: archives)
    }

    private func url(_ route: Route) -> String? {
        names(route).first
    }

    /// Every archive the route tries, in order.
    private func names(_ route: Route) -> [String] {
        if case .local(let urls) = route { return urls.map(\.lastPathComponent) }
        return []
    }

    private let inside = (lon: 12.20, lat: 46.07)

    @Test func insideOneRegionRoutesToItsArchive() {
        let table = RoutingTable(
            regions: [region("veneto", [archive(.region("veneto"), name: "veneto-basemap")])], basePacks: [])
        let route = TileRouter.route(tile(z: 14, lon: inside.lon, lat: inside.lat), in: table)
        #expect(url(route) == "veneto-basemap.pmtiles")
    }

    @Test func outsideEveryRegionIsOnline() {
        let table = RoutingTable(
            regions: [region("veneto", [archive(.region("veneto"), name: "veneto-basemap")])], basePacks: [])
        #expect(TileRouter.route(tile(z: 14, lon: 2.35, lat: 48.85), in: table) == .online)
        #expect(TileRouter.route(tile(z: 14, lon: inside.lon, lat: inside.lat), in: RoutingTable(regions: [], basePacks: [])) == .online)
    }

    @Test func overlappingRegionsPreferTheHigherMaxZoom() {
        let table = RoutingTable(
            regions: [
                region("triveneto", [archive(.region("triveneto"), name: "low", zooms: 0...12)]),
                region("veneto", [archive(.region("veneto"), name: "high", zooms: 0...14)]),
            ], basePacks: [])
        #expect(url(TileRouter.route(tile(z: 10, lon: inside.lon, lat: inside.lat), in: table)) == "high.pmtiles")
    }

    @Test func equalMaxZoomPrefersTheNewerDataDate() {
        let old = Date(timeIntervalSince1970: 1_000_000)
        let new = Date(timeIntervalSince1970: 2_000_000)
        let table = RoutingTable(
            regions: [
                region("aaa", [archive(.region("aaa"), name: "old", date: old)]),
                region("zzz", [archive(.region("zzz"), name: "new", date: new)]),
            ], basePacks: [])
        #expect(url(TileRouter.route(tile(z: 10, lon: inside.lon, lat: inside.lat), in: table)) == "new.pmtiles")
    }

    @Test func aDatedArchiveBeatsAnUndatedOne() {
        let table = RoutingTable(
            regions: [
                region("aaa", [archive(.region("aaa"), name: "undated")]),
                region("zzz", [archive(.region("zzz"), name: "dated", date: Date(timeIntervalSince1970: 1))]),
            ], basePacks: [])
        #expect(url(TileRouter.route(tile(z: 10, lon: inside.lon, lat: inside.lat), in: table)) == "dated.pmtiles")
    }

    @Test func otherwiseTheSmallerRegionIdWins() {
        let table = RoutingTable(
            regions: [
                region("veneto", [archive(.region("veneto"), name: "veneto")]),
                region("triveneto", [archive(.region("triveneto"), name: "triveneto")]),
            ], basePacks: [])
        #expect(url(TileRouter.route(tile(z: 10, lon: inside.lon, lat: inside.lat), in: table)) == "triveneto.pmtiles")
    }

    @Test func insideARegionWithoutTerrainTheTerrainTileIsEmpty() {
        let table = RoutingTable(
            regions: [region("veneto", [archive(.region("veneto"), name: "veneto-basemap")])], basePacks: [])
        let route = TileRouter.route(tile(.terrain, z: 10, lon: inside.lon, lat: inside.lat), in: table)
        #expect(route == .empty)
    }

    @Test func aZoomAboveTheArchiveRangeInsideItsRegionIsEmpty() {
        let table = RoutingTable(
            regions: [region("veneto", [archive(.region("veneto"), name: "v", zooms: 0...12)])], basePacks: [])
        #expect(TileRouter.route(tile(z: 13, lon: inside.lon, lat: inside.lat), in: table) == .empty)
    }

    /// Terrain past its archive's last zoom is that archive's to answer, as MapLibre shades with the tile above it. A
    /// basemap or land cover tile that isn't there leaves the ground blank, so that is a hole.
    @Test(arguments: [(TileLayer.terrain, true), (.basemap, false), (.landcover, false)])
    func onlyTerrainIsAskedPastItsLastZoom(_ layer: TileLayer, _ isAsked: Bool) {
        let table = RoutingTable(
            regions: [region("veneto", [archive(.region("veneto"), layer, name: "v", zooms: 0...11)])], basePacks: [])
        let route = TileRouter.route(tile(layer, z: 12, lon: inside.lon, lat: inside.lat), in: table)
        #expect(url(route) == (isAsked ? "v.pmtiles" : nil))
        #expect((route == .empty) == !isAsked)
    }

    @Test func anArchiveWithTheZoomBeatsANewerOneThatEndsBeforeIt() {
        let table = RoutingTable(
            regions: [
                region("aaa", [archive(.region("aaa"), .terrain, name: "coarse", zooms: 0...11, date: Date(timeIntervalSince1970: 2))]),
                region("zzz", [archive(.region("zzz"), .terrain, name: "fine", zooms: 0...12, date: Date(timeIntervalSince1970: 1))]),
            ], basePacks: [])
        #expect(url(TileRouter.route(tile(.terrain, z: 12, lon: inside.lon, lat: inside.lat), in: table)) == "fine.pmtiles")
    }

    /// Zoom 12 of ground in two regions' boxes: one goes to zoom 12, the other ends at 11 and has a second file with
    /// some of zoom 12. The region's own zoom 12 comes first however old it is, the coarse file last.
    @Test func aFileOfZoom12AloneComesAfterARegionsOwnZoom12AndBeforeTheCoarseOnes() {
        let new = Date(timeIntervalSince1970: 2)
        let coarse = region("aaa", [
            archive(.region("aaa"), .terrain, name: "coarse", zooms: 0...11, date: new),
            archive(.region("aaa"), .terrain, name: "detail", zooms: 12...12, date: new),
        ])
        let fine = region("zzz", [
            archive(.region("zzz"), .terrain, name: "fine", zooms: 0...12, date: Date(timeIntervalSince1970: 1)),
        ])
        let other = region("bbb", [archive(.region("bbb"), .terrain, name: "other", zooms: 0...11, date: new)])
        func tried(_ regions: [InstalledRegion], z: Int) -> [String] {
            let table = RoutingTable(regions: regions, basePacks: [])
            return names(TileRouter.route(tile(.terrain, z: z, lon: inside.lon, lat: inside.lat), in: table))
        }
        #expect(tried([coarse], z: 12) == ["detail.pmtiles", "coarse.pmtiles"])
        #expect(tried([coarse, fine], z: 12) == ["fine.pmtiles", "detail.pmtiles", "coarse.pmtiles"])
        #expect(tried([other, coarse], z: 12) == ["detail.pmtiles", "coarse.pmtiles", "other.pmtiles"])
        #expect(tried([coarse, fine], z: 11) == ["fine.pmtiles", "coarse.pmtiles"])
    }

    @Test func aZoomBelowTheArchiveRangeInsideItsRegionIsEmpty() {
        let table = RoutingTable(
            regions: [region("veneto", [archive(.region("veneto"), name: "v", zooms: 5...12)])], basePacks: [])
        #expect(TileRouter.route(tile(z: 3, lon: inside.lon, lat: inside.lat), in: table) == .empty)
    }

    @Test func aTileTouchingTheRegionEdgeCountsAsCovered() {
        // The tile at z 1 with x 1, y 0 spans lon 0...180 and lat 0...85.05.
        let touching = BoundingBox(minLon: -10, minLat: 10, maxLon: 0, maxLat: 20)
        let table = RoutingTable(
            regions: [region("edge", bbox: touching, [archive(.region("edge"), name: "edge", bounds: touching)])],
            basePacks: [])
        // x 1 starts at lon 0, exactly the region's east edge.
        let route = TileRouter.route(TileRequest(layer: .basemap, z: 1, x: 1, y: 0), in: table)
        #expect(url(route) == "edge.pmtiles")
    }

    @Test func aRegionWithoutTheLayerCoversByItsBbox() {
        let table = RoutingTable(
            regions: [region("veneto", [archive(.region("veneto"), name: "v")])], basePacks: [])
        // Terrain tile inside the bbox: the region is the authority, nothing local answers.
        #expect(TileRouter.route(tile(.terrain, z: 8, lon: 12.2, lat: 46.0), in: table) == .empty)
        // A terrain tile well outside is online.
        #expect(TileRouter.route(tile(.terrain, z: 8, lon: 30, lat: 10), in: table) == .online)
    }

    @Test func anArchiveCoversByItsOwnBoundsNotTheRegionBbox() {
        let narrow = BoundingBox(minLon: 12.0, minLat: 45.9, maxLon: 12.1, maxLat: 46.2)
        let table = RoutingTable(
            regions: [region("veneto", [archive(.region("veneto"), name: "v", bounds: narrow)])], basePacks: [])
        #expect(TileRouter.route(tile(z: 14, lon: 12.35, lat: 46.0), in: table) == .online)
    }

    @Test func theFallbackPicksABasePackWithinItsZoomRange() {
        let base = archive(.base("triveneto"), name: "base", zooms: 0...6)
        let table = RoutingTable(regions: [], basePacks: [base])
        let low = tile(z: 6, lon: inside.lon, lat: inside.lat)
        #expect(TileRouter.fallback(low, in: table) == [base])
        #expect(TileRouter.fallback(tile(z: 7, lon: inside.lon, lat: inside.lat), in: table).isEmpty)
    }

    @Test func theFallbackIsUnavailableOutsideTheBasePackBoundsOrForAnotherLayer() {
        let base = archive(.base("triveneto"), name: "base", zooms: 0...6)
        let table = RoutingTable(regions: [], basePacks: [base])
        #expect(TileRouter.fallback(tile(z: 5, lon: 2.35, lat: 48.85), in: table).isEmpty)
        #expect(TileRouter.fallback(tile(.terrain, z: 5, lon: inside.lon, lat: inside.lat), in: table).isEmpty)
    }

    @Test func theFallbackPrefersTheHigherMaxZoomThenTheNewerBasePack() {
        let a = archive(.base("a"), name: "a", zooms: 0...5)
        let b = archive(.base("b"), name: "b", zooms: 0...7)
        let table = RoutingTable(regions: [], basePacks: [a, b])
        #expect(TileRouter.fallback(tile(z: 5, lon: inside.lon, lat: inside.lat), in: table).first == b)
    }

    @Test func anInvertedZoomRangeNeverMatchesAndNeverTraps() {
        let inverted = archive(.region("veneto"), name: "bad", zooms: 0...14)
        var broken = inverted
        broken.minZoom = 12
        broken.maxZoom = 3
        let request = tile(z: 8, lon: inside.lon, lat: inside.lat)
        let regions = RoutingTable(regions: [region("veneto", [broken])], basePacks: [])
        #expect(TileRouter.route(request, in: regions) == .empty)
        let base = RoutingTable(regions: [], basePacks: [broken])
        #expect(TileRouter.fallback(request, in: base).isEmpty)
        #expect(TileRouter.fallback(request, in: regions).isEmpty)
    }

    // MARK: The ring round a region

    /// The tile `columns` east and `rows` south of the one that holds the region's south-east corner.
    private func offCorner(_ layer: TileLayer = .basemap, z: Int = 14, columns: Int = 0, rows: Int = 0) -> TileRequest {
        let corner = tile(layer, z: z, lon: Self.box.maxLon, lat: Self.box.minLat)
        return TileRequest(layer: layer, z: z, x: corner.x + columns, y: corner.y + rows)
    }

    /// Every layer has a ring, and answers from its own archive.
    @Test(arguments: [TileLayer.basemap, .landcover, .terrain], [(1, 0), (0, 1), (1, 1)])
    func aTileNextToTheRegionIsOnlineAndFallsBackToItsRing(_ layer: TileLayer, _ offset: (columns: Int, rows: Int)) {
        let archives = [TileLayer.basemap, .landcover, .terrain].map { archive(.region("veneto"), $0, name: "\($0)") }
        let table = RoutingTable(regions: [region("veneto", archives)], basePacks: [])
        for z in [8, 11, 14] {
            let next = offCorner(layer, z: z, columns: offset.columns, rows: offset.rows)
            #expect(TileRouter.route(next, in: table) == .online)
            #expect(TileRouter.fallback(next, in: table) == archives.filter { $0.layer == layer })
        }
    }

    @Test(arguments: [(2, 0), (0, 2), (2, 2)])
    func aTileTwoAwayDoesNotAskTheRegion(_ columns: Int, _ rows: Int) {
        let table = RoutingTable(regions: [region("veneto", [archive(.region("veneto"), name: "veneto")])], basePacks: [])
        for z in [8, 11, 14] {
            #expect(TileRouter.fallback(offCorner(z: z, columns: columns, rows: rows), in: table).isEmpty)
        }
    }

    @Test func theRingIsAskedOnlyForItsLayerAndZooms() {
        let table = RoutingTable(
            regions: [region("veneto", [archive(.region("veneto"), name: "veneto", zooms: 9...12)])], basePacks: [])
        #expect(TileRouter.fallback(offCorner(z: 8, columns: 1), in: table).isEmpty)
        #expect(TileRouter.fallback(offCorner(z: 13, columns: 1), in: table).isEmpty)
        #expect(TileRouter.fallback(offCorner(.terrain, z: 12, columns: 1), in: table).isEmpty)
    }

    /// The regions' rings in the ranking they have inside their boxes, then the base packs in theirs.
    @Test func theRingsComeBeforeTheBasePacksEachInTheirRanking() {
        let coarse = archive(.region("aaa"), name: "coarse", zooms: 0...12)
        let old = archive(.region("bbb"), name: "old", date: Date(timeIntervalSince1970: 1_000_000))
        let new = archive(.region("ccc"), name: "new", date: Date(timeIntervalSince1970: 2_000_000))
        let baseA = archive(.base("a"), name: "base-a", zooms: 0...10)
        let baseB = archive(.base("b"), name: "base-b", zooms: 0...11)
        // The base packs cover the ring too.
        let wide = BoundingBox(minLon: 5, minLat: 40, maxLon: 20, maxLat: 50)
        let bases = [baseA, baseB].map { pack in
            var pack = pack
            pack.bounds = wide
            return pack
        }
        let table = RoutingTable(
            regions: [region("aaa", [coarse]), region("bbb", [old]), region("ccc", [new])], basePacks: bases)
        #expect(TileRouter.fallback(offCorner(z: 10, columns: 1), in: table) == [new, old, coarse, bases[1], bases[0]])
    }

    /// The ring runs past the edge of the world there, without a crash and without wrapping to the other side.
    @Test func theRingStopsAtTheEdgeOfTheWorld() {
        let west = BoundingBox(minLon: -180, minLat: -85, maxLon: -179, maxLat: 85)
        let basemap = archive(.region("west"), name: "west", bounds: west)
        let table = RoutingTable(regions: [region("west", bbox: west, [basemap])], basePacks: [])
        let last = (1 << 8) - 1
        #expect(TileRouter.fallback(TileRequest(layer: .basemap, z: 8, x: 1, y: 0), in: table) == [basemap])
        #expect(TileRouter.fallback(TileRequest(layer: .basemap, z: 8, x: 1, y: last), in: table) == [basemap])
        #expect(TileRouter.fallback(TileRequest(layer: .basemap, z: 8, x: last, y: 0), in: table).isEmpty)
        #expect(TileRouter.fallback(TileRequest(layer: .basemap, z: 8, x: last, y: last), in: table).isEmpty)
        #expect(TileRouter.fallback(TileRequest(layer: .basemap, z: 0, x: 0, y: 0), in: table) == [basemap])
    }

    /// A region one column in from the edge has the edge's own column in its ring, on either side of the world.
    @Test(arguments: [(-178.5, 0), (177.5, (1 << 8) - 1)]) func theRingReachesTheLastColumn(_ minLon: Double, _ x: Int) {
        let box = BoundingBox(minLon: minLon, minLat: -1, maxLon: minLon + 1, maxLat: 1)
        let basemap = archive(.region("edge"), name: "edge", bounds: box)
        let table = RoutingTable(regions: [region("edge", bbox: box, [basemap])], basePacks: [])
        let tile = TileRequest(layer: .basemap, z: 8, x: x, y: 128)
        #expect(TileRouter.route(tile, in: table) == .online)
        #expect(TileRouter.fallback(tile, in: table) == [basemap])
        let other = TileRequest(layer: .basemap, z: 8, x: (1 << 8) - 1 - x, y: 128)
        #expect(TileRouter.fallback(other, in: table).isEmpty)
    }

    /// At the lowest zooms the ring of a tile covers most of the world: at z1 all of it, at z2 three columns of four,
    /// and still not the one across the antimeridian.
    @Test func theRingAtTheLowestZoomsDoesNotGoRoundTheWorld() {
        let west = BoundingBox(minLon: -180, minLat: -85, maxLon: -179, maxLat: 85)
        let basemap = archive(.region("west"), name: "west", bounds: west)
        let table = RoutingTable(regions: [region("west", bbox: west, [basemap])], basePacks: [])
        func fallback(z: Int, x: Int) -> [LocalArchive] {
            TileRouter.fallback(TileRequest(layer: .basemap, z: z, x: x, y: 1), in: table)
        }
        #expect(fallback(z: 1, x: 1) == [basemap])
        #expect(fallback(z: 2, x: 1) == [basemap])
        #expect(fallback(z: 2, x: 2).isEmpty)
        #expect(fallback(z: 2, x: 3).isEmpty)
    }
}
