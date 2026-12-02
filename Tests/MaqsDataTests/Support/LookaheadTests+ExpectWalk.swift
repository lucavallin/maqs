import Testing
@testable import MaqsData

extension LookaheadTests {
    /// One leg of an expected walk: the segment, the direction of travel, and where it is entered.
    typealias Leg = (segment: RoadSegment, direction: TravelDirection, along: Double)

    /// Checks `result` against the walk over `legs`, worked out from the `corners` rows alone: each leg starts where
    /// the one before it ended, and a corner `d` metres along its segment lies `offset + d − along` ahead forward, and
    /// `offset + along − d` backward with entry and exit swapped and its turn mirrored. Distances within 1e-9 m.
    func expectWalk(
        _ result: Lookahead, over legs: [Leg], reach: Double, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        var offset = 0.0
        var expected: [(segment: Int64, turn: Turn, entry: Double, apex: Double, exit: Double)] = []
        #expect(result.path.count == legs.count, sourceLocation: sourceLocation)
        for (step, leg) in zip(result.path, legs) {
            #expect(step.segment == leg.segment.id && step.direction == leg.direction && step.along == leg.along,
                    sourceLocation: sourceLocation)
            #expect(abs(step.distance - offset) < 1e-9, sourceLocation: sourceLocation)
            let forward = leg.direction == .forward
            func ahead(_ along: Double) -> Double { forward ? offset + along - leg.along : offset + leg.along - along }
            let ordered: [Corner] = forward ? leg.segment.corners : leg.segment.corners.reversed()
            for corner in ordered where ahead(corner.apexDistance) >= offset && ahead(corner.apexDistance) <= reach {
                expected.append((
                    leg.segment.id, forward ? corner.turn : (corner.turn == .left ? .right : .left),
                    ahead(forward ? corner.entry : corner.exit), ahead(corner.apexDistance),
                    ahead(forward ? corner.exit : corner.entry)))
            }
            offset += abs((forward ? leg.segment.length : 0) - leg.along)
        }
        #expect(result.corners.count == expected.count, sourceLocation: sourceLocation)
        for (corner, want) in zip(result.corners, expected) {
            #expect(corner.segment == want.segment && corner.turn == want.turn, sourceLocation: sourceLocation)
            #expect(abs(corner.entry - want.entry) < 1e-9, "entry on \(want.segment)", sourceLocation: sourceLocation)
            #expect(abs(corner.apex - want.apex) < 1e-9, "apex on \(want.segment)", sourceLocation: sourceLocation)
            #expect(abs(corner.exit - want.exit) < 1e-9, "exit on \(want.segment)", sourceLocation: sourceLocation)
        }
    }
}
