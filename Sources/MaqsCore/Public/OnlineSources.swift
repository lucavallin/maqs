/// The online tile providers from `config/sources.json`, one list per layer, in priority order.
///
/// Apps hand these to `MaqsUI` and `MaqsTerrain`, which never import `MaqsCore`. `nil` from
/// ``Maqs/onlineSources`` means the app turned online tiles off.
public struct OnlineSources: Sendable, Equatable {
    /// The `sources_version` of the file these came from.
    public let version: Int
    /// Vector basemap providers, preferred first.
    public let basemap: [TileSource]
    /// Terrain (elevation) providers, preferred first.
    public let terrain: [TileSource]
    /// Land cover providers, preferred first; empty in a file from before land cover.
    public let landcover: [TileSource]
}
