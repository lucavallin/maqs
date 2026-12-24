import CoreLocation

/// The roads around a user, read from the open files as they are needed and kept between fixes: where a position lies
/// on them, and which roads meet at a junction.
///
/// Roads are known by their OSM way id, so a way that two installed regions share is one road. The files don't change
/// while they are open, so nothing kept goes stale; ``Roads/setFiles(_:)`` starts a new graph.
///
/// Not `Sendable`: it reads the files of the reader actor that owns it.
struct RoadGraph {
    /// What is kept before everything is dropped and read again as needed, in the units of a ``ReadBudget``: about 16 MB.
    /// One step can go above it, by what its budget allows.
    static let maximumSize = 16_000_000

    /// A road with what matching asks of it.
    struct Road {
        let stored: SegmentRows.StoredSegment
        /// Metres along the road to each vertex of its geometry.
        let offsets: [Double]
        /// The places where other roads can meet it, its two ends included, in drawing order.
        let points: [LookaheadWalk.JunctionPoint]

        var segment: RoadSegment { stored.segment }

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
    /// The lookahead's own reading of a junction, with every row it has read, among them some that ``roads`` has no use
    /// for: a way's second row, or a road of no length. It has no other use here.
    private var walk: LookaheadWalk
    private var roads: [RoadSegment.ID: Road] = [:]
    private var branches: [Int64: [Branch]] = [:]
    /// Roads asked for by id that no open file holds.
    private var missing: Set<RoadSegment.ID> = []
    /// The files that a road near a fix came from, or one that ``use(_:)`` named, by index. They stay when the roads
    /// are dropped.
    private(set) var filesUsed: Set<Int> = []
    /// What is kept beside the rows of ``walk``, in the units of a ``ReadBudget``.
    private var ownSize = 0
    /// What is kept, in the units of a ``ReadBudget``.
    var size: Int { ownSize + walk.size }

    init(files: [LayerFile], maximumSize: Int = RoadGraph.maximumSize) {
        self.files = files
        self.maximumSize = maximumSize
        walk = LookaheadWalk(files: files, distance: 0)
    }

    /// Starts the work for one more fix: drops what is kept when it has grown too large, and starts the budget again.
    mutating func startStep() {
        if size > maximumSize { drop() }
        files.budget?.restart()
    }

    private mutating func drop() {
        (roads, branches, missing, ownSize) = ([:], [:], [], 0)
        walk = LookaheadWalk(files: files, distance: 0)
    }

    /// Counts what a search does on `road`.
    func spend(_ amount: Int, on road: Road) throws(QueryError) {
        try road.stored.file.spend(amount)
    }

    // MARK: Places near a fix

    /// The places on roads `fix` can stand for, each with its cost: at most ``MatchModel/maximumPlaces``, the nearest,
    /// and each in every direction the road may be travelled.
    ///
    /// - Parameter held: The roads the user may have been on just before, which are looked for a little further away.
    mutating func places(
        near fix: PositionFix, holding held: Set<RoadSegment.ID> = []
    ) throws(QueryError) -> [MatchPlace] {
        let reach = MatchModel.reach(accuracy: fix.accuracy)
        let heldReach = held.isEmpty ? reach : MatchModel.heldReach(accuracy: fix.accuracy)
        let box = QueryArea(around: fix.coordinate, reaching: heldReach)
        // The nearest so far, never more than are wanted.
        var found: [(road: Road, spot: Spot)] = []
        var seen: Set<RoadSegment.ID> = []
        for (index, file) in files.enumerated() {
            let statement = try file.connection.prepare("SELECT s.id, s.osm_way_id FROM segments s "
                + "JOIN segments_rtree r ON r.id = s.id WHERE \(QueryArea.rtreeCondition) ORDER BY s.id")
            defer { statement.reset() }
            try box.bind(to: statement)
            while try statement.step() {
                let id = statement.int64(at: 1)
                guard seen.insert(id).inserted,
                      let near = try road(id, atRow: statement.int64(at: 0), ofFile: index, near: fix.coordinate,
                                          within: held.contains(id) ? heldReach : reach) else { continue }
                filesUsed.insert(index)
                found += near.spots.map { (near.road, $0) }
                guard found.count > MatchModel.maximumPlaces else { continue }
                found.sort(by: Self.isNearer)
                found.removeLast(found.count - MatchModel.maximumPlaces)
            }
        }
        return found.sorted(by: Self.isNearer).flatMap { road, spot in
            [TravelDirection.forward, .backward].filter(road.allows).map { direction in
                let heading = direction == .forward ? spot.heading : spot.heading + 180
                return MatchPlace(
                    road: road.segment.id, direction: direction, along: spot.along,
                    cost: MatchModel.roadCost(distance: spot.distance, heading: heading, fix: fix))
            }
        }
    }

    /// The order of the places near a fix: by distance, and always the same between two at one distance.
    private static func isNearer(_ a: (road: Road, spot: Spot), _ b: (road: Road, spot: Spot)) -> Bool {
        if a.spot.distance != b.spot.distance { return a.spot.distance < b.spot.distance }
        if a.road.segment.id != b.road.segment.id { return a.road.segment.id < b.road.segment.id }
        return a.spot.along < b.spot.along
    }

    /// How much further away a road must go, in metres, before it can come close again and give a second spot.
    private static let spotRise = 5.0

    /// Where `road` comes close to `position`: usually once, and once for each leg of a switchback, of which the
    /// nearest alone would send the user from one leg to the other.
    ///
    /// - Parameters:
    ///   - offsets: Metres along the road to each vertex of `line`.
    ///   - length: The road's stored length, which no spot is beyond.
    private static func spots(
        on line: [CLLocationCoordinate2D], offsets: [Double], length: Double, near position: CLLocationCoordinate2D
    ) -> [Spot] {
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
            let along = offsets[vertex - 1] + t * (offsets[vertex] - offsets[vertex - 1])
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
            Spot(distance: low.distance, along: min(low.along, length),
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
            ownSize += ReadBudget.row
            return nil
        }
        return keep(stored, points: try walk.keep(stored))
    }

    /// Counts the file of road `id`, which is kept, among ``filesUsed``.
    mutating func use(_ id: RoadSegment.ID) {
        if let road = roads[id] { filesUsed.insert(road.stored.fileIndex) }
    }

    /// Makes sure that road `id`, on which a place near `fix` was found before, is kept: ``road(_:)`` would read the
    /// whole table for one that was dropped.
    mutating func hold(_ id: RoadSegment.ID, near fix: PositionFix) throws(QueryError) {
        if roads[id] != nil { return }
        _ = try places(near: fix, holding: [id])
    }

    /// The roads that lead on from `point`, the one it lies on included, without those against a one-way.
    mutating func branches(at point: LookaheadWalk.JunctionPoint) throws(QueryError) -> [Branch] {
        if let node = point.nodes.first, let known = branches[node] { return known }
        let entries: [LookaheadWalk.Entry]
        do throws(QueryError) {
            entries = try walk.branches(at: point)
        } catch {
            // Every further try would add to what the walk has read by then.
            drop()
            throw error
        }
        var found: [Branch] = []
        for entry in entries {
            let road = if let known = roads[entry.segment.id] { known } else { keep(entry.stored, points: entry.points) }
            guard road.allows(entry.direction) else { continue }
            found.append(Branch(road: entry.segment.id, direction: entry.direction, along: entry.along))
        }
        for node in point.nodes { branches[node] = found }
        ownSize += (found.count + 1) * ReadBudget.branch
        return found
    }

    /// Road `id`, stored at `row` of `file`, with its places within `reach` metres of `position`; nil when it has none.
    /// The box of a road can hold a position that the road itself is far from. Such a road is not kept.
    private mutating func road(
        _ id: RoadSegment.ID, atRow row: Int64, ofFile index: Int, near position: CLLocationCoordinate2D,
        within reach: Double
    ) throws(QueryError) -> (road: Road, spots: [Spot])? {
        func spots(_ line: [CLLocationCoordinate2D], _ offsets: [Double], _ length: Double) -> [Spot] {
            Self.spots(on: line, offsets: offsets, length: length, near: position).filter { $0.distance <= reach }
        }
        if let known = roads[id] {
            try spend(known.offsets.count, on: known)
            let found = spots(known.segment.geometry, known.offsets, known.segment.length)
            return found.isEmpty ? nil : (known, found)
        }
        let file = files[index]
        let columns = try SegmentRows.row(row, in: file)
        let line = try SegmentRows.decode(columns, in: file)
        let found = spots(line, Self.offsets(of: line), columns.length)
        guard !found.isEmpty else { return nil }
        let segment = try SegmentRows.segment(columns, geometry: line, in: file)
        let stored = SegmentRows.StoredSegment(segment: segment, rowID: row, file: file, fileIndex: index)
        return (keep(stored, points: try walk.keep(stored)), found)
    }

    /// Metres along `line` to each of its vertices.
    private static func offsets(of line: [CLLocationCoordinate2D]) -> [Double] {
        var offsets = [0.0]
        offsets.reserveCapacity(line.count)
        for (a, b) in zip(line, line.dropFirst()) { offsets.append(offsets[offsets.count - 1] + Geodesy.distance(a, b)) }
        return offsets
    }

    private mutating func keep(_ stored: SegmentRows.StoredSegment, points: [LookaheadWalk.JunctionPoint]) -> Road {
        let segment = stored.segment
        let road = Road(stored: stored, offsets: Self.offsets(of: segment.geometry), points: points)
        roads[segment.id] = road
        // The walk counts the rest: the road itself is held once.
        ownSize += ReadBudget.row + 8 * road.offsets.count
        return road
    }
}
