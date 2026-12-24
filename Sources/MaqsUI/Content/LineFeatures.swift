import CoreLocation
import Foundation
import os

/// Builds the GeoJSON of the `maqs-lines` source from the app's lines.
enum LineFeatures {
    /// One feature per line with `maqs_id`, `maqs_style` (`solid` or `hidden`), `maqs_active`, `maqs_glow` and
    /// `maqs_casing`, and `maqs_color` and `maqs_width` only when the line has its own, since the style falls back to the
    /// map's where they are missing: a `LineString` for one usable run, a `MultiLineString` for several. `colors` holds
    /// the lines' own colours as the style writes them, resolved for its scheme.
    ///
    /// Duplicate ids keep the last line, bad coordinates are dropped, a run with fewer than two points is dropped, a
    /// line with no run left is skipped, and an unknown `activeID` marks nothing.
    static func geoJSON(_ lines: [MapLine], activeID: String?, colors: [MapLine.ID: String]) -> Data {
        let features: [[String: Any]] = GeoJSONInput.lastWins(lines, id: \.id).compactMap { line in
            let runs = line.segments.compactMap { run -> [[Double]]? in
                let valid = run.filter(\.isOnEarth)
                if valid.count != run.count {
                    logger.debug("dropped \(run.count - valid.count, privacy: .public) bad points from a line")
                }
                return valid.count >= 2 ? valid.map { [$0.longitude, $0.latitude] } : nil
            }
            guard let first = runs.first else {
                logger.debug("skipped a line with fewer than two usable points")
                return nil
            }
            let geometry: [String: Any] = runs.count == 1
                ? ["type": "LineString", "coordinates": first]
                : ["type": "MultiLineString", "coordinates": runs]
            var properties: [String: Any] = [
                "maqs_id": line.id,
                "maqs_style": line.style == .solid ? "solid" : "hidden",
                "maqs_active": line.id == activeID,
                "maqs_glow": line.glows,
                "maqs_casing": line.hasCasing,
            ]
            properties["maqs_color"] = colors[line.id]
            properties["maqs_width"] = line.width
            return ["type": "Feature", "geometry": geometry, "properties": properties]
        }
        return GeoJSONInput.featureCollection(features)
    }

    #if canImport(UIKit)
    /// The lines' own colours for the light or dark style, by line id. The last line with an id decides here too, so one
    /// without a colour takes back the colour of an earlier one.
    static func colors(of lines: [MapLine], dark: Bool) -> [MapLine.ID: String] {
        var colors: [MapLine.ID: String] = [:]
        for line in lines { colors[line.id] = line.color?.hex(dark: dark) }
        return colors
    }
    #endif
}
