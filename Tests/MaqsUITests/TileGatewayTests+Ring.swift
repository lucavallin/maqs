import Foundation
import MaqsCore
import MaqsTestSupport
import Testing

@testable import MaqsUI

/// The ring of tiles a region's archives hold round its box, one tile wide at every zoom: it answers when the network
/// cannot. The committed fixtures are cut without one, so these tests write their own archives.
extension SharedGatewaySuite.TileGatewayTests {
    /// The z14 tile `columns` east of the last one that touches the region's box, on the row of `inside`.
    private static func east(_ columns: Int) -> TileRequest {
        let edge = tile(lon: regionBox.maxLon, lat: 46.07)
        return TileRequest(layer: .basemap, z: edge.z, x: edge.x + columns, y: edge.y)
    }

    private static let ringTile = east(1)

    /// Installed regions with the box of these tests, each with its basemap at a URL and that file's date, and base
    /// packs that cover the ring too.
    private static func table(regions: [(id: String, url: URL, date: Date?)], basePacks: [URL] = []) -> RoutingTable {
        RoutingTable(
            regions: regions.map { region in
                var basemap = archive(.region(region.id), region.url, bounds: regionBox)
                basemap.dataDate = region.date
                return InstalledRegion(id: region.id, bbox: regionBox, archives: [basemap])
            },
            basePacks: basePacks.enumerated().map { index, url in
                archive(.base("base-\(index)"), url,
                        bounds: BoundingBox(minLon: 10, minLat: 45, maxLon: 14, maxLat: 47))
            })
    }

    private func damagedArchive(_ name: String) throws -> URL {
        let url = try writeArchive(name, [])
        try Data(repeating: 7, count: 300).write(to: url)
        return url
    }

    @Test func aRingTileAnswersWhenOnlineFails() async throws {
        let ring = Data("ring tile".utf8)
        server.route(try Self.url(Self.ringTile)) { _ in StubResponse(transportError: .cannotConnectToHost) }
        configure()
        GatewayState.shared.setTable(Self.region(try writeArchive("region.pmtiles", [(Self.ringTile, ring)])))
        let (data, response) = try await get(Self.ringTile)
        #expect(response.statusCode == 200)
        #expect(data == ring)
        #expect(server.requests.count == 1)
        #expect(counters == GatewayCounters(local: 1))
    }

    @Test func aRingTileAnswersOfflineWithoutAskingTheNetwork() async throws {
        let ring = Data("ring tile".utf8)
        configure()
        GatewayState.shared.setTable(Self.region(try writeArchive("region.pmtiles", [(Self.ringTile, ring)])))
        GatewayState.shared.setOffline(true)
        #expect(try await get(Self.ringTile).0 == ring)
        #expect(server.requests.isEmpty)
    }

    @Test func aRingTileIsNotUsedWhileOnlineAnswers() async throws {
        let online = Data("online tile".utf8)
        server.route(try Self.url(Self.ringTile), body: online)
        configure()
        GatewayState.shared.setTable(
            Self.region(try writeArchive("region.pmtiles", [(Self.ringTile, Data("ring tile".utf8))])))
        #expect(try await get(Self.ringTile).0 == online)
        #expect(counters == GatewayCounters(online: 1))
    }

    /// The region is cut without a ring, or its ring lacks this tile.
    @Test func aTileTheRingLacksComesFromTheBasePack() async throws {
        let base = Data("base tile".utf8)
        configure()
        GatewayState.shared.setTable(Self.table(
            regions: [("test", try writeArchive("region.pmtiles", [(Self.inside, Data("region tile".utf8))]), nil)],
            basePacks: [try writeArchive("base.pmtiles", [(Self.ringTile, base)])]))
        GatewayState.shared.setOffline(true)
        #expect(try await get(Self.ringTile).0 == base)
        #expect(counters == GatewayCounters(base: 1))
    }

    @Test func aTileTheFirstBasePackLacksComesFromTheNext() async throws {
        let base = Data("base tile".utf8)
        configure()
        GatewayState.shared.setTable(Self.table(regions: [], basePacks: [
            try writeArchive("base-0.pmtiles", [(Self.inside, Data("other tile".utf8))]),
            try writeArchive("base-1.pmtiles", [(Self.ringTile, base)]),
        ]))
        GatewayState.shared.setOffline(true)
        #expect(try await get(Self.ringTile).0 == base)
        #expect(counters == GatewayCounters(base: 1))
    }

    /// Without a base pack a tile the ring lacks fails as not connected, so MapLibre keeps what it has cached; an empty
    /// answer would replace it. With a base pack that covers it and lacks it too, the answer is empty.
    @Test func aTileNothingInstalledHoldsIsUnavailableUnlessABasePackCoversIt() async throws {
        let region = try writeArchive("region.pmtiles", [(Self.inside, Data("region tile".utf8))])
        configure()
        GatewayState.shared.setTable(Self.table(regions: [("test", region, nil)]))
        GatewayState.shared.setOffline(true)
        #expect(try await failure(Self.ringTile) == .notConnectedToInternet)
        #expect(counters == GatewayCounters(failed: 1))

        GatewayState.shared.setTable(Self.table(regions: [("test", region, nil)], basePacks: [region]))
        #expect(try await get(Self.ringTile).1.statusCode == 204)
        #expect(counters == GatewayCounters(empty: 1, failed: 1))
    }

    /// The newer of two regions beside the tile answers it, and the older one where the newer lacks it.
    @Test func theBetterRegionsRingAnswersFirst() async throws {
        let below = TileRequest(layer: .basemap, z: 14, x: Self.ringTile.x, y: Self.ringTile.y + 1)
        let older = try writeArchive("older.pmtiles", [
            (Self.ringTile, Data("older".utf8)), (below, Data("older below".utf8)),
        ])
        let newer = try writeArchive("newer.pmtiles", [(Self.ringTile, Data("newer".utf8))])
        configure()
        GatewayState.shared.setTable(Self.table(regions: [
            ("aaa", older, Date(timeIntervalSince1970: 1_000_000)),
            ("zzz", newer, Date(timeIntervalSince1970: 2_000_000)),
        ]))
        GatewayState.shared.setOffline(true)
        #expect(try await get(Self.ringTile).0 == Data("newer".utf8))
        #expect(try await get(below).0 == Data("older below".utf8))
    }

    @Test func aTileTwoAwayDoesNotAskTheRegion() async throws {
        configure()
        GatewayState.shared.setTable(
            Self.region(try writeArchive("region.pmtiles", [(Self.east(2), Data("far tile".utf8))])))
        GatewayState.shared.setOffline(true)
        #expect(try await failure(Self.east(2)) == .notConnectedToInternet)
    }

    /// The region is the authority inside its box: a tile it lacks is empty, offline too, although a neighbour's ring
    /// and a base pack hold it.
    @Test(arguments: [false, true])
    func insideARegionNothingChanges(_ offline: Bool) async throws {
        let region = Data("region tile".utf8)
        var table = Self.table(
            regions: [("test", try writeArchive("region.pmtiles", [(Self.inside, region)]), nil)],
            basePacks: [try writeArchive("base.pmtiles", [(Self.insideOther, Data("base tile".utf8))])])
        // The neighbour's box starts one column east of the tile the region lacks.
        let column = 360.0 / Double(1 << 14)
        let start = (Double(Self.insideOther.x + 1) + 0.5) * column - 180
        let neighbour = BoundingBox(minLon: start, minLat: 45.9, maxLon: start + 0.4, maxLat: 46.2)
        let ring = try writeArchive("neighbour.pmtiles", [(Self.insideOther, Data("ring tile".utf8))])
        table.regions.append(InstalledRegion(id: "neighbour", bbox: neighbour,
                                             archives: [Self.archive(.region("neighbour"), ring, bounds: neighbour)]))
        configure()
        GatewayState.shared.setTable(table)
        GatewayState.shared.setOffline(offline)
        #expect(try await get(Self.inside).0 == region)
        #expect(try await get(Self.insideOther).1.statusCode == 204)
        #expect(server.requests.isEmpty)
        #expect(counters == GatewayCounters(local: 1, empty: 1))
    }

    /// The ring's answer carries nothing that would keep it, so MapLibre asks again. Its tag may be there: MapLibre files
    /// an answer without one under the tag of the copy it replaces, which the provider would then confirm.
    @Test func aRingAnswerDoesNotStayWhenOnlineIsBack() async throws {
        let ring = Data("ring tile".utf8)
        let online = Data("online tile".utf8)
        server.route(try Self.url(Self.ringTile), body: online)
        configure()
        GatewayState.shared.setTable(Self.region(try writeArchive("region.pmtiles", [(Self.ringTile, ring)])))
        GatewayState.shared.setOffline(true)
        let (data, response) = try await get(Self.ringTile)
        #expect(data == ring)
        for header in ["Cache-Control", "Expires", "Last-Modified"] {
            #expect(response.value(forHTTPHeaderField: header) == nil)
        }
        GatewayState.shared.setOffline(false)
        #expect(try await get(Self.ringTile).0 == online)
        #expect(server.requests.count == 1)
    }

    /// Logged once, as a damaged archive inside its region is, and passed over.
    @Test func aDamagedRingDoesNotStopTheNextArchive() async throws {
        let base = Data("base tile".utf8)
        let damaged = try damagedArchive("damaged.pmtiles")
        configure()
        GatewayState.shared.setTable(Self.table(
            regions: [("test", damaged, nil)], basePacks: [try writeArchive("base.pmtiles", [(Self.ringTile, base)])]))
        GatewayState.shared.setOffline(true)
        #expect(try await get(Self.ringTile).0 == base)
        #expect(try await get(Self.ringTile).0 == base)
        #expect(counters == GatewayCounters(base: 2))
        #expect(logged.events == [.archiveUnreadable(file: "damaged.pmtiles", error: "notPMTiles")])
    }

    @Test func aDamagedRingAloneIsUnavailable() async throws {
        let damaged = try damagedArchive("damaged.pmtiles")
        configure()
        GatewayState.shared.setTable(Self.region(damaged))
        GatewayState.shared.setOffline(true)
        #expect(try await failure(Self.ringTile) == .notConnectedToInternet)
        #expect(counters == GatewayCounters(failed: 1))
        #expect(logged.events == [.archiveUnreadable(file: "damaged.pmtiles", error: "notPMTiles")])
    }
}
