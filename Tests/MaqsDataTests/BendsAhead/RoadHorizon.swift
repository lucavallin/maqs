import CoreLocation
@testable import MaqsData

/// The road ahead of a place, for the bends-ahead prototype: the package's own answer, and every way on beside it.
struct RoadHorizon {
    typealias Leg = SimulatedRide.Leg

    /// One way on from the user's place.
    struct Path {
        var legs: [Leg] = []
        /// Metres ahead where the path had more than one way on.
        var forks: [Double] = []
        var length: Double { legs.reduce(0) { $0 + $1.length } }
    }

    struct Ahead {
        let bend: Bend
        /// Metres ahead of the user; `entry` is negative inside the bend.
        let entry: Double
        /// Whether a fork lies between the user and the tightest part.
        let afterFork: Bool
        let setting: UpcomingBend.Setting
    }

    /// The most ways on that are followed at once.
    static let mostPaths = 64

    let files: [LayerFile]

    /// The bends of the likeliest way on, as `cornersAhead` gives them.
    func likeliest(
        from road: RoadGraph.Road, _ direction: TravelDirection, at along: Double, distance: Double
    ) throws -> [Ahead] {
        files.budget?.restart()
        var walk = LookaheadWalk(files: files, distance: distance)
        return try walk.run(from: road.stored, direction: direction, along: along).bends.map { bend in
            Ahead(
                bend: Bend(
                    turn: bend.turn, angle: bend.angle, radius: bend.radius,
                    entry: bend.entry, tightest: bend.tightest, exit: bend.exit,
                    vertexCount: bend.vertexCount, peak: (0, 0), coordinate: bend.coordinate),
                entry: bend.entry, afterFork: bend.afterFork, setting: bend.setting)
        }
    }

    /// The corners `cornersAhead` gives today, with the radius the files hold. They carry no angle.
    func published(
        from road: RoadGraph.Road, _ direction: TravelDirection, at along: Double, distance: Double,
        in graph: inout RoadGraph
    ) throws -> [Ahead] {
        files.budget?.restart()
        var walk = LookaheadWalk(files: files, distance: distance, findsBends: false)
        return try walk.run(from: road.stored, direction: direction, along: along).corners.map { corner in
            let junction = try graph.road(corner.segment)?.segment.junction
            return Ahead(
                bend: Bend(
                    turn: corner.turn, angle: 180, radius: corner.minRadius,
                    entry: corner.entry, tightest: corner.apex, exit: corner.exit, vertexCount: 0, peak: (0, 0),
                    coordinate: corner.apexCoordinate),
                entry: corner.entry, afterFork: corner.afterFork, setting: junction == nil ? .road : .roundabout)
        }
    }

    /// The legs and forks of a walk's answer, for the trips.
    static func path(of ahead: Lookahead, distance: Double) -> Path {
        let end = if case .noContinuation(let at) = ahead.end { at } else { distance }
        var path = Path(forks: ahead.forks.map(\.distance).filter { $0 < end })
        for (index, step) in ahead.path.enumerated() {
            let next = index + 1 < ahead.path.count ? ahead.path[index + 1].distance : end
            let length = max(0, next - step.distance)
            path.legs.append(Leg(
                road: step.segment, from: step.along, to: step.along + (step.direction == .forward ? length : -length)))
        }
        return path
    }

    /// Every way on, up to ``mostPaths``.
    func all(
        from road: RoadGraph.Road, _ direction: TravelDirection, at along: Double, distance: Double,
        in graph: inout RoadGraph
    ) throws -> [Path] {
        var done: [Path] = []
        var open = [(path: Path(), road: road, direction: direction, along: along)]
        while let next = open.popLast() {
            var path = next.path
            let left = distance - path.length
            let isForward = next.direction == .forward
            let point = (isForward ? next.road.points : next.road.points.reversed()).first {
                (isForward ? $0.along - next.along : next.along - $0.along) > 0.01
            }
            guard let point, abs(point.along - next.along) < left, done.count + open.count < Self.mostPaths else {
                let end = next.along + (isForward ? left : -left)
                path.legs.append(Leg(road: next.road.segment.id, from: next.along, to: min(max(0, end), next.road.segment.length)))
                done.append(path)
                continue
            }
            path.legs.append(Leg(road: next.road.segment.id, from: next.along, to: point.along))
            let branches = try graph.branches(at: point).filter { branch in
                // Not back the way the user came.
                !(branch.road == next.road.segment.id && branch.direction != next.direction
                    && abs(branch.along - point.along) < 1)
            }
            if branches.isEmpty { done.append(path) }
            if branches.count > 1 { path.forks.append(path.length) }
            for branch in branches {
                guard let road = try graph.road(branch.road) else { continue }
                open.append((path, road, branch.direction, branch.along))
            }
        }
        return done
    }

    /// The bends of `path`, nearest first, those the user has left behind excepted.
    func bends(on path: Path, in graph: inout RoadGraph) throws -> [Ahead] {
        guard let first = path.legs.first, let start = try graph.road(first.road) else { return [] }
        let back = first.direction == .forward
            ? max(0, first.from - LookaheadWalk.behind) : min(start.segment.length, first.from + LookaheadWalk.behind)
        let behind = abs(first.from - back)
        var line = behind > 0.05 ? SimulatedRide.piece(of: start.segment.geometry, from: back, to: first.from) : []
        var ends: [(distance: Double, isRoundabout: Bool)] = []
        var length = 0.0
        for leg in path.legs {
            guard let road = try graph.road(leg.road) else { continue }
            length += leg.length
            ends.append((length, road.segment.junction == "roundabout" || road.segment.junction == "circular"))
            guard leg.length > 0.05 else { continue }
            for point in SimulatedRide.piece(of: road.segment.geometry, from: leg.from, to: leg.to) {
                if let last = line.last, Geodesy.distance(last, point) < 0.05 { continue }
                line.append(point)
            }
        }
        return BendFinder.bends(on: line).compactMap { bend in
            guard bend.exit > behind else { return nil }
            let tightest = bend.tightest - behind
            let isRound = ends.first { $0.distance >= tightest }?.isRoundabout ?? false
            return Ahead(
                bend: bend, entry: bend.entry - behind, afterFork: path.forks.contains { $0 < tightest },
                setting: isRound ? .roundabout : Self.isTurning(bend, at: path.forks.map { $0 + behind }) ? .junction : .road)
        }
    }

    /// Whether most of a bend's turn is made at a junction, which makes it a turning and not a bend.
    static func isTurning(_ bend: Bend, at forks: [Double]) -> Bool {
        bend.peak.share >= 0.5 && forks.contains { abs($0 - bend.peak.at) < 6 }
    }
}
