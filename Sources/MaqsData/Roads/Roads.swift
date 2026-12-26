import CoreLocation
import Foundation

/// Road segments from the installed curvature files: what lies near a position, a segment by its way id, and the
/// corners ahead of a user on a road. ``RoadMatcher`` finds the road a user is on.
///
/// Several files are read together (Triveneto and Veneto may both be installed); a way found in more than one
/// comes back once, from the first file in the order given. With no files every query answers empty.
public actor Roads {
    private(set) var files: [LayerFile]
    /// How often the files were replaced, for work that lets other calls in between.
    private(set) var filesVersion = 0
    /// The roads the matchers have read.
    private var graph: RoadGraph

    /// The region and segment ``cornersAhead(from:distance:)`` starts from for `segment`; for tests of the lookup.
    func startForTesting(of segment: RoadSegment) throws(QueryError) -> (region: String, segment: RoadSegment)? {
        try SegmentRows.start(of: segment, in: files).map { ($0.file.region, $0.segment) }
    }

    /// Opens every file or none.
    ///
    /// It opens and checks the files synchronously, on the caller's thread. On the main actor, pass `[]` and then
    /// `await` ``setFiles(_:)`` with the files, which opens them on the reader.
    ///
    /// - Throws: ``QueryError`` naming the first file that cannot be opened, is not a curvature file, is damaged, or
    ///   repeats another file's region.
    public init(files: [URL]) throws(QueryError) {
        try self.init(files: files, limit: ReadBudget.call)
    }

    /// ``init(files:)`` with another limit for each call's ``ReadBudget``, for tests.
    init(files: [URL], limit: Int) throws(QueryError) {
        self.files = try LayerFile.openAll(files, as: .curvature, limit: limit)
        self.graph = RoadGraph(files: self.files)
    }

    /// Replaces the files this reader answers from, opening every one or none: when one fails the previous files
    /// stay in place.
    ///
    /// Call it after `MaqsCore` installs, updates or removes a pack. Apple's SQLite cannot read an open file after
    /// it is deleted or renamed over, so until you call it, queries on a replaced file may throw
    /// ``QueryError/unreadable(file:)``.
    ///
    /// - Throws: what ``init(files:)`` throws.
    public func setFiles(_ urls: [URL]) throws(QueryError) {
        files = try LayerFile.openAll(urls, as: .curvature)
        graph = RoadGraph(files: files)
        filesVersion += 1
    }

    /// The segments within `within` metres of `position`, nearest first.
    ///
    /// Each result carries the nearest point's distance along the segment and the drawing-direction heading there.
    /// The nearest is not always the road the user is on; ``RoadMatcher`` finds that one. A way found in more than
    /// one file is returned once, from the first file.
    ///
    /// - Parameters:
    ///   - position: A real position; the no-fix value and non-finite values are rejected.
    ///   - within: 1...500 metres.
    ///   - limit: 1...100.
    /// - Returns: At most `limit` segments, nearest first, each with its distance, the distance along it and the
    ///   heading at the nearest point.
    /// - Throws: ``QueryError/invalidInput(_:)`` for a position or a bound out of range, before any file is read;
    ///   ``QueryError/corruptData(file:detail:)`` for a stored geometry that is not a valid polyline, a stored value
    ///   longer than 16 MiB, a file SQLite finds damaged, or one with far more roads near the position than a real map
    ///   has; ``QueryError/unreadable(file:)`` when SQLite cannot read a file.
    public func segments(near position: CLLocationCoordinate2D, within: Double = 50, limit: Int = 20) throws(QueryError) -> [NearbySegment] {
        guard Geodesy.isValid(position) else { throw .invalidInput("position must be a real coordinate") }
        guard (1...500).contains(within) else { throw .invalidInput("within must be within 1...500 metres") }
        guard (1...100).contains(limit) else { throw .invalidInput("limit must be within 1...100") }

        files.budget?.restart()
        let box = QueryArea(circleAround: position, radius: within)

        var found: [Candidate] = []
        var seen: Set<Int64> = []
        for (index, file) in files.enumerated() {
            var thisFile: [Int64] = []
            for (rowID, id) in try SegmentRows.rows(in: box, of: file) {
                // The first file to hold a way answers for it, even when its copy is out of range.
                thisFile.append(id)
                if seen.contains(id) { continue }
                let row = try SegmentRows.row(rowID, in: file)
                let geometry = try SegmentRows.decode(row, in: file)
                guard let hit = Geodesy.nearestPoint(on: geometry, to: Self.position(position, beside: geometry)),
                      hit.distance <= within else { continue }
                try file.spend(ReadBudget.road)
                found.append(Candidate(row: row, geometry: geometry, file: file, fileIndex: index, hit: hit))
            }
            seen.formUnion(thisFile)
        }
        found.sort { a, b in
            if a.hit.distance != b.hit.distance { return a.hit.distance < b.hit.distance }
            if a.fileIndex != b.fileIndex { return a.fileIndex < b.fileIndex }
            return a.row.wayID < b.row.wayID
        }
        var results: [NearbySegment] = []
        for candidate in found.prefix(limit) {
            let segment = try SegmentRows.segment(candidate.row, geometry: candidate.geometry, in: candidate.file)
            results.append(NearbySegment(segment: segment, distance: candidate.hit.distance,
                                         along: candidate.hit.along, heading: candidate.hit.heading))
        }
        return results
    }

    /// The segment of the OSM way `id`, from the first file that holds it; nil when none does.
    ///
    /// - Throws: ``QueryError/corruptData(file:detail:)`` for a stored geometry that is not a valid polyline, a
    ///   stored value longer than 16 MiB or a file SQLite finds damaged; ``QueryError/unreadable(file:)`` when SQLite
    ///   cannot read a file.
    public func segment(_ id: RoadSegment.ID) throws(QueryError) -> RoadSegment? {
        files.budget?.restart()
        return try SegmentRows.lookUp(id, in: files)?.segment
    }

    /// The corners coming up within `distance` metres of a user on a road (``RoadMatcher``).
    ///
    /// The walk follows the road from the position through every open file, from junction to junction: the ends of
    /// segments and, in a file with the curvature layer's `junctions` table, the nodes where roads meet a segment
    /// mid-way. So a side road is a fork on the road it leaves, the stem of a T-junction turns onto the through road,
    /// and a roundabout drawn as one ring is walked round across its closing node.
    ///
    /// Where several branches lead on it guesses. It keeps the branches with the path's last road number (`ref`),
    /// then its last name, then its last `highway` class, each step only when it leaves a branch; tags are compared
    /// whole, trimmed, with whitespace collapsed and case ignored, and a branch without the tag never matches. Among
    /// what is left it takes the smallest turn, measured over 20 m either side of the junction (or the whole
    /// stretch, when shorter); ties go to the lower way id, then `forward`. Each guess is a ``Fork``, and the corners
    /// and bends past it are marked ``UpcomingCorner/afterFork`` and ``UpcomingBend/afterFork``, the turn made at
    /// the fork itself among the bends; ask again on every position update and a wrong guess is corrected once the
    /// user is through the junction.
    ///
    /// The walk never enters a segment against its effective one-way (``RoadSegment/oneway``), except that it keeps
    /// to the user's own segment in the direction given, straight on past junctions and across a ring's closing
    /// node. The exemption ends at the first junction where the walk takes any other branch: another road, or
    /// another pass of the same way. It never travels the stretch between two junctions twice, so a loop
    /// ends the walk.
    ///
    /// The ``Lookahead/bends`` are measured on the line of the road walked, from about 80 m behind the user on their own
    /// segment to 150 m past `distance`. The extra metres show a bend whole that begins before `distance`, and change
    /// nothing else in the answer: a damaged value out there ends the line and is not thrown.
    ///
    /// In a file without the `junctions` table (built before it) the walk knows segment ends only: it passes side
    /// roads that meet the segment mid-way without a fork, and where the road ends in the middle of another way it
    /// stops with ``Lookahead/End/noContinuation(at:)``.
    ///
    /// - Parameters:
    ///   - position: The matched position. Its segment is read again from the open files by its id; `along` is
    ///     clamped to 0...length, and at the very end it continues from the node, at distance 0.
    ///   - distance: Above 0 and at most 10,000 metres.
    /// - Returns: The bends and the corners ahead, nearest first, with the path the walk took, the forks where it
    ///   guessed and why it stopped.
    /// - Throws: ``QueryError/invalidInput(_:)`` for a distance out of range or an `along` that is not finite, before
    ///   any file is read; ``QueryError/unknownSegment(_:)`` when no open file holds the segment;
    ///   ``QueryError/corruptData(file:detail:)`` for a stored value that cannot be decoded or is longer than 16 MiB, a
    ///   file SQLite finds damaged, or one with far more roads on the way than a real map has;
    ///   ``QueryError/unreadable(file:)`` when SQLite cannot read a file.
    public func cornersAhead(from position: RoadPosition, distance: Double = 1_000) throws(QueryError) -> Lookahead {
        guard distance > 0, distance <= 10_000 else {
            throw .invalidInput("distance must be above 0 and at most 10000 metres")
        }
        guard position.along.isFinite else { throw .invalidInput("along must be a finite number") }
        files.budget?.restart()
        let interval = signposter.beginInterval(
            "lookahead", id: signposter.makeSignpostID(), "\(self.files.count, privacy: .public) files")
        var lookahead: Lookahead?
        defer {
            let steps = lookahead?.path.count ?? 0
            let corners = lookahead?.corners.count ?? 0
            signposter.endInterval(
                "lookahead", interval, "\(steps, privacy: .public) steps, \(corners, privacy: .public) corners")
        }
        guard let start = try SegmentRows.start(of: position.segment, in: files) else {
            throw .unknownSegment(position.segment.id)
        }
        var walk = LookaheadWalk(files: files, distance: distance)
        let result = try walk.run(from: start, direction: position.direction, along: position.along)
        lookahead = result
        return result
    }

    /// The state of a match after one more fix, and what it says (``RoadMatcher``).
    func match(_ fix: PositionFix, after state: MatchState?)
        throws(QueryError) -> (state: MatchState, match: RoadMatch) {
        graph.startStep()
        let next = if let resting = state?.resting(at: fix) {
            resting
        } else {
            try MatchState(fix, after: state, in: &graph)
        }
        return (next, try next.match(in: &graph))
    }

    /// `position` moved a full turn east or west when that brings it within 180° of longitude of `line`'s first
    /// vertex. ``Geodesy/nearestPoint(on:to:)`` measures in a local plane that does not wrap at ±180, so a way just
    /// across the line is measured from the moved position.
    private static func position(_ position: CLLocationCoordinate2D, beside line: [CLLocationCoordinate2D])
        -> CLLocationCoordinate2D {
        guard let first = line.first else { return position }
        let difference = position.longitude - first.longitude
        guard abs(difference) > 180 else { return position }
        return CLLocationCoordinate2D(
            latitude: position.latitude, longitude: position.longitude - (difference > 0 ? 360 : -360))
    }

    /// A row in range of the position, with its decoded geometry and where the position lies on it.
    private struct Candidate {
        var row: SegmentRows.Row
        var geometry: [CLLocationCoordinate2D]
        var file: LayerFile
        var fileIndex: Int
        var hit: (distance: Double, along: Double, heading: Double)
    }
}
