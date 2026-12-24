import Foundation
import os

/// What MapLibre's snapshotter is given for a still picture, one after the other.
struct SnapshotStyle {
    /// Only where the letters and the icons are, for the file the snapshotter starts from.
    ///
    /// MapLibre draws while it still reads a style, and reads the letters' address last. A tile with a label that comes
    /// before it asks for the letters at no address, the request fails and with it the picture. MapLibre keeps the
    /// address of the style before, so with this one read first, it is there from the first tile.
    let start: Data
    /// The style of the picture, set once `start` has been read.
    let full: String
}

extension StyleAssembler {
    /// The assembled `style` as a still picture draws it: with `areas`, `lines` and `markers`, the GeoJSON a map sets
    /// on its content sources once the style has loaded, already in them, with `areaColor` as the colour of its areas'
    /// layer, and with tile and glyph URLs the gateway knows for a picture's (``SnapshotTiles``). The layers, and so
    /// the looks, are the map's. The sources' credits are left out: MapLibre reads each as HTML, with WebKit on the
    /// main thread, for a line of its own that no picture shows.
    static func snapshot(
        _ style: String, areas: Data, areaColor: Any, lines: Data, markers: Data
    ) throws(MapError) -> SnapshotStyle {
        do {
            guard var style = try JSONSerialization.jsonObject(with: Data(style.utf8)) as? [String: Any],
                  var sources = style["sources"] as? [String: Any]
            else { throw MapError.snapshotFailed }
            for (id, geoJSON) in [("maqs-areas", areas), ("maqs-lines", lines), ("maqs-markers", markers)] {
                guard var source = sources[id] as? [String: Any] else { continue }
                source["data"] = try JSONSerialization.jsonObject(with: geoJSON)
                sources[id] = source
            }
            style["layers"] = (style["layers"] as? [[String: Any]])?.map { layer in
                guard layer["id"] as? String == "maqs-areas" else { return layer }
                return layer.merging(["paint": ["fill-color": areaColor]]) { _, new in new }
            }
            for id in ["basemap", "terrain", "landcover"] {
                guard var source = sources[id] as? [String: Any], let tiles = source["tiles"] as? [String] else { continue }
                source["tiles"] = tiles.map { $0 + SnapshotTiles.mark }
                sources[id] = source
            }
            style["sources"] = sources.mapValues { source in
                guard var source = source as? [String: Any] else { return source }
                source["attribution"] = nil
                return source
            }
            style["glyphs"] = SnapshotGlyphs.template
            var start: [String: Any] = ["version": 8, "sources": [String: Any](), "layers": [Any]()]
            for key in ["glyphs", "sprite"] { start[key] = style[key] }
            let full = try JSONSerialization.data(withJSONObject: style, options: [.withoutEscapingSlashes])
            return SnapshotStyle(
                start: try JSONSerialization.data(withJSONObject: start, options: [.withoutEscapingSlashes]),
                full: String(decoding: full, as: UTF8.self))
        } catch {
            logger.error("map snapshot style not built")
            throw .snapshotFailed
        }
    }
}
