import CoreGraphics
import CoreLocation

/// Where the app was last told the moving marker is, in the map view's coordinates.
struct MovingMarkerPoint {
    /// nil when the marker is off the screen or gone, and before the first point.
    private(set) var value: CGPoint?
    /// Whether the next place is news whatever it is.
    private var isToBeRepeated = false

    /// Has the next place told even if it is the same, for a view that is new. An app that last heard of none needs no
    /// second word of that.
    mutating func repeatNext() {
        isToBeRepeated = value != nil
    }

    /// Notes where the marker is, nil for no marker, in a view with these `bounds`; whether that is news to the app.
    mutating func move(to point: CGPoint?, in bounds: CGRect) -> Bool {
        let visible = point.flatMap { point in
            // `contains` leaves out the right and the bottom edge.
            (bounds.minX...bounds.maxX).contains(point.x) && (bounds.minY...bounds.maxY).contains(point.y) ? point : nil
        }
        guard visible != value || isToBeRepeated else { return false }
        value = visible
        isToBeRepeated = false
        return true
    }

    /// Whether two places are less than a point of a flat map apart.
    ///
    /// On a tilted map MapLibre gives a place behind the camera the point it has through the back of the lens, which can
    /// be in the view. What is drawn there is another place, far off.
    static func isSame(_ place: CLLocationCoordinate2D, _ other: CLLocationCoordinate2D, atZoom zoom: Double) -> Bool {
        let degree = 512 * exp2(zoom) / 360
        let east = (place.longitude - other.longitude).remainder(dividingBy: 360) * degree
        let north = (place.latitude - other.latitude) * degree / max(cos(place.latitude * .pi / 180), 0.01)
        return abs(east) < 1 && abs(north) < 1
    }
}
