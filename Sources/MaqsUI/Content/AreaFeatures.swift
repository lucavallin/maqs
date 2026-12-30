import CoreLocation
import Foundation
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif

/// Builds what the `maqs-areas` source needs from the app's areas: their outlines with their colours as GeoJSON, and the
/// colours alone for when nothing else changes. The outlines of a few thousand areas are megabytes, so a change of colours
/// does not touch them.
enum AreaFeatures {
    /// The areas' outlines in the areas' order, which is the order they are drawn in: of two with one id only the last,
    /// and none for an area with nothing to draw.
    static func outlines(of areas: [MapArea]) -> [AreaOutline] {
        GeoJSONInput.lastWins(areas, id: \.id).compactMap(AreaOutline.init)
    }

    /// An area's id as the source has it, twice, and as a filter names it (``AreaEdges/filter``). MapLibre takes an array
    /// in an expression for a call of the operator its first text names, and raises an exception Swift cannot catch when
    /// the rest does not fit: `["at"]`, the filter of an edge that only the area "at" has. No operator starts with
    /// this prefix. MapLibre also compares bytes where Swift takes two spellings of an accent for one id, so there is
    /// one.
    static func key(_ id: MapArea.ID) -> String {
        "area:" + id.precomposedStringWithCanonicalMapping
    }

    /// One `MultiPolygon` feature per outline, with its area's ``key(_:)`` as its `id`, by which MapLibre keeps a state,
    /// and as `maqs_id`, by which a filter finds it. Its look and how large it is are the properties ``AreaPaint`` reads.
    ///
    /// Written as text, not through `JSONSerialization`, which would box every number. The points are on the earth and
    /// so finite, and Swift writes a finite number as JSON does. A colour is one ``MapPalette`` wrote.
    static func geoJSON(_ outlines: [AreaOutline], looks: [MapArea.ID: AreaLook]) -> Data {
        let encoder = JSONEncoder()
        var text = #"{"type":"FeatureCollection","features":["#
        var separator = ""
        for outline in outlines {
            guard let id = try? encoder.encode(key(outline.id)) else { continue }
            let key = String(decoding: id, as: UTF8.self)
            text += separator
            separator = ","
            text += #"{"type":"Feature","id":\#(key),"properties":{"maqs_id":\#(key),"\#(AreaPaint.acrossKey)":\#(outline.across)"#
            for (name, color) in looks[outline.id]?.properties ?? [:] { text += #","\#(name)":"\#(color)""# }
            text += #"},"geometry":{"type":"MultiPolygon","coordinates":["#
            for (index, rings) in outline.polygons.enumerated() {
                text += index == 0 ? "[" : ",["
                for (index, ring) in rings.enumerated() {
                    text += index == 0 ? "[" : ",["
                    append(ring, to: &text)
                    text += "]"
                }
                text += "]"
            }
            text += "]}}"
        }
        text += "]}"
        return Data(text.utf8)
    }

    private static func append(_ ring: [CLLocationCoordinate2D], to text: inout String) {
        var separator = "["
        for point in ring {
            text += separator
            text += point.longitude.description
            text += ","
            text += point.latitude.description
            separator = "],["
        }
        text += "]"
    }

    /// The area drawn on top at `point`, the last one filled there; nil in a hole or beside them all. MapLibre is not
    /// asked: it takes every ring for a polygon of its own, so a tap in a hole would report the area around it.
    static func top(_ outlines: [AreaOutline], at point: CLLocationCoordinate2D) -> MapArea.ID? {
        outlines.last { $0.contains(point) }?.id
    }

    #if canImport(UIKit)
    /// A colour without its opacity, and the opacity.
    private struct Tint {
        var rgb: UInt32
        var alpha: Double
    }

    /// `color` as the light or the dark style shows it, else `fallback`: without a colour, and for one with no sRGB value.
    private static func tint(_ color: Color?, dark: Bool, else fallback: Tint) -> Tint {
        guard let resolved: UIColor = color?.resolved(dark: dark), let rgb: UInt32 = resolved.sRGBValue else { return fallback }
        return Tint(rgb: rgb, alpha: Double(resolved.cgColor.alpha))
    }

    /// The areas' colours for the light or dark style, by area id. The fill is the area's own colour, else `accent`, at the
    /// area's opacity times that of its colour. The edge, where there is one, is its own colour with its own opacity, else
    /// the fill's colour without any. The last area with an id decides here too.
    static func looks(of areas: [MapArea], accent: UInt32, dark: Bool) -> [MapArea.ID: AreaLook] {
        var looks: [MapArea.ID: AreaLook] = [:]
        for area in areas {
            let fill: Tint = tint(area.color, dark: dark, else: Tint(rgb: accent, alpha: 1))
            var look = AreaLook(fill: MapPalette.rgba(fill.rgb, alpha: area.opacity * fill.alpha), edge: nil)
            if let edge: MapArea.Edge = area.edge {
                let line: Tint = tint(edge.color, dark: dark, else: Tint(rgb: fill.rgb, alpha: 1))
                look.edge = MapPalette.rgba(line.rgb, alpha: line.alpha)
            }
            looks[area.id] = look
        }
        return looks
    }
    #endif
}
