import CoreLocation
import os

/// A ``MapArea``'s outline as the map draws it, with the box around it. Made once when an app sets its areas: the
/// source's data comes from it and every tap is looked up in it, so the points are checked, and a bad one logged, only
/// once.
struct AreaOutline: Sendable {
    let id: MapArea.ID
    /// The polygons with at least their outer ring, which comes first. Every ring is closed.
    let polygons: [[[CLLocationCoordinate2D]]]
    private let longitudes: ClosedRange<Double>
    private let latitudes: ClosedRange<Double>

    /// Bad points are dropped. A ring is closed when it is not, and dropped with fewer than three corners; without its
    /// outer ring a polygon goes whole, because its holes would then be filled. Nil with no polygon left.
    init?(_ area: MapArea) {
        polygons = area.polygons.compactMap(Self.usableRings)
        let points = polygons.joined().joined()
        guard let first = points.first else {
            logger.debug("skipped an area without a usable polygon")
            return nil
        }
        var (west, east, south, north) = (first.longitude, first.longitude, first.latitude, first.latitude)
        for point in points {
            west = min(west, point.longitude)
            east = max(east, point.longitude)
            south = min(south, point.latitude)
            north = max(north, point.latitude)
        }
        (id, longitudes, latitudes) = (area.id, west...east, south...north)
    }

    private static func usableRings(_ polygon: [[CLLocationCoordinate2D]]) -> [[CLLocationCoordinate2D]]? {
        guard let outer = polygon.first.flatMap(usableRing) else { return nil }
        return [outer] + polygon.dropFirst().compactMap(usableRing)
    }

    /// The ring closed and without its bad points, the app's own array when there is nothing to change; nil with fewer
    /// than three corners.
    private static func usableRing(_ ring: [CLLocationCoordinate2D]) -> [CLLocationCoordinate2D]? {
        var points = ring
        if !ring.allSatisfy(\.isOnEarth) {
            points.removeAll { !$0.isOnEarth }
            logger.debug("dropped \(ring.count - points.count, privacy: .public) bad points from an area")
        }
        if let first = points.first, let last = points.last,
           first.latitude != last.latitude || first.longitude != last.longitude {
            points.append(first)
        }
        return points.count >= 4 ? points : nil
    }

    // MARK: Taps

    /// Whether the area is filled at `point`: inside one of its polygons and not in a hole.
    func contains(_ point: CLLocationCoordinate2D) -> Bool {
        guard longitudes.contains(point.longitude), latitudes.contains(point.latitude) else { return false }
        return polygons.contains { rings in
            rings.reduce(false) { $0 != Self.crosses($1, eastOf: point) }
        }
    }

    /// Whether the closed `ring` crosses the parallel of `point` an odd number of times east of it, as it does around a
    /// point inside. An edge is straight on the map, so between its ends latitudes are compared in Web Mercator.
    private static func crosses(_ ring: [CLLocationCoordinate2D], eastOf point: CLLocationCoordinate2D) -> Bool {
        func mercator(_ latitude: Double) -> Double { asinh(tan(latitude * .pi / 180)) }
        var isInside = false
        for (from, to) in zip(ring, ring.dropFirst())
        where (from.latitude > point.latitude) != (to.latitude > point.latitude) {
            let start = mercator(from.latitude)
            let share = (mercator(point.latitude) - start) / (mercator(to.latitude) - start)
            if point.longitude < from.longitude + share * (to.longitude - from.longitude) { isInside.toggle() }
        }
        return isInside
    }
}
