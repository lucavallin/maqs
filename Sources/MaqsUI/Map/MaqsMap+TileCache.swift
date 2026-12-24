#if canImport(MapLibre)
import Foundation
import os

extension MaqsMap {
    /// Erases MapLibre's tile cache on disk: the tiles every map of the process kept from earlier viewing, online ones
    /// and those an installed region answered alike, which show the areas the maps showed. Installed packs stay; they
    /// are `Maqs`'s to remove. MapLibre deletes the cached tiles and other resources through its own
    /// `clearAmbientCache` and returns its database's freed pages to the file system.
    ///
    /// The cache is the process's, shared by every map, and ``MapConfiguration/ambientCacheBytes`` sizes it. Clearing
    /// it is a method of a map because MapLibre's storage may be touched only once the first `MaqsMap` has put the tile
    /// gateway in front of MapLibre's network. The call can be repeated. MapLibre runs the deletion on its database
    /// thread, which it pauses while the app is in the background, so a call made then, or running when it
    /// goes there, finishes once the app is back in the foreground. Tiles a map is drawing stay in its memory, and with
    /// no network, outside installed regions, a map then shows only what it loads again. Tiles a map loads afterwards
    /// are cached as before; one that arrives while the cache is cleared is drawn but not kept. While a large cache is
    /// cleared, tiles a map asks for wait for it.
    ///
    /// - Throws: ``MapError/tileCacheNotCleared`` when MapLibre reports that the deletion failed; its error is logged.
    public func clearTileCache() async throws(MapError) {
        if let error = await seams.clearTileCache() {
            // MapLibre's message may name the cache database's path, so only the domain and code are public.
            let nsError = error as NSError
            logger.error("map tile cache not cleared: \(nsError.domain, privacy: .public) \(nsError.code, privacy: .public): \(nsError.localizedDescription, privacy: .private)")
            throw .tileCacheNotCleared
        }
        logger.info("map tile cache cleared")
    }
}
#endif
