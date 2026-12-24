import Foundation

/// The matching of a recorded track: the likeliest way through all its fixes, by the model of ``RoadMatcher``
/// (``MatchModel``), and the stretches of road on it.
///
/// It is a Viterbi pass. For every fix it keeps the likeliest way to each place near it and to being on no known road,
/// then follows the best one back from the end. The track falls into runs at its gaps, each matched by itself. The work
/// comes in small steps (``advance()``), so its owner can do other things in between.
///
/// Not `Sendable`: it reads the files of the reader actor that owns it.
struct TrackMatcher {
    /// The state of being on no known road, beside the places by their index.
    private static let offRoad = -1

    /// One fix of a run: the states the rider can be in there, each with the cost of the likeliest way to it.
    private struct Step {
        var fix: PositionFix
        let places: [MatchPlace]
        let offRoad: Double
        /// The state at the step before that the likeliest way to each place comes from.
        let origins: [Int]
        let offRoadOrigin: Int
    }

    /// Where the rider was at one fix.
    private struct Stop {
        let fix: PositionFix
        /// Nil on no known road.
        let place: MatchPlace?
        let startsRun: Bool
    }

    /// A gap in the track, and the search for the way over it.
    private struct Gap {
        var search: RoadGraphSearch
        let end: MatchPlace
        /// What the search has used of its ``ReadBudget``. Other calls run on the reader's budget between its pieces.
        var spent = 0
    }

    private let files: [LayerFile]
    private var graph: RoadGraph
    private let fixes: [PositionFix]
    private var nextFix = 0
    private var run: [Step] = []
    private var stops: [Stop] = []
    private var nextStop = 1
    private var gap: Gap?
    private var line = Line()
    private var offRoadLength = 0.0
    private var unsureLength = 0.0

    init(_ track: [PositionFix], files: [LayerFile], graphSize: Int = RoadGraph.maximumSize) {
        self.files = files
        graph = RoadGraph(files: files, maximumSize: graphSize)
        fixes = Self.counting(track)
    }

    /// Does the next step of the work: weighs one fix, or, once all are weighed, lays the way between two of them. The
    /// search for the way over a gap can take thousands of steps.
    ///
    /// - Returns: False when there was nothing left to do.
    mutating func advance() throws(QueryError) -> Bool {
        if let gap {
            // It goes on with what is kept, too: finding a dropped road again reads the whole table.
            files.budget?.restart(after: gap.spent)
        } else {
            graph.startStep()
        }
        defer { gap?.spent = files.budget?.spent ?? 0 }
        if nextFix < fixes.count {
            try weigh(fixes[nextFix])
            nextFix += 1
            if nextFix == fixes.count { settle() }
            return true
        }
        guard nextStop < stops.count else { return false }
        let (from, to) = (stops[nextStop - 1], stops[nextStop])
        if gap != nil {
            if try gap?.search.advance(in: &graph) == true { return true }
            bridge(from: from.fix, to: to.fix)
        } else if to.startsRun {
            gap = try plainGap(from: from, to: to)
            if gap != nil { return true }
            bridge(from: from.fix, to: to.fix)
        } else {
            try lay(from: from, to: to)
        }
        nextStop += 1
        return true
    }

    /// The answer, once ``advance()`` has nothing left to do.
    func result() throws(QueryError) -> MatchedTrack {
        var dates: [String] = []
        for file in files {
            if let date = try file.dataDate() { dates.append(date) }
        }
        let stretches = line.stretches
        return MatchedTrack(
            stretches: stretches, matchedLength: stretches.reduce(0) { $0 + $1.to - $1.from },
            offRoadLength: offRoadLength, unsureLength: unsureLength, dataDate: dates.min() ?? "")
    }

    // MARK: Which fixes count

    /// The fixes of `track` that say something, in the order recorded. Their dates ascend, except where the clock was
    /// set back; ``MatchModel/leads(from:to:)`` finds a gap there.
    private static func counting(_ track: [PositionFix]) -> [PositionFix] {
        let usable = track.filter { fix in
            Geodesy.isValid(fix.coordinate) && fix.time.timeIntervalSinceReferenceDate.isFinite
                && fix.accuracy >= 0 && !MatchModel.isTooCoarse(fix)
        }
        var counting: [PositionFix] = []
        for (index, fix) in usable.enumerated() {
            if let last = counting.last, fix.time <= last.time {
                // Late or dated in the past, when the next fix goes on from the last one.
                if index + 1 < usable.count, usable[index + 1].time > last.time { continue }
                if counting.count > 1, counting[counting.count - 2].time < fix.time {
                    // The last one was dated in the future: this fix goes on from the one before it.
                    counting.removeLast()
                } else if last.time.timeIntervalSince(fix.time) <= MatchModel.maximumGap {
                    continue
                }
            }
            counting.append(fix)
        }
        return counting
    }

    // MARK: Weighing the fixes

    private mutating func weigh(_ fix: PositionFix) throws(QueryError) {
        if let last = run.last?.fix {
            if MatchModel.isStanding(fix, since: last) {
                run[run.count - 1].fix.time = fix.time
                return
            }
            if !MatchModel.leads(from: last, to: fix) { settle() }
        }
        run.append(try step(to: fix, from: run.last))
    }

    /// The states at `fix`, each reached from the state of `previous` that makes it likeliest.
    private mutating func step(to fix: PositionFix, from previous: Step?) throws(QueryError) -> Step {
        var places = try graph.places(near: fix, holding: Set((previous?.places ?? []).map(\.road)))
        var offRoad = MatchModel.offRoadCost(fix)
        var origins = places.map { _ in Self.offRoad }
        var offRoadOrigin = Self.offRoad
        if let previous {
            let (straight, deviation) = Self.measure(from: previous.fix, to: fix)
            let limit = MatchModel.longestRoute(straight: straight, deviation: deviation)
            var arrivals = places.map { _ in previous.offRoad + MatchModel.joining }
            var departure = previous.offRoad
            for (origin, before) in previous.places.enumerated() where before.cost < MatchModel.negligible {
                if before.cost + MatchModel.leaving < departure {
                    (departure, offRoadOrigin) = (before.cost + MatchModel.leaving, origin)
                }
                guard !places.isEmpty else { continue }
                let search = try RoadGraphSearch(from: before, within: limit, in: &graph)
                for (index, place) in places.enumerated() {
                    let cost = before.cost + search.stepCost(to: place, straight: straight, deviation: deviation)
                    if cost < arrivals[index] { (arrivals[index], origins[index]) = (cost, origin) }
                }
            }
            for index in places.indices { places[index].cost += arrivals[index] }
            offRoad += departure
        }
        let least = min(offRoad, places.map(\.cost).min() ?? .infinity)
        for index in places.indices { places[index].cost -= least }
        return Step(fix: fix, places: places, offRoad: offRoad - least, origins: origins, offRoadOrigin: offRoadOrigin)
    }

    /// Ends the run: adds the stops of the likeliest way through it.
    private mutating func settle() {
        guard let last = run.last else { return }
        var state = Self.offRoad
        if let best = last.places.indices.min(by: { last.places[$0].cost < last.places[$1].cost }),
           last.places[best].cost < last.offRoad {
            state = best
        }
        var settled: [Stop] = []
        for (index, step) in run.enumerated().reversed() {
            let isOffRoad = state == Self.offRoad
            settled.append(Stop(fix: step.fix, place: isOffRoad ? nil : step.places[state], startsRun: index == 0))
            state = isOffRoad ? step.offRoadOrigin : step.origins[state]
        }
        stops += settled.reversed()
        run = []
    }

    /// The straight line between two fixes in metres, and the deviation the way along the roads is judged by.
    private static func measure(from: PositionFix, to: PositionFix) -> (straight: Double, deviation: Double) {
        (Geodesy.distance(from.coordinate, to.coordinate), MatchModel.deviation(accuracy: to.accuracy))
    }

    // MARK: Laying the way

    /// Adds what lies between two stops of one run: road, known not to be one, or unknown.
    private mutating func lay(from: Stop, to: Stop) throws(QueryError) {
        let (straight, deviation) = Self.measure(from: from.fix, to: to.fix)
        guard let start = from.place, let end = to.place else {
            offRoadLength += straight
            line.end()
            return
        }
        try graph.hold(start.road, near: from.fix)
        let limit = MatchModel.longestRoute(straight: straight, deviation: deviation)
        let search = try RoadGraphSearch(from: start, within: limit, in: &graph)
        switch search.step(to: end, straight: straight, deviation: deviation).way {
        case .alongTheRoads:
            for leg in search.legs(to: end) ?? [] { line.add(leg) }
        case .onTheRoad:
            // A rider who turned round did so at the place further ahead.
            let isAhead = start.direction == .forward ? end.along > start.along : end.along < start.along
            line.add(RoadGraphSearch.Leg(
                road: start.road, direction: isAhead ? start.direction : end.direction, from: start.along, to: end.along))
        case .unknown:
            unsureLength += straight
            line.end()
        }
    }

    /// The search for a road that is the plain connection between the ends of a gap; nil when there can't be one.
    private mutating func plainGap(from: Stop, to: Stop) throws(QueryError) -> Gap? {
        guard let start = from.place, let end = to.place else { return nil }
        try graph.hold(end.road, near: to.fix)
        guard let target = try graph.road(end.road)?.segment.geometry else { return nil }
        try graph.hold(start.road, near: from.fix)
        guard let source = try graph.road(start.road)?.segment.geometry else { return nil }
        let there = Geodesy.point(on: target, at: end.along)
        // Between the places, not the fixes: over a short gap the error of the fixes would decide.
        let straight = Geodesy.distance(Geodesy.point(on: source, at: start.along), there)
        let limit = min(
            straight * MatchModel.plainDetour, MatchModel.plainSpeed * to.fix.time.timeIntervalSince(from.fix.time))
        guard straight <= limit, straight <= MatchModel.longestPlainGap else { return nil }
        return Gap(search: RoadGraphSearch(from: start, within: limit, towards: there), end: end)
    }

    /// Adds what lies in a gap: the road that ``gap`` found, or unknown.
    private mutating func bridge(from: PositionFix, to: PositionFix) {
        if let gap, let legs = gap.search.legs(to: gap.end) {
            for leg in legs { line.add(leg) }
        } else {
            unsureLength += Geodesy.distance(from.coordinate, to.coordinate)
            line.end()
        }
        gap = nil
    }

    // MARK: The stretches

    /// The stretches of road so far. Legs that go on from each other on one road in one direction are one stretch; the
    /// little that the error of the fixes moves a rider back along it stays within it.
    private struct Line {
        private var ended: [RoadStretch] = []
        private var open: (last: RoadGraphSearch.Leg, from: Double, to: Double)?

        var stretches: [RoadStretch] {
            var line = self
            line.end()
            return line.ended
        }

        mutating func add(_ leg: RoadGraphSearch.Leg) {
            let (from, to) = (min(leg.from, leg.to), max(leg.from, leg.to))
            if let open, open.last.road == leg.road, open.last.direction == leg.direction, open.last.to == leg.from {
                self.open = (leg, min(open.from, from), max(open.to, to))
            } else {
                end()
                open = (leg, from, to)
            }
        }

        /// The next leg doesn't go on from the last one.
        mutating func end() {
            if let open, open.from < open.to {
                ended.append(RoadStretch(way: open.last.road, from: open.from, to: open.to))
            }
            open = nil
        }
    }
}
