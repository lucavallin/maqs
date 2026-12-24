import Foundation
import os

extension StyleAssembler {
    /// The assembled `style` as a still picture draws it: with `lines` and `markers`, the GeoJSON a map sets on its two
    /// content sources once the style has loaded, already in them, and with tile and glyph URLs the gateway knows for a
    /// picture's (``SnapshotTiles``). The layers, and so the looks, are the map's.
    static func snapshot(_ style: String, lines: Data, markers: Data) throws(MapError) -> Data {
        do {
            guard var style = try JSONSerialization.jsonObject(with: Data(style.utf8)) as? [String: Any],
                  var sources = style["sources"] as? [String: Any]
            else { throw MapError.snapshotFailed }
            for (id, geoJSON) in [("maqs-lines", lines), ("maqs-markers", markers)] {
                guard var source = sources[id] as? [String: Any] else { continue }
                source["data"] = try JSONSerialization.jsonObject(with: geoJSON)
                sources[id] = source
            }
            for id in ["basemap", "terrain", "landcover"] {
                guard var source = sources[id] as? [String: Any], let tiles = source["tiles"] as? [String] else { continue }
                source["tiles"] = tiles.map { $0 + SnapshotTiles.mark }
                sources[id] = source
            }
            style["sources"] = sources
            style["glyphs"] = SnapshotGlyphs.template
            return try JSONSerialization.data(withJSONObject: style, options: [.withoutEscapingSlashes])
        } catch {
            logger.error("map snapshot style not built")
            throw .snapshotFailed
        }
    }
}
