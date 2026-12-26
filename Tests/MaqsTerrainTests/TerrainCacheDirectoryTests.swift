import Foundation
// Not `@testable`: an app has to reach all of this.
import MaqsTerrain
import Testing

@Suite struct TerrainCacheDirectoryTests {
    @Test func theCacheDirectoryIsInCachesUntilTheAppNamesAnother() {
        var configuration = TerrainConfiguration(archives: [])
        #expect(configuration.cacheDirectory == URL.cachesDirectory.appending(path: "Maqs/terrain-tiles", directoryHint: .isDirectory))
        let other = URL.temporaryDirectory.appending(path: "terrain", directoryHint: .isDirectory)
        configuration.cacheDirectory = other
        #expect(configuration.cacheDirectory == other)
    }
}
