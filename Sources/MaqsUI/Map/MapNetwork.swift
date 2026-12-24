#if canImport(MapLibre)
import Foundation
internal import MapLibre
import os

/// MapLibre's network set-up, done once per process before the first map view exists.
///
/// MapLibre builds its session when the first `MLNMapView` is created, even one that never loads a tile, and never
/// reads its configuration again. So the gateway goes first in `protocolClasses` of the configuration MapLibre already
/// has, changed in place and never replaced: appended, or added after the first view, it is never asked.
@MainActor enum MapNetwork {
    private static var prepared = false
    /// The size of MapLibre's tile cache: MapLibre's own until an app gives another.
    private static var cacheBytes = 50 * 1_024 * 1_024

    /// Puts the gateway in front of MapLibre's session, sets MapLibre's own `User-Agent` and, when given, the size of
    /// its tile cache. Only the first call does anything.
    static func prepare(userAgent: String, ambientCacheBytes: Int?) {
        guard !prepared else { return }
        prepared = true
        let configuration: URLSessionConfiguration = MLNNetworkConfiguration.sharedManager.sessionConfiguration
        configuration.protocolClasses = [TileGateway.self] + (configuration.protocolClasses ?? [])
        // MapLibre adds this header to each request itself; the gateway sets the same string on what it forwards.
        var headers = configuration.httpAdditionalHeaders ?? [:]
        headers["User-Agent"] = userAgent
        configuration.httpAdditionalHeaders = headers
        if let bytes = ambientCacheBytes, bytes < 0 {
            logger.error("map tile cache size \(bytes, privacy: .public) is negative: MapLibre's default is kept")
        } else if let bytes = ambientCacheBytes {
            cacheBytes = bytes
            setCacheSize(bytes)
        }
        logger.info("map network prepared: the tile gateway answers first")
    }

    /// Empties MapLibre's ambient cache through its own `clearAmbientCache` and returns the error MapLibre reports, if
    /// any. Only after `prepare`: the first use of `MLNOfflineStorage` builds MapLibre's network file source, whose
    /// session is made then, so a use before the gateway is in place would leave the gateway out of every tile request.
    ///
    /// MapLibre counts the bytes it keeps, and `clearAmbientCache` deletes without counting: once a full cache was
    /// cleared, MapLibre would find no room for a single tile until the app starts again. So limits of 0 come first,
    /// which delete and count. One of them deletes only a part of a large cache, about the square root of twice its
    /// batches of fifty entries, so 100 do for 250,000 entries, and those that find nothing left cost next to nothing.
    static func clearAmbientCache() async -> (any Error)? {
        for _ in 0..<100 { setCacheSize(0) }
        let error = await withCheckedContinuation { continuation in
            // MapLibre's database thread does all this in order, and calls this on the main queue after the deletion.
            MLNOfflineStorage.shared.clearAmbientCache { error in continuation.resume(returning: error) }
        }
        setCacheSize(cacheBytes)
        return error
    }

    /// Has MapLibre's database thread set the size and delete what is over it. MapLibre logs an error itself.
    ///
    /// The call goes to the method directly because Swift, from the header, asks for a completion, and MapLibre takes
    /// nil too (`MLNOfflineStorage.mm`, `ios-v7.1.0`). With one, its database thread waits for the main thread. When
    /// the app enters the background MapLibre makes the main thread wait for that thread, and both would for good.
    private static func setCacheSize(_ bytes: Int) {
        typealias SetSize = @convention(c) (
            MLNOfflineStorage, Selector, UInt, (@convention(block) (NSError?) -> Void)?
        ) -> Void
        let storage = MLNOfflineStorage.shared
        let selector = #selector(MLNOfflineStorage.setMaximumAmbientCacheSize(_:withCompletionHandler:))
        unsafeBitCast(storage.method(for: selector), to: SetSize.self)(storage, selector, UInt(bytes), nil)
    }
}
#endif
