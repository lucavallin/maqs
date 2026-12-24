import CoreLocation
import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsData

@Suite struct CoveredRoadsTests {
    private let directory: TemporaryDirectory

    init() throws {
        directory = try TemporaryDirectory()
    }

    private static let ground = [[[
        CLLocationCoordinate2D(latitude: 46, longitude: 12), CLLocationCoordinate2D(latitude: 46, longitude: 13),
        CLLocationCoordinate2D(latitude: 47, longitude: 13), CLLocationCoordinate2D(latitude: 46, longitude: 12),
    ]]]

    /// Region 1 with district 10, whose municipalities are 100 and 101, and municipality 102, which has no district.
    private static let tree = [
        AreaRow(id: 1, relationID: 1, level: "region", name: "Regione", polygons: ground),
        AreaRow(id: 2, relationID: 10, level: "district", name: "Provincia", parent: 1, polygons: ground),
        AreaRow(id: 3, relationID: 100, name: "Sud", parent: 10, polygons: ground),
        AreaRow(id: 4, relationID: 101, name: "Nord", parent: 10, polygons: ground),
        AreaRow(id: 5, relationID: 102, name: "Est", parent: 1, polygons: ground),
    ]

    /// Way 7 goes from 100 through 101 to 102; way 8 lies in 100; way 9 in the district, in no municipality.
    private static let pieces = [
        RoadPieceRow(wayID: 7, from: 0, to: 400, area: 100), RoadPieceRow(wayID: 7, from: 400, to: 700, area: 101),
        RoadPieceRow(wayID: 7, from: 700, to: 1_000.5, area: 102),
        RoadPieceRow(wayID: 8, from: 0, to: 250, area: 100, highway: "tertiary"),
        RoadPieceRow(wayID: 9, from: 0, to: 90, area: 10, highway: "tertiary"),
    ]

    /// A boundaries file of `rows` and `pieces` with the totals the pipeline works out from them.
    private func write(
        _ rows: [AreaRow] = tree, _ pieces: [RoadPieceRow] = pieces, region: String = "synthetic"
    ) throws -> URL {
        let parents = Dictionary(uniqueKeysWithValues: rows.map { ($0.relationID, $0.parent) })
        var totals: [Int64: [String: Double]] = [:]
        for piece in pieces {
            var area: Int64? = piece.area
            while let id = area {
                totals[id, default: [:]][piece.highway, default: 0] += piece.to - piece.from
                area = parents[id] ?? nil
            }
        }
        let url = directory.url.appending(path: "\(region)-boundaries.v1.sqlite")
        let roads = totals.flatMap { area, classes in
            classes.map { AreaRoadsRow(area: area, highway: $0.key, length: $0.value) }
        }
        try LayerFileWriter.boundaries(areas: rows, pieces: pieces, roads: roads, to: url, region: region)
        return url
    }

    private func stretch(_ way: Int64, _ from: Double, _ to: Double) -> RoadStretch {
        RoadStretch(way: way, from: from, to: to)
    }

    // MARK: Areas

    @Test func aStretchAcrossABorderIsSplitByArea() async throws {
        let areas = try Areas(files: [write()])
        let covered = try await areas.coveredRoads(by: [stretch(7, 300, 800), stretch(9, 0, 90)])
        #expect(covered.lengths == [
            100: ["secondary": 100], 101: ["secondary": 300], 102: ["secondary": 100],
            10: ["secondary": 400, "tertiary": 90], 1: ["secondary": 500, "tertiary": 90],
        ])
        #expect(covered.unknownWays.isEmpty)
    }

    /// Both ends are above each other for a road travelled in opposite directions too: a stretch has no direction.
    @Test("a road travelled twice is covered once", arguments: [
        ([(0, 200), (0, 200)], 200), ([(0, 200), (150, 300)], 300), ([(150, 300), (0, 200)], 300),
        ([(0, 100), (200, 300)], 200), ([(0, 300), (100, 200), (299, 301)], 301), ([(0, 100), (100, 200)], 200),
    ] as [([(Double, Double)], Double)])
    func aRoadTravelledTwiceIsCoveredOnce(trips: [(Double, Double)], expected: Double) async throws {
        let areas = try Areas(files: [write()])
        let covered = try await areas.coveredRoads(by: trips.map { stretch(7, $0.0, $0.1) })
        #expect(covered.lengths[100] == ["secondary": expected])
        #expect(covered.lengths[1] == ["secondary": expected])
    }

    @Test func coveredNeverExceedsTheTotal() async throws {
        let url = try Fixtures.url("test/test-boundaries.v1.sqlite")
        let file = try LayerFile.open(url, as: .boundaries)
        let rows = try file.connection.prepare("SELECT osm_way_id, max(to_m) FROM road_pieces GROUP BY osm_way_id")
        var ways: [(id: Int64, length: Double)] = []
        while try rows.step() { ways.append((rows.int64(at: 0), rows.double(at: 1))) }
        #expect(ways.count > 100)
        let areas = try Areas(files: [url])
        var random = SeededGenerator(seed: 7)
        // Every way whole, in thirds that meet, beyond its end, and in random stretches.
        let covers: [(whole: Bool, stretches: [RoadStretch])] = [
            (true, ways.map { stretch($0.id, 0, $0.length) }),
            (true, ways.flatMap { way in
                (0..<3).map { stretch(way.id, way.length * Double($0) / 3, way.length * Double($0 + 1) / 3) }
            }),
            (true, ways.map { stretch($0.id, -50, $0.length * 2 + 1_000) }),
            (false, ways.flatMap { way in
                (0..<4).map { _ in
                    let from = Double.random(in: 0..<way.length, using: &random)
                    return stretch(way.id, from, from + Double.random(in: 1..<500, using: &random))
                }
            }),
        ]
        for (whole, stretches) in covers {
            let covered = try await areas.coveredRoads(by: stretches)
            #expect(covered.unknownWays.isEmpty)
            #expect(covered.lengths.count == 5)
            for (id, lengths) in covered.lengths {
                let totals = try await areas.roadLengths(in: id)
                #expect(Set(lengths.keys).isSubset(of: totals.keys))
                for (highway, total) in totals {
                    let length = lengths[highway] ?? 0
                    #expect(length <= total)
                    #expect(whole ? length > total - 1e-6 : length < total)
                }
            }
            // The cap would hide road counted twice.
            for (id, lengths) in try await areas.coveredRoads(by: stretches, capped: false).lengths {
                let totals = try await areas.roadLengths(in: id)
                #expect(lengths.allSatisfy { $0.value <= (totals[$0.key] ?? 0) + 1e-6 })
            }
        }
    }

    @Test func aRingRoadCoveredWholeEqualsItsLength() async throws {
        // A roundabout road of 400 m, entered at its south-western corner and followed for a lap and a half.
        let corners: [(x: Double, y: Double)] = [(0, 0), (100, 0), (100, 100), (0, 100), (0, 0)]
        let nodes = corners.enumerated().map { (id: Int64($0.offset % 4 + 1), x: $0.element.x, y: $0.element.y) }
        let curvature = directory.url.appending(path: "ring-curvature.sqlite")
        try RoadNetwork([RoadNetwork.Way(7, nodes)]).write(to: curvature, junctions: .derived)
        let roads = try Roads(files: [curvature])
        let lap = SyntheticTrace(line: corners + [(100, 0), (100, 100)], speed: 5)
        let matched = try await roads.match(lap.fixes())
        #expect(matched.stretches.allSatisfy { $0.way == 7 })
        #expect(matched.matchedLength > 590)
        let length = try #require(await roads.segment(7)).length
        let areas = try Areas(files: [write(Self.tree, [RoadPieceRow(wayID: 7, from: 0, to: length, area: 100)])])
        #expect(try await areas.coveredRoads(by: matched.stretches).lengths[100] == ["secondary": length])
    }

    @Test func aTrackOnRealRoadsIsCoveredInItsAreas() async throws {
        let roads = try Roads(files: [Fixtures.url("test/test-curvature.v1.sqlite")])
        let areas = try Areas(files: [Fixtures.url("test/test-boundaries.v1.sqlite")])
        let near = CLLocationCoordinate2D(latitude: 46.1152, longitude: 12.2592)
        let segment = try #require(try await roads.segments(near: near, within: 500, limit: 100)
            .map(\.segment).max { $0.length < $1.length })
        let fixes = stride(from: 0, through: segment.length, by: 12).enumerated().map { second, along in
            PositionFix(coordinate: Geodesy.point(on: segment.geometry, at: along), accuracy: 5,
                        time: Date(timeIntervalSinceReferenceDate: Double(second)))
        }
        let covered = try await areas.coveredRoads(by: roads.match(fixes).stretches)
        let metres = try #require(covered.lengths[43_648]?[segment.highway])
        #expect(segment.length > 1_000)
        #expect(abs(metres - segment.length) < 25)
        #expect(covered.unknownWays.isEmpty)
    }

    // MARK: Other data

    @Test func aWayThatIsGoneIsReported() async throws {
        let areas = try Areas(files: [write()])
        let covered = try await areas.coveredRoads(by: [stretch(7, 0, 100), stretch(70, 0, 100), stretch(71, 5, 6)])
        #expect(covered.unknownWays == [70, 71])
        #expect(covered.lengths[1] == ["secondary": 100])
        #expect(try await Areas(files: []).coveredRoads(by: [stretch(7, 0, 100)]).unknownWays == [7])
    }

    @Test func aWayThatIsShorterNowCountsToItsEnd() async throws {
        let areas = try Areas(files: [write()])
        let covered = try await areas.coveredRoads(by: [stretch(8, 200, 400), stretch(9, 95, 120)])
        #expect(covered.lengths == [100: ["tertiary": 50], 10: ["tertiary": 50], 1: ["tertiary": 50]])
        // Way 9 is there; the stretch lies beyond its end.
        #expect(covered.unknownWays.isEmpty)
    }

    @Test("a damaged stretch covers nothing", arguments: [
        (.nan, 100), (0, .nan), (.nan, .nan), (0, .infinity), (-.infinity, 100), (100, 100), (100, 0), (-50, -10),
    ] as [(Double, Double)])
    func aDamagedStretchCoversNothing(from: Double, to: Double) async throws {
        let areas = try Areas(files: [write()])
        #expect(try await areas.coveredRoads(by: [stretch(7, from, to)]).lengths.isEmpty)
        let covered = try await areas.coveredRoads(by: [stretch(7, 0, 10), stretch(7, from, to), stretch(7, 20, 30)])
        #expect(covered.lengths[100] == ["secondary": 20])
    }

    @Test func aStretchThatBeginsBeforeTheWayCountsFromItsStart() async throws {
        let areas = try Areas(files: [write()])
        #expect(try await areas.coveredRoads(by: [stretch(8, -30, 40)]).lengths[100] == ["tertiary": 40])
    }

    @Test func overlappingRegionsDoNotCountTwice() async throws {
        // The second file holds district 10 with its municipalities again, and a district of its own that way 7 goes on
        // into, under the same region.
        let first = try write(Self.tree, Self.pieces.filter { $0.area != 102 }, region: "first")
        let second = try write([
            Self.tree[0], Self.tree[1], Self.tree[2], Self.tree[3],
            AreaRow(id: 5, relationID: 20, level: "district", name: "Altra", parent: 1, polygons: Self.ground),
        ], Self.pieces.filter { $0.area != 102 } + [RoadPieceRow(wayID: 7, from: 700, to: 1_000, area: 20)], region: "second")
        for files in [[first, second], [second, first]] {
            let areas = try Areas(files: files)
            let covered = try await areas.coveredRoads(by: [stretch(7, 0, 1_000), stretch(8, 0, 250)])
            #expect(covered.lengths[100] == ["secondary": 400, "tertiary": 250])
            #expect(covered.lengths[10] == ["secondary": 700, "tertiary": 250])
            #expect(covered.lengths[20] == ["secondary": 300])
            // The region is in both files, and the first answers for it, as it does for its total.
            #expect(covered.lengths[1]?["secondary"] == (files[0] == first ? 700 : 1_000))
            for (id, lengths) in covered.lengths {
                let totals = try await areas.roadLengths(in: id)
                #expect(lengths.allSatisfy { $0.value <= totals[$0.key] ?? 0 })
            }
        }
    }

    /// Every level has to be larger than the one below, so no chain of areas is longer than three.
    @Test("an area that lies in one that is not larger is damage", arguments: [
        ("district", "district", 10), ("municipality", "district", nil), ("municipality", "municipality", nil),
        ("region", "region", nil),
    ] as [(String, String, Int64?)])
    func anAreaInOneThatIsNotLargerIsDamage(parent: String, child: String, grandparent: Int64?) async throws {
        let areas = [
            AreaRow(id: 1, relationID: 10, level: child, name: "A", parent: 11, polygons: Self.ground),
            AreaRow(id: 2, relationID: 11, level: parent, name: "B", parent: grandparent, polygons: Self.ground),
        ]
        let url = directory.url.appending(path: "chain.sqlite")
        let piece = RoadPieceRow(wayID: 7, from: 0, to: 40, area: 10)
        let totals = [10, 11].map { AreaRoadsRow(area: $0, highway: "secondary", length: 40) }
        try LayerFileWriter.boundaries(areas: areas, pieces: [piece], roads: totals, to: url)
        await #expect(throws: QueryError.corruptData(file: "chain.sqlite", detail: "area 11 holds one that is not smaller")) {
            _ = try await Areas(files: [url]).coveredRoads(by: [stretch(7, 0, 40)])
        }
    }

    @Test func aClassWithoutATotalIsDamage() async throws {
        let url = try write()
        try LayerFileWriter.execute("DELETE FROM area_roads WHERE area_relation_id = 100 AND highway = 'secondary'", in: url)
        let areas = try Areas(files: [url])
        #expect(try await areas.coveredRoads(by: [stretch(8, 0, 10)]).lengths[100] == ["tertiary": 10])
        await #expect(throws: QueryError.corruptData(
            file: url.lastPathComponent, detail: "area 100 has road of a class without a total in area_roads")) {
            _ = try await areas.coveredRoads(by: [stretch(7, 0, 40)])
        }
    }

    @Test func withoutStretchesNothingIsCovered() async throws {
        let covered = try await Areas(files: [write()]).coveredRoads(by: [])
        #expect(covered.lengths.isEmpty && covered.unknownWays.isEmpty)
    }

    // MARK: Stored stretches

    @Test func theStoredFormOfAStretchStays() throws {
        let stretch = RoadStretch(way: 28_412_345, from: 12.5, to: 880.25)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = #"{"from":12.5,"to":880.25,"way":28412345}"#
        #expect(String(decoding: try encoder.encode(stretch), as: UTF8.self) == json)
        #expect(try JSONDecoder().decode(RoadStretch.self, from: Data(json.utf8)) == stretch)
    }
}
