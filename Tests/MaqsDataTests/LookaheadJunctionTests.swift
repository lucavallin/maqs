import CoreLocation
import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsData

extension LookaheadTests {
    // MARK: Junctions met mid-way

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
}
