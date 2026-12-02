import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsData

extension LookaheadTests {
    // MARK: Corners

    @Test("backward travel flips turns, distances and order")
    func backward() async throws {
        let directory = try TemporaryDirectory()
        let roads = try roads(RoadNetwork([Self.sBend]), in: directory)
        let segment = try #require(await roads.segment(100))
        #expect(segment.corners.map(\.turn) == [.right, .left])
        let result = try await lookahead(roads, on: 100, .backward, at: segment.length)
        let length = segment.length
        #expect(result.corners == segment.corners.reversed().map { corner in
            UpcomingCorner(
                turn: corner.turn == .left ? .right : .left, minRadius: corner.minRadius,
                entry: length - corner.exit, apex: length - corner.apexDistance, exit: length - corner.entry,
                apexCoordinate: corner.apex, segment: 100, afterFork: false)
        })
        #expect(result.corners.map(\.turn) == [.right, .left])
    }

    @Test("a corner with its entry behind and its apex ahead is reported")
    func entryBehind() async throws {
        let directory = try TemporaryDirectory()
        let roads = try roads(RoadNetwork([Self.sBend]), in: directory)
        let segment = try #require(await roads.segment(100))
        let result = try await lookahead(roads, on: 100, .forward, at: 50)
        let first = try #require(result.corners.first)
        let bend = try #require(segment.corners.first)
        #expect(first.entry == bend.entry - 50)
        #expect(first.entry < 0)
        #expect(first.apex == bend.apexDistance - 50)
        #expect(first.exit == bend.exit - 50)
        #expect(result.corners.count == 2)
    }

    @Test("a corner with its apex behind is not reported")
    func apexBehind() async throws {
        let directory = try TemporaryDirectory()
        let roads = try roads(RoadNetwork([Self.sBend]), in: directory)
        let segment = try #require(await roads.segment(100))
        let result = try await lookahead(roads, on: 100, .forward, at: 150)
        try #require(segment.corners.count == 2)
        #expect(result.corners.map(\.apex) == [segment.corners[1].apexDistance - 150])
        #expect(result.corners.map(\.turn) == [.left])
    }

    @Test("corners past the distance are left out")
    func pastDistance() async throws {
        let directory = try TemporaryDirectory()
        let roads = try roads(RoadNetwork([Self.sBend]), in: directory)
        let segment = try #require(await roads.segment(100))
        let result = try await lookahead(roads, on: 100, .forward, at: 0, distance: 200)
        let bend = try #require(segment.corners.first)
        #expect(result.corners.map(\.apex) == [bend.apexDistance])
        #expect(result.end == .reachedDistance)
    }

    @Test("corners after a fork are afterFork, corners before it are not")
    func afterFork() async throws {
        let directory = try TemporaryDirectory()
        let roads = try roads(RoadNetwork([
            Way(100, [(1, 0, -200), (5, 20, -100), (2, 0, 0)], ref: "SS1"),
            Way(201, [(2, 0, 0), (6, -20, 100), (3, 0, 200)], ref: "SS1"),
            Way(202, [(2, 0, 0), (4, 60, 100)]),
        ]), in: directory)
        let result = try await lookahead(roads, on: 100, .forward, at: 0)
        #expect(result.forks.count == 1)
        #expect(result.corners.map(\.segment) == [100, 201])
        #expect(result.corners.map(\.afterFork) == [false, true])
    }

    @Test("corners on later segments count from the position, forward and backward, up to the reach")
    func laterSegments() async throws {
        let directory = try TemporaryDirectory()
        // One bend per way, about 102 m along it; way 300 is drawn against the chain, so the walk enters it backward.
        let roads = try roads(RoadNetwork([
            Way(100, [(1, 0, 0), (11, 100, 20), (2, 200, 0)]),
            Way(200, [(2, 200, 0), (21, 300, -20), (3, 400, 0)]),
            Way(300, [(4, 600, 0), (31, 500, 20), (3, 400, 0)]),
            Way(400, [(4, 600, 0), (41, 700, -20), (5, 800, 0)]),
        ]), in: directory)
        let s100 = try #require(await roads.segment(100))
        let s200 = try #require(await roads.segment(200))
        let s300 = try #require(await roads.segment(300))
        let s400 = try #require(await roads.segment(400))
        #expect([s100, s200, s300, s400].map(\.corners.count) == [1, 1, 1, 1])

        // The reach of 600 m leaves out the bend on the last way of each walk.
        let ahead = try await lookahead(roads, on: 100, .forward, at: 50, distance: 600)
        expectWalk(ahead, over: [(s100, .forward, 50), (s200, .forward, 0), (s300, .backward, s300.length),
                                 (s400, .forward, 0)], reach: 600)
        #expect(ahead.corners.map(\.segment) == [100, 200, 300])
        #expect(ahead.end == .reachedDistance)

        let back = try await lookahead(roads, on: 400, .backward, at: s400.length - 50, distance: 600)
        expectWalk(back, over: [(s400, .backward, s400.length - 50), (s300, .forward, 0),
                                (s200, .backward, s200.length), (s100, .backward, s100.length)], reach: 600)
        #expect(back.corners.map(\.segment) == [400, 300, 200])
        #expect(back.end == .reachedDistance)
    }
}
