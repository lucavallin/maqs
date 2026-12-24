import CoreLocation

/// The roads around a rider, read from the open files as they are needed and kept between fixes: where a position lies
/// on them, and which roads meet at a junction.
///
/// Roads are known by their OSM way id, so a way that two installed regions share is one road. The files don't change
/// while they are open, so nothing kept goes stale; ``Roads/setFiles(_:)`` starts a new graph.
///
/// Not `Sendable`: it reads the files of the reader actor that owns it.
struct RoadGraph {
    /// What is kept before everything is dropped and read again as needed, in vertices, junction points and branches:
    /// a few megabytes, and more than a day's ride passes.
    static let maximumSize = 100_000

    /// A road with what matching asks of it.
    struct Road {
        let segment: RoadSegment
        /// Metres along the road to each vertex of its geometry.
        let offsets: [Double]
        /// The places where other roads can meet it, its two ends included, in drawing order.
        let points: [LookaheadWalk.JunctionPoint]

        /// Whether traffic may go in `direction`.
        func allows(_ direction: TravelDirection) -> Bool {
            switch (direction, segment.oneway) {
            case (.forward, .backward), (.backward, .forward): false
            default: true
            }
        }
    }

    /// A way to leave a junction: a road, the direction it is travelled in from there, and where that is along it.
    struct Branch {
        let road: RoadSegment.ID
        let direction: TravelDirection
        let along: Double
    }

    /// A place on a road where it comes closest to a position, before it goes further away again.
    struct Spot {
        let distance: Double
        let along: Double
        /// The drawing direction there, in degrees clockwise from north.
        let heading: Double
    }

    private let files: [LayerFile]
    private let maximumSize: Int
    private var roads: [RoadSegment.ID: Road] = [:]
    private var branches: [Int64: [Branch]] = [:]
    /// Roads asked for by id that no open file holds.
    private var missing: Set<RoadSegment.ID> = []
    /// The vertices, junction points and branches kept, and the roads known to be missing.
    private(set) var size = 0

    init(files: [LayerFile], maximumSize: Int = RoadGraph.maximumSize) {
        self.files = files
        self.maximumSize = maximumSize
    }

    // MARK: Places near a fix

    /// The places on roads `fix` can stand for, each with its cost: at most ``MatchModel/maximumPlaces``, the nearest,
    /// and each in every direction the road may be travelled.
    ///
    /// - Parameter held: The roads the rider may have been on just before, which are looked for a little further away.
    mutating func places(
        near fix: PositionFix, holding held: Set<RoadSegment.ID> = []
    ) throws(QueryError) -> [MatchPlace] {
        if size > maximumSize { (roads, branches, missing, size) = ([:], [:], [], 0) }
        let reach = MatchModel.reach(accuracy: fix.accuracy)
        let heldReach = held.isEmpty ? reach : MatchModel.heldReach(accuracy: fix.accuracy)
        let box = QueryArea(around: fix.coordinate, reaching: heldReach)
        var found: [(road: Road, spot: Spot)] = []
        var seen: Set<RoadSegment.ID> = []
        for file in files {
            let statement = try file.connection.prepare("SELECT s.id, s.osm_way_id FROM segments s "
                + "JOIN segments_rtree r ON r.id = s.id WHERE \(QueryArea.rtreeCondition) ORDER BY s.id")
            defer { statement.reset() }
            try box.bind(to: statement)
            while try statement.step() {
                let id = statement.int64(at: 1)
                guard seen.insert(id).inserted,
                      let road = try self.road(id, atRow: statement.int64(at: 0), in: file) else { continue }
                let limit = held.contains(id) ? heldReach : reach
                found += Self.spots(on: road, near: fix.coordinate).filter { $0.distance <= limit }.map { (road, $0) }
            }
        }
        found.sort { a, b in
            if a.spot.distance != b.spot.distance { return a.spot.distance < b.spot.distance }
            if a.road.segment.id != b.road.segment.id { return a.road.segment.id < b.road.segment.id }
            return a.spot.along < b.spot.along
        }
        return found.prefix(MatchModel.maximumPlaces).flatMap { road, spot in
            [TravelDirection.forward, .backward].filter(road.allows).map { direction in
                let heading = direction == .forward ? spot.heading : spot.heading + 180
                return MatchPlace(
                    road: road.segment.id, direction: direction, along: spot.along,
                    cost: MatchModel.roadCost(distance: spot.distance, heading: heading, fix: fix))
            }
        }
    }

    /// How much further away a road must go, in metres, before it can come close again and give a second spot.
    private static let spotRise = 5.0

    /// Where `road` comes close to `position`: usually once, and once for each leg of a switchback, of which the
    /// nearest alone would send the rider from one leg to the other.
    static func spots(on road: Road, near position: CLLocationCoordinate2D) -> [Spot] {
        let line = road.segment.geometry
        guard line.count > 1 else { return [] }
        let scaleLongitude = Geodesy.metresPerDegreeLongitudeAtEquator * cos(position.latitude * .pi / 180)
        // Metres east and north of the position, on a plane there; the remainder carries it across ±180.
        func plane(_ point: CLLocationCoordinate2D) -> (x: Double, y: Double) {
            ((point.longitude - position.longitude).remainder(dividingBy: 360) * scaleLongitude,
             (point.latitude - position.latitude) * Geodesy.metresPerDegreeLatitude)
        }
        var lows: [(distance: Double, along: Double, vertex: Int)] = []
        var low: (distance: Double, along: Double, vertex: Int)?
        var high = 0.0
        var a = plane(line[0])
        for vertex in 1..<line.count {
            let b = plane(line[vertex])
            let (dx, dy) = (b.x - a.x, b.y - a.y)
            let squaredLength = dx * dx + dy * dy
            let t = squaredLength > 0 ? max(0, min(1, -(a.x * dx + a.y * dy) / squaredLength)) : 0
            let distance = ((a.x + t * dx) * (a.x + t * dx) + (a.y + t * dy) * (a.y + t * dy)).squareRoot()
            let along = road.offsets[vertex - 1] + t * (road.offsets[vertex] - road.offsets[vertex - 1])
            a = b
            if let current = low {
                if distance < current.distance {
                    low = (distance, along, vertex)
                } else if distance > current.distance + spotRise {
                    lows.append(current)
                    low = nil
                    high = distance
                }
            } else {
                high = max(high, distance)
                if vertex == 1 || distance < high - spotRise { low = (distance, along, vertex) }
            }
        }
        if let low { lows.append(low) }
        return lows.map { low in
            // The stored length is what the junction points are measured by, and rounding can differ.
            Spot(distance: low.distance, along: min(low.along, road.segment.length),
                 heading: Geodesy.initialBearing(from: line[low.vertex - 1], to: line[low.vertex]))
        }
    }

    // MARK: Roads and junctions

    /// The road with way id `id`; nil when no open file holds it.
    mutating func road(_ id: RoadSegment.ID) throws(QueryError) -> Road? {
        if let known = roads[id] { return known }
        // Only a road that was dropped, or known before the files changed, gets here: finding one by id reads the
        // whole table. One that is gone is remembered, as a state asks for it again with every fix.
        if missing.contains(id) { return nil }
        guard let stored = try SegmentRows.lookUp(id, in: files) else {
            missing.insert(id)
            size += 1
            return nil
        }
        return keep(stored, points: try LookaheadWalk(files: files, distance: 0).junctionPoints(of: stored))
    }

    /// The roads that lead on from `point`, the one it lies on included, without those against a one-way.
    mutating func branches(at point: LookaheadWalk.JunctionPoint) throws(QueryError) -> [Branch] {
        if let node = point.nodes.first, let known = branches[node] { return known }
        // The lookahead's own reading of a junction. The walk has no other use here.
        var walk = LookaheadWalk(files: files, distance: 0)
        var found: [Branch] = []
        for entry in try walk.branches(at: point) {
            let road = if let known = roads[entry.segment.id] { known } else { keep(entry.stored, points: entry.points) }
            guard road.allows(entry.direction) else { continue }
            found.append(Branch(road: entry.segment.id, direction: entry.direction, along: entry.along))
        }
        for node in point.nodes { branches[node] = found }
        size += (found.count + 1) * point.nodes.count
        return found
    }

    private mutating func road(_ id: RoadSegment.ID, atRow row: Int64, in file: LayerFile) throws(QueryError) -> Road? {
        if let known = roads[id] { return known }
        let statement = try file.connection.prepare("\(SegmentRows.select(file)) WHERE s.id = ?1")
        defer { statement.reset() }
        try statement.bind(row, at: 1)
        guard try statement.step() else { return nil }
        let stored = try SegmentRows.stored(from: SegmentRows.row(statement), in: file)
        return keep(stored, points: try LookaheadWalk(files: files, distance: 0).junctionPoints(of: stored))
    }

    private mutating func keep(_ stored: SegmentRows.StoredSegment, points: [LookaheadWalk.JunctionPoint]) -> Road {
        let line = stored.segment.geometry
        var offsets = [0.0]
        for (a, b) in zip(line, line.dropFirst()) { offsets.append(offsets[offsets.count - 1] + Geodesy.distance(a, b)) }
        let road = Road(segment: stored.segment, offsets: offsets, points: points)
        roads[stored.segment.id] = road
        size += line.count + points.count
        return road
    }
}
