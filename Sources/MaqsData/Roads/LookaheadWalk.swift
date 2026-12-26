import CoreLocation

/// The walk behind ``Roads/cornersAhead(from:distance:)``: along the road from a position, from junction point to
/// junction point, taking the likeliest branch where several lead on and collecting the corners on the way. It goes on a
/// little past the distance asked for, to see the bends whole that begin before it.
///
/// A junction point is a place on a segment where other roads can meet it, with the OSM nodes there: the segment's
/// two ends and, in a file with the `junctions` table, each place inside it where it passes a node another segment
/// also has. A stretch is the piece of a segment between two neighbouring junction points. The walk travels whole
/// stretches (the first one from the position) and records each, so it never travels a stretch twice and every walk
/// ends. Because it records stretches rather than segments, it walks a ring round across its closing node and
/// follows a road that leaves a way back onto the rest of that way.
///
/// Not `Sendable`: it reads the reader actor's files and lives for one call on that actor.
struct LookaheadWalk {
    /// How far a node met mid-way can lie from its junction row's point, in metres. The row places the node on the
    /// stored line, from which the 5 m vertex merge may have dropped the node's own vertex: a dropped vertex lies
    /// within 5 m of a kept one, or within 10 m near the way's last vertex, where the merge also runs backward. The
    /// box searched for segments ending at such a node is widened by this much.
    static let rowSlack = 10.0

    /// A place on a segment where other roads can meet it.
    struct JunctionPoint {
        /// The OSM nodes there: usually one, more where junction rows share a distance or fall on an end.
        var nodes: [Int64]
        /// Metres from the segment's first vertex.
        let along: Double
        var coordinate: CLLocationCoordinate2D
        /// Metres the nodes can lie from `coordinate`: 0 at an end vertex, ``rowSlack`` once a junction row is here.
        var slack: Double

        mutating func add(_ node: Int64) {
            if !nodes.contains(node) { nodes.append(node) }
            slack = LookaheadWalk.rowSlack
        }
    }

    /// A piece of a segment between two neighbouring junction points, in drawing-direction metres, `from <= to`.
    struct Stretch {
        let from: Double
        let to: Double
    }

    /// A way along a segment: entered `along` metres from its first vertex and travelled in `direction`.
    struct Entry {
        let stored: SegmentRows.StoredSegment
        /// The segment's junction points by distance along it, at least two: its start first, its end last.
        let points: [JunctionPoint]
        let direction: TravelDirection
        let along: Double

        var segment: RoadSegment { stored.segment }
        var branch: RoadBranch { RoadBranch(segment: segment.id, direction: direction) }
        var key: BranchKey { BranchKey(segment.id, direction, along) }
    }

    /// A branch's identity: its way, its direction and where it is entered, to the metre. The same way in two files
    /// is one branch, while a way that passes a node twice offers a branch for each pass.
    struct BranchKey: Hashable {
        let way: RoadSegment.ID
        let direction: TravelDirection
        let metre: Double

        init(_ way: RoadSegment.ID, _ direction: TravelDirection, _ along: Double) {
            self.way = way
            self.direction = direction
            self.metre = along.rounded()
        }
    }

    /// Where the path's current step starts. Distances on its segment count from here, so going straight on past a
    /// junction met mid-way adds no rounding.
    private struct StepStart {
        /// Metres from the segment's first vertex.
        let along: Double
        /// Metres ahead of the position.
        let distance: Double

        /// How far ahead of the position the point `to` metres along the segment lies, travelling in `direction`.
        func ahead(_ to: Double, _ direction: TravelDirection) -> Double {
            distance + (direction == .forward ? to - along : along - to)
        }
    }

    private struct CornerKey: Hashable {
        let segment: RoadSegment.ID
        let ordinal: Int
    }

    /// A `segments` row of one open file, by the file's index in ``files``.
    struct RowKey: Hashable {
        let file: Int
        let row: Int64
    }

    /// How much of the walk lies within the distance asked for, and how it ended there.
    private struct Asked {
        let path: Int
        let forks: Int
        let end: Lookahead.End
    }

    let files: [LayerFile]
    let distance: Double
    private let findsBends: Bool
    /// The segments read for branches during this walk, with their junction points. The walk meets the segment it is
    /// on again at every junction it passes, and reading one decodes its geometry and queries its corners and its
    /// junction rows. The files are immutable and the walk lasts one call, so nothing here goes stale.
    private(set) var segmentsRead: [RowKey: (stored: SegmentRows.StoredSegment, points: [JunctionPoint])] = [:]
    /// What ``segmentsRead`` takes, in the units of a ``ReadBudget``.
    private(set) var size = 0
    /// The stretches travelled, by way id.
    private(set) var covered: [RoadSegment.ID: [Stretch]] = [:]
    private var reported: Set<CornerKey> = []
    /// The path's last non-empty value of each rule's tag, normalised.
    var carried: [Fork.Reason: String] = [:]
    private var corners: [UpcomingCorner] = []
    private var path: [PathStep] = []
    private var forks: [Fork] = []
    /// The roads of ``path``, for the line the bends are found on.
    private var legs: [Leg] = []
    /// Set once the walk has come as far as asked.
    private var asked: Asked?
    /// Metres ahead of the position to where the walk is.
    private var reached = 0.0

    /// - Parameter findsBends: Whether to walk on past the distance and find the bends. False is for tests, which compare
    ///   the rest of the answer and the time.
    init(files: [LayerFile], distance: Double, findsBends: Bool = true) {
        self.files = files
        self.distance = distance
        self.findsBends = findsBends
    }

    /// Adds `stored` to ``segmentsRead``.
    ///
    /// - Returns: Its junction points.
    mutating func keep(_ stored: SegmentRows.StoredSegment) throws(QueryError) -> [JunctionPoint] {
        let points = try junctionPoints(of: stored)
        let segment = stored.segment
        segmentsRead[RowKey(file: stored.fileIndex, row: stored.rowID)] = (stored, points)
        size += ReadBudget.road + 16 * segment.geometry.count
            + ReadBudget.row * (points.reduce(0) { $0 + $1.nodes.count } + segment.corners.count)
        for text in [segment.name, segment.ref, segment.highway, segment.surface, segment.junction, segment.maxspeed] {
            size += text?.utf8.count ?? 0
        }
        return points
    }

    /// What lies ahead of the place `along` metres on `start` for a user who travels in `direction`.
    mutating func run(from start: SegmentRows.StoredSegment, direction: TravelDirection, along: Double)
        throws(QueryError) -> Lookahead {
        var end = Lookahead.End.reachedDistance
        do throws(QueryError) {
            end = try walk(from: start, direction: direction, along: along)
        } catch {
            // Past the distance asked for, the answer is complete but for the bends. A damaged road out there, or more
            // roads than the budget has room for, ends the line they are found on and nothing else. A file that can't be
            // read at the moment is worth another try, so that is thrown.
            guard asked != nil, case .corruptData = error else { throw error }
        }
        let within = self.asked ?? Asked(path: path.count, forks: forks.count, end: end)
        return Lookahead(
            corners: corners, bends: findsBends ? bends(along: legs, forks: forks.map(\.distance), to: reached) : [],
            path: Array(path.prefix(within.path)), forks: Array(forks.prefix(within.forks)), end: within.end)
    }

    /// Walks from `along` metres on `start` in `direction`, which may run against the segment's one-way: the walk
    /// keeps to it straight on, past junctions met mid-way and across a closed way's closing node, until it leaves
    /// the segment.
    ///
    /// - Returns: Why the walk stopped.
    private mutating func walk(from start: SegmentRows.StoredSegment, direction: TravelDirection, along: Double)
        throws(QueryError) -> Lookahead.End {
        let limit = findsBends ? distance + Self.beyond : distance
        var entry = Entry(stored: start, points: try junctionPoints(of: start), direction: direction,
                          along: Self.clamped(along, to: start.segment.length))
        var entryDistance = 0.0
        var step = StepStart(along: entry.along, distance: 0)
        var entering = true
        var onStart = true
        while true {
            // This road's points, its corners and the stretches travelled on it are looked through once a stretch.
            try entry.stored.file.spend(
                ReadBudget.branch + entry.points.count + entry.segment.corners.count
                    + (covered[entry.segment.id]?.count ?? 0))
            let (point, stretch) = Self.next(entry)
            if entering {
                step = StepStart(along: entry.along, distance: entryDistance)
                path.append(PathStep(
                    segment: entry.segment.id, direction: entry.direction, along: step.along, distance: step.distance))
                legs.append(Leg(entry: entry, distance: step.distance))
            }
            let nodeDistance = step.ahead(point.along, entry.direction)
            covered[entry.segment.id, default: []].append(stretch)
            try carry(entry.stored)
            if asked == nil { collectCorners(on: entry, from: entryDistance, to: nodeDistance, measuredFrom: step) }
            reached = min(nodeDistance, limit)
            if nodeDistance >= distance, asked == nil {
                asked = Asked(path: path.count, forks: forks.count, end: .reachedDistance)
            }
            if nodeDistance >= limit { return .reachedDistance }

            let straightOn = BranchKey(entry.segment.id, entry.direction, point.along)
            let staying = Self.across(entry, at: point)
            func stays(_ key: BranchKey) -> Bool { key == straightOn || key == staying }
            var open: [Entry] = []
            for branch in try branches(at: point) {
                try branch.stored.file.spend(covered[branch.segment.id]?.count ?? 0)
                if isOpen(branch, exempt: onStart && stays(branch.key)) { open.append(branch) }
            }
            guard var chosen = open.first else { return .noContinuation(at: nodeDistance) }
            if open.count > 1 {
                // The turn onto each branch is measured along its line and this road's.
                let vertices = open.reduce(entry.segment.geometry.count) { $0 + $1.segment.geometry.count }
                try entry.stored.file.spend(vertices * MemoryLayout<CLLocationCoordinate2D>.stride)
                let (choice, reason) = try choose(among: open, arrivingOn: entry, over: stretch)
                chosen = choice
                forks.append(Fork(
                    distance: nodeDistance, chosen: choice.branch,
                    alternatives: open.filter { $0.key != choice.key }.map(\.branch), reason: reason))
            }
            // Straight on along the same segment continues its step; across a closing node it starts a new one, but
            // the walk is still on the user's segment.
            entering = chosen.key != straightOn
            onStart = onStart && stays(chosen.key)
            entry = chosen
            entryDistance = nodeDistance
        }
    }

    /// The branch that carries `entry` on across its segment's closing node, when the segment is a closed way and
    /// `point` is that node: onto its start travelling forward, onto its end travelling backward.
    private static func across(_ entry: Entry, at point: JunctionPoint) -> BranchKey? {
        let segment = entry.segment
        guard segment.startNode == segment.endNode, segment.length > 0 else { return nil }
        switch entry.direction {
        case .forward: return point.along == segment.length ? BranchKey(segment.id, .forward, 0) : nil
        case .backward: return point.along == 0 ? BranchKey(segment.id, .backward, segment.length) : nil
        }
    }

    // MARK: Corners

    /// Reports the corners of `entry`'s segment whose apex lies on the stretch travelled, from `start` to `end` metres
    /// ahead of the position, and within the walk's distance. Distances count from `step`; they, the turns and the
    /// order follow the direction of travel.
    private mutating func collectCorners(
        on entry: Entry, from start: Double, to end: Double, measuredFrom step: StepStart
    ) {
        let forward = entry.direction == .forward
        func ahead(_ along: Double) -> Double { step.ahead(along, entry.direction) }
        let ordered: [Corner] = forward ? entry.segment.corners : entry.segment.corners.reversed()
        for corner in ordered {
            let apex = ahead(corner.apexDistance)
            guard apex >= start, apex <= end, apex <= distance,
                  reported.insert(CornerKey(segment: entry.segment.id, ordinal: corner.ordinal)).inserted
            else { continue }
            corners.append(UpcomingCorner(
                turn: forward ? corner.turn : (corner.turn == .left ? .right : .left), minRadius: corner.minRadius,
                entry: ahead(forward ? corner.entry : corner.exit), apex: apex,
                exit: ahead(forward ? corner.exit : corner.entry), apexCoordinate: corner.apex,
                segment: entry.segment.id, afterFork: !forks.isEmpty))
        }
    }
}
