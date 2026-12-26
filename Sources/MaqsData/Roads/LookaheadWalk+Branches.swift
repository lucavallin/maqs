import CoreLocation

extension LookaheadWalk {
    // MARK: Junction points

    /// The points of `stored` where other roads can meet it, by distance along it: its start, then, in a file with
    /// the `junctions` table, its rows (`junctions_segment`), then its end. Rows at one distance share a point, and
    /// rows at a distance of 0 or the length join the start or the end.
    ///
    /// - Throws: ``QueryError/corruptData(file:detail:)`` for a length that is negative or not finite, or a row
    ///   distance that is not finite, which would leave the walk without stretches to record.
    func junctionPoints(of stored: SegmentRows.StoredSegment) throws(QueryError) -> [JunctionPoint] {
        let segment = stored.segment
        guard segment.length.isFinite, segment.length >= 0 else {
            throw .corruptData(file: stored.file.fileName, detail: "segment \(stored.rowID) has no valid length")
        }
        // An empty geometry, which the pipeline never writes, finds no branch at its ends.
        var start = JunctionPoint(nodes: [segment.startNode], along: 0,
                                  coordinate: segment.geometry.first ?? kCLLocationCoordinate2DInvalid, slack: 0)
        var end = JunctionPoint(nodes: [segment.endNode], along: segment.length,
                                coordinate: segment.geometry.last ?? kCLLocationCoordinate2DInvalid, slack: 0)
        var inside: [JunctionPoint] = []
        if stored.file.hasJunctions {
            var rows: [(node: Int64, along: Double)] = []
            let statement = try stored.file.connection.prepare(
                "SELECT node, along_m FROM junctions WHERE segment_id = ?1")
            defer { statement.reset() }
            try statement.bind(stored.rowID, at: 1)
            while try statement.step() {
                rows.append((statement.int64(at: 0), statement.double(at: 1)))
            }
            rows.sort { a, b in a.along != b.along ? a.along < b.along : a.node < b.node }
            for (node, rowAlong) in rows {
                // A point's nodes are looked through for each one added.
                try stored.file.spend((inside.last ?? start).nodes.count + end.nodes.count)
                let along = try Self.rowAlong(rowAlong, length: segment.length, row: stored.rowID, in: stored.file)
                if along == 0 {
                    start.add(node)
                } else if along == segment.length {
                    end.add(node)
                } else if inside.last?.along == along {
                    inside[inside.count - 1].add(node)
                } else {
                    // Placed below, all in one pass over the line.
                    inside.append(JunctionPoint(
                        nodes: [node], along: along, coordinate: kCLLocationCoordinate2DInvalid, slack: Self.rowSlack))
                }
            }
        }
        let coordinates = Self.points(on: segment.geometry, at: inside.map(\.along))
        for index in inside.indices { inside[index].coordinate = coordinates[index] }
        return [start] + inside + [end]
    }

    /// ``Geodesy/point(on:at:)`` for each of `alongs`. While they ascend, as a segment's junction rows do, it makes
    /// one pass over `line` rather than one walk from the first vertex per distance; a distance that goes back starts
    /// again from the first vertex. The arithmetic is the same, in the same order, so each point is bit for bit the
    /// one `point(on:at:)` gives.
    static func points(on line: [CLLocationCoordinate2D], at alongs: [Double]) -> [CLLocationCoordinate2D] {
        guard let first = line.first else { return alongs.map { _ in kCLLocationCoordinate2DInvalid } }
        guard line.count > 1 else { return alongs.map { _ in first } }
        var points: [CLLocationCoordinate2D] = []
        points.reserveCapacity(alongs.count)
        // The pair ending at vertex `index`, its length and the length of the line before it.
        let firstPair = Geodesy.distance(line[0], line[1])
        var index = 1
        var lengthBefore = 0.0
        var pairLength = firstPair
        for along in alongs {
            guard along > 0 else {
                points.append(first)
                continue
            }
            if along <= lengthBefore {
                (index, lengthBefore, pairLength) = (1, 0, firstPair)
            }
            while index < line.count, along > lengthBefore + pairLength {
                lengthBefore += pairLength
                index += 1
                if index < line.count { pairLength = Geodesy.distance(line[index - 1], line[index]) }
            }
            guard index < line.count else {
                points.append(line[line.count - 1])
                continue
            }
            let a = line[index - 1]
            let b = line[index]
            let fraction = pairLength > 0 ? (along - lengthBefore) / pairLength : 0
            points.append(CLLocationCoordinate2D(
                latitude: a.latitude + fraction * (b.latitude - a.latitude),
                longitude: a.longitude + fraction * (b.longitude - a.longitude)))
        }
        return points
    }

    /// A junction row's `along_m` on segment row `rowID` of `file`, clamped to its `length`: the pipeline measures it
    /// on the stored line, so rounding can put it a hair past an end.
    ///
    /// - Throws: ``QueryError/corruptData(file:detail:)`` for a distance that is not finite.
    private static func rowAlong(_ along: Double, length: Double, row rowID: Int64, in file: LayerFile)
        throws(QueryError) -> Double {
        guard along.isFinite else {
            throw .corruptData(file: file.fileName, detail: "a junction of segment \(rowID) has no valid distance")
        }
        return clamped(along, to: length)
    }

    static func clamped(_ along: Double, to length: Double) -> Double {
        min(max(along, 0), length)
    }

    /// The junction point `entry` reaches next and the stretch that leads to it.
    ///
    /// The segment's far end counts even at distance 0, so a user at the very end continues from its node; a point
    /// inside the segment must lie strictly ahead. The first stretch from a position is the whole stretch around it,
    /// so the walk never turns back onto the user's own stretch.
    static func next(_ entry: Entry) -> (point: JunctionPoint, stretch: Stretch) {
        let points = entry.points
        switch entry.direction {
        case .forward:
            let index = points.indices.dropFirst().first { points[$0].along > entry.along } ?? points.count - 1
            return (points[index], Stretch(from: points[index - 1].along, to: points[index].along))
        case .backward:
            let index = points.indices.dropLast().last { points[$0].along < entry.along } ?? 0
            return (points[index], Stretch(from: points[index].along, to: points[index + 1].along))
        }
    }

    // MARK: Branches

    /// A node to search for branches at, the coordinate searched around, and how far in metres the node can lie
    /// from it.
    private struct NodeProbe {
        let node: Int64
        let coordinate: CLLocationCoordinate2D
        let slack: Double
    }

    /// One search for the branches at a junction point: the branches found so far, and the node probes queued, the
    /// point's own nodes first.
    private struct BranchSearch {
        private(set) var found: [BranchKey: Entry] = [:]
        /// The file each branch was read from, by index; a branch is read again only from an earlier file.
        private var seen: [BranchKey: Int] = [:]
        private(set) var probes: [NodeProbe]
        private var queued: Set<Int64>

        init(at point: JunctionPoint) {
            probes = point.nodes.map { NodeProbe(node: $0, coordinate: point.coordinate, slack: point.slack) }
            queued = Set(point.nodes)
        }

        /// Adds the `ways` along road `id` of file `index` that no earlier file gave, and queues the nodes at the
        /// junction points they leave from. `read` reads the road, and is called only when one of the ways is new.
        mutating func add(
            _ id: RoadSegment.ID, _ ways: [(direction: TravelDirection, along: Double)], file index: Int,
            reading read: () throws(QueryError) -> (stored: SegmentRows.StoredSegment, points: [JunctionPoint])
        ) throws(QueryError) {
            let new = ways.filter { way in
                seen[BranchKey(id, way.direction, way.along)].map { index < $0 } ?? true
            }
            guard !new.isEmpty else { return }
            let (stored, points) = try read()
            try stored.file.spend(new.count * (ReadBudget.branch + points.count))
            for here in points where new.contains(where: { $0.along == here.along }) {
                for node in here.nodes where queued.insert(node).inserted {
                    probes.append(NodeProbe(node: node, coordinate: here.coordinate, slack: here.slack))
                }
            }
            for way in new {
                let entry = Entry(stored: stored, points: points, direction: way.direction, along: way.along)
                seen[entry.key] = index
                found[entry.key] = LookaheadWalk.next(entry).point.along == way.along ? nil : entry
            }
        }
    }

    /// Every way on from `point`, from every open file: for each of its nodes, the segments that start or end at the
    /// node, found through `segments_rtree` around the point and travelled away from it, and, in a file with the
    /// `junctions` table, the segments that pass through it (`junctions_node`), each travelled both ways from there.
    /// The segment the walk is on is one of the latter, so going straight on is a branch.
    ///
    /// A segment met here may hold this place as a junction point with other nodes too: a row on its end shares the
    /// end's point, and rows at one distance share theirs. Those nodes are searched as well, until no new one turns
    /// up, so every road at this place is found whichever of its nodes the walk arrives at. A branch that would travel
    /// nothing (along a segment's end, or a segment of no length) is left out: the roads beyond it are found here.
    ///
    /// A branch found in several files (``BranchKey``) comes from the first. The order is by way id, `forward` first,
    /// then by where the branch is entered, the order ties are broken in.
    mutating func branches(at point: JunctionPoint) throws(QueryError) -> [Entry] {
        var search = BranchSearch(at: point)
        var cursor = 0
        while cursor < search.probes.count {
            let probe = search.probes[cursor]
            cursor += 1
            // The box's margin beyond the slack (`QueryArea.rtreeMargin`) covers the polyline's 1e-6° rounding and
            // the R*Tree's float32 rounding.
            let box = QueryArea(circleAround: probe.coordinate, radius: probe.slack)
            for (index, file) in files.enumerated() {
                let ends = try file.connection.prepare("SELECT \(SegmentRows.Ends.columns) FROM segments s "
                    + "JOIN segments_rtree r ON r.id = s.id WHERE \(QueryArea.rtreeCondition) "
                    + "AND (s.start_node = ?5 OR s.end_node = ?5)")
                defer { ends.reset() }
                try box.bind(to: ends)
                try ends.bind(probe.node, at: 5)
                var roads: [SegmentRows.Ends] = []
                while try ends.step() { roads.append(SegmentRows.Ends(ends)) }
                for road in roads.sorted(by: { $0.rowID < $1.rowID }) {
                    var ways: [(direction: TravelDirection, along: Double)] = []
                    if road.startNode == probe.node { ways.append((.forward, 0)) }
                    if road.endNode == probe.node { ways.append((.backward, road.length)) }
                    try search.add(road.wayID, ways, file: index) { () throws(QueryError) in
                        try read(road.rowID, ofFile: index)
                    }
                }

                guard file.hasJunctions else { continue }
                let through = try file.connection.prepare(
                    "SELECT \(SegmentRows.Ends.columns), j.along_m FROM segments s "
                    + "JOIN junctions j ON j.segment_id = s.id WHERE j.node = ?1")
                defer { through.reset() }
                try through.bind(probe.node, at: 1)
                var passing: [(road: SegmentRows.Ends, along: Double)] = []
                while try through.step() { passing.append((SegmentRows.Ends(through), through.double(at: 5))) }
                passing.sort { a, b in a.road.rowID != b.road.rowID ? a.road.rowID < b.road.rowID : a.along < b.along }
                for (road, stored) in passing {
                    let along = try Self.rowAlong(stored, length: road.length, row: road.rowID, in: file)
                    try search.add(road.wayID, [(.forward, along), (.backward, along)], file: index) {
                        () throws(QueryError) in try read(road.rowID, ofFile: index)
                    }
                }
            }
        }
        return search.found.values.sorted { a, b in
            if a.segment.id != b.segment.id { return a.segment.id < b.segment.id }
            if a.direction != b.direction { return a.direction == .forward }
            return a.along < b.along
        }
    }

    /// Row `rowID` of file `index`, read and given its junction points once per walk (``segmentsRead``).
    private mutating func read(
        _ rowID: Int64, ofFile index: Int
    ) throws(QueryError) -> (stored: SegmentRows.StoredSegment, points: [JunctionPoint]) {
        if let known = segmentsRead[RowKey(file: index, row: rowID)] { return known }
        let stored = try SegmentRows.stored(rowID, ofFile: index, in: files)
        return (stored, try keep(stored))
    }

    /// Whether the walk may take `branch`: not against its effective one-way, unless `exempt`, and its first stretch
    /// not yet on the path (judged by the stretch's middle, so a stretch is never travelled twice).
    func isOpen(_ branch: Entry, exempt: Bool) -> Bool {
        if !exempt {
            switch (branch.direction, branch.segment.oneway) {
            case (.forward, .backward), (.backward, .forward): return false
            default: break
            }
        }
        let stretch = Self.next(branch).stretch
        let middle = (stretch.from + stretch.to) / 2
        return !(covered[branch.segment.id] ?? []).contains { $0.from <= middle && middle <= $0.to }
    }
}
