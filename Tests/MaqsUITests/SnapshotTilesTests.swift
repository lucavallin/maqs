import Foundation
import MaqsCore
import MaqsTestSupport
import Testing

@testable import MaqsUI

extension SharedGatewaySuite.TileGatewayTests {
    /// What the gateway answers a still picture, whose tile URLs end in a mark. MapLibre gives a picture up over one
    /// error, so there is never one.
    @Suite(.timeLimit(.minutes(1))) struct Snapshot {
        private let gateway: SharedGatewaySuite.TileGatewayTests
        private typealias Tests = SharedGatewaySuite.TileGatewayTests

        init() throws {
            gateway = try SharedGatewaySuite.TileGatewayTests()
            SnapshotTiles.shared.begin()
        }

        private func get(_ tile: TileRequest, headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
            try await gateway.get(marked: tile, headers: headers)
        }

        @Test func anInstalledTileIsAnsweredAndAskedForAgainNextTime() async throws {
            GatewayState.shared.setTable(Tests.region(try gateway.writeArchive("r.pmtiles", [(Tests.inside, Data("tile".utf8))])))
            gateway.configure()
            let (body, response) = try await get(Tests.inside)
            #expect(body == Data("tile".utf8))
            #expect(response.statusCode == 200)
            #expect(response.value(forHTTPHeaderField: "Cache-Control") == "must-revalidate")
            #expect(SnapshotTiles.shared.missing == 0)
            #expect(gateway.server.requests.isEmpty)
        }

        /// For the log line of a picture that failed. A map's requests do not count.
        @Test func aPicturesRequestsAndTheirAnswersAreCounted() async throws {
            GatewayState.shared.setTable(Tests.region(try gateway.writeArchive("r.pmtiles", [(Tests.inside, Data("tile".utf8))])))
            gateway.configure()
            _ = try await get(Tests.inside)
            _ = try await get(Tests.outside)
            _ = try await gateway.get(Tests.inside)
            let requests = SnapshotTiles.shared.requests
            #expect(requests.asked == 2 && requests.answered == 2)
            #expect(requests.lastAnswer != nil)
            SnapshotTiles.shared.begin()
            #expect(SnapshotTiles.shared.requests.asked == 0)
        }

        @Test func aRegionThatHasNothingThereIsComplete() async throws {
            GatewayState.shared.setTable(Tests.region(try gateway.writeArchive("r.pmtiles", [(Tests.inside, Data("tile".utf8))])))
            gateway.configure()
            #expect(try await get(Tests.insideOther).1.statusCode == 204)
            #expect(SnapshotTiles.shared.missing == 0)
        }

        @Test func aRegionsArchiveThatCannotBeReadIsMissingATile() async throws {
            GatewayState.shared.setTable(Tests.region(URL(filePath: "/nowhere/r.pmtiles")))
            gateway.configure()
            #expect(try await get(Tests.inside).1.statusCode == 204)
            #expect(SnapshotTiles.shared.missing == 1)
        }

        /// A region installed without the layer, or whose archive of it cannot be opened: a map has a hole there.
        @Test func aRegionWithoutAnArchiveOfTheLayerIsMissingATile() async throws {
            GatewayState.shared.setTable(RoutingTable(
                regions: [InstalledRegion(id: "test", bbox: Tests.regionBox, archives: [])], basePacks: []))
            gateway.configure()
            #expect(try await get(Tests.inside).1.statusCode == 204)
            #expect(SnapshotTiles.shared.missing == 1)
            #expect(try await gateway.get(Tests.inside).1.statusCode == 204)
            #expect(SnapshotTiles.shared.missing == 1)
        }

        /// The mark never leaves the device, and the provider's expiry stays.
        @Test func anOnlineTileKeepsItsExpiryAndTheProviderNeverSeesTheMark() async throws {
            gateway.server.route(try Tests.url(Tests.outside), headers: ["Cache-Control": "max-age=60", "ETag": "\"a\""],
                                 body: Data("online".utf8))
            gateway.configure()
            let (body, response) = try await get(Tests.outside)
            #expect(body == Data("online".utf8))
            #expect(response.value(forHTTPHeaderField: "Cache-Control") == "max-age=60, must-revalidate")
            #expect(response.value(forHTTPHeaderField: "ETag") == "\"a\"")
            #expect(try gateway.server.requests.map(\.url) == [Tests.url(Tests.outside)])
            #expect(SnapshotTiles.shared.missing == 0)
        }

        @Test(arguments: [204, 404]) func aProviderThatHasNothingThereIsComplete(_ status: Int) async throws {
            gateway.server.route(try Tests.url(Tests.outside), status: status, body: Data())
            gateway.configure()
            #expect(try await get(Tests.outside).1.statusCode == status)
            #expect(SnapshotTiles.shared.missing == 0)
        }

        @Test(arguments: [
            StubResponse(status: 500), StubResponse(status: 403), StubResponse(status: 429),
            StubResponse(transportError: .notConnectedToInternet), StubResponse(transportError: .badServerResponse),
        ])
        func aTileTheNetworkCannotGiveIsMissing(_ stub: StubResponse) async throws {
            gateway.server.route(try Tests.url(Tests.outside)) { _ in stub }
            gateway.configure()
            let (body, response) = try await get(Tests.outside)
            #expect(body.isEmpty && response.statusCode == 204)
            #expect(SnapshotTiles.shared.missing == 1)
        }

        @Test func aBasePackThatLacksTheTileLeavesAHole() async throws {
            GatewayState.shared.setTable(Tests.basePack(try gateway.writeArchive("b.pmtiles", [(Tests.outside, Data("base".utf8))])))
            gateway.configure()
            GatewayState.shared.setOffline(true)
            #expect(try await get(Tests.outside).0 == Data("base".utf8))
            #expect(SnapshotTiles.shared.missing == 0)
            #expect(try await get(Tests.outsideOther).1.statusCode == 204)
            #expect(SnapshotTiles.shared.missing == 1)
        }

        /// MapLibre asks about the copy it holds with a condition; "not modified" makes it draw that copy.
        @Test(arguments: ["If-None-Match", "If-Modified-Since"])
        func aTileKeptFromAnEarlierPictureStandsInOffline(_ condition: String) async throws {
            gateway.configure()
            GatewayState.shared.setOffline(true)
            let (_, response) = try await get(Tests.outside, headers: [condition: "\"a\""])
            #expect(response.statusCode == 304)
            #expect(response.value(forHTTPHeaderField: "Cache-Control") == "must-revalidate")
            #expect(SnapshotTiles.shared.missing == 0)
        }

        @Test func aPictureThatStoppedWaitingTakesNothingMoreFromTheNetwork() async throws {
            let gate = StubGate()
            gateway.server.route(try Tests.url(Tests.outside)) { _ in
                SnapshotTiles.shared.stopWaiting()
                return StubResponse(body: Data("late".utf8), gate: gate)
            }
            gateway.configure()
            #expect(try await get(Tests.outside).1.statusCode == 204)
            #expect(SnapshotTiles.shared.missing == 1)
            #expect(try await get(Tests.outside).1.statusCode == 204)
            #expect(SnapshotTiles.shared.missing == 2)
        }

        /// The network never answers. Once the picture waits no more, the tile under way and the ones still to come are
        /// taken from the phone, as a map takes them when the network fails, and the later ones are not sent at all.
        @Test(arguments: ["ring", "base pack"])
        func aPictureThatStoppedWaitingTakesWhatIsOnThePhone(_ source: String) async throws {
            let body = Data("stored".utf8)
            let border = Tests.tile(lon: 12.0, lat: 46.07)
            let tile = source == "ring" ? TileRequest(layer: .basemap, z: border.z, x: border.x - 1, y: border.y) : Tests.outside
            let archive = try gateway.writeArchive("a.pmtiles", [(tile, body)])
            GatewayState.shared.setTable(source == "ring" ? Tests.region(archive) : Tests.basePack(archive))
            gateway.server.route(try Tests.url(tile)) { _ in StubResponse(body: Data("late".utf8), gate: StubGate()) }
            gateway.configure()
            async let underWay = get(tile)
            try await Tests.waitUntil { gateway.server.requests.count == 1 }
            SnapshotTiles.shared.stopWaiting()
            #expect(try await underWay.0 == body)
            #expect(try await get(tile).0 == body)
            #expect(gateway.server.requests.count == 1)
            #expect(SnapshotTiles.shared.missing == 0)
        }

        @Test func aNewPictureStartsItsOwnCount() async throws {
            gateway.configure()
            GatewayState.shared.setOffline(true)
            _ = try await get(Tests.outside)
            #expect(SnapshotTiles.shared.missing == 1)
            SnapshotTiles.shared.begin()
            #expect(SnapshotTiles.shared.missing == 0)
        }

        /// A map's tile fails as before and never counts.
        @Test func aMapsTilesAreLeftAsTheyWere() async throws {
            gateway.configure()
            GatewayState.shared.setOffline(true)
            #expect(try await gateway.failure(Tests.outside) == .notConnectedToInternet)
            #expect(SnapshotTiles.shared.missing == 0)
        }

        @Test func aPicturesGlyphsComeFromTheBundleAndAMissingFileIsEmpty() async throws {
            gateway.configure()
            func glyphs(_ stack: String, _ range: String) async throws -> (Data, HTTPURLResponse) {
                try await gateway.get(string: SnapshotGlyphs.template.replacingOccurrences(of: "{fontstack}", with: stack)
                    .replacingOccurrences(of: "{range}", with: range))
            }
            let (latin, response) = try await glyphs("noto_sans_regular", "0-255")
            #expect(response.statusCode == 200)
            #expect(try latin == BundledAssets.data(at: "glyphs/noto_sans_regular/0-255.pbf"))
            #expect(try await glyphs("noto_sans_regular", "1024-1279").1.statusCode == 204)
            #expect(try await glyphs("Open%20Sans%20Regular,Arial", "0-255").1.statusCode == 204)
            #expect(try await glyphs("..%2F..%2Fglyphs%2Fnoto_sans_regular", "0-255").1.statusCode == 204)
        }
    }

    /// A still picture's request for `tile`.
    func get(marked tile: TileRequest, headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
        try await get(string: Self.url(tile).absoluteString + SnapshotTiles.mark, headers: headers)
    }

    func get(string: String, headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: try #require(URL(string: string)))
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await session.data(for: request)
        return (data, try #require(response as? HTTPURLResponse))
    }
}
