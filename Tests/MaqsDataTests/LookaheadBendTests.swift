import CoreLocation
import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsData

/// The bends of a ``Lookahead``, and that finding them changes nothing else in it.
@Suite struct LookaheadBendTests {
    private typealias Way = RoadNetwork.Way

    private let directory: TemporaryDirectory

    init() throws {
        directory = try TemporaryDirectory()
    }

    private func file(_ ways: [RoadNetwork.Way], junctions: RoadNetwork.Junctions = .derived) throws -> URL {
        let url = directory.url.appending(path: "\(UUID().uuidString).sqlite")
        try RoadNetwork(ways).write(to: url, junctions: junctions)
        return url
    }

    private func ahead(
        _ files: [URL], on id: Int64, _ direction: TravelDirection = .forward, at along: Double = 0,
        distance: Double = 1_000
    ) async throws -> Lookahead {
        let roads = try Roads(files: files)
        let segment = try #require(await roads.segment(id))
        return try await roads.cornersAhead(
            from: RoadPosition(segment: segment, direction: direction, along: along), distance: distance)
    }

    /// The walk itself, with the bends or, as it was before there were any, without.
    private func walk(
        _ files: [LayerFile], on id: Int64, _ direction: TravelDirection, at along: Double, distance: Double,
        findsBends: Bool
    ) throws -> Lookahead {
        files.budget?.restart()
        let start = try #require(try SegmentRows.lookUp(id, in: files))
        var walk = LookaheadWalk(files: files, distance: distance, findsBends: findsBends)
        return try walk.run(from: start, direction: direction, along: along)
    }

    private func expectSound(_ bends: [UpcomingBend], sourceLocation: SourceLocation = #_sourceLocation) {
        for bend in bends {
            #expect(bend.radius.isFinite && bend.radius > 0, sourceLocation: sourceLocation)
            #expect(bend.angle.isFinite && bend.angle > 0, sourceLocation: sourceLocation)
            #expect(bend.entry <= bend.tightest && bend.tightest <= bend.exit, sourceLocation: sourceLocation)
            #expect(bend.exit > 0 && bend.vertexCount > 0, sourceLocation: sourceLocation)
            #expect(Geodesy.isValid(bend.coordinate), sourceLocation: sourceLocation)
        }
        #expect(zip(bends, bends.dropFirst()).allSatisfy { $0.entry <= $1.entry }, sourceLocation: sourceLocation)
    }

    /// 300 m east, a hairpin to the left, and 300 m back.
    private static let hairpin = DrawnLine.points(
        Array(repeating: (50, 0), count: 6) + [(15, 180)] + Array(repeating: (50, 0), count: 6))
    /// The length of the hairpin's arc.
    private static let arc = 15 * Double.pi

    // MARK: One road

    @Test func aBendAcrossTheEndOfAWayIsOne() async throws {
        let first = DrawnLine.points([(300, 0), (15, 90)])
        let end = try #require(first.last)
        let second = DrawnLine.points(x: end.x, y: end.y, heading: 90, [(15, 90), (300, 0)])
        let url = try file([Way(100, first, from: 1, to: 2), Way(200, second, from: 2, to: 3)])
        let result = try await ahead([url], on: 100)
        #expect(result.corners.count == 2)
        #expect(result.bends.count == 1)
        let bend = try #require(result.bends.first)
        #expect(bend.angle >= 170 && bend.angle < 190)
        #expect((12...18).contains(bend.radius))
        #expect(bend.turn == .left && bend.setting == .road && !bend.afterFork)
        #expect(abs(bend.entry - 300) < 6 && abs(bend.exit - 300 - Self.arc) < 6)
        #expect(bend.tightest > 300 && bend.tightest < 300 + Self.arc)
        #expect([100, 200].contains(bend.segment))
    }

    @Test func aBendTheUserIsInIsWhole() async throws {
        let url = try file([Way(100, Self.hairpin, from: 1, to: 2)])
        let before = try #require(try await ahead([url], on: 100, at: 100).bends.first)
        #expect(abs(before.entry - 200) < 6)
        // From anywhere before the bend and in it: the vertex 80 m or more behind is always before the bend.
        for along in stride(from: 0.0, to: 100 + before.exit, by: 7) {
            let bends = try await ahead([url], on: 100, at: along).bends
            #expect(bends.count == 1)
            let bend = try #require(bends.first)
            #expect(abs(bend.radius - before.radius) < 1e-6 && abs(bend.angle - before.angle) < 1e-6, "at \(along) m")
            #expect(abs(bend.entry + along - before.entry - 100) < 1e-6)
            #expect(abs(bend.tightest + along - before.tightest - 100) < 1e-6)
            #expect(bend.vertexCount == before.vertexCount)
            expectSound(bends)
        }
        let inside = try #require(try await ahead([url], on: 100, at: 310).bends.first)
        #expect(inside.entry < 0 && inside.exit > 0)
        #expect(try await ahead([url], on: 100, at: 100 + before.exit + 1).bends.isEmpty)
        // The bend is over a few metres after the arc is.
        #expect(try await ahead([url], on: 100, at: 300 + Self.arc + 6).bends.isEmpty)
    }

    /// Whether `next` is `last` again, `metres` further on, by the rule in the documentation of ``Lookahead/bends``.
    private func isSame(_ next: UpcomingBend, as last: UpcomingBend, after metres: Double) -> Bool {
        let (from, to) = (last.entry - metres, last.exit - metres)
        return next.turn == last.turn
            && min(next.exit, to) - max(next.entry, from) > min(next.exit - next.entry, to - from) / 2
    }

    @Test func aBendIsKnownAgainOverTheEndOfAWay() async throws {
        let first = DrawnLine.points([(300, 0), (15, 90)])
        let node = try #require(first.last)
        let second = DrawnLine.points(x: node.x, y: node.y, heading: 90, [(15, 90), (100, 0), (15, -90), (300, 0)])
        let url = try file([Way(100, first, from: 1, to: 2), Way(200, second, from: 2, to: 3)])
        let length = try #require(try await Roads(files: [url]).segment(100)).length
        var last = try await ahead([url], on: 100, at: 250).bends
        #expect(last.count == 2)
        for along in stride(from: 253, to: length + 15 * .pi / 2 - 3, by: 3) {
            let bends = along <= length
                ? try await ahead([url], on: 100, at: along).bends
                : try await ahead([url], on: 200, at: along - length).bends
            // Behind the user only their own way is looked at, so past the node the bend is what is left of it.
            #expect(bends.count == 2)
            let hairpin = try #require(bends.first)
            #expect(along <= length ? hairpin.angle > 170 : hairpin.angle < 100)
            for bend in bends { #expect(last.filter { isSame(bend, as: $0, after: 3) }.count == 1, "at \(along) m") }
            last = bends
        }
    }

    @Test func theDistanceDoesNotCutABend() async throws {
        let url = try file([Way(100, Self.hairpin, from: 1, to: 2)])
        let whole = try await ahead([url], on: 100, distance: 520)
        #expect(whole.bends.count == 1)
        #expect(try await ahead([url], on: 100, distance: 320).bends == whole.bends)
        #expect(try await ahead([url], on: 100, distance: 240).bends.isEmpty)
    }

    @Test func theOtherDirectionSwapsLeftAndRight() async throws {
        let url = try file([Way(100, Self.hairpin, from: 1, to: 2)])
        let there = try #require(try await ahead([url], on: 100).bends.first)
        let length = try #require(try await Roads(files: [url]).segment(100)).length
        let back = try #require(try await ahead([url], on: 100, .backward, at: length).bends.first)
        #expect(there.turn == .left && back.turn == .right)
        #expect(abs(there.angle - back.angle) < 0.01 && abs(there.radius - back.radius) < 0.5)
        #expect(abs(there.entry - (length - back.exit)) < 0.01 && abs(there.exit - (length - back.entry)) < 0.01)
    }

    @Test func aWayOfAMetreInABend() async throws {
        let first = DrawnLine.points([(300, 0), (15, 90)])
        let a = try #require(first.last)
        let short = DrawnLine.points(x: a.x, y: a.y, heading: 90, [(1, 0)])
        let b = try #require(short.last)
        let second = DrawnLine.points(x: b.x, y: b.y, heading: 90, [(15, 90), (300, 0)])
        let url = try file([
            Way(100, first, from: 1, to: 2), Way(150, short, from: 2, to: 3), Way(200, second, from: 3, to: 4),
        ])
        let bends = try await ahead([url], on: 100).bends
        #expect(bends.count == 1)
        let bend = try #require(bends.first)
        #expect(bend.angle >= 170 && (12...18).contains(bend.radius))
        // On the short way itself, both ways and from both its ends.
        for (direction, along) in [(TravelDirection.forward, 0.0), (.forward, 1), (.backward, 1), (.backward, 0)] {
            expectSound(try await ahead([url], on: 150, direction, at: along).bends)
        }
    }

    @Test func aStraightRoadHasNone() async throws {
        let url = try file([Way(100, [(1, 0, 0), (2, 400, 0)])])
        for along in [0.0, 1, 399, 400] {
            #expect(try await ahead([url], on: 100, at: along).bends.isEmpty)
        }
    }

    // MARK: Junctions

    @Test func turningAtAJunctionIsNoBendOfTheRoad() async throws {
        let url = try file(LookaheadTests.tJunction().ways)
        let result = try await ahead([url], on: 200)
        #expect(result.forks.count == 1)
        #expect(result.bends.map(\.setting) == [.junction])
        #expect(result.bends.map(\.vertexCount) == [1])
        // It is only there because the walk guessed the branch.
        #expect(result.bends.map(\.afterFork) == [true])
    }

    @Test func aMainRoadThatTurnsAtASideRoadIsAJunction() async throws {
        // One point turns the road by 84° where a side road leaves it straight on.
        let url = try file([
            Way(100, [(1, 0, 0), (2, 200, 0), (3, 221, 199)], ref: "A"), Way(200, [(2, 200, 0), (4, 300, 5)]),
        ])
        let result = try await ahead([url], on: 100)
        #expect(result.forks.map(\.reason) == [.sameRef])
        #expect(result.bends.map(\.setting) == [.junction])
        #expect(result.bends.map(\.afterFork) == [true])
    }

    @Test func aBendWithASideRoadInItIsOne() async throws {
        let road = DrawnLine.points([(200, 0), (30, 90), (200, 0)])
        // The middle of the arc, where a road leaves to the right.
        let middle = 1 + road.count / 2 - 1
        let node = (id: 100_000 + Int64(middle), x: road[middle].x, y: road[middle].y)
        let url = try file([
            Way(100, road, from: 1, to: 2, ref: "A"), Way(200, [node, (9, node.x + 100, node.y - 30)]),
        ])
        let result = try await ahead([url], on: 100)
        #expect(result.forks.map(\.reason) == [.sameRef])
        #expect(result.bends.count == 1)
        let bend = try #require(result.bends.first)
        #expect(bend.setting == .road)
        #expect(abs(bend.angle - 90) < 15 && abs(bend.radius - 30) < 7)
    }

    @Test func aRoundaboutSaysSo() async throws {
        let url = try file(LookaheadTests.roundabout().ways)
        let bends = try await ahead([url], on: 100).bends
        expectSound(bends)
        #expect(bends.contains { $0.setting == .roundabout && $0.segment == 300 })
        #expect(bends.allSatisfy { ($0.segment == 300) == ($0.setting == .roundabout) })
    }

    @Test func aRingEnteredAtItsClosingNode() async throws {
        let ring = DrawnLine.points([(20, 360)])
        let nodes = ring.enumerated().map { index, point in
            (id: index == ring.count - 1 ? 1 : Int64(index) + 1, x: point.x, y: point.y)
        }
        let url = try file([Way(300, nodes, junction: "roundabout"), Way(400, [(1, 0, 0), (900, 0, -100)])])
        let length = try #require(try await Roads(files: [url]).segment(300)).length
        for along in [0, 1, length / 2, length - 1, length] {
            let bends = try await ahead([url], on: 300, at: along).bends
            expectSound(bends)
            // The ring is one stretch, so from its last metre the walk leaves it and its bend is behind the user.
            if along < length - 1 { #expect(bends.contains { $0.setting == .roundabout && $0.turn == .left }) }
        }
        // From the road into the ring.
        expectSound(try await ahead([url], on: 400, .backward, at: 100).bends)
    }

    @Test func aBendPastAForkIsMarked() async throws {
        let first = DrawnLine.points([(150, 0), (30, 60), (150, 0)])
        let node = try #require(first.last)
        let second = DrawnLine.points(x: node.x, y: node.y, heading: 60, [(150, 0), (30, -60), (150, 0)])
        let url = try file([
            Way(100, first, from: 1, to: 2, ref: "A"), Way(200, second, from: 2, to: 3, ref: "A"),
            Way(300, [(2, node.x, node.y), (4, node.x + 100, node.y - 100)]),
        ])
        let result = try await ahead([url], on: 100)
        #expect(result.forks.count == 1)
        #expect(result.bends.map(\.afterFork) == [false, true])
        #expect(result.bends.map(\.segment) == [100, 200])
        #expect(result.bends.map(\.setting) == [.road, .road])
    }

    // MARK: Files

    @Test func aWayInTwoFilesIsOneRoad() async throws {
        let ways = [Way(100, Self.hairpin, from: 1, to: 2)]
        let (one, other) = (try file(ways), directory.url.appending(path: "other.sqlite"))
        try RoadNetwork(ways).write(to: other, junctions: .derived, region: "other")
        let alone = try await ahead([one], on: 100)
        #expect(alone.bends.count == 1)
        #expect(try await ahead([one, other], on: 100) == alone)
    }

    @Test func aFileWithoutJunctionRows() async throws {
        let ways = [Way(100, Self.hairpin, from: 1, to: 2)]
        let old = try await ahead([file(ways, junctions: .none)], on: 100)
        #expect(old.bends.count == 1)
        #expect(old.bends == (try await ahead([file(ways)], on: 100)).bends)
    }

    /// What a crafted row can hold: no line, one point, one place many times, a length that is not the line's.
    @Test(arguments: [
        "geometry = ''", "geometry = '_ulLnnqC'", "geometry = '_ulLnnqC????????'", "length_m = 1e9", "length_m = 1e-9",
        "length_m = 0", "length_m = 1e300",
    ])
    func anOddWayGivesNoOddBend(change: String) throws {
        let first = DrawnLine.points([(100, 0), (15, 90)])
        let a = try #require(first.last)
        let second = DrawnLine.points(x: a.x, y: a.y, heading: 90, [(15, 90), (100, 0)])
        let b = try #require(second.last)
        for changed in 1...3 {
            let url = try file([
                Way(100, first, from: 1, to: 2), Way(200, second, from: 2, to: 3),
                Way(300, [(3, b.x, b.y), (4, b.x - 200, b.y + 5)]),
            ])
            try LayerFileWriter.execute("UPDATE segments SET \(change) WHERE id = \(changed)", in: url)
            let files = try LayerFile.openAll([url], as: .curvature)
            for id in [100, 200, 300] as [Int64] {
                for direction in [TravelDirection.forward, .backward] {
                    for along in [0, 0.5, 100, 1e12] {
                        let result = try walk(files, on: id, direction, at: along, distance: 1_000, findsBends: true)
                        expectSound(result.bends)
                    }
                }
            }
        }
    }

    // MARK: Everything else

    private func expectTheRestAsBefore(_ url: URL, _ distances: [Double]) throws {
        let files = try LayerFile.openAll([url], as: .curvature)
        var ids: [Int64] = []
        let statement = try files[0].connection.prepare("SELECT osm_way_id FROM segments")
        while try statement.step() { ids.append(statement.int64(at: 0)) }
        statement.reset()
        #expect(!ids.isEmpty)
        for id in ids {
            let length = try #require(try SegmentRows.lookUp(id, in: files)).segment.length
            for direction in [TravelDirection.forward, .backward] {
                for along in [0, 0.3 * length, length] {
                    for distance in distances {
                        let with = try walk(files, on: id, direction, at: along, distance: distance, findsBends: true)
                        let without = try walk(files, on: id, direction, at: along, distance: distance, findsBends: false)
                        #expect(with.corners == without.corners && with.path == without.path)
                        #expect(with.forks == without.forks && with.end == without.end)
                        #expect(without.bends.isEmpty)
                        expectSound(with.bends)
                    }
                }
            }
        }
    }

    @Test(arguments: [50.0, 300, 1_000]) func everythingElseIsAsBefore(distance: Double) throws {
        for network in [
            LookaheadTests.fork(), LookaheadTests.tJunction(), LookaheadTests.tJunction(mirrored: true),
            LookaheadTests.roundabout(), RoadNetwork([LookaheadTests.sBend]),
        ] {
            try expectTheRestAsBefore(file(network.ways), [distance])
            try expectTheRestAsBefore(file(network.ways, junctions: .none), [distance])
        }
    }

    @Test func everythingElseIsAsBeforeOnRealRoads() throws {
        try expectTheRestAsBefore(Fixtures.url("test/test-curvature.v1.sqlite"), [50, 300, 1_000])
    }

    @Test func aLengthPastTheLineTravelsNoBendTwice() throws {
        // A file that gives the road ten times its length: stretches out there are all at the line's last vertex.
        let url = try file([Way(100, Self.hairpin, from: 1, to: 2)])
        try LayerFileWriter.execute("UPDATE segments SET length_m = 10 * length_m", in: url)
        let files = try LayerFile.openAll([url], as: .curvature)
        let stored = try #require(try SegmentRows.lookUp(100, in: files))
        let walk = LookaheadWalk(files: files, distance: 2_000)
        let legs = [5_000.0, 4_000, 3_000].enumerated().map { index, along in
            LookaheadWalk.Leg(
                entry: .init(stored: stored, points: [], direction: .backward, along: along),
                distance: 500 * Double(index))
        }
        #expect(walk.bends(along: legs, forks: [], to: 1_500).isEmpty)
    }

    @Test func aDamagedRoadPastTheDistanceIsNotTheAnswers() async throws {
        let first = DrawnLine.points([(100, 0), (30, 90), (100, 0)])
        let node = try #require(first.last)
        let url = try file([
            Way(100, first, from: 1, to: 2), Way(200, [(2, node.x, node.y), (3, node.x, node.y + 300)]),
        ])
        let sound = try await ahead([url], on: 100, distance: 200)
        #expect(sound.bends.count == 1 && sound.end == .reachedDistance)
        try LayerFileWriter.execute("UPDATE segments SET geometry = '!' WHERE osm_way_id = 200", in: url)
        #expect(try await ahead([url], on: 100, distance: 200) == sound)
        await #expect(throws: QueryError.self) { try await ahead([url], on: 100, distance: 300) }
    }

    @Test func aDamagedRoadPastTheDistanceCutsTheLastBend() async throws {
        let first = DrawnLine.points([(300, 0), (15, 90)])
        let node = try #require(first.last)
        let second = DrawnLine.points(x: node.x, y: node.y, heading: 90, [(15, 90), (300, 0)])
        let url = try file([Way(100, first, from: 1, to: 2), Way(200, second, from: 2, to: 3)])
        let sound = try await ahead([url], on: 100, distance: 310)
        #expect(sound.bends.map { $0.angle > 170 } == [true])
        try LayerFileWriter.execute("UPDATE segments SET geometry = '!' WHERE osm_way_id = 200", in: url)
        let cut = try await ahead([url], on: 100, distance: 310)
        #expect(cut.end == .reachedDistance && cut.path == sound.path && cut.corners == sound.corners)
        #expect(cut.bends.map { $0.angle < 100 } == [true])
    }
}
