import CoreLocation

/// The point-in-outline test of ``Areas/areas(containing:)``.
///
/// It is an even-odd test over all rings together, so it needs no strictly valid polygon: rounding to six decimals
/// makes a ring of a few areas touch or cross itself at a narrow tip (`docs/data-format.md`).
///
/// Neighbours store the same points along their common border, and a position on it must be in one of them, not in
/// both or none. Two things see to that:
/// - The rule is half-open. An edge holds its southern end and not its northern one, and a position on an edge is east
///   of it. So a position on a border is in the area to the east, or to the north where the border runs east to west.
/// - The arithmetic is exact. The position is rounded to the outlines' own six decimals (about 0.1 m), and an edge is
///   compared in whole millionths of a degree. Both neighbours therefore get the same answer for the same edge,
///   whichever way they draw it. In floating point the two directions can round differently, and then a position on
///   a slanted border is in both areas or in none.
enum PolygonContains {
    private static let scale = 1_000_000.0

    /// Whether `position` is in the area that `polygons` outline, each polygon a list of closed rings.
    ///
    /// `position` must be a real one (``Geodesy/isValid(_:)``).
    static func contains(_ position: CLLocationCoordinate2D, in polygons: [[[CLLocationCoordinate2D]]]) -> Bool {
        let x = millionths(position.longitude)
        let y = millionths(position.latitude)
        // The same division as the decoder's, so equal millionths are equal numbers.
        let latitude = Double(y) / scale
        var isInside = false
        for polygon in polygons {
            for ring in polygon {
                guard var a = ring.first else { continue }
                for b in ring.dropFirst() {
                    if (a.latitude > latitude) != (b.latitude > latitude), isWest(x, y, ofEdgeFrom: a, to: b) {
                        isInside.toggle()
                    }
                    a = b
                }
            }
        }
        return isInside
    }

    /// Whether the point is west of the edge, which passes its latitude; false when it is on the edge.
    ///
    /// No product reaches 2^57: a longitude difference is at most 3.6e8 and a latitude difference 1.8e8.
    private static func isWest(
        _ x: Int64, _ y: Int64, ofEdgeFrom a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D
    ) -> Bool {
        let (south, north) = a.latitude < b.latitude ? (a, b) : (b, a)
        let southX = millionths(south.longitude)
        let southY = millionths(south.latitude)
        return (x - southX) * (millionths(north.latitude) - southY) < (y - southY) * (millionths(north.longitude) - southX)
    }

    private static func millionths(_ degrees: Double) -> Int64 {
        Int64((degrees * scale).rounded())
    }
}
