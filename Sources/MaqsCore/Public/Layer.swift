/// A data layer of a region pack, as named in `manifest.json` and `docs/data-format.md`.
///
/// Apps declare the layers they need in ``MaqsConfiguration/layers``; only those are listed in the catalog and downloaded.
///
/// A later version can add a case, also a minor one: give a `switch` over it a `default`.
public enum Layer: String, Codable, Sendable, CaseIterable, Hashable, CodingKeyRepresentable {
    /// Shortbread vector tiles (PMTiles).
    case basemap
    /// Land cover vector tiles, zoom 0–10 (PMTiles): ESA WorldCover with OSM's land use, drawn under the basemap.
    case landcover
    /// Terrarium DEM tiles, zoom 0 to 12, or to 11 where the only source is a 30 m world model (PMTiles).
    case terrain
    /// Optional higher-zoom terrain (PMTiles); the manifest key is `terrain-hd`.
    case terrainHD = "terrain-hd"
    /// Trails: a SQLite file and an overlay tile file.
    case trails
    /// Places: a SQLite file and an overlay tile file.
    case places
    /// Road curvature segments and corners (SQLite).
    case curvature
    /// Administrative areas with their outlines, and the roads in each (SQLite). Releases up to `data-2026-12` have
    /// none; a pack from one of them installs without the layer.
    case boundaries
}
