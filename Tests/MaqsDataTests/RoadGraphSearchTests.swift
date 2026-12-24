import CoreLocation
import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsData

@Suite struct RoadGraphSearchTests {
    private typealias Way = RoadNetwork.Way

    private let directory: TemporaryDirectory

    init() throws {
        directory = try TemporaryDirectory()
    }

    private func graph(
        _ ways: [RoadNetwork.Way], maximumSize: Int = RoadGraph.maximumSize, budget: Int = ReadBudget.step
    ) throws -> RoadGraph {
        let url = directory.url.appending(path: "\(UUID().uuidString).sqlite")
        try RoadNetwork(ways).write(to: url, junctions: .derived)
        return RoadGraph(files: try LayerFile.openAll([url], as: .curvature), maximumSize: maximumSize, budget: budget)
    }

    private func place(_ road: Int64, _ direction: TravelDirection, _ along: Double) -> MatchPlace {
        MatchPlace(road: road, direction: direction, along: along, cost: 0)
    }

    private func fix(x: Double, y: Double, accuracy: Double = 5) -> PositionFix {
        PositionFix(coordinate: RoadNetwork.coordinate(x: x, y: y), accuracy: accuracy,
                    time: Date(timeIntervalSinceReferenceDate: 0))
    }

    /// A road east (100) that a side road (200) leaves to the north 100 m along it, and a second road (300) on from
    /// its end.
    private static let roads = [
        Way(100, [(1, 0, 0), (2, 100, 0), (3, 200, 0)]),
        Way(200, [(2, 100, 0), (4, 100, 100)]),
        Way(300, [(3, 200, 0), (5, 300, 0)]),
    ]

    // MARK: Distances

    @Test func distancesFollowTheRoadsThroughJunctions() throws {
        var graph = try graph(Self.roads)
        let search = try RoadGraphSearch(from: place(100, .forward, 40), within: 500, in: &graph)
        let ahead = try #require(search.distance(to: place(100, .forward, 90)))
        #expect(abs(ahead - 50) < 0.01)
        let side = try #require(search.distance(to: place(200, .forward, 30)))
        #expect(abs(side - 90) < 0.5)
        let next = try #require(search.distance(to: place(300, .forward, 50)))
        #expect(abs(next - 210) < 0.5)
    }

    @Test func theLegsAreTheRoadsOnTheWay() throws {
        var graph = try graph(Self.roads)
        let search = try RoadGraphSearch(from: place(100, .forward, 40), within: 500, in: &graph)
        #expect(search.legs(to: place(100, .forward, 90)) == [.init(road: 100, direction: .forward, from: 40, to: 90)])
        let legs = try #require(search.legs(to: place(300, .forward, 50)))
        #expect(legs.map(\.road) == [100, 300])
        #expect(legs[0].from == 40)
        // The first road to its very end, the next from its start.
        #expect(legs[0].to == (try graph.road(100)?.segment.length))
        #expect(legs[1] == .init(road: 300, direction: .forward, from: 0, to: 50))
        #expect(abs(legs.reduce(0) { $0 + $1.to - $1.from } - (search.distance(to: place(300, .forward, 50)) ?? 0)) < 1e-9)
        let back = try RoadGraphSearch(from: place(300, .backward, 50), within: 500, in: &graph)
        #expect(back.legs(to: place(200, .forward, 30))?.map(\.direction) == [.backward, .backward, .forward])
        #expect(back.legs(to: place(100, .forward, 150)) == nil)
    }

    @Test func aTargetNarrowsTheSearchAndFindsTheSameWay() throws {
        var graph = try graph(Self.roads)
        let target = RoadNetwork.coordinate(x: 250, y: 0)
        let start = place(100, .forward, 40)
        let wide = try RoadGraphSearch(from: start, within: 220, in: &graph)
        var narrow = RoadGraphSearch(from: start, within: 220, towards: target)
        while try narrow.advance(in: &graph) {}
        #expect(narrow.legs(to: place(300, .forward, 50)) == wide.legs(to: place(300, .forward, 50)))
        #expect(narrow.legs(to: place(300, .forward, 50)) != nil)
        // The side road's far end is within the limit and too far from the target.
        #expect(wide.distance(to: place(200, .backward, 50)) == nil)
        #expect(wide.distance(to: place(200, .forward, 50)) != nil)
        var far = RoadGraphSearch(from: start, within: 220, towards: RoadNetwork.coordinate(x: 100, y: 400))
        while try far.advance(in: &graph) {}
        #expect(far.distance(to: place(300, .forward, 0)) == nil)
    }

    @Test func theSearchNeverTurnsRound() throws {
        var graph = try graph(Self.roads)
        let search = try RoadGraphSearch(from: place(100, .forward, 40), within: 500, in: &graph)
        #expect(search.distance(to: place(100, .forward, 30)) == nil)
        #expect(search.distance(to: place(100, .backward, 30)) == nil)
        #expect(search.distance(to: place(200, .backward, 30)) == nil)
        let back = try RoadGraphSearch(from: place(300, .backward, 50), within: 500, in: &graph)
        #expect(back.distance(to: place(100, .backward, 150)) != nil)
        #expect(back.distance(to: place(100, .forward, 150)) == nil)
    }

    @Test func theStartOfARoadIsPastTheChoiceBetweenTheRoadsThere() throws {
        // Both 200 and the rest of 100 leave from node 2; a rider at the start of one has not taken the other.
        var graph = try graph(Self.roads)
        let side = try RoadGraphSearch(from: place(200, .forward, 0), within: 50, in: &graph)
        #expect(side.distance(to: place(100, .forward, 110)) == nil)
        #expect(side.distance(to: place(200, .forward, 10)) != nil)
        // At the end of a road they are still ahead.
        let end = try RoadGraphSearch(from: place(200, .backward, 0), within: 50, in: &graph)
        #expect(end.distance(to: place(100, .forward, 110)) != nil)
        #expect(end.distance(to: place(100, .backward, 90)) != nil)
    }

    @Test func theLimitEndsTheSearch() throws {
        var graph = try graph(Self.roads)
        let search = try RoadGraphSearch(from: place(100, .forward, 40), within: 80, in: &graph)
        #expect(search.distance(to: place(200, .forward, 19)) != nil)
        #expect(search.distance(to: place(200, .forward, 21)) == nil)
        #expect(search.distance(to: place(300, .forward, 0)) == nil)
    }

    @Test func aOneWayIsNotEnteredAgainstIt() throws {
        for (oneway, open) in [(1, true), (-1, false)] {
            var ways = Self.roads
            ways[1].oneway = oneway
            var graph = try graph(ways)
            let search = try RoadGraphSearch(from: place(100, .forward, 40), within: 500, in: &graph)
            #expect((search.distance(to: place(200, .forward, 30)) != nil) == open)
        }
    }

    @Test func theShortestOfTwoWaysCounts() throws {
        // From node 2 a detour (200) and a straight road (300) both lead to node 3.
        var graph = try graph([
            Way(100, [(1, 0, 0), (2, 100, 0)]),
            Way(200, [(2, 100, 0), (6, 150, 80), (3, 200, 0)]),
            Way(300, [(2, 100, 0), (3, 200, 0)]),
            Way(400, [(3, 200, 0), (4, 300, 0)]),
        ])
        let search = try RoadGraphSearch(from: place(100, .forward, 50), within: 1_000, in: &graph)
        let distance = try #require(search.distance(to: place(400, .forward, 10)))
        #expect(abs(distance - 160) < 0.5)
    }

    @Test func aRingIsRiddenRoundAcrossItsClosingNode() throws {
        var graph = try graph(LookaheadTests.roundabout().ways)
        let search = try RoadGraphSearch(from: place(300, .forward, 140), within: 100, in: &graph)
        let distance = try #require(search.distance(to: place(300, .forward, 20)))
        #expect(abs(distance - 40) < 0.5)
        #expect(search.distance(to: place(200, .forward, 5)) != nil)
    }

    // MARK: Steps

    @Test func aStepAlongTheRoadIsCheaperThanTurningRoundAndThanLeaving() throws {
        var graph = try graph(Self.roads)
        let search = try RoadGraphSearch(from: place(100, .forward, 40), within: 500, in: &graph)
        func cost(_ place: MatchPlace) -> Double { search.stepCost(to: place, straight: 15, deviation: 5) }
        let on = cost(place(100, .forward, 55))
        let turned = cost(place(100, .backward, 25))
        #expect(on < 0.01)
        #expect(abs(turned - MatchModel.turningRound) < 0.01)
        // Straight on is no way to have got 15 m back.
        #expect(cost(place(100, .forward, 25)) > on + 1)
        // A road there is no way to costs what leaving the roads and coming back does.
        #expect(cost(place(200, .backward, 30)) == MatchModel.leaving + MatchModel.joining)
    }

    // MARK: Places

    @Test func aFixStandsForEveryRoadNearItInEachDirection() throws {
        var graph = try graph(Self.roads)
        let places = try graph.places(near: fix(x: 100, y: 12))
        #expect(places.map(\.road) == [200, 200, 100, 100])
        #expect(places.map(\.direction) == [.forward, .backward, .forward, .backward])
        try #require(places.count == 4)
        #expect(abs(places[0].along - 12) < 0.2 && abs(places[2].along - 100) < 0.2)
        #expect(try graph.places(near: fix(x: 100, y: -31)).isEmpty)
        #expect(try graph.places(near: fix(x: 100, y: -31), holding: [100]).isEmpty)
        #expect(try graph.places(near: fix(x: 100, y: -45, accuracy: 15), holding: [100]).map(\.road) == [100, 100])
        #expect(try graph.places(near: fix(x: 100, y: -45, accuracy: 15), holding: [300]).isEmpty)
    }

    @Test func aOneWayRoadHasOneDirection() throws {
        for (oneway, direction) in [(1, TravelDirection.forward), (-1, .backward)] {
            var graph = try graph([Way(100, [(1, 0, 0), (2, 100, 0)], oneway: oneway)])
            #expect(try graph.places(near: fix(x: 50, y: 0)).map(\.direction) == [direction])
        }
    }

    @Test func atMostEightPlacesAreCompared() throws {
        // Twelve roads side by side, 2 m apart.
        var ways: [Way] = []
        for index in 0..<12 as Range<Int64> {
            let y = Double(index) * 2
            ways.append(Way(100 + index, [(2 * index, 0, y), (2 * index + 1, 100, y)]))
        }
        var graph = try graph(ways)
        let places = try graph.places(near: fix(x: 50, y: 0))
        #expect(places.count == 2 * MatchModel.maximumPlaces)
        #expect(places.allSatisfy { $0.road < 108 })
    }

    @Test func aSwitchbackComesCloseOnceForEachLeg() throws {
        // Two legs 24 m apart, joined at the east end.
        var graph = try graph([Way(100, [(1, 0, 0), (2, 200, 0), (3, 212, 12), (4, 200, 24), (5, 0, 24)])])
        let places = try graph.places(near: fix(x: 80, y: 10))
        try #require(places.count == 4)
        #expect(abs(places[0].along - 80) < 0.5)
        #expect(places[2].along > 300)
        // At the bend there is one place.
        #expect(try graph.places(near: fix(x: 212, y: 12)).count == 2)
    }

    // MARK: What is kept

    @Test func whatIsKeptIsBoundedAndDroppingItChangesNothing() throws {
        // Forty roads of 100 m, one after the other.
        var ways: [Way] = []
        for index in 0..<40 as Range<Int64> {
            let x = Double(index) * 100
            ways.append(Way(100 + index, [(index, x, 0), (index + 1, x + 100, 0)]))
        }
        var bounded = try graph(ways, maximumSize: 20)
        var unbounded = try graph(ways)
        var largest = 0
        for x in stride(from: 5.0, to: 3_900, by: 45) {
            bounded.startStep()
            let places = try bounded.places(near: fix(x: x, y: 0))
            let same = try unbounded.places(near: fix(x: x, y: 0))
            #expect(places.map(\.road) == same.map(\.road))
            #expect(places.map(\.along) == same.map(\.along))
            let first = try #require(places.first)
            let target = place(first.road + 1, .forward, 10)
            let search = try RoadGraphSearch(from: first, within: 300, in: &bounded)
            let sameSearch = try RoadGraphSearch(from: first, within: 300, in: &unbounded)
            #expect(search.distance(to: target) == sameSearch.distance(to: target))
            largest = max(largest, bounded.size)
        }
        #expect(largest < 80)
        #expect(unbounded.size > 160)
        // A road that was dropped is found again by its id; one in no file is not.
        #expect(try bounded.road(100)?.segment.id == 100)
        #expect(try bounded.road(1) == nil)
    }

    // MARK: Crafted files

    /// Whether `error` says that a file holds more than one step may read.
    private func isOverTheBudget(_ error: any Error) -> Bool {
        if case .corruptData(let file, let detail) = error as? QueryError {
            file.hasSuffix(".sqlite") && detail.contains("more roads at one place")
        } else {
            false
        }
    }

    /// `count` roads that go round the origin half a kilometre away, so the box of each holds it.
    private func roundTheOrigin(_ count: Int64) -> [RoadNetwork.Way] {
        (0..<count).map { index in
            let r = 500 + Double(index)
            return Way(1_000 + index, [
                (10 * index, -r, -r), (10 * index + 1, r, -r), (10 * index + 2, r, r), (10 * index + 3, -r, r),
            ])
        }
    }

    @Test func roadsWhoseBoxHoldsThePositionAreNotKept() throws {
        var graph = try graph(Self.roads + roundTheOrigin(200))
        #expect(try graph.places(near: fix(x: 50, y: 0)).map(\.road) == [100, 100])
        // Three vertices and three junction points of the one road.
        #expect(graph.size == 6)
    }

    @Test func tooManyRoadsRoundAPositionAreAnError() throws {
        var graph = try graph(Self.roads + roundTheOrigin(200), budget: 40_000)
        #expect { try graph.places(near: fix(x: 50, y: 0)) } throws: { isOverTheBudget($0) }
        // Elsewhere the file still answers.
        graph.startStep()
        #expect(try graph.places(near: fix(x: 5_000, y: 0)).isEmpty)
    }

    @Test func onlyTheNearestPlacesAreCompared() throws {
        // Thirty roads side by side, 2 m apart, the nearest in the middle of the file.
        let ways = (0..<30 as Range<Int64>).map { index in
            Way(100 + index, [(2 * index, 0, Double(index - 15) * 2), (2 * index + 1, 200, Double(index - 15) * 2)], oneway: 1)
        }
        var graph = try graph(ways)
        let places = try graph.places(near: fix(x: 100, y: 0.4))
        #expect(places.map(\.road) == [115, 116, 114, 117, 113, 118, 112, 119])
    }

    @Test func aJunctionWithTooManyBranchesIsAnError() throws {
        // Three hundred short roads that leave one node.
        let star = (0..<300 as Range<Int64>).map { index in
            let angle = Double(index) / 300 * 2 * .pi
            return Way(1_000 + index, [(2, 100, 0), (1_000 + index, 100 + 40 * cos(angle), 40 * sin(angle))])
        }
        let ways = [Way(100, [(1, 0, 0), (2, 100, 0)])] + star
        var small = try graph(ways, budget: 30_000)
        #expect { _ = try RoadGraphSearch(from: place(100, .forward, 40), within: 80, in: &small) } throws: {
            isOverTheBudget($0)
        }
        // The real budget has room for it.
        var graph = try graph(ways)
        let search = try RoadGraphSearch(from: place(100, .forward, 40), within: 80, in: &graph)
        #expect(search.distance(to: place(1_299, .forward, 10)).map { abs($0 - 70) < 0.5 } == true)
    }

    @Test func aLongChainOfTinyRoadsIsAnError() throws {
        // Four hundred roads of 6 m, one after the other.
        let chain = (0..<400 as Range<Int64>).map { index in
            Way(1_000 + index, [(index, Double(index) * 6, 0), (index + 1, Double(index + 1) * 6, 0)])
        }
        var graph = try graph(chain, budget: 60_000)
        #expect { _ = try RoadGraphSearch(from: place(1_000, .forward, 0), within: 1_500, in: &graph) } throws: {
            isOverTheBudget($0)
        }
    }

    @Test func aRoadInNoFileIsLookedForOnce() throws {
        // Looking for one reads the whole table, and a state can go on asking for it.
        var graph = try graph(Self.roads)
        #expect(try graph.road(1) == nil)
        #expect(graph.size == 1)
        #expect(try graph.road(1) == nil)
        #expect(graph.size == 1)
    }
}
