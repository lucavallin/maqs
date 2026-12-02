import CoreLocation
import Foundation
import MaqsTestSupport
import Synchronization
import Testing
@testable import MaqsTerrain

/// Collects what `MaqsTerrain` reports through its log sink.
private final class LogRecorder: Sendable {
    private let recorded = Mutex<[TerrainLogEvent]>([])
    var events: [TerrainLogEvent] { recorded.withLock { $0 } }
    func record(_ event: TerrainLogEvent) { recorded.withLock { $0.append(event) } }
}

@Suite(.timeLimit(.minutes(1))) struct TerrainConfigurationTests {
    private static let template = "https://tiles.example.org/{z}/{x}/{y}"
    private static let fixture = "test/test-terrain.v1.pmtiles"

    private func source() throws -> OnlineTerrainSource {
        try OnlineTerrainSource(tiles: Self.template, format: "webp", tileSize: 512, minZoom: 0, maxZoom: 12)
    }

    @Test(arguments: ["", "  "])
    func aBlankUserAgentWithAnOnlineSourceIsRejected(userAgent: String) throws {
        let configuration = TerrainConfiguration(archives: [], online: try source(), userAgent: userAgent)
        let error = try #require(throws: TerrainError.self) {
            _ = try Terrain(configuration: configuration)
        }
        guard case .invalidConfiguration = error else { Issue.record("expected invalidConfiguration, got \(error)"); return }
    }

    @Test func aBlankUserAgentWithoutOneIsFine() throws {
        _ = try Terrain(configuration: TerrainConfiguration(archives: [Fixtures.url(Self.fixture)]))
    }

    @Test func aBasemapArchiveIsNotTerrain() throws {
        let basemap = try Fixtures.url("test/test-basemap.v1.pmtiles")
        #expect(throws: TerrainError.notTerrain(basemap)) {
            _ = try Terrain(configuration: TerrainConfiguration(archives: [basemap]))
        }
    }

    @Test func aCorruptArchiveThrowsAPMTilesError() throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "corrupt.pmtiles")
        try Data(repeating: 7, count: 300).write(to: url)
        #expect(throws: PMTilesError.self) {
            _ = try Terrain(configuration: TerrainConfiguration(archives: [url]))
        }
    }

    @Test func setArchivesClearsTheCache() async throws {
        let terrain = try Terrain(configuration: TerrainConfiguration(archives: [Fixtures.url(Self.fixture)]))
        _ = try await terrain.elevation(at: CLLocationCoordinate2D(latitude: 46.1, longitude: 12.25))
        #expect(await terrain.cachedBytes > 0)
        try await terrain.setArchives([Fixtures.url(Self.fixture)])
        #expect(await terrain.cachedBytes == 0)
    }

    @Test func theUserAgentIsTheAppStringPlusMaqs() async throws {
        let server = StubServer()
        let directory = try TemporaryDirectory()
        var configuration = TerrainConfiguration(archives: [], online: try source(), userAgent: "Test/1")
        configuration.urlSessionConfiguration = server.configuration
        configuration.cacheDirectory = directory.url
        let terrain = try Terrain(configuration: configuration)
        _ = try await terrain.elevation(at: CLLocationCoordinate2D(latitude: 46.1, longitude: 12.25))
        let request = try #require(server.requests.first)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Test/1 Maqs/0.1.0")
    }

    // MARK: Logging

    @Test func anArchiveThatFailsToOpenIsLoggedAndThrown() throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "corrupt.pmtiles")
        try Data(repeating: 7, count: 300).write(to: url)
        let log = LogRecorder()
        #expect(throws: PMTilesError.notPMTiles) {
            _ = try Terrain(configuration: TerrainConfiguration(archives: [url]), logSink: { log.record($0) })
        }
        #expect(log.events == [.archiveUnopened(file: "corrupt.pmtiles", error: "notPMTiles")])
    }

    @Test func setArchivesLogsAnArchiveThatIsNotTerrain() async throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "basemap.pmtiles")
        try FileManager.default.copyItem(at: Fixtures.url("test/test-basemap.v1.pmtiles"), to: url)
        let log = LogRecorder()
        let terrain = try Terrain(configuration: TerrainConfiguration(archives: []), logSink: { log.record($0) })
        await #expect(throws: TerrainError.notTerrain(url)) {
            try await terrain.setArchives([url])
        }
        // The case only: the URL the error carries holds the app's container path.
        #expect(log.events == [.archiveUnopened(file: "basemap.pmtiles", error: "notTerrain")])
    }
}
