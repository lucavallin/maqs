import CoreLocation
import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsData

/// What a crafted file can make a reader do: every call ends at the limit of its ``ReadBudget``.
@Suite struct ReadBudgetTests {
    private typealias Way = RoadNetwork.Way

    private let directory: TemporaryDirectory

    init() throws {
        directory = try TemporaryDirectory()
    }

    private func file(_ ways: [RoadNetwork.Way]) throws -> URL {
        let url = directory.url.appending(path: "\(UUID().uuidString).sqlite")
        try RoadNetwork(ways).write(to: url, junctions: .derived)
        return url
    }

    private func graph(_ file: URL, limit: Int = ReadBudget.call) throws -> RoadGraph {
        RoadGraph(files: try LayerFile.openAll([file], as: .curvature, limit: limit))
    }

    private func place(_ road: Int64, _ along: Double) -> MatchPlace {
        MatchPlace(road: road, direction: .forward, along: along, cost: 0)
    }

    private func fix(x: Double, y: Double, at second: Double = 0) -> PositionFix {
        PositionFix(
            coordinate: RoadNetwork.coordinate(x: x, y: y), accuracy: 5,
            time: Date(timeIntervalSinceReferenceDate: second))
    }

    /// Whether `error` says that a file holds more than one call may read.
    private func isOverTheLimit(_ error: any Error) -> Bool {
        if case .corruptData(let file, let detail) = error as? QueryError {
            file.hasSuffix(".sqlite") && detail.contains("more data at one place")
        } else {
            false
        }
    }

    // MARK: Crafted roads

    /// A road east that a side road leaves to the north 100 m along it, and a second road on from its end.
    private static let roads = [
        Way(100, [(1, 0, 0), (2, 100, 0), (3, 200, 0)]),
        Way(200, [(2, 100, 0), (4, 100, 100)]),
        Way(300, [(3, 200, 0), (5, 300, 0)]),
    ]

    /// `count` roads that go round the origin half a kilometre away, so the box of each holds it.
    private func roundTheOrigin(_ count: Int64) -> [RoadNetwork.Way] {
        (0..<count).map { index in
            let r = 500 + Double(index) / 10
            return Way(1_000 + index, [
                (10 * index + 10, -r, -r), (10 * index + 11, r, -r), (10 * index + 12, r, r), (10 * index + 13, -r, r),
            ])
        }
    }

    /// `count` short roads that leave node 2, 100 m east of the origin.
    private func star(_ count: Int64) -> [RoadNetwork.Way] {
        (0..<count).map { index in
            let angle = Double(index) / Double(count) * 2 * .pi
            return Way(1_000 + index, [(2, 100, 0), (1_000 + index, 100 + 40 * cos(angle), 40 * sin(angle))])
        }
    }

    /// `count` roads of 6 m, one after the other.
    private func chain(_ count: Int64) -> [RoadNetwork.Way] {
        (0..<count).map { index in
            Way(1_000 + index, [(index, Double(index) * 6, 0), (index + 1, Double(index + 1) * 6, 0)])
        }
    }

    @Test func roadsWhoseBoxHoldsThePositionAreNotKept() throws {
        var alone = try graph(file(Self.roads))
        var crowded = try graph(file(Self.roads + roundTheOrigin(200)))
        #expect(try alone.places(near: fix(x: 50, y: 0)).map(\.road) == [100, 100])
        #expect(try crowded.places(near: fix(x: 50, y: 0)).map(\.road) == [100, 100])
        #expect(crowded.size == alone.size)
    }

    @Test func tooManyRoadsRoundAPositionAreAnError() throws {
        var graph = try graph(file(Self.roads + roundTheOrigin(200)), limit: 100_000)
        #expect { try graph.places(near: fix(x: 50, y: 0)) } throws: { isOverTheLimit($0) }
        // Elsewhere the file still answers.
        graph.startStep()
        #expect(try graph.places(near: fix(x: 5_000, y: 0)).isEmpty)
    }

    @Test func theWorkOfAQueryThatGivesNoRowsCounts() throws {
        // The box of each of the 4,000 roads holds the junction, and none of them has its node: the query for the roads
        // that leave it looks at all of them and gives none.
        let limit = 60_000
        var alone = try graph(file(Self.roads), limit: limit)
        let search = try RoadGraphSearch(from: place(100, 40), within: 70, in: &alone)
        #expect(search.distance(to: place(200, 5)) != nil)
        var crowded = try graph(file(Self.roads + roundTheOrigin(4_000)), limit: limit)
        #expect { _ = try RoadGraphSearch(from: place(100, 40), within: 70, in: &crowded) } throws: { isOverTheLimit($0) }
    }

    @Test func aJunctionsTableWithoutItsIndexCostsItsWork() throws {
        // 6,000 junction rows on two roads far away, and no index to find the ones of a node by.
        let nodes = (0..<3_002 as Range<Int64>).map { (id: $0, x: Double($0) * 6, y: 9_000.0) }
        let place = (id: Int64(9_001), x: 100.0, y: 0.0)
        let url = try file([
            Way(100, nodes), Way(200, nodes.reversed()), Way(300, [(9_000, 0, 0), place]), Way(400, [place, (9_002, 200, 0)]),
        ])
        var indexed = try graph(url, limit: 60_000)
        #expect(try indexed.branches(at: junction(place)).map(\.road) == [300, 400])
        try LayerFileWriter.execute("DROP INDEX junctions_node", in: url)
        var graph = try graph(url, limit: 60_000)
        #expect { _ = try graph.branches(at: junction(place)) } throws: { isOverTheLimit($0) }
    }

    private func junction(_ node: RoadNetwork.Node) -> LookaheadWalk.JunctionPoint {
        .init(nodes: [node.id], along: 0, coordinate: RoadNetwork.coordinate(x: node.x, y: node.y), slack: 0)
    }

    @Test func aJunctionWithTooManyBranchesIsAnError() throws {
        let url = try file([Way(100, [(1, 0, 0), (2, 100, 0)])] + star(300))
        var small = try graph(url, limit: 200_000)
        #expect { _ = try RoadGraphSearch(from: place(100, 40), within: 80, in: &small) } throws: { isOverTheLimit($0) }
        // The real limit has room for it.
        var graph = try graph(url)
        let search = try RoadGraphSearch(from: place(100, 40), within: 80, in: &graph)
        #expect(search.distance(to: place(1_299, 10)).map { abs($0 - 70) < 0.5 } == true)
    }

    @Test func whatAFailedStepReadIsNotKept() throws {
        // Tried again and again, it would read a little more every time and keep all of it.
        var graph = try graph(file([Way(100, [(1, 0, 0), (2, 100, 0)])] + star(300)), limit: 200_000)
        for _ in 0..<5 {
            graph.startStep()
            #expect { _ = try RoadGraphSearch(from: place(100, 40), within: 80, in: &graph) } throws: { isOverTheLimit($0) }
            #expect(graph.size == 0)
        }
    }

    @Test func whatTheWalkReadForNothingCountsAsKept() throws {
        // Roads of no length lead nowhere, so none of the 100 becomes a branch or a road of the graph.
        let url = try file([Way(100, [(1, 0, 0), (2, 100, 0)])] + star(100))
        try LayerFileWriter.execute("UPDATE segments SET length_m = 0 WHERE osm_way_id >= 1000", in: url)
        var graph = RoadGraph(files: try LayerFile.openAll([url], as: .curvature), maximumSize: 100_000)
        let search = try RoadGraphSearch(from: place(100, 40), within: 80, in: &graph)
        #expect(search.distance(to: place(100, 90)) != nil)
        #expect(graph.size > 100 * ReadBudget.road)
        graph.startStep()
        #expect(graph.size == 0)
    }

    // MARK: Texts that nothing asks for

    /// Makes the name of row `row` longer than a value may be, so that any query that reads it fails.
    private func giveAnEndlessName(to row: Int64, in url: URL) throws {
        try LayerFileWriter.execute(
            "UPDATE segments SET name = replace(hex(zeroblob(8500000)), '0', 'n') WHERE id = \(row)", in: url)
    }

    @Test func aJunctionLeavesTheTextsOfARoadItKnowsInTheFile() throws {
        // Way 200 is there twice, also as one that passes through. Only its first row is needed.
        let side = Way(200, [(2, 100, 0), (4, 100, 100)])
        let through = Way(300, [(5, 100, -100), (2, 100, 0), (6, 200, -100)])
        let url = try file([Way(100, [(1, 0, 0), (2, 100, 0)]), side, side, through, through])
        for row in [3, 5] as [Int64] { try giveAnEndlessName(to: row, in: url) }
        var graph = try graph(url)
        #expect(try graph.branches(at: junction((2, 100, 0))).map(\.road) == [100, 200, 300, 300])
        try giveAnEndlessName(to: 2, in: url)
        var needed = try self.graph(url)
        #expect(throws: QueryError.self) { try needed.branches(at: junction((2, 100, 0))) }
    }

    @Test func theRoadsNearAPositionLeaveTheTextsOfASecondCopyInTheFile() async throws {
        let (first, second) = (try file(Self.roads), directory.url.appending(path: "second.sqlite"))
        try RoadNetwork(Self.roads).write(to: second, region: "second")
        try giveAnEndlessName(to: 1, in: second)
        let near = RoadNetwork.coordinate(x: 50, y: 0)
        #expect(try await Roads(files: [first, second]).segments(near: near, within: 40).map(\.segment.id) == [100])
        await #expect(throws: QueryError.self) {
            _ = try await Roads(files: [second]).segments(near: near, within: 40)
        }
    }

    // MARK: Long searches

    @Test func aLongChainOfTinyRoadsIsAnError() throws {
        var graph = try graph(file(chain(400)), limit: 300_000)
        #expect { _ = try RoadGraphSearch(from: place(1_000, 0), within: 1_500, in: &graph) } throws: { isOverTheLimit($0) }
    }

    @Test func whatIsReadCountsAtLeastAsWhatIsKept() throws {
        let files = try LayerFile.openAll([file(Self.roads + star(50))], as: .curvature)
        var graph = RoadGraph(files: files)
        graph.startStep()
        _ = try graph.places(near: fix(x: 90, y: 0))
        _ = try RoadGraphSearch(from: place(100, 40), within: 300, in: &graph)
        #expect(graph.size > 50 * ReadBudget.road)
        #expect(files.budget.map { $0.spent > graph.size } == true)
    }

    // MARK: Opening

    /// `count(*)` would go through all of them, in one instruction of SQLite.
    @Test func manyMetadataRowsAreNotAllRead() throws {
        let url = directory.url.appending(path: "many.sqlite")
        try LayerFileWriter.places([], to: url)
        try LayerFileWriter.execute("""
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 300000)
            INSERT INTO metadata SELECT metadata.* FROM metadata, n;
            """, in: url)
        #expect(throws: QueryError.corruptData(file: "many.sqlite", detail: "metadata has more than one row")) {
            _ = try LayerFile.openAll([url], as: .places, limit: 60_000)
        }
    }

    // MARK: Calls of the readers

    @Test func theLookaheadHasALimit() async throws {
        let ways = [Way(100, [(1, 0, 0), (2, 100, 0)])] + star(300)
        for (ways, start) in [(ways, Int64(100)), (chain(400), 1_000)] {
            let url = try file(ways)
            let small = try Roads(files: [url], limit: 200_000)
            let segment = try #require(try await small.segment(start))
            let position = RoadPosition(segment: segment, direction: .forward, along: 0)
            await #expect { _ = try await small.cornersAhead(from: position, distance: 2_000) } throws: { isOverTheLimit($0) }
            #expect(try await Roads(files: [url]).cornersAhead(from: position, distance: 2_000).path.isEmpty == false)
        }
    }

    @Test func tenKilometresOfBendsStayInTheBudget() async throws {
        // A bend every 60 m, drawn with a vertex every 5 m.
        let nodes = (0...2_000).map { index in
            let x = 5 * Double(index)
            return (id: Int64(index + 1), x: x, y: 25 * sin(x / 20))
        }
        let roads = try Roads(files: [try file([Way(100, nodes)])])
        let segment = try #require(try await roads.segment(100))
        let position = RoadPosition(segment: segment, direction: .forward, along: 0)
        let ahead = try await roads.cornersAhead(from: position, distance: 10_000)
        #expect(ahead.end == .reachedDistance)
        #expect(ahead.bends.count > 100)
        #expect(ahead.bends.allSatisfy { $0.radius < 100 })
    }

    @Test func theRoadsNearAPositionHaveALimit() async throws {
        let roads = try Roads(files: [file(Self.roads + roundTheOrigin(200))], limit: 100_000)
        await #expect { _ = try await roads.segments(near: RoadNetwork.origin) } throws: { isOverTheLimit($0) }
        #expect(try await roads.segments(near: RoadNetwork.coordinate(x: 5_000, y: 0)).isEmpty)
    }

    /// The rest of the track doesn't depend on it. A call in between doesn't give the search a new budget either.
    @Test func aGapThatAsksForTooMuchIsUnsure() async throws {
        // 5 km of tiny roads in a straight line, and no fix on them but at both ends.
        let url = try file(chain(900))
        func ends(_ x: Double, at second: Double) -> [PositionFix] {
            (0..<6).map { index in
                PositionFix(coordinate: RoadNetwork.coordinate(x: x + Double(index) * 15, y: 0), accuracy: 5,
                            time: Date(timeIntervalSinceReferenceDate: second + Double(index)), course: 90, speed: 15)
            }
        }
        let fixes = ends(10, at: 0) + ends(5_200, at: 200)
        let whole = try await Roads(files: [url]).match(fixes)
        #expect(whole.matchedLength > 5_000)
        let roads = try Roads(files: [url], limit: 1_000_000)
        let matched = try await roads.match(fixes, piece: .zero) { _ = try? await roads.segment(1_000) }
        #expect(abs(matched.matchedLength - 150) < 1)
        #expect(abs(matched.unsureLength - 5_115) < 10)
    }

    @Test func aFixAmongTooManyRoadsFailsTheMatch() async throws {
        let roads = try Roads(files: [file(Self.roads + roundTheOrigin(200))], limit: 100_000)
        let fixes = (0..<5).map { fix(x: 30 * Double($0), y: 0, at: Double($0)) }
        await #expect { _ = try await roads.match(fixes) } throws: { isOverTheLimit($0) }
    }

    /// A file whose way 7 is cut into 3,000 pieces, and way 8 into one.
    private func piecesOfOneWay() throws -> URL {
        let ground = [[[
            CLLocationCoordinate2D(latitude: 46, longitude: 12), CLLocationCoordinate2D(latitude: 46, longitude: 13),
            CLLocationCoordinate2D(latitude: 47, longitude: 13), CLLocationCoordinate2D(latitude: 46, longitude: 12),
        ]]]
        let url = directory.url.appending(path: "pieces.sqlite")
        let pieces = (0..<3_000).map { RoadPieceRow(wayID: 7, from: Double($0), to: Double($0 + 1), area: 1) }
            + [RoadPieceRow(wayID: 8, from: 0, to: 10, area: 1)]
        try LayerFileWriter.boundaries(
            areas: [AreaRow(id: 1, relationID: 1, level: "region", name: "R", polygons: ground)], pieces: pieces,
            roads: [AreaRoadsRow(area: 1, highway: "secondary", length: 3_010)], to: url)
        return url
    }

    @Test func manyPiecesOfOneWayAreAnError() async throws {
        let areas = try Areas(files: [piecesOfOneWay()], limit: 100_000)
        #expect(try await areas.coveredRoads(by: [RoadStretch(way: 8, from: 0, to: 10)]).lengths[1] == ["secondary": 10])
        await #expect {
            _ = try await areas.coveredRoads(by: [RoadStretch(way: 7, from: 0, to: 10)])
        } throws: { isOverTheLimit($0) }
    }

    @Test func roadsThatAreGoneDoNotUseUpAStep() throws {
        // Looking for one reads the whole table, and a user can have been on several of them.
        var graph = try graph(file(chain(4_000)), limit: 150_000)
        for road in 1...8 as ClosedRange<Int64> { #expect(try graph.road(road) == nil) }
    }

    @Test("a search has a budget for each file", arguments: ["places", "trails", "boundaries"])
    func aSearchHasABudgetForEachFile(layer: String) async throws {
        let fixture = try Fixtures.url("test/test-\(layer).v1.sqlite")
        let copies = try (0..<4).map { index in
            let copy = directory.url.appending(path: "copy-\(index)-\(layer).sqlite")
            try FileManager.default.copyItem(at: fixture, to: copy)
            try LayerFileWriter.execute("UPDATE metadata SET region = 'copy-\(index)'", in: copy)
            return copy
        }
        let box = try QueryArea(minLongitude: 12, minLatitude: 45.9, maxLongitude: 12.6, maxLatitude: 46.4)
        func search(_ files: [URL], limit: Int) async throws {
            switch layer {
            case "places":
                let places = try Places(files: files, limit: limit)
                _ = (try await places.places(in: box), try await places.search("m"))
                _ = try await places.places(in: BearingCone(
                    origin: RoadNetwork.origin, bearing: 0, halfAngle: 180, maxDistance: 100_000))
            case "trails":
                let trails = try Trails(files: files, limit: limit)
                _ = (try await trails.trails(in: box), try await trails.search("a"))
            default:
                let areas = try Areas(files: files, limit: limit)
                _ = (try await areas.areas(level: .municipality, in: box), try await areas.search("b"))
                _ = try await areas.areas(containing: RoadNetwork.origin)
            }
        }
        // The least that one file needs, to a tenth.
        var limit = 1_000.0
        while (try? await search([copies[0]], limit: Int(limit))) == nil { limit *= 1.1 }
        // Four copies of it need no more for each, besides what looking an area up in the files before takes.
        try await search(copies, limit: Int(limit * 1.5))
    }

    // MARK: After a call that went over its limit

    /// Expects that `heavy` goes over the limit and that each of `calls` still answers right after it.
    private func expectAnswers(
        after heavy: () async throws -> Void, _ calls: [(name: String, call: () async throws -> Void)]
    ) async {
        for (name, call) in calls {
            var (before, after) = (nil as (any Error)?, nil as (any Error)?)
            do { try await heavy() } catch { before = error }
            do { try await call() } catch { after = error }
            #expect(before.map(isOverTheLimit) == true)
            #expect(after == nil, "\(name)")
        }
    }

    @Test func roadsAnswerAfterACallOverTheLimit() async throws {
        let roads = try Roads(files: [file(Self.roads + roundTheOrigin(200))], limit: 100_000)
        let segment = try #require(try await roads.segment(300))
        let far = RoadNetwork.coordinate(x: 5_000, y: 0)
        await expectAnswers(after: { _ = try await roads.segments(near: RoadNetwork.origin) }, [
            ("match", {
                let track = (0..<5).map { fix(x: 5_000 + 15 * Double($0), y: 0, at: Double($0)) }
                _ = try await roads.match(track)
            }),
            ("update", { _ = try await RoadMatcher(roads: roads).update(fix(x: 5_000, y: 0)) }),
            ("segments", { _ = try await roads.segments(near: far) }),
            ("segment", { _ = try await roads.segment(300) }),
            ("cornersAhead", {
                _ = try await roads.cornersAhead(
                    from: RoadPosition(segment: segment, direction: .forward, along: 10), distance: 50)
            }),
        ])
    }

    @Test func areasAnswerAfterACallOverTheLimit() async throws {
        let areas = try Areas(files: [piecesOfOneWay()], limit: 100_000)
        let box = try QueryArea(minLongitude: 12, minLatitude: 46, maxLongitude: 13, maxLatitude: 47)
        await expectAnswers(after: { _ = try await areas.coveredRoads(by: [RoadStretch(way: 7, from: 0, to: 10)]) }, [
            ("containing", { _ = try await areas.areas(containing: RoadNetwork.origin) }),
            ("area", { _ = try await areas.area(1) }),
            ("children", { _ = try await areas.children(of: 1) }),
            ("level", { _ = try await areas.areas(level: .region, in: box) }),
            ("search", { _ = try await areas.search("r") }),
            ("outline", { _ = try await areas.outline(of: 1) }),
            ("roadLengths", { _ = try await areas.roadLengths(in: 1) }),
            ("coveredRoads", { _ = try await areas.coveredRoads(by: [RoadStretch(way: 8, from: 0, to: 10)]) }),
        ])
    }

    @Test func placesAndTrailsAnswerAfterACallOverTheLimit() async throws {
        let box = try QueryArea(minLongitude: 12, minLatitude: 45.9, maxLongitude: 12.6, maxLatitude: 46.4)
        let (placesFile, trailsFile) = (
            directory.url.appending(path: "places.sqlite"), directory.url.appending(path: "trails.sqlite"))
        try FileManager.default.copyItem(at: Fixtures.url("test/test-places.v1.sqlite"), to: placesFile)
        try FileManager.default.copyItem(at: Fixtures.url("test/test-trails.v1.sqlite"), to: trailsFile)
        let foundPlaces = try await Places(files: [placesFile]).places(in: box)
        let foundTrails = try await Trails(files: [trailsFile]).trails(in: box)
        let (place, trail) = (try #require(foundPlaces.first), try #require(foundTrails.first))
        #expect(foundPlaces.count > 20 && foundTrails.count > 7)
        // Texts of 4,000 bytes in several columns of all the others are over the limit together.
        func texts(_ columns: [String]) -> String {
            columns.map { "\($0) = replace(hex(zeroblob(2000)), '0', 'n')" }.joined(separator: ", ")
        }
        let placeTexts = texts(["name", "name_it", "name_de", "name_fur", "name_sl"])
        let trailTexts = texts([
            "name", "ref", "ref_rei", "difficulty_value", "operator", "network", "osmc_symbol", "from_name", "to_name",
        ])
        try LayerFileWriter.execute("UPDATE places SET \(placeTexts) WHERE id <> \(place.featureID)", in: placesFile)
        try LayerFileWriter.execute("UPDATE trails SET \(trailTexts) WHERE id <> \(trail.featureID)", in: trailsFile)
        let places = try Places(files: [placesFile], limit: 1_000_000)
        let trails = try Trails(files: [trailsFile], limit: 700_000)
        await expectAnswers(after: { _ = try await places.places(in: box) }, [
            ("place", { _ = try await places.place(place.id) }),
            ("place by row", { _ = try await places.place(region: place.region, featureID: place.featureID) }),
        ])
        await expectAnswers(after: { _ = try await trails.trails(in: box) }, [
            ("trail", { _ = try await trails.trail(trail.id) }),
            ("trail by row", { _ = try await trails.trail(region: trail.region, featureID: trail.featureID) }),
        ])
    }

    /// A call that left the count of the one before it would fail after a while.
    @Test func everyCallStartsItsOwnBudget() async throws {
        let limit = 6_000_000
        let (roads, areas, places, trails) = (
            try Roads(files: [Fixtures.url("test/test-curvature.v1.sqlite")], limit: limit),
            try Areas(files: [Fixtures.url("test/test-boundaries.v1.sqlite")], limit: limit),
            try Places(files: [Fixtures.url("test/test-places.v1.sqlite")], limit: limit),
            try Trails(files: [Fixtures.url("test/test-trails.v1.sqlite")], limit: limit))
        let near = CLLocationCoordinate2D(latitude: 46.1152, longitude: 12.2592)
        let box = try QueryArea(minLongitude: 12, minLatitude: 45.9, maxLongitude: 12.6, maxLatitude: 46.4)
        let cone = try BearingCone(origin: near, bearing: 0, halfAngle: 180, maxDistance: 100_000)
        let nearest = try #require(try await roads.segments(near: near, within: 500).first)
        let position = RoadPosition(segment: nearest.segment, direction: .forward, along: nearest.along)
        let place = try #require(try await places.places(in: cone).first?.place)
        let trail = try #require(try await trails.trails(in: box).first)
        let area = try #require(try await areas.areas(containing: near).first)
        let matcher = RoadMatcher(roads: roads)
        let calls: [(String, (Int) async throws -> Void)] = [
            ("segments", { _ in _ = try await roads.segments(near: near, within: 500) }),
            ("segment", { _ in _ = try await roads.segment(nearest.segment.id) }),
            ("cornersAhead", { _ in _ = try await roads.cornersAhead(from: position, distance: 10_000) }),
            ("update", { second in
                _ = try await matcher.update(PositionFix(
                    coordinate: near, accuracy: 5, time: Date(timeIntervalSinceReferenceDate: Double(second))))
            }),
            ("containing", { _ in _ = try await areas.areas(containing: near) }),
            ("area", { _ in _ = try await areas.area(area.id) }),
            ("children", { _ in _ = try await areas.children(of: area.parent ?? 0) }),
            ("level", { _ in _ = try await areas.areas(level: .municipality, in: box) }),
            ("area search", { _ in _ = try await areas.search("b", limit: 500) }),
            ("outline", { _ in _ = try await areas.outline(of: area.id, simplified: false) }),
            ("roadLengths", { _ in _ = try await areas.roadLengths(in: area.id) }),
            ("coveredRoads", { _ in
                _ = try await areas.coveredRoads(by: [RoadStretch(way: nearest.segment.id, from: 0, to: 10)])
            }),
            ("cone", { _ in _ = try await places.places(in: cone) }),
            ("places", { _ in _ = try await places.places(in: box) }),
            ("place search", { _ in _ = try await places.search("m") }),
            ("place", { _ in _ = try await places.place(place.id) }),
            ("place by row", { _ in _ = try await places.place(region: place.region, featureID: place.featureID) }),
            ("trails", { _ in _ = try await trails.trails(in: box) }),
            ("trail search", { _ in _ = try await trails.search("a") }),
            ("trail", { _ in _ = try await trails.trail(trail.id) }),
            ("trail by row", { _ in _ = try await trails.trail(region: trail.region, featureID: trail.featureID) }),
        ]
        for (name, call) in calls {
            var failure: (any Error)?
            for count in 0..<100 where failure == nil {
                do { try await call(count) } catch { failure = error }
            }
            #expect(failure == nil, "\(name)")
        }
    }
}
