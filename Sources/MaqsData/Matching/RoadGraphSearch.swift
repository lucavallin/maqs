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
    }

    private let start: MatchPlace
    private let limit: Double
    private var entries: [Heading: [Entry]] = [:]

    init(from start: MatchPlace, within limit: Double, in graph: inout RoadGraph) throws(QueryError) {
        self.start = start
        self.limit = limit
        var reached: Set<LookaheadWalk.BranchKey> = []
        let first = Heading(road: start.road, direction: start.direction)
        var open = [Entry(heading: first, along: start.along, distance: 0)]
        while let nearest = open.indices.min(by: { open[$0].distance < open[$1].distance }) {
            let entry = open.remove(at: nearest)
            let heading = entry.heading
            guard reached.insert(LookaheadWalk.BranchKey(heading.road, heading.direction, entry.along)).inserted,
                  let road = try graph.road(heading.road) else { continue }
            entries[heading, default: []].append(entry)
            try graph.spend(road.points.count, on: road)
            let isForward = heading.direction == .forward
            let entrance = isForward ? 0 : road.segment.length
            for point in isForward ? road.points : road.points.reversed() {
                let ahead = isForward ? point.along - entry.along : entry.along - point.along
                // Not the end this road is entered at: a user on it is past the choice between the roads there.
                guard ahead > 0 || (ahead == 0 && point.along != entrance) else { continue }
                guard entry.distance + ahead <= limit else { break }
                let branches = try graph.branches(at: point)
                try graph.spend(branches.count, on: road)
                for branch in branches {
                    // This road at this very place: straight on is still this entry, and the other way is a U-turn.
                    if branch.road == heading.road, abs(branch.along - point.along) < 1 { continue }
                    // All open entries are looked through for the nearest.
                    try graph.spend(ReadBudget.row + open.count, on: road)
                    open.append(Entry(
                        heading: Heading(road: branch.road, direction: branch.direction), along: branch.along,
                        distance: entry.distance + ahead))
                }
            }
        }
    }

    /// Metres along the roads to `place`; nil when it can't be reached within the limit.
    func distance(to place: MatchPlace) -> Double? {
        let entered = entries[Heading(road: place.road, direction: place.direction)] ?? []
        let ways = entered.compactMap { entry -> Double? in
            let ahead = place.direction == .forward ? place.along - entry.along : entry.along - place.along
            return ahead >= 0 && entry.distance + ahead <= limit ? entry.distance + ahead : nil
        }
        return ways.min()
    }

    /// The cost of being at `place` one fix after the start, `straight` metres from it: along the roads, or by turning
    /// round on the road, or by leaving the known roads and coming back, whichever costs least.
    func stepCost(to place: MatchPlace, straight: Double, deviation: Double) -> Double {
        var cost = MatchModel.leaving + MatchModel.joining
        if let route = distance(to: place) {
            cost = min(cost, MatchModel.stepCost(route: route, straight: straight, deviation: deviation))
        }
        if place.road == start.road {
            // Below zero when the error of the fixes moves the user back a little.
            let moved = place.direction == .forward ? place.along - start.along : start.along - place.along
            let turning = place.direction == start.direction ? 0 : MatchModel.turningRound
            cost = min(cost, turning + MatchModel.stepCost(route: moved, straight: straight, deviation: deviation))
        }
        return cost
    }
}
