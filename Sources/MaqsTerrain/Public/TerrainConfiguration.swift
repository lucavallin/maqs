import Foundation

/// Everything an app tells ``Terrain`` once, when it creates it.
public struct TerrainConfiguration: Sendable {
    /// Installed terrarium PMTiles archives. Where several cover a position, the one with the highest zoom wins.
    public var archives: [URL]
    /// The online elevation source used where no archive has a tile, or `nil` for offline-only.
    public var online: OnlineTerrainSource?
    /// An app-identifying `User-Agent` prefix such as `"MyApp/1.2 (iOS)"`. The package appends its own token.
    /// Free tile providers block generic agents, so ``Terrain/init(configuration:)`` throws
    /// ``TerrainError/invalidConfiguration(_:)`` when ``online`` is set and this is empty or only whitespace.
    public var userAgent: String
    /// The most bytes of decoded tiles kept in memory. Defaults to 64 MiB.
    ///
    /// A call reads its tiles in batches of about this size and samples each batch before reading the next, so while it
    /// runs it holds the cache and one batch: about twice this value, or the cache and one sight line's (one bearing's)
    /// tiles when those are more, because a look or a panorama reads a line whole. That bound counts tiles only; a call's
    /// cost per position is in ``Terrain/elevations(at:)`` and ``Terrain/grid(_:columns:rows:)``. The cache is emptied
    /// when the system reports memory pressure, and the next calls read their tiles again.
    public var memoryCacheBytes: Int = 64 << 20
    /// The size of the on-disk HTTP cache for online tiles. Defaults to 64 MiB.
    ///
    /// URLSession stores a response on disk only when it is at most about 5 % of the disk capacity (Apple documents
    /// this for `URLSessionDataDelegate`'s `urlSession(_:dataTask:willCacheResponse:completionHandler:)`; ADR 0015
    /// records it), so the default keeps tiles of up to about 3 MB. Keep this value well above 20 times the largest
    /// tile the source serves.
    public var diskCacheBytes: Int = 64 << 20
    /// The directory of the on-disk HTTP cache for online tiles, `Maqs/terrain-tiles` in the user's Caches directory
    /// unless you say otherwise.
    ///
    /// Give each ``Terrain`` that lives at the same time a directory of its own, such as each test of an app. An app
    /// keeps it in Caches: elsewhere the tiles, which show roughly where online calls looked, would go into the device's
    /// backups. ``Terrain/clearTileCaches()`` empties the directory it is given here and no other, so an app that changes
    /// it deletes the old one itself.
    public var cacheDirectory = URL.cachesDirectory.appending(path: "Maqs/terrain-tiles", directoryHint: .isDirectory)

    /// Test seam: a stub `URLProtocol` is injected through `protocolClasses`. The configuration is copied, never mutated.
    var urlSessionConfiguration: URLSessionConfiguration = .default
    /// Test seam: the clock used for the 429 cool-down.
    var now: @Sendable () -> ContinuousClock.Instant = { .now }

    /// Creates a configuration with the values most apps set; every other field has a default.
    public init(archives: [URL], online: OnlineTerrainSource? = nil, userAgent: String = "") {
        self.archives = archives
        self.online = online
        self.userAgent = userAgent
    }

    /// The full `User-Agent` header value: the app's string followed by the package token.
    var fullUserAgent: String { "\(userAgent) Maqs/\(TerrainVersion.string)" }
}
