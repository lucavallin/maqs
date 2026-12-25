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

    /// The tiles the view covered last.
    private var covered: Set<MarkerTile> = []
    /// Whether tiles may have come since the map was last idle.
    private var mayBeOff = false
    /// When the first and the last of the tiles were asked for that no repair during a move has seen; nil for none.
    private var asked: (first: ContinuousClock.Instant, last: ContinuousClock.Instant)?

    /// The view covers `tiles` now.
    mutating func covers(_ tiles: Set<MarkerTile>, at now: ContinuousClock.Instant) {
        let isNew = !tiles.isSubset(of: covered)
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
    /// them.
    func isAtStake(for markers: [CLLocationCoordinate2D], zoom: Double) -> Bool {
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

    /// The tiles a view covers whose corners, in order around it, are `corners`. A turned or tilted view covers fewer
    /// than its bounding box does.
    static func covered(by corners: [CLLocationCoordinate2D], zoom: Double) -> Set<MarkerTile> {
        let zoom = whole(zoom)
        // A view may be wider than half the earth, and its corners then say nothing about the way round.
        guard zoom > 1 else {
            let side = 1 << zoom
            return Set((0..<side).flatMap { x in (0..<side).map { MarkerTile(zoom: zoom, x: x, y: $0) } })
        }
        guard let first = corners.first?.longitude.remainder(dividingBy: 360),
              corners.allSatisfy({ $0.latitude.isFinite && $0.longitude.isFinite }) else { return [] }
        let points = corners.map { corner in
            var corner = corner
            corner.longitude = first + (corner.longitude - first).remainder(dividingBy: 360)
            return position(corner, zoom: zoom)
        }
        let xs = points.map(\.x), ys = points.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return [] }
        var tiles: Set<MarkerTile> = []
        for x in Int(minX.rounded(.down))...Int(maxX.rounded(.down)) {
            for y in Int(minY.rounded(.down))...Int(maxY.rounded(.down)) where touches(points, x: Double(x), y: Double(y)) {
                tiles.insert(MarkerTile(zoom: zoom, x: x, y: y))
            }
        }
        return tiles
    }

    /// Whether the convex shape `points` and the tile at `x`, `y` meet, given that their boxes do: they do unless the tile
    /// lies outside one of the shape's edges.
    private static func touches(_ points: [CGPoint], x: Double, y: Double) -> Bool {
        let tile = [CGPoint(x: x, y: y), CGPoint(x: x + 1, y: y), CGPoint(x: x + 1, y: y + 1), CGPoint(x: x, y: y + 1)]
        return points.indices.allSatisfy { index in
            let start = points[index], end = points[(index + 1) % points.count]
            func side(_ point: CGPoint) -> Double {
                (end.x - start.x) * (point.y - start.y) - (end.y - start.y) * (point.x - start.x)
            }
            let inside = points.map(side).max { abs($0) < abs($1) } ?? 0
            return tile.contains { side($0) * inside >= 0 }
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
