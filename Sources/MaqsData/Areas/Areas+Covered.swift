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
    /// An area in more than one file is counted from the first file that holds it, as everywhere in this reader, so a
    /// road in two installed regions counts once.
    ///
    /// - Returns: The lengths, and the ways not found; both empty without stretches.
    /// - Throws: ``QueryError/unreadable(file:)`` when SQLite cannot read a file and
    ///   ``QueryError/corruptData(file:detail:)`` when it finds one damaged.
    public func coveredRoads(by stretches: [RoadStretch]) throws(QueryError) -> CoveredRoads {
        let covered = Self.joined(stretches)
        let ways = covered.keys.sorted()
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
                    let length = (covered[way] ?? []).reduce(0) { $0 + max(0, min($1.to, to) - max($1.from, from)) }
                    guard length > 0 else { continue }
                    let area = pieces.int64(at: 2)
                    let highway = pieces.text(at: 3) ?? ""
                    if counted[area] == nil { counted[area] = try areas(from: area, countedIn: index) }
                    for id in counted[area] ?? [] { lengths[id, default: [:]][highway, default: 0] += length }
                }
            }
        }
        // The pieces add up to the total in another order there, so rounding can put a sum a hair above it.
        for (id, classes) in lengths {
            let totals = try roadLengths(in: id)
            let capped = classes.compactMap { highway, length in
                totals[highway].flatMap { $0 > 0 ? (highway, min(length, $0)) : nil }
            }
            lengths[id] = capped.isEmpty ? nil : Dictionary(uniqueKeysWithValues: capped)
        }
        return CoveredRoads(lengths: lengths, unknownWays: unknown)
    }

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
    private func areas(from id: Area.ID, countedIn index: Int) throws(QueryError) -> [Area.ID] {
        var counted: [Area.ID] = []
        var seen: Set<Area.ID> = []
        var next: Area.ID? = id
        // A damaged file could name an area as its own ancestor.
        while let area = next, seen.insert(area).inserted {
            let statement = try files[index].connection.prepare(AreaRows.parentSQL)
            defer { statement.reset() }
            try statement.bind(area, at: 1)
            guard try statement.step() else { break }
            next = statement.isNull(at: 0) ? nil : statement.int64(at: 0)
            if try isFirst(index, toHold: area) { counted.append(area) }
        }
        return counted
    }
}
