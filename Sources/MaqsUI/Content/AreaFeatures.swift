import CoreLocation
import Foundation
import os
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif

/// Builds what the `maqs-areas` source and layer need from the app's areas: their outlines as GeoJSON, and their colours
/// as one expression beside it. The outlines of a few thousand areas are megabytes and the colours a few kilobytes, so a
/// change of colours does not touch the outlines.
enum AreaFeatures {
    /// One `MultiPolygon` feature per area with its `maqs_id`, in the areas' order, which is the order they are drawn in.
    ///
    /// Duplicate ids keep the last area and bad coordinates are dropped. A ring is closed when it is not, and dropped with
    /// fewer than three corners; without its outer ring a polygon goes whole, because its holes would then be filled. An
    /// area with no polygon left is skipped.
    ///
    /// Written as text, not through `JSONSerialization`, which would box every number. The points are on the earth and so
    /// finite, and Swift writes a finite number as JSON does.
    static func geoJSON(_ areas: [MapArea]) -> Data {
        let encoder = JSONEncoder()
        var text = #"{"type":"FeatureCollection","features":["#
        var next = #"{"type":"Feature","properties":{"maqs_id":"#
        for area in GeoJSONInput.lastWins(areas, id: \.id) {
            let polygons = area.polygons.compactMap(usableRings)
            guard !polygons.isEmpty, let id = try? encoder.encode(area.id) else {
                logger.debug("skipped an area without a usable polygon")
                continue
            }
            text += next
            next = #",{"type":"Feature","properties":{"maqs_id":"#
            text += String(decoding: id, as: UTF8.self)
            text += #"},"geometry":{"type":"MultiPolygon","coordinates":["#
            for (index, rings) in polygons.enumerated() {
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

    private static func usableRings(_ polygon: [[CLLocationCoordinate2D]]) -> [[CLLocationCoordinate2D]]? {
        guard let outer = polygon.first.flatMap(usableRing) else { return nil }
        return [outer] + polygon.dropFirst().compactMap(usableRing)
    }

    /// The ring closed and without its bad points; nil with fewer than three corners.
    private static func usableRing(_ ring: [CLLocationCoordinate2D]) -> [CLLocationCoordinate2D]? {
        var points = ring.filter(\.isOnEarth)
        if points.count != ring.count {
            logger.debug("dropped \(ring.count - points.count, privacy: .public) bad points from an area")
        }
        if let first = points.first, let last = points.last,
           first.latitude != last.latitude || first.longitude != last.longitude {
            points.append(first)
        }
        return points.count >= 4 ? points : nil
    }

    /// The area drawn on top at `point`, the last one it lies in; nil in a hole or beside them all. MapLibre is not asked: it
    /// takes every ring for a polygon of its own, so a tap in a hole would report the area around it.
    ///
    /// Walks every outline: a few milliseconds for a country's municipalities, once per tap.
    static func top(_ areas: [MapArea], at point: CLLocationCoordinate2D) -> MapArea.ID? {
        GeoJSONInput.lastWins(areas, id: \.id).last { area in
            area.polygons.contains { polygon in
                (usableRings(polygon) ?? []).reduce(false) { $0 != crosses($1, eastOf: point) }
            }
        }?.id
    }

    /// Whether the closed `ring` crosses the parallel of `point` an odd number of times east of it: once for a point inside.
    /// An edge is straight on the map, so between its ends latitudes are compared in Web Mercator.
    private static func crosses(_ ring: [CLLocationCoordinate2D], eastOf point: CLLocationCoordinate2D) -> Bool {
        func mercator(_ latitude: Double) -> Double { asinh(tan(latitude * .pi / 180)) }
        var isInside = false
        for (from, to) in zip(ring, ring.dropFirst()) where (from.latitude > point.latitude) != (to.latitude > point.latitude) {
            let start = mercator(from.latitude)
            let share = (mercator(point.latitude) - start) / (mercator(to.latitude) - start)
            if point.longitude < from.longitude + share * (to.longitude - from.longitude) { isInside.toggle() }
        }
        return isInside
    }

    /// The layer's `fill-color` for areas with these colours, by area id: a `match` on `maqs_id` with one branch per colour,
    /// or a constant when there are none, because a `match` needs a branch.
    static func fillColor(_ colors: [MapArea.ID: String]) -> Any {
        guard !colors.isEmpty else { return StyleAssembler.transparent }
        var expression: [Any] = ["match", ["get", "maqs_id"]]
        for (color, areas) in Dictionary(grouping: colors.keys, by: { colors[$0] ?? "" }).sorted(by: { $0.key < $1.key }) {
            expression += [areas.sorted(), color]
        }
        return expression + [StyleAssembler.transparent]
    }

    #if canImport(UIKit)
    /// The areas' colours for the light or dark style, by area id: the area's own, else `accent`, at the area's opacity times
    /// that of its colour. The last area with an id decides here too.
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
