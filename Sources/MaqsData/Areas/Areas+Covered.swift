extension Areas {
    /// How much road `stretches` cover in each area, in metres by `highway` class, for the areas they lie in and every
    /// area above those.
    ///
    /// Pass the stretches of one track or of many. Road covered twice counts once, also when two stretches overlap only
    /// in part or were travelled in opposite directions. A way across a border counts in each area with the part that
    /// lies there. Compare the answer with ``roadLengths(in:)``: both count the same roads in the same way.
    ///
    /// The stretches can come from older data than the open files. A way that is in none of them is in
    /// ``CoveredRoads/unknownWays`` and counts nowhere; what a stretch has beyond the end of a way that is shorter now
    /// counts for nothing. A stretch that isn't one (``RoadStretch/from`` not below ``RoadStretch/to``, or not a finite
    /// number) is left out.
    ///
    /// An area in more than one file is counted from the first file that holds it, as everywhere in this reader. A road
    /// along the border of two regions is different: each region's file gives it to an area of its own when it lies
    /// within about 5 m of it, because neither knows the other's areas. Each area's length still fits its total in
    /// ``roadLengths(in:)``, but a sum over areas of both regions can count such a road twice.
    ///
    /// - Returns: The lengths, and the ways not found; both empty without stretches.
    /// - Throws: ``QueryError/unreadable(file:)`` when SQLite cannot read a file and
    ///   ``QueryError/corruptData(file:detail:)`` when it finds one damaged, when an area lies in one that is not
    ///   larger or has road without a total for it, or when a file holds far more pieces of a way than a real one.
    public func coveredRoads(by stretches: [RoadStretch]) throws(QueryError) -> CoveredRoads {
        try coveredRoads(by: stretches, capped: true)
    }

    /// ``coveredRoads(by:)``, or the sums as they come from the pieces, for tests that they never count road twice.
    func coveredRoads(by stretches: [RoadStretch], capped: Bool) throws(QueryError) -> CoveredRoads {
        let covered = Self.joined(stretches)
        let ways = covered.keys.sorted()
        files.budget?.restart(adding: ways.count * files.count * Self.unitsPerWay)
        var unknown = Set(ways)
        var lengths: [Area.ID: [String: Double]] = [:]
        for (index, file) in files.enumerated() {
            // The areas a piece of an area counts for, by that area's id.
            var counted: [Area.ID: [Area.ID]] = [:]
            for way in ways {
                let pieces = try file.connection.prepare(AreaRows.piecesSQL)
                defer { pieces.reset() }
                try pieces.bind(way, at: 1)
                while try pieces.step() {
                    unknown.remove(way)
                    let from = pieces.double(at: 0)
                    let to = pieces.double(at: 1)
                    let stretches = covered[way] ?? []
                    try file.spend(stretches.count)
                    let length = stretches.reduce(0) { $0 + max(0, min($1.to, to) - max($1.from, from)) }
                    guard length > 0 else { continue }
                    let area = pieces.int64(at: 2)
                    let highway = pieces.text(at: 3) ?? ""
                    if counted[area] == nil { counted[area] = try areas(from: area, countedIn: index) }
                    for id in counted[area] ?? [] { lengths[id, default: [:]][highway, default: 0] += length }
                }
            }
        }
        for (id, classes) in lengths {
            guard let file = try firstFile(holding: id) else { continue }
            let totals = try Self.roadLengths(in: id, of: file)
            for (highway, length) in classes {
                guard let total = totals[highway], total > 0 else {
                    throw .corruptData(
                        file: file.fileName, detail: "area \(id) has road of a class without a total in area_roads")
                }
                // The pieces add up to the total in another order there, so rounding can put a sum a hair above it.
                if capped { lengths[id]?[highway] = min(length, total) }
            }
        }
        return CoveredRoads(lengths: lengths, unknownWays: unknown)
    }

    /// What one way may add to the ``ReadBudget`` in each file. A way in several municipalities takes about 1,000.
    private static let unitsPerWay = 5_000

    /// What `stretches` cover of each way: stretches that don't overlap, by where they begin.
    private static func joined(_ stretches: [RoadStretch]) -> [RoadSegment.ID: [RoadStretch]] {
        let real = stretches.filter { $0.from.isFinite && $0.to.isFinite && $0.from < $0.to }
        return Dictionary(grouping: real, by: \.way).mapValues { stretches in
            var joined: [RoadStretch] = []
            for stretch in stretches.sorted(by: { $0.from < $1.from }) {
                if let last = joined.last, stretch.from <= last.to {
                    joined[joined.count - 1] = RoadStretch(way: last.way, from: last.from, to: max(last.to, stretch.to))
                } else {
                    joined.append(stretch)
                }
            }
            return joined
        }
    }

    /// Area `id` and the areas above it in the file at `index`, without those an earlier file holds and answers for.
    ///
    /// - Throws: ``QueryError/corruptData(file:detail:)`` for an area that lies in one of its own level or a smaller
    ///   one, so the way up ends at a region after three areas at most.
    private func areas(from id: Area.ID, countedIn index: Int) throws(QueryError) -> [Area.ID] {
        var counted: [Area.ID] = []
        var depth = Int.max
        var next: Area.ID? = id
        while let area = next {
            let statement = try files[index].connection.prepare(AreaRows.parentSQL)
            defer { statement.reset() }
            try statement.bind(area, at: 1)
            guard try statement.step() else { break }
            let level = AreaRows.depth(try AreaRows.level(statement, at: 0, of: area, in: files[index]))
            guard level < depth else {
                throw .corruptData(file: files[index].fileName, detail: "area \(area) holds one that is not smaller")
            }
            depth = level
            next = statement.isNull(at: 1) ? nil : statement.int64(at: 1)
            if try isFirst(index, toHold: area) { counted.append(area) }
        }
        return counted
    }
}
