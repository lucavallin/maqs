import CoreLocation

/// The outline of an area: its land, cut off at the sea shore.
public struct AreaOutline: Sendable, Equatable {
    /// The area's polygons, more than one when it has islands or exclaves. A polygon is its rings, the outer one first
    /// and then its holes. A ring is closed: its last point repeats its first.
    public let polygons: [[[CLLocationCoordinate2D]]]

    /// Compares every point; `CLLocationCoordinate2D` is not `Equatable`, so its two numbers are compared here.
    public static func == (a: AreaOutline, b: AreaOutline) -> Bool {
        a.polygons.elementsEqual(b.polygons) { polygonA, polygonB in
            polygonA.elementsEqual(polygonB) { ringA, ringB in
                ringA.elementsEqual(ringB) { $0.latitude == $1.latitude && $0.longitude == $1.longitude }
            }
        }
    }
}
