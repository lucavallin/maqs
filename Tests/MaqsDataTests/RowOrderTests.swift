import CoreLocation
import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsData

/// The order of results at ties, and of rows that a file holds in another order or without an index. The queries ask
/// SQLite for no order.
@Suite struct RowOrderTests {
    private let directory: TemporaryDirectory
    private let position = CLLocationCoordinate2D(latitude: 46, longitude: 12)

    init() throws {
        directory = try TemporaryDirectory()
    }

    private func box() throws -> QueryArea {
        try QueryArea(minLongitude: 11, minLatitude: 45, maxLongitude: 13, maxLatitude: 47)
    }

    @Test func placesOfOneRankComeInTheOrderOfTheirRows() async throws {
        let url = directory.url.appending(path: "places.sqlite")
        let rows = [(5, 1.0), (3, 1), (6, 2), (4, 1), (1, 1), (2, 0.5)].map { id, rank in
            PlaceRow(id: id, name: "Col \(id)", coordinate: position, rankScore: rank)
        }
        try LayerFileWriter.places(rows, to: url)
        let places = try Places(files: [url])
        for limit in 1...6 {
            let expected = Array([6, 1, 3, 4, 5, 2].prefix(limit)) as [Int64]
            #expect(try await places.places(in: box(), limit: limit).map(\.featureID) == expected)
            #expect(try await places.search("col", limit: limit).map(\.featureID) == expected)
        }
    }

    @Test func trailsOfOneLengthComeInTheOrderOfTheirRows() async throws {
        let url = directory.url.appending(path: "trails.sqlite")
        let rows = [(5, 1.0), (3, 1), (6, 2), (4, 1), (1, 1), (2, 0.5)].map { id, length in
            TrailRow(id: id, name: "Alta Via", length: length, legs: [[position, position]])
        }
        try LayerFileWriter.trails(rows, to: url)
        let trails = try Trails(files: [url])
        for limit in 1...6 {
            #expect(try await trails.trails(in: box(), limit: limit).map(\.featureID)
                == Array([6, 1, 3, 4, 5, 2].prefix(limit)) as [Int64])
            #expect(try await trails.search("alta via", limit: limit).map(\.featureID)
                == Array([1, 2, 3, 4, 5, 6].prefix(limit)) as [Int64])
            #expect(try await trails.search("alta", limit: limit).map(\.featureID)
                == Array([1, 2, 3, 4, 5, 6].prefix(limit)) as [Int64])
        }
    }

    @Test func aRoadIsTheSameWithItsRowsTheOtherWayRound() async throws {
        let whole = try Fixtures.url("test/test-curvature.v1.sqlite")
        let turned = directory.url.appending(path: "curvature.sqlite")
        try FileManager.default.copyItem(at: whole, to: turned)
        for table in ["corners", "junctions"] {
            // Without an index SQLite reads the rows as they are stored.
            try LayerFileWriter.execute("""
                DROP INDEX \(table)_segment;
                CREATE TABLE copy AS SELECT * FROM \(table) ORDER BY rowid DESC;
                DROP TABLE \(table);
                ALTER TABLE copy RENAME TO \(table);
                """, in: turned)
        }
        let (expected, roads) = (try Roads(files: [whole]), try Roads(files: [turned]))
        let near = CLLocationCoordinate2D(latitude: 46.1152, longitude: 12.2592)
        let segments = try await expected.segments(near: near, within: 500, limit: 100).map(\.segment)
        #expect(segments.contains { $0.corners.count > 2 })
        for segment in segments {
            let found = try #require(try await roads.segment(segment.id))
            #expect(found.corners.map(\.ordinal) == segment.corners.map(\.ordinal))
            for direction in [TravelDirection.forward, .backward] {
                let start = RoadPosition(segment: segment, direction: direction, along: segment.length / 2)
                let ahead = try await roads.cornersAhead(from: start, distance: 5_000)
                let right = try await expected.cornersAhead(from: start, distance: 5_000)
                #expect(ahead.path.map(\.segment) == right.path.map(\.segment))
                #expect(ahead.corners.map(\.apex) == right.corners.map(\.apex))
                #expect(ahead.forks.map(\.distance) == right.forks.map(\.distance))
            }
        }
    }

    @Test func piecesOfARoadCountInAnyOrder() async throws {
        let url = directory.url.appending(path: "boundaries.sqlite")
        let ground = [[[(46.0, 12.0), (46, 13), (47, 13), (46, 12)].map {
            CLLocationCoordinate2D(latitude: $0.0, longitude: $0.1)
        }]]
        try LayerFileWriter.boundaries(
            areas: [AreaRow(id: 1, relationID: 1, level: "region", name: "R", polygons: ground)],
            pieces: [(200, 300), (0, 100), (100, 200)].map { RoadPieceRow(wayID: 7, from: $0, to: $1, area: 1) },
            roads: [AreaRoadsRow(area: 1, highway: "secondary", length: 300)], to: url)
        try LayerFileWriter.execute("DROP INDEX road_pieces_way", in: url)
        let covered = try await Areas(files: [url]).coveredRoads(by: [RoadStretch(way: 7, from: 50, to: 250)])
        #expect(covered.lengths == [1: ["secondary": 200]])
    }
}
