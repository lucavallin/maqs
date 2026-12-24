import Foundation

/// A place the rider may be at: a road, a direction along it and how far along it, with a cost (``MatchModel``).
struct MatchPlace: Sendable {
    let road: RoadSegment.ID
    let direction: TravelDirection
    /// Metres from the road's first vertex, in drawing direction.
    let along: Double
    /// How badly the place fits: the last fix alone when ``RoadGraph`` finds it, all fixes so far in a ``MatchState``.
    var cost: Double
}

/// What the fixes so far say: how likely each place near the last one is, and how likely it is that the rider is on
/// none of the known roads. It is the forward pass of a hidden Markov model with those as its states.
struct MatchState: Sendable {
    /// The last fix that counted, with the time of the last one that came.
    private(set) var fix: PositionFix
    /// The places near the last fix. The likeliest state, one of these or ``offRoad``, costs 0.
    let places: [MatchPlace]
    /// The cost of being on no known road.
    let offRoad: Double

    /// The state after `fix`, continuing from `previous` unless the fix is too far from it in time or space, or dated
    /// before it.
    ///
    /// - Precondition: `fix` is a real position and not too coarse (``MatchModel/isTooCoarse(_:)``).
    init(_ fix: PositionFix, after previous: MatchState?, in graph: inout RoadGraph) throws(QueryError) {
        let previous = previous.flatMap { $0.leads(to: fix) ? $0 : nil }
        var places = try graph.places(near: fix, holding: Set((previous?.places ?? []).map(\.road)))
        var offRoad = MatchModel.offRoadCost(fix)
        if let previous {
            let straight = Geodesy.distance(previous.fix.coordinate, fix.coordinate)
            let deviation = MatchModel.deviation(accuracy: fix.accuracy)
            let limit = MatchModel.longestRoute(straight: straight, deviation: deviation)
            var arrivals = places.map { _ in [previous.offRoad + MatchModel.joining] }
            var departures = [previous.offRoad]
            for before in previous.places where before.cost < MatchModel.negligible {
                departures.append(before.cost + MatchModel.leaving)
                guard !places.isEmpty else { continue }
                let search = try RoadGraphSearch(from: before, within: limit, in: &graph)
                for (index, place) in places.enumerated() {
                    arrivals[index].append(
                        before.cost + search.stepCost(to: place, straight: straight, deviation: deviation))
                }
            }
            for index in places.indices { places[index].cost += MatchModel.total(arrivals[index]) }
            offRoad += MatchModel.total(departures)
        }
        let least = min(offRoad, places.map(\.cost).min() ?? .infinity)
        for index in places.indices { places[index].cost -= least }
        self.fix = fix
        self.places = places
        self.offRoad = offRoad - least
    }

    /// This state at the time of `next` when the rider stands still there; nil when `next` says something new.
    ///
    /// The fixes of a rider who waits at a light repeat one position, each with another error. Counted one by one, their
    /// jumping back and forth would first turn the rider round and then take them off the road.
    func resting(at next: PositionFix) -> MatchState? {
        guard let speed = next.speed, speed >= 0, speed < MatchModel.standingSpeed, next.accuracy >= fix.accuracy,
              Geodesy.distance(fix.coordinate, next.coordinate) <= MatchModel.standingReach(accuracy: next.accuracy),
              leads(to: next) else { return nil }
        var state = self
        state.fix.time = next.time
        return state
    }

    /// Whether `next` can continue this state: later, by at most ``MatchModel/maximumGap``, and no further away than
    /// ``MatchModel/maximumSpeed`` allows once both fixes' accuracies are taken off.
    private func leads(to next: PositionFix) -> Bool {
        let seconds = next.time.timeIntervalSince(fix.time)
        let distance = Geodesy.distance(fix.coordinate, next.coordinate) - fix.accuracy - next.accuracy
        return seconds > 0 && seconds <= MatchModel.maximumGap && distance <= MatchModel.maximumSpeed * seconds
    }

    /// The answer: the likeliest place when it beats every other place, and being on no known road, by
    /// ``MatchModel/margin``.
    ///
    /// Places within ``MatchModel/samePlace`` metres of road of the best one, ahead of it or behind it, don't compete
    /// with it but count with it. Another road, another leg of a switchback and the other direction do compete.
    func match(in graph: inout RoadGraph) throws(QueryError) -> RoadMatch {
        guard let best = places.indices.min(by: { places[$0].cost < places[$1].cost }) else { return .offKnownRoads }
        let place = places[best]
        let onward = try RoadGraphSearch(from: place, within: MatchModel.samePlace, in: &graph)
        var together = [place.cost]
        var hasRival = false
        for (index, other) in places.enumerated() where index != best && other.cost < place.cost + MatchModel.margin {
            var isTogether = onward.distance(to: other) != nil
            if !isTogether {
                isTogether = try RoadGraphSearch(from: other, within: MatchModel.samePlace, in: &graph)
                    .distance(to: place) != nil
            }
            if isTogether { together.append(other.cost) } else { hasRival = true }
        }
        let onRoad = MatchModel.total(together)
        if offRoad + MatchModel.margin <= onRoad { return .offKnownRoads }
        guard !hasRival, onRoad + MatchModel.margin <= offRoad else { return .unsure }
        // Gone when the files were replaced while the rider stood still.
        guard let road = try graph.road(place.road) else { return .offKnownRoads }
        return .road(RoadPosition(segment: road.segment, direction: place.direction, along: place.along))
    }
}
