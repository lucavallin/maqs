import CoreLocation
import Testing
@testable import MaqsTerrain

@Suite struct TileCacheTests {
    private func megabyteTile() throws -> ElevationTile {
        try ElevationTile(size: 512, elevations: [Float](repeating: 1, count: 512 * 512))
    }

    private func source(_ index: Int) -> SourceTile {
        SourceTile(provider: 0, key: TileKey(z: 12, x: index, y: 0))
    }

    @Test func theByteBoundHoldsUnderASweep() throws {
        let cache = TileCache(byteLimit: 10 << 20)
        let tile = try megabyteTile()
        for index in 0..<100 {
            cache.insert(tile, for: source(index))
            #expect(cache.byteCount <= 10 << 20)
        }
        #expect(cache.byteCount == 10 << 20)
    }

    @Test func leastRecentlyUsedGoesFirst() throws {
        let cache = TileCache(byteLimit: 3 << 20)
        let tile = try megabyteTile()
        let (a, b, c, d) = (source(0), source(1), source(2), source(3))
        cache.insert(tile, for: a)
        cache.insert(tile, for: b)
        cache.insert(tile, for: c)
        #expect(cache.tile(for: a) != nil)
        cache.insert(tile, for: d)
        #expect(cache.tile(for: b) == nil)
        #expect(cache.tile(for: a) != nil)
        #expect(cache.tile(for: c) != nil)
        #expect(cache.tile(for: d) != nil)
    }

    @Test func aTileLargerThanTheLimitIsNotKept() throws {
        let cache = TileCache(byteLimit: 1 << 19)
        cache.insert(try megabyteTile(), for: source(0))
        #expect(cache.tile(for: source(0)) == nil)
        #expect(cache.byteCount == 0)
    }

    /// No API raises a real memory-pressure event; the handler runs `dropCachedTiles()`, so the test calls it.
    @Test func aMemoryPressurePurgeEmptiesATerrainsCacheAndTheNextCallReadsAgain() async throws {
        let provider = SyntheticTerrain(tileSize: 256, zoomRange: 0...12) { longitude, latitude in longitude + latitude }
        let terrain = Terrain(providers: [provider], memoryCacheBytes: 64 << 20)
        let point = CLLocationCoordinate2D(latitude: 46.1, longitude: 12.25)
        let first = try await terrain.elevation(at: point)
        #expect(await terrain.cachedBytes > 0)
        await terrain.dropCachedTiles()
        #expect(await terrain.cachedBytes == 0)
        #expect(try await terrain.elevation(at: point) == first)
        #expect(provider.loads.count == 2)
    }

    /// The pressure handler holds the terrain weakly; a strong capture would keep every terrain and its cache alive.
    @Test func aTerrainIsReleasedWhileItWatchesMemoryPressure() {
        var terrain: Terrain? = Terrain(providers: [], memoryCacheBytes: 1 << 20)
        weak let released = terrain
        terrain = nil
        #expect(released == nil)
    }
}
