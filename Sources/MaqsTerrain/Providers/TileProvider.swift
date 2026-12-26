/// The outcome of loading one tile. Online failures are values; local read errors are thrown instead.
enum TileLoad: Sendable {
    case tile(ElevationTile)
    case missing(MissingReason)
}

/// A source of elevation tiles: an installed archive or an online service.
/// The synchronous requirements are plain reads, or a directory lookup that may read the file, and none touches an
/// actor's state, so an actor can satisfy them with `nonisolated` members.
protocol TileProvider: Sendable {
    /// Zoom levels the provider can serve.
    var zoomRange: ClosedRange<Int> { get }
    /// The pixel size of its tiles; positions are computed with it.
    var tileSize: Int { get }
    var isOnline: Bool { get }
    /// Whether the provider has this tile. Local: a directory lookup; online: the zoom is in range.
    func covers(_ key: TileKey) throws -> Bool
    func load(_ key: TileKey) async throws -> TileLoad
    /// The same for a call with `pass`: nothing is written to disk once that has ended. Only an online provider writes
    /// anything.
    func load(_ key: TileKey, pass: CachePass) async throws -> TileLoad
}

extension TileProvider {
    func load(_ key: TileKey, pass: CachePass) async throws -> TileLoad { try await load(key) }
}
