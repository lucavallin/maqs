import CoreLocation
import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsData

@Suite struct LookaheadTests {
    typealias Way = RoadNetwork.Way

    func roads(
        _ network: RoadNetwork, junctions: RoadNetwork.Junctions = .none, in directory: TemporaryDirectory
    ) throws -> Roads {
        let url = directory.url.appending(path: "roads.sqlite")
        try network.write(to: url, junctions: junctions)
        return try Roads(files: [url])
    }

    /// Where `node` lies along way `way`'s stored line, once per pass, as the `.derived` junction rows record it.
    func along(
        of node: Int64, on way: Int64, in network: RoadNetwork, sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> [Double] {
        let analyses = try network.ways.map { way in
            try Curvature.analyze(way.nodes.map { RoadNetwork.coordinate(x: $0.x, y: $0.y) })
        }
        let row = Int64(try #require(network.ways.firstIndex { $0.id == way }, sourceLocation: sourceLocation) + 1)
        return RoadNetwork.junctionRows(network.ways, analyses).filter { $0.segmentID == row && $0.node == node }
            .map(\.along)
    }

    /// The distance of a `noContinuation` end; nil for `reachedDistance`.
    func stop(_ result: Lookahead) -> Double? {
        if case .noContinuation(let distance) = result.end { distance } else { nil }
    }

    func lookahead(
        _ roads: Roads, on id: Int64, _ direction: TravelDirection, at along: Double, distance: Double = 1_000,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> Lookahead {
        let segment = try #require(await roads.segment(id), sourceLocation: sourceLocation)
        return try await roads.cornersAhead(from: RoadPosition(segment: segment, direction: direction, along: along),
                                            distance: distance)
    }

    func length(
        of id: Int64, in roads: Roads, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> Double {
        try #require(await roads.segment(id), sourceLocation: sourceLocation).length
    }

    // MARK: Path and forks

    @Test("a way split continues with no fork")
    func waySplit() async throws {
        let directory = try TemporaryDirectory()
        let roads = try roads(RoadNetwork([
            Way(100, [(1, 0, 0), (2, 0, 100)]),
            Way(200, [(2, 0, 100), (3, 0, 200)]),
        ]), in: directory)
        let first = try await length(of: 100, in: roads)
        let second = try await length(of: 200, in: roads)
        let result = try await lookahead(roads, on: 100, .forward, at: 0)
        #expect(result.path == [
            PathStep(segment: 100, direction: .forward, along: 0, distance: 0),
            PathStep(segment: 200, direction: .forward, along: 0, distance: first),
        ])
        #expect(result.forks.isEmpty)
        #expect(result.end == .noContinuation(at: first + second))
    }

    @Test("a Y split is decided by ref, compared trimmed, whitespace collapsed, case ignored and whole")
    func forkByRef() async throws {
        let directory = try TemporaryDirectory()
        var network = Self.fork()
        network.ways[0].ref = "SS 51"
        network.ways[1].ref = "SS51"
        network.ways[2].ref = " ss  51 "
        let roads = try roads(network, in: directory)
        let result = try await lookahead(roads, on: 100, .forward, at: 0)
        let stem = try await length(of: 100, in: roads)
        #expect(result.forks == [Fork(distance: stem, chosen: RoadBranch(segment: 202, direction: .forward),
                                      alternatives: [RoadBranch(segment: 201, direction: .forward)], reason: .sameRef)])
        #expect(result.path.map(\.segment) == [100, 202])
    }

    @Test("a Y split is decided by name when ref does not narrow it")
    func forkByName() async throws {
        let directory = try TemporaryDirectory()
        var network = Self.fork()
        for index in network.ways.indices { network.ways[index].ref = "SP1" }
        network.ways[0].name = "Via Roma"
        network.ways[1].name = "Via Verdi"
        network.ways[2].name = "Via Roma"
        let result = try await lookahead(roads(network, in: directory), on: 100, .forward, at: 0)
        #expect(result.forks.map(\.chosen) == [RoadBranch(segment: 202, direction: .forward)])
        #expect(result.forks.map(\.reason) == [.sameName])
    }

    @Test("a Y split is decided by highway")
    func forkByHighway() async throws {
        let directory = try TemporaryDirectory()
        var network = Self.fork()
        network.ways[0].highway = "primary"
        network.ways[2].highway = "primary"
        let result = try await lookahead(roads(network, in: directory), on: 100, .forward, at: 0)
        #expect(result.forks.map(\.chosen) == [RoadBranch(segment: 202, direction: .forward)])
        #expect(result.forks.map(\.reason) == [.sameHighway])
    }

    @Test("a Y split with nothing to tell the branches apart takes the smallest turn")
    func forkBySmallestTurn() async throws {
        let directory = try TemporaryDirectory()
        let result = try await lookahead(roads(Self.fork(), in: directory), on: 100, .forward, at: 0)
        #expect(result.forks.map(\.chosen) == [RoadBranch(segment: 201, direction: .forward)])
        #expect(result.forks.map(\.alternatives) == [[RoadBranch(segment: 202, direction: .forward)]])
        #expect(result.forks.map(\.reason) == [.smallestTurn])
    }

    @Test("a tie goes to the lower way id")
    func tie() async throws {
        let directory = try TemporaryDirectory()
        // Mirrored about the stem's meridian, so both turns are the same; the higher id is written first.
        let roads = try roads(RoadNetwork([
            Way(100, [(1, 0, -100), (2, 0, 0)]),
            Way(302, [(2, 0, 0), (3, -50, 100)]),
            Way(301, [(2, 0, 0), (4, 50, 100)]),
        ]), in: directory)
        let result = try await lookahead(roads, on: 100, .forward, at: 0)
        #expect(result.forks.map(\.chosen) == [RoadBranch(segment: 301, direction: .forward)])
        #expect(result.forks.map(\.alternatives) == [[RoadBranch(segment: 302, direction: .forward)]])
        #expect(result.forks.map(\.reason) == [.smallestTurn])
    }

    @Test("the turn is measured on the road the walk arrives on, also when it arrives travelling backward")
    func forkArrivingBackward() async throws {
        let directory = try TemporaryDirectory()
        // The stem is drawn west from the fork, so the rider travels it backward and arrives heading east. Way 203
        // is about 6° off east. A degenerate incoming bearing of 0° would pick 201 (about 11° east of north), one of
        // 180° would pick 202 (about 11° east of south); the highest id is the right one, so a tie cannot help.
        let roads = try roads(RoadNetwork([
            Way(100, [(2, 0, 0), (1, -100, 0)]),
            Way(201, [(2, 0, 0), (3, 20, 100)]),
            Way(202, [(2, 0, 0), (4, 20, -100)]),
            Way(203, [(2, 0, 0), (5, 100, 10)]),
        ]), in: directory)
        let stem = try await length(of: 100, in: roads)
        let result = try await lookahead(roads, on: 100, .backward, at: stem)
        #expect(result.forks.map(\.chosen) == [RoadBranch(segment: 203, direction: .forward)])
        #expect(result.forks.map(\.reason) == [.smallestTurn])
        #expect(result.forks.map(\.distance) == [stem])
    }

    @Test("the carried ref crosses an unnamed link")
    func carriedRef() async throws {
        let directory = try TemporaryDirectory()
        let roads = try roads(RoadNetwork([
            Way(100, [(1, 0, -100), (2, 0, 0)], ref: "SS1"),
            Way(150, [(2, 0, 0), (5, 0, 30)]),
            Way(201, [(5, 0, 30), (3, -10, 130)], ref: "SP2"),
            Way(202, [(5, 0, 30), (4, 60, 130)], ref: "SS1"),
        ]), in: directory)
        let result = try await lookahead(roads, on: 100, .forward, at: 0)
        let link = try await length(of: 100, in: roads) + length(of: 150, in: roads)
        #expect(result.path.map(\.segment) == [100, 150, 202])
        #expect(result.forks.map(\.distance) == [link])
        #expect(result.forks.map(\.reason) == [.sameRef])
    }

    @Test("a branch without the tag never matches, not even a path without it")
    func missingTagNeverMatches() async throws {
        let directory = try TemporaryDirectory()
        var network = Self.fork()
        // Were a missing tag equal to a missing tag, way 202 would win by ref or name.
        network.ways[1].ref = "SP2"
        network.ways[1].name = "Via Verdi"
        let result = try await lookahead(roads(network, in: directory), on: 100, .forward, at: 0)
        #expect(result.forks.map(\.chosen) == [RoadBranch(segment: 201, direction: .forward)])
        #expect(result.forks.map(\.reason) == [.smallestTurn])
    }

    // MARK: One-way

    @Test("a one-way branch entered against its direction is left out")
    func oneWayBranch() async throws {
        let directory = try TemporaryDirectory()
        let roads = try roads(RoadNetwork([
            Way(100, [(1, 0, -100), (2, 0, 0)]),
            Way(201, [(3, -10, 100), (2, 0, 0)], oneway: 1),
            Way(202, [(2, 0, 0), (4, 60, 100)]),
            Way(203, [(2, 0, 0), (5, -60, 100)], oneway: -1),
        ]), in: directory)
        let result = try await lookahead(roads, on: 100, .forward, at: 0)
        #expect(result.forks.isEmpty)
        #expect(result.path.map(\.segment) == [100, 202])
    }

    @Test("the starting segment ignores its own one-way")
    func startAgainstOneWay() async throws {
        let directory = try TemporaryDirectory()
        let roads = try roads(RoadNetwork([
            Way(100, [(1, 0, 0), (2, 0, 100)], oneway: 1),
            Way(99, [(0, 0, -100), (1, 0, 0)]),
        ]), in: directory)
        let before = try await length(of: 99, in: roads)
        let result = try await lookahead(roads, on: 100, .backward, at: 50)
        #expect(result.path == [
            PathStep(segment: 100, direction: .backward, along: 50, distance: 0),
            PathStep(segment: 99, direction: .backward, along: before, distance: 50),
        ])
        #expect(result.end == .noContinuation(at: 50 + before))
    }

    @Test("roundabouts and motorways without a oneway tag are one-way, circular junctions are not",
          arguments: [("secondary", "roundabout", true), ("motorway", nil, true), ("secondary", "circular", false)]
              as [(String, String?, Bool)])
    func impliedOneWay(highway: String, junction: String?, oneWay: Bool) async throws {
        let directory = try TemporaryDirectory()
        // Way 201 is drawn towards the fork, so leaving the fork along it is against its drawing direction.
        let roads = try roads(RoadNetwork([
            Way(100, [(1, 0, -100), (2, 0, 0)]),
            Way(201, [(3, -10, 100), (2, 0, 0)], highway: highway, junction: junction),
            Way(202, [(2, 0, 0), (4, 60, 100)]),
        ]), in: directory)
        let result = try await lookahead(roads, on: 100, .forward, at: 0)
        #expect(result.forks.isEmpty == oneWay)
        if oneWay {
            #expect(result.path.map(\.segment) == [100, 202])
        } else {
            #expect(result.forks.map(\.chosen) == [RoadBranch(segment: 201, direction: .backward)])
        }
    }

    // MARK: Ends and loops

    @Test("a dead end gives noContinuation at the node's distance")
    func deadEnd() async throws {
        let directory = try TemporaryDirectory()
        let roads = try roads(RoadNetwork([Way(100, [(1, 0, 0), (2, 0, 100)])]), in: directory)
        let total = try await length(of: 100, in: roads)
        let result = try await lookahead(roads, on: 100, .forward, at: 30)
        #expect(result.end == .noContinuation(at: total - 30))
        #expect(result.path.count == 1)
    }

    @Test("a loop of three segments does not repeat")
    func loop() async throws {
        let directory = try TemporaryDirectory()
        let roads = try roads(RoadNetwork([
            Way(101, [(1, 0, 0), (2, 100, 0)]),
            Way(102, [(2, 100, 0), (3, 50, 80)]),
            Way(103, [(3, 50, 80), (1, 0, 0)]),
        ]), in: directory)
        var total = 0.0
        for id: Int64 in [101, 102, 103] { total += try await length(of: id, in: roads) }
        let result = try await lookahead(roads, on: 101, .forward, at: 0, distance: 10_000)
        #expect(result.path.map(\.segment) == [101, 102, 103])
        #expect(result.forks.isEmpty)
        #expect(result.end == .noContinuation(at: total))
    }
}
