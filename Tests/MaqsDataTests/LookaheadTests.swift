import CoreLocation
import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsData

@Suite struct LookaheadTests {
    private typealias Way = RoadNetwork.Way

    /// A stem (way 100) drawn north from node 1 to node 2 at the origin, where two branches leave: way 201 nearly
    /// straight on (about 6° to the left) and way 202 a sharper turn (about 31° to the right). No tags.
    private static func fork() -> RoadNetwork {
        RoadNetwork([
            Way(100, [(1, 0, -100), (2, 0, 0)]),
            Way(201, [(2, 0, 0), (3, -10, 100)]),
            Way(202, [(2, 0, 0), (4, 60, 100)]),
        ])
    }

    /// One way (100) with two corners: a right bend at about 102 m and a left bend at about 306 m.
    private static let sBend = Way(100, [(1, 0, 0), (5, 100, 20), (6, 200, 0), (7, 300, -20), (2, 400, 0)])

    private func roads(
        _ network: RoadNetwork, junctions: RoadNetwork.Junctions = .none, in directory: TemporaryDirectory
    ) throws -> Roads {
        let url = directory.url.appending(path: "roads.sqlite")
        try network.write(to: url, junctions: junctions)
        return try Roads(files: [url])
    }

    /// Where `node` lies along way `way`'s stored line, once per pass, as the `.derived` junction rows record it.
    private func along(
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
    private func stop(_ result: Lookahead) -> Double? {
        if case .noContinuation(let distance) = result.end { distance } else { nil }
    }

    private func lookahead(
        _ roads: Roads, on id: Int64, _ direction: TravelDirection, at along: Double, distance: Double = 1_000,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> Lookahead {
        let segment = try #require(await roads.segment(id), sourceLocation: sourceLocation)
        return try await roads.cornersAhead(from: RoadPosition(segment: segment, direction: direction, along: along),
                                            distance: distance)
    }

    private func length(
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

    /// One leg of an expected walk: the segment, the direction of travel, and where it is entered.
    private typealias Leg = (segment: RoadSegment, direction: TravelDirection, along: Double)

    /// Checks `result` against the walk over `legs`, worked out from the `corners` rows alone: each leg starts where
    /// the one before it ended, and a corner `d` metres along its segment lies `offset + d − along` ahead forward, and
    /// `offset + along − d` backward with entry and exit swapped and its turn mirrored. Distances within 1e-9 m.
    private func expectWalk(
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

    // MARK: Positions and files

    @Test("a continuation in a second file is followed")
    func secondFile() async throws {
        let directory = try TemporaryDirectory()
        let network = RoadNetwork([
            Way(100, [(1, 0, 0), (2, 0, 100)]),
            Way(200, [(2, 0, 100), (3, 0, 200)]),
        ])
        let first = directory.url.appending(path: "a.sqlite")
        let second = directory.url.appending(path: "b.sqlite")
        try network.write(to: first, only: [100], region: "a")
        try network.write(to: second, only: [200], region: "b")
        let roads = try Roads(files: [first, second])
        let result = try await lookahead(roads, on: 100, .forward, at: 0)
        #expect(result.path.map(\.segment) == [100, 200])
        #expect(result.forks.isEmpty)
    }

    @Test("along below 0 is clamped to 0, and along past the length to the length")
    func clamped() async throws {
        let directory = try TemporaryDirectory()
        let roads = try roads(RoadNetwork([Way(100, [(1, 0, 0), (2, 0, 100)])]), in: directory)
        let total = try await length(of: 100, in: roads)
        #expect(try await lookahead(roads, on: 100, .forward, at: -5).path.first?.along == 0)
        #expect(try await lookahead(roads, on: 100, .forward, at: -5).end == .noContinuation(at: total))
        #expect(try await lookahead(roads, on: 100, .backward, at: total + 5).path.first?.along == total)
        #expect(try await lookahead(roads, on: 100, .backward, at: total + 5).end == .noContinuation(at: total))
    }

    @Test("the start segment is the first file's copy when two files hold the way")
    func startFromFirstFile() async throws {
        let directory = try TemporaryDirectory()
        let line: [RoadNetwork.Node] = [(1, 0, 0), (2, 0, 100)]
        let first = directory.url.appending(path: "a.sqlite")
        let second = directory.url.appending(path: "b.sqlite")
        try RoadNetwork([Way(100, line, ref: "A")]).write(to: first, region: "a")
        try RoadNetwork([Way(100, line, ref: "B")]).write(to: second, region: "b")
        let roads = try Roads(files: [first, second])
        let segment = try #require(await roads.segment(100))
        let start = try #require(try await roads.startForTesting(of: segment))
        #expect(start.region == "a")
        #expect(start.segment.ref == "A")
    }

    @Test("the start segment is still found by a scan when the passed geometry is off")
    func startByScan() async throws {
        let directory = try TemporaryDirectory()
        let roads = try roads(RoadNetwork([Way(100, [(1, 0, 0), (2, 0, 100)])]), in: directory)
        let real = try #require(await roads.segment(100))
        let far = [CLLocationCoordinate2D(latitude: 10, longitude: 10), CLLocationCoordinate2D(latitude: 10.1, longitude: 10)]
        let made = RoadSegment(
            id: real.id, name: nil, ref: nil, highway: real.highway, surface: nil, junction: nil, maxspeed: nil,
            oneway: real.oneway, length: real.length, score: 0, startNode: 1, endNode: 2, geometry: far, corners: [])
        let start = try #require(try await roads.startForTesting(of: made))
        #expect(start.segment.geometry.count == real.geometry.count)
        let result = try await roads.cornersAhead(from: RoadPosition(segment: made, direction: .forward, along: 0))
        #expect(result.path.first?.segment == 100)
    }

    @Test("an out-of-range distance or a non-finite along is invalidInput before any file is read",
          arguments: [
              (0.0, 0.0, "distance"), (10_001.0, 0.0, "distance"), (.nan, 0.0, "distance"), (-1.0, 0.0, "distance"),
              (1_000.0, .nan, "along"), (1_000.0, .infinity, "along"),
          ] as [(Double, Double, String)])
    func invalidInput(distance: Double, along: Double, name: String) async throws {
        let directory = try TemporaryDirectory()
        let segment = try #require(await roads(Self.fork(), in: directory).segment(100))
        // No files: a check made after the lookup would throw unknownSegment instead.
        let empty = try Roads(files: [])
        let expected = name == "distance"
            ? "distance must be above 0 and at most 10000 metres" : "along must be a finite number"
        await #expect(throws: QueryError.invalidInput(expected)) {
            try await empty.cornersAhead(from: RoadPosition(segment: segment, direction: .forward, along: along),
                                         distance: distance)
        }
    }

    @Test("the edges of the distance are accepted")
    func distanceEdges() async throws {
        let directory = try TemporaryDirectory()
        let roads = try roads(Self.fork(), in: directory)
        #expect(try await lookahead(roads, on: 100, .forward, at: 0, distance: 10_000).path.count == 2)
        #expect(try await lookahead(roads, on: 100, .forward, at: 0, distance: 1e-9).end == .reachedDistance)
    }

    @Test("a segment in none of the open files is unknownSegment")
    func unknownSegment() async throws {
        let directory = try TemporaryDirectory()
        let other = directory.url.appending(path: "other.sqlite")
        try RoadNetwork([Way(999, [(1, 0, 0), (2, 0, 100)])]).write(to: other, region: "other")
        let segment = try #require(await Roads(files: [other]).segment(999))
        let roads = try roads(Self.fork(), in: directory)
        await #expect(throws: QueryError.unknownSegment(999)) {
            try await roads.cornersAhead(from: RoadPosition(segment: segment, direction: .forward, along: 0))
        }
    }

    @Test("with no files cornersAhead throws unknownSegment")
    func noFiles() async throws {
        let directory = try TemporaryDirectory()
        let segment = try #require(await roads(Self.fork(), in: directory).segment(100))
        let empty = try Roads(files: [])
        await #expect(throws: QueryError.unknownSegment(100)) {
            try await empty.cornersAhead(from: RoadPosition(segment: segment, direction: .forward, along: 0))
        }
    }

    // No case uses NaN: SQLite stores a bound NaN as NULL, which these NOT NULL columns refuse.

    @Test("a stored segment length that is negative or not finite is corruptData", arguments: [-5.0, .infinity])
    func invalidLength(length: Double) async throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "roads.sqlite")
        try LayerFileWriter.curvature(segments: [
            SegmentRow(id: 1, length: length, startNode: 1, endNode: 2,
                       coordinates: [RoadNetwork.coordinate(x: 0, y: 0), RoadNetwork.coordinate(x: 0, y: 100)]),
        ], to: url)
        let roads = try Roads(files: [url])
        let segment = try #require(await roads.segment(1))
        await #expect(throws: QueryError.corruptData(file: "roads.sqlite", detail: "segment 1 has no valid length")) {
            try await roads.cornersAhead(from: RoadPosition(segment: segment, direction: .forward, along: 0))
        }
    }

    @Test("a stored junction distance that is not finite is corruptData", arguments: [Double.infinity, -.infinity])
    func invalidJunctionDistance(along: Double) async throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "roads.sqlite")
        try LayerFileWriter.curvature(
            segments: [
                SegmentRow(id: 1, length: 100, startNode: 1, endNode: 2,
                           coordinates: [RoadNetwork.coordinate(x: 0, y: 0), RoadNetwork.coordinate(x: 0, y: 100)]),
            ],
            junctions: [JunctionRow(segmentID: 1, node: 3, along: along)], to: url)
        let roads = try Roads(files: [url])
        let segment = try #require(await roads.segment(1))
        let expected = QueryError.corruptData(file: "roads.sqlite", detail: "a junction of segment 1 has no valid distance")
        await #expect(throws: expected) {
            try await roads.cornersAhead(from: RoadPosition(segment: segment, direction: .forward, along: 0))
        }
    }

    // MARK: Review focus 5

    @Test("a rider at the very end continues onto the next segment, counting from 0 at the node")
    func atTheEnd() async throws {
        let directory = try TemporaryDirectory()
        let roads = try roads(RoadNetwork([
            Way(100, [(1, 0, 0), (2, 100, 0)]),
            Way(200, [(2, 100, 0), (5, 200, 20), (3, 300, 0)]),
        ]), in: directory)
        let first = try await length(of: 100, in: roads)
        let next = try #require(await roads.segment(200))
        let corner = try #require(next.corners.first)
        let result = try await lookahead(roads, on: 100, .forward, at: first)
        #expect(result.path == [
            PathStep(segment: 100, direction: .forward, along: first, distance: 0),
            PathStep(segment: 200, direction: .forward, along: 0, distance: 0),
        ])
        #expect(result.corners == [UpcomingCorner(
            turn: corner.turn, minRadius: corner.minRadius, entry: corner.entry, apex: corner.apexDistance,
            exit: corner.exit, apexCoordinate: corner.apex, segment: 200, afterFork: false)])
        #expect(result.end == .noContinuation(at: next.length))
        #expect(try await lookahead(roads, on: 100, .forward, at: first + 50).corners == result.corners)
        // The same at the first vertex, travelling backward.
        let back = try await lookahead(roads, on: 200, .backward, at: 0)
        #expect(back.path == [
            PathStep(segment: 200, direction: .backward, along: 0, distance: 0),
            PathStep(segment: 100, direction: .backward, along: first, distance: 0),
        ])
        #expect(back.end == .noContinuation(at: first))
    }

    // MARK: Review focus 2

    @Test("the network written into two files gives the same lookahead as one file, with no forks")
    func twoFiles() async throws {
        let directory = try TemporaryDirectory()
        let network = RoadNetwork([
            Self.sBend,
            Way(200, [(2, 400, 0), (8, 500, 20), (9, 600, 0)]),
            Way(300, [(9, 600, 0), (10, 700, -20), (11, 800, 0)]),
        ])
        let one = directory.url.appending(path: "one.sqlite")
        let first = directory.url.appending(path: "a.sqlite")
        let second = directory.url.appending(path: "b.sqlite")
        try network.write(to: one)
        try network.write(to: first, region: "a")
        try network.write(to: second, region: "b")
        let single = try await lookahead(Roads(files: [one]), on: 100, .forward, at: 0, distance: 2_000)
        let both = try await lookahead(Roads(files: [first, second]), on: 100, .forward, at: 0, distance: 2_000)
        #expect(both == single)
        #expect(both.forks.isEmpty)
        #expect(both.path.map(\.segment) == [100, 200, 300])
        #expect(both.corners.count == 4)
    }

    // MARK: Junctions met mid-way

    /// A T-junction: the through road (100) drawn east through node 3, 100 m along it, and a stem (200) that ends
    /// there, heading north-east from the south-west, or north-west from the south-east when `mirrored`. No tags.
    private static func tJunction(mirrored: Bool = false) -> RoadNetwork {
        RoadNetwork([
            Way(100, [(1, 0, 0), (3, 100, 0), (2, 200, 0)]),
            Way(200, [(4, mirrored ? 150 : 50, -100), (3, 100, 0)]),
        ])
    }

    /// A roundabout drawn as one ring (300), counter-clockwise round a 40 m square from its south-east corner (node
    /// 20), with a node at the middle of each side: south 11, east 12, north 13, west 14. It is `junction=roundabout`
    /// with no `oneway` tag, so one-way in its drawing direction. Along it: east 20 m, north 60 m, west 100 m, south
    /// 140 m, and the closing node 160 m.
    private static let ring = Way(300, [
        (20, 40, 0), (12, 40, 20), (21, 40, 40), (13, 20, 40), (22, 0, 40), (14, 0, 20), (23, 0, 0), (11, 20, 0),
        (20, 40, 0),
    ], junction: "roundabout")

    /// The ring with an entry on SS1 (100) from the south, an exit on SP2 (200) to the east and SS1 (400) leaving
    /// north. From the entry the walk crosses the ring's closing node before it reaches either exit.
    private static func roundabout() -> RoadNetwork {
        RoadNetwork([
            Way(100, [(1, 20, -100), (11, 20, 0)], ref: "SS1"),
            Way(200, [(12, 40, 20), (2, 140, 20)], ref: "SP2"),
            Self.ring,
            Way(400, [(13, 20, 40), (4, 20, 140)], ref: "SS1"),
        ])
    }

    @Test("a side road met mid-way is a fork on the through road")
    func sideRoad() async throws {
        let directory = try TemporaryDirectory()
        // The through road bends left at node 3 where the side road carries on nearly straight, so the smallest turn
        // alone would take the side road: the ref keeps the walk on the through road.
        let network = RoadNetwork([
            Way(100, [(1, 0, 0), (3, 100, 0), (2, 160, 80)], ref: "SS1"),
            Way(200, [(3, 100, 0), (4, 200, 10)], ref: "SP2"),
        ])
        let roads = try roads(network, junctions: .derived, in: directory)
        let through = try await length(of: 100, in: roads)
        let node = try #require(along(of: 3, on: 100, in: network).first)
        let result = try await lookahead(roads, on: 100, .forward, at: 0)
        #expect(result.forks == [Fork(
            distance: node, chosen: RoadBranch(segment: 100, direction: .forward),
            alternatives: [RoadBranch(segment: 200, direction: .forward)], reason: .sameRef)])
        // Going straight on stays in the step on the through road.
        #expect(result.path == [PathStep(segment: 100, direction: .forward, along: 0, distance: 0)])
        let end = try #require(stop(result))
        #expect(abs(end - through) < 1e-9)
    }

    @Test("the stem of a T-junction turns onto the through road, where both directions are branches",
          arguments: [false, true])
    func stem(mirrored: Bool) async throws {
        let directory = try TemporaryDirectory()
        let network = Self.tJunction(mirrored: mirrored)
        let roads = try roads(network, junctions: .derived, in: directory)
        let stem = try await length(of: 200, in: roads)
        let node = try #require(along(of: 3, on: 100, in: network).first)
        let result = try await lookahead(roads, on: 200, .forward, at: 0)
        // Heading north-east, east is the smaller turn; mirrored, heading north-west, west is.
        let east = RoadBranch(segment: 100, direction: .forward)
        let west = RoadBranch(segment: 100, direction: .backward)
        let (chosen, other) = mirrored ? (west, east) : (east, west)
        #expect(result.forks == [Fork(distance: stem, chosen: chosen, alternatives: [other], reason: .smallestTurn)])
        #expect(result.path == [
            PathStep(segment: 200, direction: .forward, along: 0, distance: 0),
            PathStep(segment: 100, direction: chosen.direction, along: node, distance: stem),
        ])
    }

    @Test("the same T-junction without the junctions table stops at the stem's end")
    func stemWithoutJunctions() async throws {
        let directory = try TemporaryDirectory()
        let roads = try roads(Self.tJunction(), junctions: .none, in: directory)
        let stem = try await length(of: 200, in: roads)
        let result = try await lookahead(roads, on: 200, .forward, at: 0)
        #expect(result.end == .noContinuation(at: stem))
        #expect(result.forks.isEmpty)
        #expect(result.path.map(\.segment) == [200])
    }

    @Test("a crossing at a shared node offers three ways on")
    func crossing() async throws {
        let directory = try TemporaryDirectory()
        let network = RoadNetwork([
            Way(100, [(1, 0, 0), (5, 100, 0), (2, 200, 0)]),
            Way(200, [(3, 100, -100), (5, 100, 0), (4, 100, 100)]),
        ])
        let roads = try roads(network, junctions: .derived, in: directory)
        let node = try #require(along(of: 5, on: 100, in: network).first)
        let result = try await lookahead(roads, on: 100, .forward, at: 0)
        let north = RoadBranch(segment: 200, direction: .forward)
        let south = RoadBranch(segment: 200, direction: .backward)
        #expect(result.forks == [Fork(
            distance: node, chosen: RoadBranch(segment: 100, direction: .forward), alternatives: [north, south],
            reason: .smallestTurn)])
    }

    @Test("a ring roundabout is walked round, across its closing node, to the exit on the carried ref")
    func roundaboutRing() async throws {
        let directory = try TemporaryDirectory()
        let network = Self.roundabout()
        let roads = try roads(network, junctions: .derived, in: directory)
        let entry = try await length(of: 100, in: roads)
        let ring = try await length(of: 300, in: roads)
        let south = try #require(along(of: 11, on: 300, in: network).first)
        let east = try #require(along(of: 12, on: 300, in: network).first)
        let north = try #require(along(of: 13, on: 300, in: network).first)
        let result = try await lookahead(roads, on: 100, .forward, at: 0)

        // Onto the ring at its south node, across the closing node, past the SP2 exit, off at the SS1 exit.
        try #require(result.path.map(\.segment) == [100, 300, 300, 400])
        #expect(result.path.map(\.direction) == [.forward, .forward, .forward, .forward])
        #expect(result.path.map(\.along) == [0, south, 0, 0])
        #expect(result.path[1].distance == entry)
        #expect(abs(result.path[2].distance - (entry + ring - south)) < 1e-9)
        #expect(abs(result.path[3].distance - (result.path[2].distance + north)) < 1e-9)
        #expect(result.forks == [
            // Straight on round the ring rather than the 90° turn onto SP2; no tag tells them apart.
            Fork(distance: result.path[2].distance + east, chosen: RoadBranch(segment: 300, direction: .forward),
                 alternatives: [RoadBranch(segment: 200, direction: .forward)], reason: .smallestTurn),
            Fork(distance: result.path[3].distance, chosen: RoadBranch(segment: 400, direction: .forward),
                 alternatives: [RoadBranch(segment: 300, direction: .forward)], reason: .sameRef),
        ])
    }

    @Test("the ring is never walked against its direction, even where the shorter way round is backward")
    func ringOneWay() async throws {
        let directory = try TemporaryDirectory()
        // The entry arrives heading north-west, so backward round the ring (west) is the smaller turn, and the SS1
        // exit at the west node is 40 m backward but 120 m forward.
        let roads = try roads(RoadNetwork([
            Way(100, [(1, 60, -40), (11, 20, 0)], ref: "SS1"),
            Self.ring,
            Way(400, [(14, 0, 20), (4, -100, 20)], ref: "SS1"),
        ]), junctions: .derived, in: directory)
        let result = try await lookahead(roads, on: 100, .forward, at: 0)
        #expect(result.path.map(\.segment) == [100, 300, 300, 400])
        #expect(result.path.allSatisfy { $0.direction == .forward })
        #expect(result.forks.map(\.chosen) == [RoadBranch(segment: 400, direction: .forward)])
        #expect(result.forks.map(\.alternatives) == [[RoadBranch(segment: 300, direction: .forward)]])
    }

    @Test("a rider on a ring is walked round across its closing node")
    func riderOnRing() async throws {
        let directory = try TemporaryDirectory()
        let network = Self.roundabout()
        let roads = try roads(network, junctions: .derived, in: directory)
        let entry = try await length(of: 100, in: roads)
        let ring = try await length(of: 300, in: roads)
        let south = try #require(along(of: 11, on: 300, in: network).first)
        // 10 m past the south node: round the ring past both exits (no ref is carried, so straight on wins), then
        // off on the entry road, since the ring from the south node is the rider's own stretch.
        let result = try await lookahead(roads, on: 300, .forward, at: south + 10, distance: 10_000)
        #expect(result.path.map(\.segment) == [300, 300, 100])
        #expect(result.path.map(\.direction) == [.forward, .forward, .backward])
        #expect(result.forks.map(\.chosen) == [
            RoadBranch(segment: 300, direction: .forward), RoadBranch(segment: 300, direction: .forward),
        ])
        let end = try #require(stop(result))
        #expect(abs(end - (ring - 10 + entry)) < 1e-9)
    }

    @Test("a road that leaves a way and rejoins it is followed back onto the way")
    func leavesAndRejoins() async throws {
        let directory = try TemporaryDirectory()
        // SS1 (50) runs onto way 100, which has no ref; SS1 (200) leaves 100 at node 2 and rejoins it at node 3.
        let network = RoadNetwork([
            Way(50, [(0, -100, 0), (1, 0, 0)], ref: "SS1"),
            Way(100, [(1, 0, 0), (2, 100, 0), (3, 200, 0), (4, 300, 0)]),
            Way(200, [(2, 100, 0), (5, 150, 40), (3, 200, 0)], ref: "SS1"),
        ])
        let roads = try roads(network, junctions: .derived, in: directory)
        let rejoin = try #require(along(of: 3, on: 100, in: network).first)
        let result = try await lookahead(roads, on: 50, .forward, at: 0)
        #expect(result.path.map(\.segment) == [50, 100, 200, 100])
        #expect(result.path.last?.direction == .forward)
        #expect(result.path.last?.along == rejoin)
        #expect(result.forks.map(\.chosen) == [
            RoadBranch(segment: 200, direction: .forward), RoadBranch(segment: 100, direction: .forward),
        ])
        #expect(result.forks.map(\.reason) == [.sameRef, .smallestTurn])
    }

    @Test("the rider's own segment is followed against its one-way straight on past a junction met mid-way")
    func startAgainstOneWayPastJunction() async throws {
        let directory = try TemporaryDirectory()
        let roads = try roads(RoadNetwork([
            Way(100, [(1, 0, 0), (3, 100, 0), (2, 200, 0)], oneway: 1),
            Way(200, [(3, 100, 0), (4, 100, 100)]),
        ]), junctions: .derived, in: directory)
        let total = try await length(of: 100, in: roads)
        let result = try await lookahead(roads, on: 100, .backward, at: total)
        #expect(result.path == [PathStep(segment: 100, direction: .backward, along: total, distance: 0)])
        #expect(result.forks.map(\.chosen) == [RoadBranch(segment: 100, direction: .backward)])
        #expect(result.forks.map(\.alternatives) == [[RoadBranch(segment: 200, direction: .forward)]])
        let end = try #require(stop(result))
        #expect(abs(end - total) < 1e-9)
    }

    @Test("the rider's own segment, entered again after the walk left it, obeys its one-way")
    func startEnteredAgain() async throws {
        let directory = try TemporaryDirectory()
        // The rider travels 100 against its one-way towards node 1, where 300 leads round to node 2 at the other end
        // of 100. Way 200 splits 100 at node 3, so the stretch from node 2 is not the rider's own.
        let roads = try roads(RoadNetwork([
            Way(100, [(1, 0, 0), (3, 100, 0), (2, 200, 0)], oneway: 1),
            Way(200, [(3, 100, 0), (4, 100, 100)]),
            Way(300, [(1, 0, 0), (5, 100, -80), (2, 200, 0)]),
        ]), junctions: .derived, in: directory)
        let loop = try await length(of: 300, in: roads)
        let result = try await lookahead(roads, on: 100, .backward, at: 50)
        #expect(result.path.map(\.segment) == [100, 300])
        let end = try #require(stop(result))
        #expect(abs(end - (50 + loop)) < 1e-9)
    }

    @Test("a stem that ends where the merge dropped the through road's vertex is still a branch")
    func stemAtMergedVertex() async throws {
        let directory = try TemporaryDirectory()
        // Node 3 is 4.2 m from node 6, so the merge drops its vertex and the stored line passes 3 m from it; the
        // junction row's point lies there, outside the ±1e-5° box around the stem's end.
        let roads = try roads(RoadNetwork([
            Way(100, [(1, 0, 0), (6, 97, 0), (3, 100, 3), (4, 200, 0)]),
            Way(200, [(3, 100, 3), (5, 100, 100)]),
        ]), junctions: .derived, in: directory)
        #expect(try #require(await roads.segment(100)).geometry.count == 3)
        let result = try await lookahead(roads, on: 100, .forward, at: 0)
        #expect(result.forks.map(\.chosen) == [RoadBranch(segment: 100, direction: .forward)])
        #expect(result.forks.map(\.alternatives) == [[RoadBranch(segment: 200, direction: .forward)]])
    }

    @Test("a junction row on a segment's end is met there together with the end's own node")
    func rowOnTheEnd() async throws {
        let directory = try TemporaryDirectory()
        // Way 100 passes node 3 and doubles back 3.6 m to its end, node 2: the merge drops node 3, which lies past the
        // stored line's end, so its row is at the full length. Way 200 leaves node 3, way 300 leaves node 2.
        let network = RoadNetwork([
            Way(100, [(1, 0, 0), (3, 100, 0), (2, 97, 2)]),
            Way(200, [(3, 100, 0), (4, 200, 0)]),
            Way(300, [(2, 97, 2), (5, 97, 100)]),
        ])
        let roads = try roads(network, junctions: .derived, in: directory)
        let total = try await length(of: 100, in: roads)
        #expect(try along(of: 3, on: 100, in: network) == [total])
        let result = try await lookahead(roads, on: 100, .forward, at: 0)
        #expect(result.forks == [Fork(
            distance: total, chosen: RoadBranch(segment: 200, direction: .forward),
            alternatives: [RoadBranch(segment: 300, direction: .forward)], reason: .smallestTurn)])
    }

    @Test("a stem that meets a row on the through way's end turns onto the way, never along its empty end",
          arguments: [false, true])
    func stemAtRowOnTheEnd(atStart: Bool) async throws {
        let directory = try TemporaryDirectory()
        // The merge drops node 3, 3.6 m from the dead end at node 2, and its row falls on 100's end, or on its start
        // when mirrored. Heading north, the stem's only way on is along 100, away from node 2.
        let network = atStart
            ? RoadNetwork([Way(100, [(2, 3, 2), (3, 0, 0), (1, 100, 0)]), Way(200, [(4, 0, -100), (3, 0, 0)])])
            : RoadNetwork([Way(100, [(1, 0, 0), (3, 100, 0), (2, 97, 2)]), Way(200, [(4, 100, -100), (3, 100, 0)])])
        let roads = try roads(network, junctions: .derived, in: directory)
        let way = try await length(of: 100, in: roads)
        let stem = try await length(of: 200, in: roads)
        #expect(try along(of: 3, on: 100, in: network) == [atStart ? 0 : way])
        let result = try await lookahead(roads, on: 200, .forward, at: 0)
        #expect(result.forks.isEmpty)
        #expect(result.path == [
            PathStep(segment: 200, direction: .forward, along: 0, distance: 0),
            PathStep(segment: 100, direction: atStart ? .forward : .backward, along: atStart ? 0 : way, distance: stem),
        ])
        let end = try #require(stop(result))
        #expect(abs(end - (stem + way)) < 1e-9)
    }

    @Test("arriving at a way's end node also finds the side road whose row lies on that end")
    func endNodeFindsRowOnTheEnd() async throws {
        let directory = try TemporaryDirectory()
        // As in the test above, node 3's row lies on 100's end at node 2. Way 300 arrives at node 2 from the north;
        // way 200 leaves node 3 south-east, the smaller turn.
        let roads = try roads(RoadNetwork([
            Way(100, [(1, 0, 0), (3, 100, 0), (2, 97, 2)]),
            Way(200, [(3, 100, 0), (4, 200, -60)]),
            Way(300, [(5, 97, 100), (2, 97, 2)]),
        ]), junctions: .derived, in: directory)
        let result = try await lookahead(roads, on: 300, .forward, at: 0)
        #expect(result.forks.map(\.chosen) == [RoadBranch(segment: 200, direction: .forward)])
        #expect(result.forks.map(\.alternatives) == [[RoadBranch(segment: 100, direction: .backward)]])
    }

    @Test("a rider against a one-way ring keeps to it across its closing node until the walk turns off")
    func againstRingAcrossClosingNode() async throws {
        let directory = try TemporaryDirectory()
        let network = Self.roundabout()
        let roads = try roads(network, junctions: .derived, in: directory)
        let ring = try await length(of: 300, in: roads)
        // Backward from 30 m: past the SP2 exit, across the closing node, past the entry road, and off at the SS1
        // exit, the only way on once the ring ahead is the rider's own stretch.
        let result = try await lookahead(roads, on: 300, .backward, at: 30, distance: 10_000)
        try #require(result.path.map(\.segment) == [300, 300, 400])
        #expect(result.path.map(\.direction) == [.backward, .backward, .forward])
        #expect(result.path[1].along == ring)
        #expect(result.forks.map(\.chosen) == [
            RoadBranch(segment: 300, direction: .backward), RoadBranch(segment: 300, direction: .backward),
        ])
        #expect(result.forks.map(\.alternatives) == [
            [RoadBranch(segment: 200, direction: .forward)], [RoadBranch(segment: 100, direction: .backward)],
        ])
    }

    @Test("junction rows at one distance share a junction point")
    func rowsAtOneDistance() async throws {
        let directory = try TemporaryDirectory()
        // Way 100 turns north at node 2 after a 3 m zigzag through nodes 3 and 4, which the merge drops; both lie
        // off the outside of the bend, so both rows fall on node 2's vertex. Way 200 leaves node 3, way 300 node 4.
        let network = RoadNetwork([
            Way(100, [(1, 0, 0), (2, 100, 0), (3, 102, -1), (4, 101, -3), (5, 100, 100)]),
            Way(200, [(3, 102, -1), (6, 200, -1)]),
            Way(300, [(4, 101, -3), (7, 101, -100)]),
        ])
        let roads = try roads(network, junctions: .derived, in: directory)
        let bend = try along(of: 3, on: 100, in: network)
        try #require(bend.count == 1)
        #expect(try along(of: 4, on: 100, in: network) == bend)
        let result = try await lookahead(roads, on: 100, .forward, at: 0)
        // Heading east, way 200 carries straight on; going on along 100 and turning onto 300 are both 90°.
        let onward = RoadBranch(segment: 100, direction: .forward)
        let south = RoadBranch(segment: 300, direction: .forward)
        #expect(result.forks.first == Fork(
            distance: bend[0], chosen: RoadBranch(segment: 200, direction: .forward), alternatives: [onward, south],
            reason: .smallestTurn))
    }

    @Test("a way through one node twice offers both passes, each both ways")
    func nodePassedTwice() async throws {
        let directory = try TemporaryDirectory()
        // Way 100 runs east through node 2, loops round by nodes 3 and 5, passes node 2 again and leaves south-west.
        let network = RoadNetwork([
            Way(100, [(1, 0, 0), (2, 100, 0), (3, 200, 0), (5, 150, 80), (2, 100, 0), (6, 0, -100)]),
            Way(200, [(7, 100, -100), (2, 100, 0)]),
        ])
        let roads = try roads(network, junctions: .derived, in: directory)
        let stem = try await length(of: 200, in: roads)
        let passes = try along(of: 2, on: 100, in: network)
        try #require(passes.count == 2)
        let result = try await lookahead(roads, on: 200, .forward, at: 0)
        // Heading north, the smallest turn is backward along the second pass, towards node 5.
        let fork = try #require(result.forks.first)
        #expect(fork.chosen == RoadBranch(segment: 100, direction: .backward))
        #expect(fork.alternatives == [
            RoadBranch(segment: 100, direction: .forward), RoadBranch(segment: 100, direction: .forward),
            RoadBranch(segment: 100, direction: .backward),
        ])
        try #require(result.path.count > 1)
        #expect(result.path[1] == PathStep(segment: 100, direction: .backward, along: passes[1], distance: stem))
    }

    @Test("the network with junctions written into two files gives the same lookahead as one file")
    func twoFilesWithJunctions() async throws {
        let directory = try TemporaryDirectory()
        let network = Self.roundabout()
        let one = directory.url.appending(path: "one.sqlite")
        let first = directory.url.appending(path: "a.sqlite")
        let second = directory.url.appending(path: "b.sqlite")
        try network.write(to: one, junctions: .derived)
        try network.write(to: first, junctions: .derived, region: "a")
        try network.write(to: second, junctions: .derived, region: "b")
        let single = try await lookahead(Roads(files: [one]), on: 100, .forward, at: 0)
        let both = try await lookahead(Roads(files: [first, second]), on: 100, .forward, at: 0)
        #expect(both == single)
        #expect(both.forks.count == 2)
    }

    @Test("junction points placed in one pass are bit for bit those of Geodesy.point(on:at:)")
    func onePassPlacement() {
        // Uneven pairs and a pair of no length (the third and fourth vertices coincide).
        let line = [(0.0, 0.0), (30, 40), (100, 40), (100, 40), (100, 300), (-50, 320)]
            .map { RoadNetwork.coordinate(x: $0.0, y: $0.1) }
        var lengths = [0.0]
        for index in 1..<line.count {
            lengths.append(lengths[index - 1] + Geodesy.distance(line[index - 1], line[index]))
        }
        let total = lengths[lengths.count - 1]
        // Ascending as a segment's rows are, through every vertex's own distance, a repeat and past the end; then
        // distances that go back.
        let alongs: [Double] = [-3, 0, 1e-9, 20] + lengths
            + [lengths[2] + 1, lengths[2] + 1, total - 1e-9, total, total + 5, 150, 0.5, -1, total + 1]
        func bits(_ points: [CLLocationCoordinate2D]) -> [[UInt64]] {
            points.map { [$0.latitude.bitPattern, $0.longitude.bitPattern] }
        }
        for line in [line, [line[0]], []] {
            #expect(bits(LookaheadWalk.points(on: line, at: alongs)) == bits(alongs.map { Geodesy.point(on: line, at: $0) }),
                    "\(line.count) vertices")
        }
    }

    // MARK: Fixture

    @Test("on the fixture, the corners ahead of a segment from its start are its corners rows")
    func fixtureCorners() async throws {
        let roads = try Roads(files: [Fixtures.url("test/test-curvature.v1.sqlite")])
        var checked = 0
        for entry in try DataGolden.load().segments {
            let segment = try #require(await roads.segment(entry.osmWayId))
            guard segment.length > 0, segment.length <= 10_000 else { continue }
            let position = RoadPosition(segment: segment, direction: .forward, along: 0)
            let result = try await roads.cornersAhead(from: position, distance: segment.length)
            // Going straight on past a side road met mid-way is a fork, so the corners past it are afterFork.
            #expect(result.corners == segment.corners.map { corner in
                UpcomingCorner(
                    turn: corner.turn, minRadius: corner.minRadius, entry: corner.entry, apex: corner.apexDistance,
                    exit: corner.exit, apexCoordinate: corner.apex, segment: segment.id,
                    afterFork: result.forks.contains { $0.distance < corner.apexDistance })
            }, "way \(segment.id)")
            #expect(result.end == .reachedDistance, "way \(segment.id)")
            if !segment.corners.isEmpty { checked += 1 }
        }
        #expect(checked > 50)
    }

    @Test("on the fixture, a junction met mid-way is a fork at its distance ahead")
    func fixtureForks() async throws {
        let url = try Fixtures.url("test/test-curvature.v1.sqlite")
        // The junctions rows whose node another two-way road also has, so at least that road leads on.
        let file = try LayerFile.open(url, as: .curvature)
        let statement = try file.connection.prepare("""
            SELECT s.osm_way_id, j.along_m FROM junctions j JOIN segments s ON s.id = j.segment_id
            WHERE EXISTS (SELECT 1 FROM segments o WHERE o.id <> s.id AND o.oneway = 0
                AND coalesce(o.junction, '') <> 'roundabout' AND o.highway <> 'motorway'
                AND (o.start_node = j.node OR o.end_node = j.node
                     OR o.id IN (SELECT segment_id FROM junctions WHERE node = j.node)))
            ORDER BY s.id, j.along_m
            """)
        var rows: [(way: Int64, along: Double)] = []
        while try statement.step() { rows.append((statement.int64(at: 0), statement.double(at: 1))) }
        statement.reset()
        #expect(rows.count >= 10)

        let roads = try Roads(files: [url])
        for row in rows {
            let segment = try #require(await roads.segment(row.way))
            let start = max(0, row.along - 50)
            let result = try await roads.cornersAhead(
                from: RoadPosition(segment: segment, direction: .forward, along: start), distance: 1_000)
            #expect(result.forks.contains { abs($0.distance - (row.along - start)) < 1e-9 },
                    "way \(row.way) at \(row.along) m")
        }
    }

    // MARK: Test support

    @Test("the network's derived junctions follow the pipeline's rule")
    func derivedJunctions() throws {
        // A T-junction: the stem (200) ends at node 3 inside the through way (100). The merge drops node 3's vertex,
        // 2 m after node 6; nodes 2 and 6 are shared with nothing, and the stem has no interior node.
        let network = RoadNetwork([
            Way(100, [(1, 0, 0), (2, 50, 0), (6, 98, 0), (3, 100, 0), (4, 200, 0)]),
            Way(200, [(3, 100, 0), (5, 100, 100)]),
        ])
        let analyses = try network.ways.map { way in
            try Curvature.analyze(way.nodes.map { RoadNetwork.coordinate(x: $0.x, y: $0.y) })
        }
        #expect(analyses[0].merged.count == 4)
        let rows = RoadNetwork.junctionRows(network.ways, analyses)
        #expect(rows.count == 1)
        #expect(rows.first?.segmentID == 1)
        #expect(rows.first?.node == 3)
        let along = try #require(rows.first?.along)
        #expect(abs(along - 100) < 0.2)
    }
}
