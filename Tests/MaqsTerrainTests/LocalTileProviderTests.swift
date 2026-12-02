import CoreLocation
import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsTerrain

@Suite struct LocalTileProviderTests {
    @Test func theTerrainFixtureIsAProvider() throws {
        let provider = try LocalTileProvider(url: Fixtures.url("test/test-terrain.v1.pmtiles"))
        #expect(provider.zoomRange == 0...12)
        #expect(provider.tileSize == 512)
        #expect(!provider.isOnline)
    }

    @Test func theBasemapFixtureIsNotTerrain() throws {
        let url = try Fixtures.url("test/test-basemap.v1.pmtiles")
        #expect(throws: TerrainError.notTerrain(url)) { try LocalTileProvider(url: url) }
    }

    @Test func anArchiveWithoutTileSchemaIsAccepted() throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "plain.pmtiles")
        try PMTilesWriter.write(tiles: [(z: 3, x: 1, y: 1, data: Data([1]))], to: url, tileType: 2, metadata: [:])
        let provider = try LocalTileProvider(url: url)
        #expect(provider.zoomRange == 3...3)
        #expect(try provider.covers(TileKey(z: 3, x: 1, y: 1)))
        #expect(try !provider.covers(TileKey(z: 3, x: 2, y: 1)))
    }

    @Test(arguments: [256, 512])
    func aTileSizeOf256Or512IsAccepted(_ size: Int) throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "sized.pmtiles")
        try PMTilesWriter.write(tiles: [(z: 3, x: 1, y: 1, data: Data([1]))], to: url,
                                metadata: ["tile_schema": "dem/terrarium", "tile_size": size])
        #expect(try LocalTileProvider(url: url).tileSize == size)
    }

    /// 0 would divide by zero when a call sizes its batches, 2^32 would overflow `size * size`, 300 is a size no
    /// terrain source serves, and the rest are not whole numbers.
    static let otherTileSizes: [any Sendable] = [0, 300, 1 << 32, "512", 512.5, true]

    @Test(arguments: otherTileSizes)
    func anyOtherTileSizeIsNotTerrain(_ size: any Sendable) throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "sized.pmtiles")
        try PMTilesWriter.write(tiles: [(z: 3, x: 1, y: 1, data: Data([1]))], to: url,
                                metadata: ["tile_schema": "dem/terrarium", "tile_size": size])
        #expect(throws: TerrainError.notTerrain(url)) { try LocalTileProvider(url: url) }
    }

    /// Mapbox Terrain-RGB tiles are PNG or WebP too, but they encode heights another way, so they would read as wrong
    /// elevations.
    @Test(arguments: [("PNG", UInt8(2)), ("WebP", UInt8(4))])
    func anotherElevationSchemaIsNotTerrain(format: String, tileType: UInt8) throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "mapbox.pmtiles")
        try PMTilesWriter.write(tiles: [(z: 3, x: 1, y: 1, data: Data([1]))], to: url, tileType: tileType,
                                metadata: ["tile_schema": "dem/mapbox"])
        #expect(throws: TerrainError.notTerrain(url)) { try LocalTileProvider(url: url) }
    }

    /// The reader takes the header's zoom range as written; the provider's own check is what keeps an inverted one from
    /// trapping where it builds its zoom range.
    @Test func aMinimumZoomAboveTheMaximumIsNotTerrain() throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "inverted.pmtiles")
        try PMTilesWriter.write(tiles: [(z: 4, x: 1, y: 1, data: Data([1]))], to: url, minZoom: 5, maxZoom: 3)
        #expect(throws: TerrainError.notTerrain(url)) { try LocalTileProvider(url: url) }
    }

    /// A damaged local tile is a broken install, so it throws rather than reading as no data (ADR 0015).
    @Test func aDamagedTileIsUndecodableWhenLoaded() async throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "damaged.pmtiles")
        try PMTilesWriter.write(tiles: [(z: 3, x: 4, y: 2, data: Data([1]))], to: url)
        let provider = try LocalTileProvider(url: url)
        await #expect(throws: TerrainError.undecodableTile) { try await provider.load(TileKey(z: 3, x: 4, y: 2)) }
    }

    @Test func aDamagedTileIsUndecodableThroughTerrain() async throws {
        let coordinate = CLLocationCoordinate2D(latitude: 46.1, longitude: 12.25)
        let key = try #require(WebMercator.position(longitude: coordinate.longitude, latitude: coordinate.latitude, zoom: 3, tileSize: 512)).key
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "damaged.pmtiles")
        try PMTilesWriter.write(tiles: [(z: key.z, x: key.x, y: key.y, data: Data([1]))], to: url)
        let terrain = try Terrain(configuration: TerrainConfiguration(archives: [url]))
        await #expect(throws: TerrainError.undecodableTile) { try await terrain.elevation(at: coordinate) }
    }
}
