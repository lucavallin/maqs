import CoreLocation

/// When the unranked markers may lie in another order than the app's, so that MapLibre has to put them right.
///
/// MapLibre sorts them by `symbol-sort-key` across the tiles it prepares for one frame, and draws a tile that comes later
/// over those it has, whatever the keys. So the order can only be off once a tile has come, new or from MapLibre's own
/// cache: after the view covers a tile it did not, or after new markers. Having it put right prepares every marker again,
/// too much to do for each fix or turn of the compass while the map follows the location.
struct MarkerOrder {
    /// How long a tile of markers, which is cut on the device, is given to come on a map that never becomes idle.
    static let tileTime: Duration = .milliseconds(500)

    /// The tiles the view covered last; nil where that is not known.
    private var covered: Set<MarkerTile>? = []
    /// Whether tiles may have come since the map was last idle.
    private var mayBeOff = false
    /// When the first and the last of the tiles were asked for that no repair during a move has seen; nil for none.
    private var asked: (first: ContinuousClock.Instant, last: ContinuousClock.Instant)?

    /// The view covers `tiles` now. Where they are not known, nil, any move may have brought one; without a move, `moved`
    /// says, none has come, or an idle map would put the order right again and again.
    mutating func covers(_ tiles: Set<MarkerTile>?, moved: Bool, at now: ContinuousClock.Instant) {
        let isNew = switch (tiles, covered) {
        case (nil, nil): moved
        case (let tiles?, let covered?): !tiles.isSubset(of: covered)
        default: true
        }
        covered = tiles
        if isNew { tilesWillCome(at: now) }
    }

    /// The markers changed, so all their tiles come again; or the view covers a new one.
    mutating func tilesWillCome(at now: ContinuousClock.Instant) {
        mayBeOff = true
        asked = (asked?.first ?? now, now)
    }

    /// Whether to put the order right now that the map is idle, with every tile there.
    mutating func becameIdle() -> Bool {
        defer { (mayBeOff, asked) = (false, nil) }
        return mayBeOff
    }

    /// Whether to put the order right now that a move of the camera has ended. A map that follows the location may never
    /// become idle, so this does not wait for that, but does not count as it either: a tile may take longer.
    mutating func moveEnded(at now: ContinuousClock.Instant) -> Bool {
        guard let asked, now - asked.first >= Self.tileTime else { return false }
        self.asked = now - asked.last >= Self.tileTime ? nil : (asked.last, asked.last)
        return true
    }

    /// Whether to put the order right now, on a map that is neither idle nor ends a move because something else keeps it
    /// drawing. This is asked many times a second, so it waits for the last tile and says yes once for all of them.
    mutating func tilesCame(at now: ContinuousClock.Instant) -> Bool {
        guard let asked, now - asked.last >= Self.tileTime else { return false }
        self.asked = nil
        return true
    }

    /// Whether `markers` lie in more than one of the tiles the view covers at `zoom`. In a single tile the keys order
    /// them. Where the tiles are not known, two markers will do: far out, a tile can also lie beside itself.
    func isAtStake(for markers: [CLLocationCoordinate2D], zoom: Double) -> Bool {
        guard let covered else { return markers.count > 1 }
        var tiles: Set<MarkerTile> = []
        return markers.contains { marker in
            let tile = MarkerTile(containing: marker, zoom: zoom)
            if covered.contains(tile) { tiles.insert(tile) }
            return tiles.count > 1
        }
    }
}

/// A tile of the markers' source, as MapLibre cuts it: 512 points wide at a whole zoom.
struct MarkerTile: Hashable {
    /// The zoom of a GeoJSON source's smallest tiles. Beyond it MapLibre cuts the same tiles again for each zoom.
    private static let maxZoom = 18
    /// The most tiles that are looked at for a view, about twice as many as a large tablet needs on a map tilted by 60
    /// degrees. A corner of the view near the horizon can be any distance away.
    private static let limit = 128.0

    /// The map's zoom, rounded down.
    var zoom: Int
    var x: Int
    var y: Int

    private init(zoom: Int, x: Int, y: Int) {
        let side = 1 << min(zoom, Self.maxZoom)
        // The map goes on past 180 degrees with the same tiles.
        (self.zoom, self.x, self.y) = (zoom, (x % side + side) % side, y)
    }

    /// The tile `coordinate`, which must be on the earth, lies in.
    init(containing coordinate: CLLocationCoordinate2D, zoom: Double) {
        let zoom = Self.whole(zoom)
        let point = Self.position(coordinate, zoom: zoom)
        self.init(zoom: zoom, x: Int(point.x.rounded(.down)), y: Int(point.y.rounded(.down)))
    }

    /// The tiles a view covers whose corners, clockwise from the top left one, are `corners`. A turned or tilted view
    /// covers fewer than its bounding box does.
    ///
    /// Nil where the corners don't tell: below zoom 3 and for a view of more than a quarter of the earth, because they say
    /// nothing about the way round it, and for one that reaches the horizon or comes near it.
    static func covered(by corners: [CLLocationCoordinate2D], zoom: Double) -> Set<MarkerTile>? {
        let zoom = whole(zoom)
        guard zoom > 2, let first = corners.first?.longitude.remainder(dividingBy: 360),
              corners.allSatisfy({ $0.latitude.isFinite && $0.longitude.isFinite }) else { return nil }
        let points = corners.map { corner in
            var corner = corner
            corner.longitude = first + (corner.longitude - first).remainder(dividingBy: 360)
            return position(corner, zoom: zoom)
        }
        let xs = points.map(\.x), ys = points.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return nil }
        let quarter = Double(1 << min(zoom, maxZoom)) / 4
        guard maxX - minX <= quarter, maxY - minY <= quarter, (maxX - minX + 1) * (maxY - minY + 1) <= limit,
              isClockwise(points) else { return nil }
        var tiles: Set<MarkerTile> = []
        for x in Int(minX.rounded(.down))...Int(maxX.rounded(.down)) {
            for y in Int(minY.rounded(.down))...Int(maxY.rounded(.down)) where touches(points, x: Double(x), y: Double(y)) {
                tiles.insert(MarkerTile(zoom: zoom, x: x, y: y))
            }
        }
        return tiles
    }

    /// Whether `points` go round a convex shape clockwise, as the corners of a view do. A corner above the horizon is given
    /// a place behind the camera, and then they don't.
    private static func isClockwise(_ points: [CGPoint]) -> Bool {
        points.indices.allSatisfy { index in
            side(of: points[(index + 2) % points.count], from: points[index], to: points[(index + 1) % points.count]) >= 0
        }
    }

    /// Positive for a `point` to the right of the way from `start` to `end`, where y grows downwards; 0 for one on it.
    private static func side(of point: CGPoint, from start: CGPoint, to end: CGPoint) -> Double {
        (end.x - start.x) * (point.y - start.y) - (end.y - start.y) * (point.x - start.x)
    }

    /// Whether the convex shape `points`, clockwise, and the tile at `x`, `y` meet, given that their boxes do: they do
    /// unless the tile lies outside one of the shape's edges.
    private static func touches(_ points: [CGPoint], x: Double, y: Double) -> Bool {
        let tile = [CGPoint(x: x, y: y), CGPoint(x: x + 1, y: y), CGPoint(x: x + 1, y: y + 1), CGPoint(x: x, y: y + 1)]
        return points.indices.allSatisfy { index in
            tile.contains { side(of: $0, from: points[index], to: points[(index + 1) % points.count]) >= 0 }
        }
    }

    private static func whole(_ zoom: Double) -> Int {
        zoom.isFinite ? Int(min(max(zoom, 0), 30).rounded(.down)) : 0
    }

    /// Where `coordinate` is on a square map of the earth, counted in tiles from its north-west corner.
    private static func position(_ coordinate: CLLocationCoordinate2D, zoom: Int) -> CGPoint {
        let side = Double(1 << min(zoom, maxZoom))
        // The map ends at about 85.0511 degrees; just inside it, a place is in the last row of tiles.
        let sine = sin(min(max(coordinate.latitude, -85.0511), 85.0511) * .pi / 180)
        return CGPoint(x: (coordinate.longitude / 360 + 0.5) * side,
                       y: (0.5 - log((1 + sine) / (1 - sine)) / (4 * .pi)) * side)
    }
}
