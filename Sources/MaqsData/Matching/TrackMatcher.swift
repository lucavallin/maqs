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

    /// One fix of a run: the states the user can be in there, each with the cost of the likeliest way to it.
    private struct Step {
        var fix: PositionFix
        let places: [MatchPlace]
        let offRoad: Double
        /// The state at the step before that the likeliest way to each place comes from.
        let origins: [Int]
        let offRoadOrigin: Int
    }

    /// Where the user was at one fix.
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
        var use = ReadBudget.Use()
    }

    private let files: [LayerFile]
    /// The date of each file's data.
    private let dates: [String]
    private var graph: RoadGraph
    private let fixes: [PositionFix]
    private var nextFix = 0
    private var run: [Step] = []
    private var stops: [Stop] = []
    private var nextStop = 1
    private var gap: Gap?
    private var line = Line()
    private var nextShort = 0
    private var elsewhere = Elsewhere()

    /// - Throws: ``QueryError`` for a file that doesn't say how old its data is, before any work is done.
    init(
        _ track: [PositionFix], files: [LayerFile], graphSize: Int = RoadGraph.maximumSize
    ) throws(QueryError) {
        self.files = files
        // The call before may have ended at the limit.
        files.budget?.restart()
        var dates: [String] = []
        for file in files { dates.append(try file.dataDate()) }
        self.dates = dates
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
            files.budget?.restart(after: gap.use)
        } else {
            graph.startStep()
        }
        defer {
            if gap != nil, let use = files.budget?.use { gap?.use = use }
        }
        if nextFix < fixes.count {
            try weigh(fixes[nextFix])
            nextFix += 1
            if nextFix == fixes.count { settle() }
            return true
        }
        guard nextStop < stops.count else { return try doubtNext() }
        let (from, to) = (stops[nextStop - 1], stops[nextStop])
        if to.startsRun {
            if try cross(from: from, to: to) { return true }
        } else {
            try lay(from: from, to: to)
        }
        nextStop += 1
        return true
    }

    /// The answer, once ``advance()`` has nothing left to do.
    func result() -> MatchedTrack {
        let stretches = line.stretches
        var lengths = elsewhere.lengths
        lengths.unsure += line.doubtedLength
        let used = graph.filesUsed.isEmpty ? dates : graph.filesUsed.map { dates[$0] }
        return MatchedTrack(
            stretches: stretches, matchedLength: stretches.reduce(0) { $0 + $1.to - $1.from },
            offRoadLength: lengths.offRoad, unsureLength: lengths.unsure, dataDate: used.min() ?? "")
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
            elsewhere.add(.offRoad, from: from.fix, to: to.fix)
            line.end()
            return
        }
        try graph.hold(start.road, near: from.fix)
        let limit = MatchModel.longestRoute(straight: straight, deviation: deviation)
        let search = try RoadGraphSearch(from: start, within: limit, in: &graph)
        switch search.step(to: end, straight: straight, deviation: deviation).way {
        case .alongTheRoads:
            elsewhere.end()
            for leg in search.legs(to: end) ?? [] { line.add(leg, at: nextStop) }
        case .onTheRoad:
            elsewhere.end()
            // A user who turned round did so at the place further ahead.
            let isAhead = start.direction == .forward ? end.along > start.along : end.along < start.along
            line.add(RoadGraphSearch.Leg(
                road: start.road, direction: isAhead ? start.direction : end.direction, from: start.along,
                to: end.along), at: nextStop)
        case .unknown:
            elsewhere.add(.unsure, from: from.fix, to: to.fix)
            line.end()
        }
    }

    /// Does the next step of the way over a gap.
    ///
    /// - Returns: Whether there is more to do. Then ``gap`` holds the search.
    private mutating func cross(from: Stop, to: Stop) throws(QueryError) -> Bool {
        do throws(QueryError) {
            if gap == nil {
                gap = try plainGap(from: from, to: to)
                if gap != nil { return true }
            } else if try gap?.search.advance(in: &graph) == true {
                return true
            }
        } catch {
            // Too much to look at for one gap. The rest of the track doesn't depend on it.
            guard files.budget?.isExceeded == true else { throw error }
            gap = nil
        }
        bridge(from: from.fix, to: to.fix)
        return false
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
            elsewhere.end()
            for leg in legs {
                line.add(leg, at: nil)
                graph.use(leg.road)
            }
        } else {
            elsewhere.add(.unsure, from: from, to: to)
            line.end()
        }
        gap = nil
    }

    // MARK: Short stretches

    /// Looks at the next short stretch between two other roads, and takes it out when the track does nearly as well
    /// without it. At a junction the error of a few fixes is enough to lead over the short way beside the one travelled.
    ///
    /// - Returns: False when there was none left.
    private mutating func doubtNext() throws(QueryError) -> Bool {
        guard nextShort < line.visits.count else { return false }
        let visit = line.visits[nextShort]
        let road = line.ended[visit.stretch].way
        let (first, last) = window(around: visit)
        do throws(QueryError) {
            let without = try cost(from: first, to: last, avoiding: road)
            if without.isFinite, try without < cost(from: first, to: last, avoiding: nil) + MatchModel.needed {
                line.doubted.insert(visit.stretch)
            }
        } catch {
            // Too much to look at, so nothing says that the stretch is needed.
            guard files.budget?.isExceeded == true else { throw error }
            line.doubted.insert(visit.stretch)
        }
        nextShort += 1
        return true
    }

    /// The stops between which the way without a visit is looked for, all on known roads and in one run.
    private func window(around visit: Line.Visit) -> (first: Int, last: Int) {
        var (first, last) = (visit.first - 1, visit.last)
        for _ in 0..<MatchModel.visitReach {
            if first > 0, !stops[first].startsRun, stops[first - 1].place != nil { first -= 1 }
            if last + 1 < stops.count, !stops[last + 1].startsRun, stops[last + 1].place != nil { last += 1 }
        }
        return (first, last)
    }

    /// What the likeliest way from stop `first` to stop `last` costs, through the fixes between them and, when given,
    /// without `road`.
    private mutating func cost(
        from first: Int, to last: Int, avoiding road: RoadSegment.ID?
    ) throws(QueryError) -> Double {
        guard var start = stops[first].place, var end = stops[last].place else { return .infinity }
        (start.cost, end.cost) = (0, 0)
        var reached = [start]
        for index in first + 1...last {
            let (from, to) = (stops[index - 1].fix, stops[index].fix)
            var places = [end]
            if index < last {
                places = try graph.places(near: to, holding: Set(reached.map(\.road))).filter { $0.road != road }
            }
            let (straight, deviation) = Self.measure(from: from, to: to)
            let limit = MatchModel.longestRoute(straight: straight, deviation: deviation)
            var arrivals = places.map { _ in Double.infinity }
            let least = reached.map(\.cost).min() ?? .infinity
            for before in reached where before.cost < least + MatchModel.negligible {
                try graph.hold(before.road, near: from)
                let search = try RoadGraphSearch(from: before, within: limit, avoiding: road, in: &graph)
                for (index, place) in places.enumerated() {
                    let cost = before.cost + search.stepCost(to: place, straight: straight, deviation: deviation)
                    arrivals[index] = min(arrivals[index], cost)
                }
            }
            for index in places.indices { places[index].cost += arrivals[index] }
            reached = places
        }
        return reached.map(\.cost).min() ?? .infinity
    }

    // MARK: Off the roads and unknown

    /// The lengths of what isn't on a known road, straight from fix to fix.
    ///
    /// Not every fix counts, or the errors of all of them would add up: the next one that does is further from the last
    /// than ``MatchModel/apart(_:_:)`` says the two errors can explain, or it is where the part ends.
    private struct Elsewhere {
        enum Kind {
            case offRoad, unsure
        }

        private var closed = (offRoad: 0.0, unsure: 0.0)
        private var open: (kind: Kind, counted: PositionFix, last: PositionFix)?

        var lengths: (offRoad: Double, unsure: Double) {
            var elsewhere = self
            elsewhere.end()
            return elsewhere.closed
        }

        mutating func add(_ kind: Kind, from: PositionFix, to: PositionFix) {
            if open?.kind != kind { end() }
            let counted = open?.counted ?? from
            if Geodesy.distance(counted.coordinate, to.coordinate) > MatchModel.apart(counted, to) {
                add(kind, straight: (counted, to))
                open = (kind, to, to)
            } else {
                open = (kind, counted, to)
            }
        }

        /// The part ends at the last fix.
        mutating func end() {
            if let open { add(open.kind, straight: (open.counted, open.last)) }
            open = nil
        }

        private mutating func add(_ kind: Kind, straight: (from: PositionFix, to: PositionFix)) {
            let length = Geodesy.distance(straight.from.coordinate, straight.to.coordinate)
            switch kind {
            case .offRoad: closed.offRoad += length
            case .unsure: closed.unsure += length
            }
        }
    }

    // MARK: The stretches

    /// The stretches of road so far. Legs that go on from each other on one road in one direction are one stretch; the
    /// little that the error of the fixes moves a user back along it stays within it.
    private struct Line {
        /// A short stretch between two other roads: its place in ``ended``, and the first and the last of the stops that
        /// the way led to over it.
        struct Visit {
            let stretch: Int
            let first: Int
            let last: Int
        }

        private struct Open {
            var last: RoadGraphSearch.Leg
            var from: Double
            var to: Double
            /// The road before it, when the way led from that straight onto this one.
            let previous: RoadSegment.ID?
            /// Nil when part of it lies in a gap.
            var stops: (first: Int, last: Int)?
        }

        private(set) var ended: [RoadStretch] = []
        private(set) var visits: [Visit] = []
        /// The stretches that don't count, by their place in ``ended``.
        var doubted: Set<Int> = []
        private var open: Open?

        var stretches: [RoadStretch] {
            var line = self
            line.end()
            return line.ended.enumerated().filter { !doubted.contains($0.offset) }.map(\.element)
        }

        var doubtedLength: Double { doubted.reduce(0) { $0 + ended[$1].to - ended[$1].from } }

        /// - Parameter stop: The index of the stop that the way leads to over `leg`; nil in a gap.
        mutating func add(_ leg: RoadGraphSearch.Leg, at stop: Int?) {
            let (from, to) = (min(leg.from, leg.to), max(leg.from, leg.to))
            if var open, open.last.road == leg.road, open.last.direction == leg.direction, open.last.to == leg.from {
                (open.last, open.from, open.to) = (leg, min(open.from, from), max(open.to, to))
                open.stops = if let stop, let first = open.stops?.first { (first, stop) } else { nil }
                self.open = open
            } else {
                let previous = open?.last.road
                if let open, let stops = open.stops, let before = open.previous, before != open.last.road,
                   leg.road != open.last.road, open.from < open.to, open.to - open.from < MatchModel.shortVisit,
                   stops.last - stops.first < MatchModel.enoughFixes {
                    visits.append(Visit(stretch: ended.count, first: stops.first, last: stops.last))
                }
                end()
                open = Open(last: leg, from: from, to: to, previous: previous, stops: stop.map { ($0, $0) })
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
