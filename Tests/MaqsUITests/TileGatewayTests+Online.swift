import Foundation
import MaqsTestSupport
import Testing

@testable import MaqsUI

extension SharedGatewaySuite.TileGatewayTests {
    // MARK: Online

    @Test func aTileOutsideEveryRegionGoesOnlineWithTheAppsUserAgent() async throws {
        let body = Data("online tile".utf8)
        server.route(try Self.url(Self.outside), body: body)
        configure()
        let (data, response) = try await get(Self.outside, headers: ["If-None-Match": "\"v1\""])
        #expect(response.statusCode == 200)
        #expect(data == body)
        #expect(server.requests.count == 1)
        let sent = try #require(server.requests.first)
        #expect(sent.value(forHTTPHeaderField: "User-Agent") == Self.userAgent)
        #expect(sent.value(forHTTPHeaderField: "If-None-Match") == "\"v1\"")
        #expect(sent.value(forHTTPHeaderField: "Pragma") == nil)
        #expect(sent.value(forHTTPHeaderField: "Cache-Control")?.contains("no-cache") != true)
        #expect(counters.online == 1)
    }

    /// The identifying User-Agent does not depend on what MapLibre's session was given.
    @Test func theConfiguredUserAgentReplacesTheRequestsOwn() async throws {
        server.route(try Self.url(Self.outside), body: Data("online tile".utf8))
        configure()
        _ = try await get(Self.outside, headers: ["User-Agent": "MapLibre Native/6.31.0 SomeApp/1"])
        let sent = try #require(server.requests.first)
        #expect(sent.value(forHTTPHeaderField: "User-Agent") == Self.userAgent)
    }

    /// The gateway talks only to the hosts its templates name.
    @Test func aRedirectToAnotherHostIsNotFollowed() async throws {
        let elsewhere = try #require(URL(string: "https://elsewhere.invalid/osm/14/1/1"))
        server.route(try Self.url(Self.outside), status: 302, headers: ["Location": elsewhere.absoluteString],
                     body: Data())
        server.route(elsewhere, body: Data("elsewhere".utf8))
        configure()
        let (data, response) = try await get(Self.outside)
        #expect(response.statusCode == 302)
        #expect(data.isEmpty)
        #expect(server.requests.count == 1)
        #expect(!server.requests.contains { $0.url?.host == "elsewhere.invalid" })
    }

    @Test func aRedirectOnTheSameHostIsFollowed() async throws {
        let moved = try Self.url(Self.outsideOther)
        let body = Data("moved tile".utf8)
        server.route(try Self.url(Self.outside), status: 301, headers: ["Location": moved.absoluteString],
                     body: Data())
        server.route(moved, body: body)
        configure()
        let (data, response) = try await get(Self.outside)
        #expect(response.statusCode == 200)
        #expect(data == body)
        #expect(server.requests.map(\.url) == [try Self.url(Self.outside), moved])
    }

    /// URLSession has decoded the body by the time the gateway sees it, so the headers that describe the encoded
    /// bytes would be wrong for MapLibre; the caching headers are the provider's and pass unchanged.
    @Test func anOnlineResponseKeepsItsCachingHeadersAndLosesItsEncodingOnes() async throws {
        let headers = ["Cache-Control": "max-age=21600", "ETag": "\"v2\"", "Content-Encoding": "gzip"]
        server.route(try Self.url(Self.outside), headers: headers, body: Data("online tile".utf8))
        configure()
        let (_, response) = try await get(Self.outside)
        #expect(response.value(forHTTPHeaderField: "Cache-Control") == "max-age=21600")
        #expect(response.value(forHTTPHeaderField: "ETag") == "\"v2\"")
        #expect(response.value(forHTTPHeaderField: "Content-Encoding") == nil)
        #expect(response.value(forHTTPHeaderField: "Content-Length") == nil)
    }

    @Test func anOnlineErrorStatusIsPassedBack() async throws {
        server.route(try Self.url(Self.outside), status: 404, body: Data())
        configure()
        let (_, response) = try await get(Self.outside)
        #expect(response.statusCode == 404)
        #expect(!GatewayState.shared.isPaused)
    }

    @Test func a429PausesOnlineTiles() async throws {
        server.route(try Self.url(Self.outside), status: 429, body: Data())
        configure()
        #expect(try await failure(Self.outside) == .notConnectedToInternet)
        #expect(GatewayState.shared.isPaused)
        clock.advance(by: .seconds(59))
        #expect(try await failure(Self.outsideOther) == .notConnectedToInternet)
        #expect(server.requests.count == 1)
        #expect(GatewayState.shared.isPaused)
    }

    /// A pause is logged once when it starts, and once when it ends, the first time it is seen over.
    @Test func aPauseIsLoggedWhenItStartsAndWhenItEnds() async throws {
        server.route(try Self.url(Self.outside), status: 429, body: Data())
        configure()
        _ = try await failure(Self.outside)
        #expect(logged.events == [.rateLimited, .pauseStarted(seconds: 60)])
        clock.advance(by: .seconds(61))
        #expect(!GatewayState.shared.isPaused)
        #expect(!GatewayState.shared.isPaused)
        #expect(logged.events == [.rateLimited, .pauseStarted(seconds: 60), .pauseEnded])
    }

    @Test func a429IsAnsweredFromABasePackThatCoversTheTile() async throws {
        let tile = Data("base tile".utf8)
        server.route(try Self.url(Self.outside), status: 429, body: Data())
        configure()
        GatewayState.shared.setTable(Self.basePack(try writeArchive("base.pmtiles", [(Self.outside, tile)])))
        let (data, _) = try await get(Self.outside)
        #expect(data == tile)
        #expect(GatewayState.shared.isPaused)
        #expect(counters.base == 1)
    }

    /// A tile after the pause is a success outside it, so the next pause is 60 s again.
    @Test func onlineTilesResumeWhenThePauseIsOver() async throws {
        server.route(try Self.url(Self.outside), status: 429, body: Data())
        let body = Data("online tile".utf8)
        server.route(try Self.url(Self.outsideOther), body: body)
        configure()
        _ = try await failure(Self.outside)
        clock.advance(by: .seconds(61))
        #expect(!GatewayState.shared.isPaused)
        #expect(try await get(Self.outsideOther).0 == body)
        _ = try await failure(Self.outside)
        #expect(server.requests.count == 3)
        clock.advance(by: .seconds(59))
        #expect(GatewayState.shared.isPaused)
        clock.advance(by: .seconds(2))
        #expect(!GatewayState.shared.isPaused)
    }

    /// A 304 is the provider answering: after the pause it sets the next pause back to 60 s, as a 200 does, and it
    /// goes back to MapLibre, whose cached copy it revalidates.
    @Test func a304AfterThePauseResetsTheDoublingAndIsPassedBack() async throws {
        server.route(try Self.url(Self.outside), status: 429, body: Data())
        server.route(try Self.url(Self.outsideOther), status: 304, headers: ["ETag": "\"v1\""], body: Data())
        configure()
        _ = try await failure(Self.outside)
        clock.advance(by: .seconds(61))
        let (_, response) = try await get(Self.outsideOther, headers: ["If-None-Match": "\"v1\""])
        #expect(response.statusCode == 304)
        #expect(counters.online == 1)
        _ = try await failure(Self.outside)
        #expect(server.requests.count == 3)
        clock.advance(by: .seconds(59))
        #expect(GatewayState.shared.isPaused)
        clock.advance(by: .seconds(2))
        #expect(!GatewayState.shared.isPaused)
    }

    /// A 200 for a request sent before the 429 came back says nothing about the server's limit now.
    @Test func aTileFromBeforeThePauseDoesNotUndoTheDoubling() async throws {
        let gate = StubGate()
        defer { gate.release() }
        let body = Data("online tile".utf8)
        server.route(try Self.url(Self.outsideOther)) { _ in StubResponse(status: 200, body: body, gate: gate) }
        server.route(try Self.url(Self.outside), status: 429, body: Data())
        configure()
        let early = Task { try await get(Self.outsideOther) }
        try await Self.waitUntil { server.requests.count == 1 }
        #expect(try await failure(Self.outside) == .notConnectedToInternet)
        gate.release()
        #expect(try await early.value.0 == body)
        clock.advance(by: .seconds(61))
        #expect(!GatewayState.shared.isPaused)
        _ = try await failure(Self.outside)
        // The second 429 starts a 120 s pause, not 60 s.
        clock.advance(by: .seconds(119))
        #expect(GatewayState.shared.isPaused)
        clock.advance(by: .seconds(2))
        #expect(!GatewayState.shared.isPaused)
    }

    @Test(arguments: [URLError.Code.cannotConnectToHost, .timedOut, .networkConnectionLost])
    func aConnectionFailureFallsBackToABasePack(_ code: URLError.Code) async throws {
        let tile = Data("base tile".utf8)
        server.route(try Self.url(Self.outside)) { _ in StubResponse(transportError: code) }
        configure()
        GatewayState.shared.setTable(Self.basePack(try writeArchive("base.pmtiles", [(Self.outside, tile)])))
        let (data, _) = try await get(Self.outside)
        #expect(data == tile)
        #expect(server.requests.count == 1)
        #expect(counters.base == 1)
    }

    /// A hotel's captive portal answers HTTPS with its own certificate or breaks the handshake: the network cannot
    /// give the tile, so a base pack answers instead of a blank tile.
    @Test(arguments: [
        URLError.Code.secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
        .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
    ])
    func aCaptivePortalOrTLSFailureFallsBackToABasePack(_ code: URLError.Code) async throws {
        let tile = Data("base tile".utf8)
        server.route(try Self.url(Self.outside)) { _ in StubResponse(transportError: code) }
        configure()
        GatewayState.shared.setTable(Self.basePack(try writeArchive("base.pmtiles", [(Self.outside, tile)])))
        let (data, _) = try await get(Self.outside)
        #expect(data == tile)
        #expect(server.requests.count == 1)
        #expect(counters.base == 1)
        #expect(counters.failed == 0)
    }

    /// Any other transport error means the network was reached: it is counted, goes back to MapLibre as it came,
    /// and the base pack that covers the tile does not answer in its place.
    @Test func aTransportErrorThatIsNoConnectionFailureIsPassedBackAndNoBasePackAnswers() async throws {
        server.route(try Self.url(Self.outside)) { _ in StubResponse(transportError: .cannotDecodeRawData) }
        configure()
        GatewayState.shared.setTable(
            Self.basePack(try writeArchive("base.pmtiles", [(Self.outside, Data("base tile".utf8))])))
        #expect(try await failure(Self.outside) == .cannotDecodeRawData)
        #expect(server.requests.count == 1)
        #expect(counters.failed == 1)
        #expect(counters.base == 0)
        #expect(counters.online == 0)
    }

    @Test func withNoNetworkABasePackAnswers() async throws {
        let tile = Data("base tile".utf8)
        configure()
        GatewayState.shared.setTable(Self.basePack(try writeArchive("base.pmtiles", [(Self.outside, tile)])))
        GatewayState.shared.setOffline(true)
        let (data, response) = try await get(Self.outside)
        #expect(response.statusCode == 200)
        #expect(data == tile)
        #expect(response.value(forHTTPHeaderField: "Cache-Control") == nil)
        #expect(response.value(forHTTPHeaderField: "Expires") == nil)
        #expect(server.requests.isEmpty)
        #expect(counters.base == 1)
    }

    @Test func withOnlineTilesOffNothingReachesTheNetwork() async throws {
        server.route(try Self.url(Self.outside), body: Data("online tile".utf8))
        configure(onlineAllowed: false)
        #expect(try await failure(Self.outside) == .notConnectedToInternet)
        #expect(server.requests.isEmpty)
        #expect(counters.failed == 1)
    }
}
