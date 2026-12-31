import CoreLocation
import Foundation
import MaqsPMTiles
import MaqsTestSupport
import Synchronization
import Testing
@testable import MaqsTerrain

/// A provider whose loads wait until the test lets them go.
private final class GatedProvider: TileProvider {
    let zoomRange = 0...12
    let tileSize = 256
    let isOnline = false
    private let started = Mutex(false)
    private let release = Mutex<CheckedContinuation<Void, Never>?>(nil)

    var hasStarted: Bool { started.withLock { $0 } }

    func covers(_ key: TileKey) throws -> Bool { true }

    func load(_ key: TileKey) async throws -> TileLoad {
        await withCheckedContinuation { continuation in
            release.withLock { $0 = continuation }
            started.withLock { $0 = true }
        }
        return .tile(try ElevationTile(size: tileSize, elevations: [Float](repeating: 10, count: tileSize * tileSize)))
    }

    func open() { release.withLock { $0?.resume(); $0 = nil } }
}

@Suite(.timeLimit(.minutes(1))) struct ElevationTests {
    private static let fixture = "test/test-terrain.v1.pmtiles"

    private func terrain(archives: [URL]? = nil) throws -> Terrain {
        try Terrain(configuration: TerrainConfiguration(archives: archives ?? [Fixtures.url(Self.fixture)]))
    }

    private func coordinate(_ point: Golden.Point) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: point.lat, longitude: point.lon)
    }

    @Test func elevationMatchesTheGoldenPoints() async throws {
        let golden = try Golden.load()
        let terrain = try terrain()
        for point in golden.points {
            let sample = try await terrain.elevation(at: coordinate(point))
            switch (point.elevation, sample) {
            case (nil, .missing(.noData)): break
            case (let expected?, .elevation(let value)): #expect(abs(value - expected) < 1e-6)
            default: Issue.record("lon \(point.lon) lat \(point.lat): expected \(String(describing: point.elevation)), got \(sample)")
            }
        }
    }

    @Test func aRouteKeepsItsOrder() async throws {
        let golden = try Golden.load()
        let points = Array(golden.points.prefix(40).reversed())
        let samples = try await terrain().elevations(at: points.map(coordinate))
        #expect(samples.count == points.count)
        for (point, sample) in zip(points, samples) {
            switch (point.elevation, sample) {
            case (nil, .missing(.noData)): break
            case (let expected?, .elevation(let value)): #expect(abs(value - expected) < 1e-6)
            default: Issue.record("lon \(point.lon) lat \(point.lat): unexpected \(sample)")
            }
        }
    }

    /// Where the only heights are a 30 m model's, a region's terrain ends at zoom 11. Every call reads its finest zoom,
    /// and none goes online for the zoom 12 the region lacks.
    @Test func terrainThatEndsAtZoom11AnswersFromItsOwnFinestZoom() async throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "coarse.pmtiles")
        try Fixtures.cutTerrain(Fixtures.url(Self.fixture), toZoom: 11, at: url)
        let coarse = try LocalTileProvider(url: url)
        #expect(coarse.zoomRange == 0...11)
        let online = SyntheticTerrain(tileSize: 512, zoomRange: 0...12, isOnline: true, elevation: { _, _ in -400 })
        let terrain = Terrain(providers: [coarse, online], memoryCacheBytes: 64 << 20)
        let route = (0...40).map { CLLocationCoordinate2D(latitude: 46.085 + Double($0) * 0.001, longitude: 12.25) }

        let whole = try self.terrain()
        let expected = try await whole.samples(at: route, zoomLimits: route.map { _ in 11 })
        let finer = try await whole.elevations(at: route)
        #expect(try await terrain.elevations(at: route) == expected)
        #expect(expected != finer)
        for sample in expected {
            guard case .elevation = sample else { Issue.record("no elevation on the route: \(sample)"); continue }
        }
        // The bands ask for zoom 12 up to 10 km.
        let profile = try await terrain.profile(from: route[0], to: route[40])
        #expect(profile.points.count > 100)
        for point in profile.points {
            guard case .elevation(let metres) = point.ground else { Issue.record("a hole in the profile"); continue }
            #expect(metres > 0)
        }
        #expect(online.loads.isEmpty)
    }

    /// A region whose terrain ends at zoom 11 can have a second file with some of zoom 12 (ADR 0049): heights come from
    /// it where it has the tile, and from zoom 11 beside it.
    @Test func aSecondFileOfZoom12GivesTheHeightsWhereItHasTiles() async throws {
        let directory = try TemporaryDirectory()
        let source = try Fixtures.url(Self.fixture)
        let coarse = directory.url.appending(path: "coarse.pmtiles")
        try Fixtures.cutTerrain(source, toZoom: 11, at: coarse)
        let kept = try #require(WebMercator.position(longitude: 12.25, latitude: 46.1, zoom: 12, tileSize: 512)).key
        let archive = try PMTilesArchive(url: source)
        let tile = try #require(try archive.tile(z: kept.z, x: kept.x, y: kept.y))
        let detail = directory.url.appending(path: "detail.pmtiles")
        try PMTilesWriter.write(tiles: [(kept.z, kept.x, kept.y, tile)], to: detail, tileType: archive.header.tileType,
                                metadata: ["tile_schema": "dem/terrarium", "tile_size": 512])
        #expect(try LocalTileProvider(url: detail).zoomRange == 12...12)

        // From the tile to the west, across the edge at 12.2168.
        let route = (0...60).map { CLLocationCoordinate2D(latitude: 46.1, longitude: 12.2 + Double($0) * 0.0015) }
        let whole = try terrain()
        let fine = try await whole.elevations(at: route)
        let rough = try await whole.samples(at: route, zoomLimits: route.map { _ in 11 })
        let heights = try await terrain(archives: [coarse, detail]).elevations(at: route)
        #expect(zip(heights, zip(fine, rough)).allSatisfy { $0 == $1.0 || $0 == $1.1 })
        #expect(zip(heights, rough).contains { $0 != $1 })
        #expect(zip(heights, fine).contains { $0 != $1 })
    }

    @Test func noArchivesMeansNoDataThenSetArchivesBringsValues() async throws {
        let terrain = try terrain(archives: [])
        let place = CLLocationCoordinate2D(latitude: 46.1, longitude: 12.25)
        #expect(try await terrain.elevation(at: place) == .missing(.noData))
        try await terrain.setArchives([Fixtures.url(Self.fixture)])
        guard case .elevation = try await terrain.elevation(at: place) else {
            Issue.record("expected an elevation after setArchives")
            return
        }
    }

    @Test func setArchivesDuringALoadDoesNotCacheTheOldTile() async throws {
        let gated = GatedProvider()
        let terrain = Terrain(providers: [gated], memoryCacheBytes: 64 << 20)
        let place = CLLocationCoordinate2D(latitude: 46.1, longitude: 12.25)
        let inFlight = Task { try await terrain.elevation(at: place) }
        // The time limit cancels only this task, so the loop must check for it or a hang stalls the whole run.
        while !gated.hasStarted {
            try Task.checkCancellation()
            await Task.yield()
        }
        try await terrain.setArchives([Fixtures.url(Self.fixture)])
        gated.open()
        #expect(try await inFlight.value == .elevation(10))
        #expect(await terrain.cachedBytes == 0)
        guard case .elevation(let value) = try await terrain.elevation(at: place) else {
            Issue.record("expected an elevation from the new archive")
            return
        }
        #expect(value != 10)
    }
}
