import CoreLocation
import SwiftUI

/// An area the app asks the map to fill, for example a municipality in a colour that says something about it.
///
/// The fill lies over the land cover, the hillshade and the water and under the roads, the labels and everything else
/// the app draws. It ends in a hairline of the area's own colour, which keeps neighbours of one colour apart; an ``edge``
/// draws a line of its own along the outline. Where two areas overlap, the later one in ``MaqsMap/areas`` lies on top and
/// a tap reports that one.
///
/// Coordinates are WGS 84. Points with a non-finite or out-of-range value are dropped when the area is drawn. A ring
/// left with fewer than three corners is not drawn: a hole is then filled, and a polygon without its outer ring is left
/// out with its holes. As with a line, two points either side of the 180° meridian are joined the long way round the
/// world: cut an area that crosses it into two polygons. Areas with the same `id` replace each other: the last one
/// wins.
public struct MapArea: Identifiable, Sendable, Equatable {
    /// The app's own identifier for the area.
    public let id: String
    /// The polygons of the area, more than one when it has islands or exclaves. A polygon is its rings, the outer one
    /// first and then its holes; which way round a ring runs does not matter, and one whose last point does not repeat
    /// its first is closed. The polygons of one area must not overlap each other.
    public let polygons: [[[CLLocationCoordinate2D]]]
    /// The colour of the area; nil for the map's accent. A colour with a light and a dark variant follows the style.
    /// Its own opacity multiplies ``opacity``, and one with no sRGB value, such as a pattern, counts as nil.
    public let color: Color?
    /// How strongly the colour covers the map, kept within 0…1. A value that is not finite counts as 0.35, the default.
    /// An area at 0 cannot be seen and still answers a tap.
    public let opacity: Double
    /// The line along the outline; nil for none.
    public let edge: Edge?

    /// Creates an area without an ``edge``.
    ///
    /// - Parameters:
    ///   - id: The app's own identifier.
    ///   - polygons: The polygons, each its rings, the outer one first and then its holes.
    ///   - color: The colour; nil for the map's accent.
    ///   - opacity: How strongly the colour covers the map, kept within 0…1.
    public init(id: String, polygons: [[[CLLocationCoordinate2D]]], color: Color? = nil, opacity: Double = 0.35) {
        self.init(id: id, polygons: polygons, color: color, opacity: opacity, edge: nil)
    }

    /// Creates an area with a line along its outline.
    ///
    /// - Parameters:
    ///   - id: The app's own identifier.
    ///   - polygons: The polygons, each its rings, the outer one first and then its holes.
    ///   - color: The colour; nil for the map's accent.
    ///   - opacity: How strongly the colour covers the map, kept within 0…1. It does not count for the edge.
    ///   - edge: The line along the outline; nil for none.
    public init(
        id: String, polygons: [[[CLLocationCoordinate2D]]], color: Color? = nil, opacity: Double = 0.35, edge: Edge?
    ) {
        self.id = id
        self.polygons = polygons
        self.color = color
        self.opacity = opacity.isFinite ? min(max(opacity, 0), 1) : 0.35
        self.edge = edge
    }

    /// Two areas are equal when their id, colour, opacity and edge are equal and so is every point of every ring, by
    /// latitude and longitude.
    public static func == (lhs: MapArea, rhs: MapArea) -> Bool {
        lhs.color == rhs.color && lhs.opacity == rhs.opacity && lhs.edge == rhs.edge && lhs.hasSameOutline(as: rhs)
    }

    /// Whether `other` has the same id and the same polygons, whatever the two look like.
    func hasSameOutline(as other: MapArea) -> Bool {
        id == other.id && polygons.elementsEqual(other.polygons) { left, right in
            left.elementsEqual(right) { left, right in
                left.elementsEqual(right) { $0.latitude == $1.latitude && $0.longitude == $1.longitude }
            }
        }
    }
}
