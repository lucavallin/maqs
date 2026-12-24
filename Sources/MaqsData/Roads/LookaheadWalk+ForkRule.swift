extension LookaheadWalk {
    // MARK: The fork rule

    /// How far before and after a junction the turn onto a branch is measured, in metres.
    private static let turnReach = 20.0
    /// Turns closer than this, in degrees, are a tie: mirrored branches differ only by floating-point rounding.
    private static let turnTie = 1e-6
    /// The fork rule's tags, in the order they narrow the branches.
    private static let rules: [(reason: Fork.Reason, tag: @Sendable (ForkTags) -> String?)] = [
        (.sameRef, { $0.ref }), (.sameName, { $0.name }), (.sameHighway, { $0.highway }),
    ]

    /// The likeliest of `branches` and the last rule that narrowed them.
    ///
    /// Each rule keeps the branches whose tag equals the path's last one, when at least one does; then the smallest
    /// turn decides, ties going to the earlier branch (lower way id, then `forward`).
    func choose(among branches: [Entry], arrivingOn entry: Entry, over stretch: Stretch)
        throws(QueryError) -> (Entry, Fork.Reason) {
        var remaining = branches
        var reason = Fork.Reason.smallestTurn
        for (rule, tag) in Self.rules {
            guard let wanted = carried[rule] else { continue }
            var matching: [Entry] = []
            for branch in remaining {
                guard let value = tag(try branch.stored.tagsForForks()) else { continue }
                // Two equal tags are compared to their ends.
                try branch.stored.file.spend(min(value.utf8.count, wanted.utf8.count))
                if value == wanted { matching.append(branch) }
            }
            if !matching.isEmpty, matching.count < remaining.count {
                remaining = matching
                reason = rule
            }
        }
        let node = entry.direction == .forward ? stretch.to : stretch.from
        let back = Self.moved(node, by: Self.turnReach, entry.direction == .forward ? .backward : .forward, within: stretch)
        let incoming = Self.bearing(on: entry.segment, from: back, to: node)
        var best = remaining[0]
        var bestTurn = Double.infinity
        for branch in remaining {
            let far = Self.moved(branch.along, by: Self.turnReach, branch.direction, within: Self.next(branch).stretch)
            let outgoing = Self.bearing(on: branch.segment, from: branch.along, to: far)
            let difference = abs(outgoing - incoming).truncatingRemainder(dividingBy: 360)
            let turn = difference > 180 ? 360 - difference : difference
            if turn < bestTurn - Self.turnTie {
                best = branch
                bestTurn = turn
            }
        }
        return (best, reason)
    }

    /// Keeps the segment's tags that are set as the path's last ones.
    mutating func carry(_ stored: SegmentRows.StoredSegment) throws(QueryError) {
        let tags = try stored.tagsForForks()
        for (rule, tag) in Self.rules {
            if let value = tag(tags) { carried[rule] = value }
        }
    }

    /// `along` moved `metres` in `direction`, kept inside `stretch`.
    private static func moved(
        _ along: Double, by metres: Double, _ direction: TravelDirection, within stretch: Stretch
    ) -> Double {
        direction == .forward ? min(stretch.to, along + metres) : max(stretch.from, along - metres)
    }

    /// The bearing from the point `from` metres along `segment` to the point `to` metres along it.
    private static func bearing(on segment: RoadSegment, from: Double, to: Double) -> Double {
        Geodesy.initialBearing(
            from: Geodesy.point(on: segment.geometry, at: from), to: Geodesy.point(on: segment.geometry, at: to))
    }
}
