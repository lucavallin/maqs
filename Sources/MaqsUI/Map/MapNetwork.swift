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
            MLNOfflineStorage.shared.setMaximumAmbientCacheSize(UInt(bytes)) { error in
                if let error {
                    // The message may name the cache database's path, so only the domain and code are public.
                    let nsError = error as NSError
                    logger.error("map tile cache size not set: \(nsError.domain, privacy: .public) \(nsError.code, privacy: .public): \(nsError.localizedDescription, privacy: .private)")
                }
            }
        }
        logger.info("map network prepared: the tile gateway answers first")
    }

    /// Empties MapLibre's ambient cache through its own `clearAmbientCache` and returns the error MapLibre reports, if
    /// any. Only after `prepare`: the first use of `MLNOfflineStorage` builds MapLibre's network file source, whose
    /// session is made then, so a use before the gateway is in place would leave the gateway out of every tile request.
    static func clearAmbientCache() async -> (any Error)? {
        await withCheckedContinuation { continuation in
            // MapLibre calls this on the main queue once its database thread has run the deletion.
            MLNOfflineStorage.shared.clearAmbientCache { error in continuation.resume(returning: error) }
        }
    }
}
#endif
