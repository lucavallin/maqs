import CoreLocation

/// The ways along the roads from one place, up to a limit, by shortest distance.
///
/// It follows the roads as the user can: on in the place's direction, onto any road at a junction, never against a
/// one-way and never turning round. Turning round on a road is judged apart (``stepCost(to:straight:deviation:)``).
struct RoadGraphSearch {
    /// A road entered in a direction.
    private struct Heading: Hashable {
        let road: RoadSegment.ID
        let direction: TravelDirection
    }

    /// Where the search enters a road, and how far from the start that is.
    private struct Entry {
        let heading: Heading
        let along: Double
        let distance: Double
        /// The entry the way here comes from, by its place in ``entries``, and where it leaves that road; nil at the
        /// start.
        let origin: (entry: Int, along: Double)?
    }

    /// A stretch of one road on the way to a place, from where it is entered to where it is left.
    struct Leg: Equatable {
        let road: RoadSegment.ID
        let direction: TravelDirection
        let from: Double
        let to: Double
    }

    /// How the rider got from the start to a place one fix later.
    enum Way {
        /// Along the roads, by ``legs(to:)``.
        case alongTheRoads
        /// On the start's own road, by turning round or by the little that the error of the fixes moves a rider back.
        case onTheRoad
        /// Off the known roads and back, or over a gap in the data.
        case unknown
    }

    private let start: MatchPlace
    private let limit: Double
    private let target: CLLocationCoordinate2D?
    private let avoided: RoadSegment.ID?
    private var entries: [Entry] = []
    private var entered: [Heading: [Int]] = [:]
    /// The entries found and not followed yet.
    private var open: [Entry]
    private var reached: Set<LookaheadWalk.BranchKey> = []

    /// The whole search from `start` up to `limit` metres.
    ///
    /// - Parameter avoided: A road that is not entered, to find the way without it.
    init(
        from start: MatchPlace, within limit: Double, avoiding avoided: RoadSegment.ID? = nil, in graph: inout RoadGraph
    ) throws(QueryError) {
        self.init(from: start, within: limit, avoiding: avoided)
        while try advance(in: &graph) {}
    }

    /// A search for ``advance(in:)`` to carry out. With a `target` it only follows roads by which a way within the limit
    /// can still lead there, which keeps a search over kilometres small.
    init(
        from start: MatchPlace, within limit: Double, towards target: CLLocationCoordinate2D? = nil,
        avoiding avoided: RoadSegment.ID? = nil
    ) {
        self.avoided = avoided
        self.start = start
        self.limit = limit
        self.target = target
        let first = Heading(road: start.road, direction: start.direction)
        open = [Entry(heading: first, along: start.along, distance: 0, origin: nil)]
    }

    /// Follows one road from the nearest place it is entered at.
    ///
    /// - Returns: False when there was nothing left to follow.
    mutating func advance(in graph: inout RoadGraph) throws(QueryError) -> Bool {
        guard let nearest = open.indices.min(by: { open[$0].distance < open[$1].distance }) else { return false }
        let entry = open.remove(at: nearest)
        let heading = entry.heading
        guard reached.insert(LookaheadWalk.BranchKey(heading.road, heading.direction, entry.along)).inserted,
              let road = try graph.road(heading.road) else { return true }
        let index = entries.count
        entries.append(entry)
        entered[heading, default: []].append(index)
        try graph.spend(road.points.count, on: road)
        let isForward = heading.direction == .forward
        let entrance = isForward ? 0 : road.segment.length
        for point in isForward ? road.points : road.points.reversed() {
            let ahead = isForward ? point.along - entry.along : entry.along - point.along
            // Not the end this road is entered at: a user on it is past the choice between the roads there.
            guard ahead > 0 || (ahead == 0 && point.along != entrance) else { continue }
            guard entry.distance + ahead <= limit else { break }
            if let target, entry.distance + ahead + Geodesy.distance(point.coordinate, target) > limit + Self.slack {
                continue
            }
            let branches = try graph.branches(at: point)
            try graph.spend(branches.count, on: road)
            for branch in branches {
                // This road at this very place: straight on is still this entry, and the other way is a U-turn.
                if branch.road == heading.road, abs(branch.along - point.along) < 1 { continue }
                if branch.road == avoided { continue }
                // All open entries are looked through for the nearest.
                try graph.spend(ReadBudget.branch + open.count, on: road)
                open.append(Entry(
                    heading: Heading(road: branch.road, direction: branch.direction), along: branch.along,
                    distance: entry.distance + ahead, origin: (index, point.along)))
            }
        }
        return true
    }

    /// Metres by which a stored length can differ from the line it was measured on.
    private static let slack = 1.0

    /// Metres along the roads to `place`; nil when it can't be reached within the limit.
    func distance(to place: MatchPlace) -> Double? {
        arrival(at: place)?.distance
    }

    /// The shortest way along the roads to `place`, road by road; nil when it can't be reached within the limit.
    func legs(to place: MatchPlace) -> [Leg]? {
        guard let arrival = arrival(at: place) else { return nil }
        var legs: [Leg] = []
        var left = place.along
        var next: Int? = arrival.entry
        while let index = next {
            let entry = entries[index]
            legs.append(Leg(road: entry.heading.road, direction: entry.heading.direction, from: entry.along, to: left))
            left = entry.origin?.along ?? 0
            next = entry.origin?.entry
        }
        return legs.reversed()
    }

    /// The entry the shortest way to `place` ends with, and how long that way is.
    private func arrival(at place: MatchPlace) -> (entry: Int, distance: Double)? {
        var nearest: (entry: Int, distance: Double)?
        for index in entered[Heading(road: place.road, direction: place.direction)] ?? [] {
            let entry = entries[index]
            let ahead = place.direction == .forward ? place.along - entry.along : entry.along - place.along
            guard ahead >= 0, entry.distance + ahead <= min(limit, nearest?.distance ?? .infinity) else { continue }
            nearest = (index, entry.distance + ahead)
        }
        return nearest
    }

    /// The cost of being at `place` one fix after the start, `straight` metres from it (``step(to:straight:deviation:)``).
    func stepCost(to place: MatchPlace, straight: Double, deviation: Double) -> Double {
        step(to: place, straight: straight, deviation: deviation).cost
    }

    /// How the rider got to `place` one fix after the start, `straight` metres from it, and what that costs: along the
    /// roads, or by turning round on the road, or by leaving the known roads and coming back, whichever costs least.
    func step(to place: MatchPlace, straight: Double, deviation: Double) -> (way: Way, cost: Double) {
        var step = (way: Way.unknown, cost: MatchModel.leaving + MatchModel.joining)
        if let route = distance(to: place) {
            let cost = MatchModel.stepCost(route: route, straight: straight, deviation: deviation)
            if cost < step.cost { step = (.alongTheRoads, cost) }
        }
        if place.road == start.road {
            // Below zero when the error of the fixes moves the user back a little.
            let moved = place.direction == .forward ? place.along - start.along : start.along - place.along
            let turning = place.direction == start.direction ? 0 : MatchModel.turningRound
            let cost = turning + MatchModel.stepCost(route: moved, straight: straight, deviation: deviation)
            if cost < step.cost { step = (.onTheRoad, cost) }
        }
        return step
    }
}
