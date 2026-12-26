import CoreLocation

extension LookaheadWalk {
    /// Metres of road behind the user that are looked at too, for a bend the user is already in.
    static let behind = 80.0
    /// Metres walked past the distance asked for, so that a bend that starts before it is seen whole.
    static let beyond = 150.0
    /// Metres from a fork within which a point of the line is at the junction.
    static let atFork = 6.0
    /// Metres within which two points of a line are one.
    private static let samePlace = 0.05

    /// A road of the path, from where the walk entered it.
    struct Leg {
        let entry: Entry
        /// Metres ahead of the position.
        let distance: Double
    }

    /// The bends along `legs`, nearest first: those that begin within the distance asked for and end ahead of the user.
    ///
    /// The line they are found on starts at a vertex at least ``behind`` metres behind the user, or where the user's own
    /// road starts, and goes on to `end` or the vertex after it. The user's own place is no point of it. So a bend is the
    /// same from every place it is seen whole from.
    ///
    /// It counts nothing on the budget: the walk counted every vertex when it read it and travels no stretch twice. The
    /// offsets add 8 bytes to a vertex's 16, and the line has no more points than ``samePlace`` lets into its length.
    ///
    /// - Parameters:
    ///   - forks: Metres ahead of the position to each fork, ascending.
    ///   - end: Metres ahead of the position to where the walk stopped.
    func bends(along legs: [Leg], forks: [Double], to end: Double) -> [UpcomingBend] {
        var line: [CLLocationCoordinate2D] = []
        var length = 0.0
        // Metres along the line to the user, and to the start of each leg.
        var user = 0.0
        var starts: [Double] = []
        var offsets: [RowKey: [Double]] = [:]
        for (index, leg) in legs.enumerated() {
            starts.append(length)
            let stored = leg.entry.stored
            let geometry = stored.segment.geometry
            let key = RowKey(file: stored.fileIndex, row: stored.rowID)
            let along = offsets[key] ?? Self.offsets(of: geometry)
            offsets[key] = along
            guard let total = along.last else { continue }
            let isLast = index == legs.count - 1
            let ahead = (isLast ? end : legs[index + 1].distance) - leg.distance
            let isForward = leg.entry.direction == .forward
            var from = min(leg.entry.along, total)
            // From where the walk was, not from `from`: in a file whose lengths run past its lines, stretches out there
            // would all lead back over the same vertices.
            var to = Self.clamped(leg.entry.along + (isForward ? ahead : -ahead), to: total)
            if isLast { to = Self.vertex(at: to, orAbove: isForward, in: along) }
            if index == 0 {
                let here = from
                let back = Self.clamped(here + (isForward ? -Self.behind : Self.behind), to: total)
                from = Self.vertex(at: back, orAbove: !isForward, in: along)
                user = abs(here - from)
                starts[0] = user
            }
            for point in Self.piece(of: geometry, offsets: along, from: from, to: to) {
                if let last = line.last {
                    let step = Geodesy.distance(last, point)
                    // Where one way ends and the next begins the node is there twice.
                    guard step >= Self.samePlace else { continue }
                    length += step
                }
                line.append(point)
            }
        }
        // A detour over a dropped vertex can make the line a little longer than the walk, so a fork is placed by its leg.
        var leg = 0
        let forks = forks.map { fork in
            while leg + 1 < legs.count, legs[leg + 1].distance <= fork { leg += 1 }
            return starts[leg] + fork - legs[leg].distance
        }
        return BendFinder.bends(on: line).compactMap { bend in
            guard bend.exit > user, bend.entry - user <= distance else { return nil }
            // The last leg that starts before the tightest part, or the user's own.
            let segment = legs[max(0, starts.firstIndex(notBelow: bend.tightest) - 1)].entry.segment
            let nearest = forks.firstIndex(notBelow: bend.peak.at - Self.atFork)
            let isAtFork = nearest < forks.count && forks[nearest] <= bend.peak.at + Self.atFork
            let isTurning = bend.peak.share >= 0.5 && isAtFork
            let setting: UpcomingBend.Setting = switch segment.junction {
            case "roundabout", "circular": .roundabout
            default: isTurning ? .junction : .road
            }
            return UpcomingBend(
                turn: bend.turn, angle: bend.angle, radius: bend.radius,
                entry: bend.entry - user, tightest: bend.tightest - user, exit: bend.exit - user,
                coordinate: bend.coordinate, segment: segment.id, vertexCount: bend.vertexCount,
                setting: setting,
                // The turn made at the fork is on the guessed branch too, though its tightest part can lie before it.
                afterFork: isTurning || (forks.first.map { $0 < bend.tightest } ?? false))
        }
    }

    /// Metres along `line` to each of its vertices.
    private static func offsets(of line: [CLLocationCoordinate2D]) -> [Double] {
        guard !line.isEmpty else { return [] }
        var offsets = [0.0]
        offsets.reserveCapacity(line.count)
        for (a, b) in zip(line, line.dropFirst()) {
            offsets.append(offsets[offsets.count - 1] + Geodesy.distance(a, b))
        }
        return offsets
    }

    /// `along`, moved to the vertex at or above it, or at or below it.
    private static func vertex(at along: Double, orAbove isAbove: Bool, in offsets: [Double]) -> Double {
        let index = min(offsets.firstIndex(notBelow: along), offsets.count - 1)
        return isAbove || offsets[index] <= along ? offsets[index] : offsets[max(0, index - 1)]
    }

    /// The part of `line` between two distances along it, in the order travelled.
    private static func piece(
        of line: [CLLocationCoordinate2D], offsets: [Double], from: Double, to: Double
    ) -> [CLLocationCoordinate2D] {
        let (low, high) = (min(from, to), max(from, to))
        let first = offsets.firstIndex(notBelow: low + samePlace)
        let last = max(first, offsets.firstIndex(notBelow: high - samePlace))
        let points = [point(on: line, offsets: offsets, at: low)] + line[first..<last]
            + [point(on: line, offsets: offsets, at: high)]
        return to >= from ? points : points.reversed()
    }

    private static func point(
        on line: [CLLocationCoordinate2D], offsets: [Double], at along: Double
    ) -> CLLocationCoordinate2D {
        let next = offsets.firstIndex(notBelow: along)
        guard next > 0 else { return line[0] }
        guard next < line.count else { return line[line.count - 1] }
        let share = (along - offsets[next - 1]) / (offsets[next] - offsets[next - 1])
        return Geodesy.point(between: line[next - 1], and: line[next], at: share)
    }
}

extension [Double] {
    /// The index of the first of these ascending values that is not below `value`; their count when all are.
    fileprivate func firstIndex(notBelow value: Double) -> Int {
        var (low, high) = (0, count)
        while low < high {
            let middle = (low + high) / 2
            if self[middle] < value { low = middle + 1 } else { high = middle }
        }
        return low
    }
}
