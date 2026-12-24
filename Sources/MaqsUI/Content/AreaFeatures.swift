import CoreLocation
import Foundation
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif

/// Builds what the `maqs-areas` source and layer need from the app's areas: their outlines as GeoJSON, and their
/// colours as one expression beside it. The outlines of a few thousand areas are megabytes and the colours a few
/// kilobytes, so a change of colours does not touch the outlines.
enum AreaFeatures {
    /// The areas' outlines in the areas' order, which is the order they are drawn in: of two with one id only the last,
    /// and none for an area with nothing to draw.
    static func outlines(of areas: [MapArea]) -> [AreaOutline] {
        GeoJSONInput.lastWins(areas, id: \.id).compactMap(AreaOutline.init)
    }

    /// An area's id as the source's `maqs_id` and the labels of ``fillColor(_:)`` carry it. MapLibre takes an array in
    /// an expression for a call of the operator its first text names, and raises an exception Swift cannot catch when
    /// the rest does not fit: `["at"]`, the labels of a colour that only the area "at" has. No operator starts with
    /// this prefix. MapLibre also compares bytes where Swift takes two spellings of an accent for one id, so there is
    /// one.
    static func key(_ id: MapArea.ID) -> String {
        "area:" + id.precomposedStringWithCanonicalMapping
    }

    /// One `MultiPolygon` feature per outline with its area's ``key(_:)`` as `maqs_id`.
    ///
    /// Written as text, not through `JSONSerialization`, which would box every number. The points are on the earth and
    /// so finite, and Swift writes a finite number as JSON does.
    static func geoJSON(_ outlines: [AreaOutline]) -> Data {
        let encoder = JSONEncoder()
        var text = #"{"type":"FeatureCollection","features":["#
        var next = #"{"type":"Feature","properties":{"maqs_id":"#
        for outline in outlines {
            guard let id = try? encoder.encode(key(outline.id)) else { continue }
            text += next
            next = #",{"type":"Feature","properties":{"maqs_id":"#
            text += String(decoding: id, as: UTF8.self)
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

    /// The layer's `fill-color` for areas with these colours, by area id: a `match` on `maqs_id` with one branch per
    /// colour, or a constant when there are none, because a `match` needs a branch.
    static func fillColor(_ colors: [MapArea.ID: String]) -> Any {
        guard !colors.isEmpty else { return StyleAssembler.transparent }
        var expression: [Any] = ["match", ["get", "maqs_id"]]
        let areas = Dictionary(grouping: colors.keys) { colors[$0] ?? "" }
        for (color, ids) in areas.sorted(by: { $0.key < $1.key }) {
            expression += [ids.map(key).sorted(), color]
        }
        return expression + [StyleAssembler.transparent]
    }

    #if canImport(UIKit)
    /// The areas' colours for the light or dark style, by area id: the area's own, else `accent`, at the area's opacity
    /// times that of its colour. The last area with an id decides here too.
    static func colors(of areas: [MapArea], accent: UInt32, dark: Bool) -> [MapArea.ID: String] {
        var colors: [MapArea.ID: String] = [:]
        for area in areas {
            let color = area.color?.resolved(dark: dark)
            if let color, let own = color.sRGBValue {
                colors[area.id] = MapPalette.rgba(own, alpha: area.opacity * color.cgColor.alpha)
            } else {
                colors[area.id] = MapPalette.rgba(accent, alpha: area.opacity)
            }
        }
        return colors
    }
    #endif
}
