import Foundation
import MaqsCore
import MaqsTestSupport
import Testing

@testable import MaqsUI

/// MapLibre draws the copy of a tile it cached and asks again with that copy's `ETag`. A region's tile it already has is
/// answered 304, so MapLibre does not parse it a second time. What MapLibre makes of the tags is in `MapTileReloadTests`.
extension SharedGatewaySuite.TileGatewayTests {
    private func installRegion(_ name: String, _ tile: Data) throws {
        GatewayState.shared.setTable(Self.region(try writeArchive(name, [(Self.inside, tile)])))
    }

    private func tag(_ response: HTTPURLResponse) throws -> String {
        try #require(response.value(forHTTPHeaderField: "ETag"))
    }

    @Test func aRegionsTileMapLibreAlreadyHasIsNotSentAgain() async throws {
        let tile = Data("region tile".utf8)
        configure()
        try installRegion("region.pmtiles", tile)
        let (first, answer) = try await get(Self.inside)
        #expect(answer.statusCode == 200)
        #expect(first == tile)
        let tag = try tag(answer)
        #expect(tag.hasPrefix("\"maqs-") && tag.hasSuffix("\""), "strong, and not to be mistaken for the provider's")

        let (second, again) = try await get(Self.inside, headers: ["If-None-Match": tag])

        #expect(again.statusCode == 304)
        #expect(second.isEmpty)
        #expect(again.value(forHTTPHeaderField: "ETag") == tag)
        #expect(again.value(forHTTPHeaderField: "Cache-Control") == nil)
        #expect(again.value(forHTTPHeaderField: "Expires") == nil)
        #expect(counters == GatewayCounters(local: 2, unchanged: 1))
        #expect(server.requests.isEmpty)
    }

    @Test func aTileThatChangedWithTheRegionIsSent() async throws {
        let new = Data("new tile".utf8)
        configure()
        try installRegion("old.pmtiles", Data("old tile".utf8))
        let old = try tag(try await get(Self.inside).1)
        try installRegion("new.pmtiles", new)

        let (data, response) = try await get(Self.inside, headers: ["If-None-Match": old])

        #expect(response.statusCode == 200)
        #expect(data == new)
        #expect(try tag(response) != old)
    }

    /// A region installed where the map had cached online tiles. The server's tag may look like anything.
    @Test(arguments: ["\"5f2b\"", "W/\"5f2b\"", "\"\"", "*"])
    func aTagOfTheProvidersGetsTheRegionsTile(_ provider: String) async throws {
        let tile = Data("region tile".utf8)
        configure()
        try installRegion("region.pmtiles", tile)

        let (data, response) = try await get(Self.inside, headers: ["If-None-Match": provider])

        #expect(response.statusCode == 200)
        #expect(data == tile)
        #expect(counters == GatewayCounters(local: 1))
    }

    /// Only the tag as the gateway gave it, which is what MapLibre sends back, saves the tile: anything else, a weak form
    /// or a list, gets it, which is always right.
    @Test func aWeakTagOrAListOfTagsGetsTheTile() async throws {
        let tile = Data("region tile".utf8)
        configure()
        try installRegion("region.pmtiles", tile)
        let tag = try tag(try await get(Self.inside).1)

        for condition in ["W/" + tag, "\"other\", " + tag] {
            let (data, response) = try await get(Self.inside, headers: ["If-None-Match": condition])
            #expect(response.statusCode == 200)
            #expect(data == tile)
        }
    }

    /// A tile of the ring round a region or of a base pack is asked for again too, and its tag is never the provider's.
    @Test(arguments: ["ring", "base pack"]) func aTileOfTheFallbackHasATagOfItsOwn(_ source: String) async throws {
        let body = Data("stored".utf8)
        let edge = Self.tile(lon: Self.regionBox.minLon, lat: 46.07)
        let tile = source == "ring" ? TileRequest(layer: .basemap, z: edge.z, x: edge.x - 1, y: edge.y) : Self.outside
        let archive = try writeArchive("a.pmtiles", [(tile, body)])
        configure()
        GatewayState.shared.setTable(source == "ring" ? Self.region(archive) : Self.basePack(archive))
        GatewayState.shared.setOffline(true)

        let (data, response) = try await get(tile, headers: ["If-None-Match": "\"provider\""])
        #expect(response.statusCode == 200)
        #expect(data == body)
        let tag = try tag(response)
        #expect(tag.hasPrefix("\"maqs-"))

        #expect(try await get(tile, headers: ["If-None-Match": tag]).1.statusCode == 304)
    }

    /// MapLibre keeps the old tag beside an answer without one, so an empty answer has one too, which confirms nothing.
    @Test func anEmptyAnswerIsNeverConfirmed() async throws {
        configure()
        let region = try writeArchive("region.pmtiles", [(Self.inside, Data("tile".utf8))])
        let damaged = try writeArchive("damaged.pmtiles", [])
        try Data(repeating: 7, count: 300).write(to: damaged)
        GatewayState.shared.setOffline(true)
        let holes: [(RoutingTable, TileRequest)] = [
            (Self.region(region), Self.insideOther), (Self.region(damaged), Self.inside),
            (RoutingTable(regions: [InstalledRegion(id: "test", bbox: Self.regionBox, archives: [])], basePacks: []), Self.inside),
            (Self.basePack(region), Self.outside),
        ]
        for (table, tile) in holes {
            GatewayState.shared.setTable(table)
            let (_, response) = try await get(tile)
            #expect(response.statusCode == 204)
            let tag = try tag(response)
            #expect(try await get(tile, headers: ["If-None-Match": tag]).1.statusCode == 204)
            #expect(try await get(marked: tile).1.value(forHTTPHeaderField: "ETag") == tag, "a picture's too")
        }
        #expect(counters.unchanged == 0)
    }

    // MARK: Online again

    /// The provider knows nothing of the gateway's tags. MapLibre sends no date beside a tag; the gateway takes one off all
    /// the same.
    @Test func aCopyTheGatewayMadeIsNotTheProvidersToConfirm() async throws {
        let online = Data("online tile".utf8)
        server.route(try Self.url(Self.outside), headers: ["ETag": "\"provider\""], body: online)
        configure()
        for tag in [TileTag.unconfirmed, TileTag.tag(of: Data("base tile".utf8))] {
            let (data, response) = try await get(Self.outside, headers: [
                "If-None-Match": tag, "If-Modified-Since": "Thu, 24 Dec 2026 06:00:00 GMT",
            ])
            #expect(data == online)
            #expect(try self.tag(response) == "\"provider\"")
        }
        for request in server.requests {
            #expect(request.value(forHTTPHeaderField: "If-None-Match") == nil)
            #expect(request.value(forHTTPHeaderField: "If-Modified-Since") == nil)
        }
        #expect(server.requests.count == 2)
    }

    @Test func theProvidersOwnTagReachesIt() async throws {
        server.route(try Self.url(Self.outside)) { _ in StubResponse(status: 304) }
        configure()
        let (_, response) = try await get(Self.outside, headers: ["If-None-Match": "W/\"provider\""])
        #expect(response.statusCode == 304)
        #expect(response.value(forHTTPHeaderField: "ETag") == nil)
        #expect(server.requests.first?.value(forHTTPHeaderField: "If-None-Match") == "W/\"provider\"")
    }

    /// Without one, MapLibre would keep the tag of the region's tile beside the provider's. The tag confirms nothing, but
    /// a picture knows by it that its copy is the provider's, which stands in for a tile that cannot be had.
    @Test func aProvidersTileWithoutATagDoesNotInheritTheGateways() async throws {
        server.route(try Self.url(Self.outside), body: Data("online tile".utf8))
        configure()
        let ours = TileTag.tag(of: Data("region tile".utf8))
        let tag = try tag(try await get(Self.outside, headers: ["If-None-Match": ours]).1)
        #expect(tag.hasPrefix("\"maqs-") && tag != ours)
        #expect(try await get(Self.outside).1.value(forHTTPHeaderField: "ETag") == nil)
        #expect(try await get(Self.outside, headers: ["If-None-Match": tag]).1.statusCode == 200)

        SnapshotTiles.shared.begin()
        GatewayState.shared.setOffline(true)
        #expect(try await get(marked: Self.outside, headers: ["If-None-Match": tag]).1.statusCode == 304)
        #expect(SnapshotTiles.shared.missing == 0)
    }

    // MARK: Still pictures

    @Test func aPictureIsToldThatItsTileHasNotChanged() async throws {
        configure()
        try installRegion("region.pmtiles", Data("region tile".utf8))
        let tag = try tag(try await get(marked: Self.inside).1)
        let (_, response) = try await get(marked: Self.inside, headers: ["If-None-Match": tag])
        #expect(response.statusCode == 304)
        #expect(response.value(forHTTPHeaderField: "Cache-Control") == "must-revalidate")
    }

    /// MapLibre would ask about the copy of a tile without a tag and a date as if it had none, and it could not stand in.
    @Test func aPicturesTileWithoutATagIsKnownAsTheProviders() async throws {
        server.route(try Self.url(Self.outside), body: Data("online tile".utf8))
        configure()
        #expect(try tag(try await get(marked: Self.outside).1) == TileTag.provided)
        #expect(try await get(Self.outside).1.value(forHTTPHeaderField: "ETag") == nil, "a map's stays as it came")

        server.route(try Self.url(Self.outside), headers: ["Last-Modified": "Thu, 24 Dec 2026 06:00:00 GMT"],
                     body: Data("online tile".utf8))
        let dated = try await get(marked: Self.outside).1
        #expect(dated.value(forHTTPHeaderField: "ETag") == nil, "MapLibre sends its date only without a tag")
    }

    /// MapLibre has nothing to draw when an empty copy is confirmed, so a picture never keeps the provider's tag for one.
    @Test(arguments: [204, 404, 200]) func anEmptyAnswerToAPictureIsNeverConfirmed(_ status: Int) async throws {
        server.route(try Self.url(Self.outside), status: status, headers: ["ETag": "\"provider\""], body: Data())
        configure()
        #expect(try tag(try await get(marked: Self.outside).1) == TileTag.unconfirmed)
        #expect(try tag(try await get(Self.outside).1) == "\"provider\"", "a map keeps it")
        SnapshotTiles.shared.begin()
        GatewayState.shared.setOffline(true)
        #expect(try await get(marked: Self.outside, headers: ["If-None-Match": TileTag.unconfirmed]).1.statusCode == 204)
        #expect(SnapshotTiles.shared.missing == 1)
    }

    /// The region has gone, and with it the tile: the copy may not stand in, as the provider's may.
    @Test func aPictureDoesNotKeepTheTileOfARegionThatHasGone() async throws {
        SnapshotTiles.shared.begin()
        configure()
        GatewayState.shared.setOffline(true)
        let (_, response) = try await get(marked: Self.outside, headers: [
            "If-None-Match": TileTag.tag(of: Data("region tile".utf8)), "If-Modified-Since": "Thu, 24 Dec 2026 06:00:00 GMT",
        ])
        #expect(response.statusCode == 204)
        #expect(SnapshotTiles.shared.missing == 1)
    }
}
