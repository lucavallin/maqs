import CoreLocation
import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsData

/// Long texts in a crafted file, which SQLite goes through before a reader sees a row.
@Suite struct LongValueTests {
    private let directory: TemporaryDirectory
    private let position = CLLocationCoordinate2D(latitude: 46, longitude: 12)
    private let ground: [[[CLLocationCoordinate2D]]] = [[[(46.0, 12.0), (46, 13), (47, 13), (46, 12)].map {
        CLLocationCoordinate2D(latitude: $0.0, longitude: $0.1)
    }]]
    /// A mebibyte of text, as SQL.
    private let long = "replace(hex(zeroblob(524288)), '0', 'n')"

    init() throws {
        directory = try TemporaryDirectory()
    }

    private func world() throws -> QueryArea {
        try QueryArea(minLongitude: -180, minLatitude: -90, maxLongitude: 180, maxLatitude: 90)
    }

    /// Replaces the box table of `table` by one that names rows 1 and 2 in turn, 1,500 times.
    private func nameTwoRowsAgainAndAgain(_ table: String, in url: URL) throws {
        try LayerFileWriter.execute("""
            DROP TABLE \(table)_rtree;
            CREATE TABLE \(table)_rtree (id INTEGER, min_lon REAL, max_lon REAL, min_lat REAL, max_lat REAL);
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 1500)
            INSERT INTO \(table)_rtree SELECT 1 + i % 2, -180, 180, -90, 90 FROM n;
            """, in: url)
    }

    private func places() throws -> URL {
        let url = directory.url.appending(path: "places.sqlite")
        try LayerFileWriter.places((1...2).map { PlaceRow(id: $0, name: "Col", coordinate: position) }, to: url)
        return url
    }

    private func expectDamaged(
        _ detail: String, _ call: () async throws -> Void, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        await #expect(sourceLocation: sourceLocation) { try await call() } throws: { error in
            guard case .corruptData(_, let found) = error as? QueryError else { return false }
            return found.contains(detail)
        }
    }

    // MARK: Texts on the way to another column

    @Test func aPlaceNamedAgainAndAgainIsAnError() async throws {
        let url = try places()
        try LayerFileWriter.execute("UPDATE places SET name = \(long)", in: url)
        try nameTwoRowsAgainAndAgain("places", in: url)
        await expectDamaged("SQLite result code 18") { _ = try await Places(files: [url]).places(in: world(), limit: 1) }
    }

    @Test func aTrailNamedAgainAndAgainIsAnError() async throws {
        let url = directory.url.appending(path: "trails.sqlite")
        let rows = (1...2).map { TrailRow(id: $0, name: "Alta Via", legs: [[position, position]]) }
        try LayerFileWriter.trails(rows, to: url)
        try LayerFileWriter.execute("UPDATE trails SET name = \(long)", in: url)
        try nameTwoRowsAgainAndAgain("trails", in: url)
        await expectDamaged("SQLite result code 18") { _ = try await Trails(files: [url]).trails(in: world(), limit: 1) }
    }

    /// A cone looks at the position first, which comes after the names: SQLite passes their pages, and gives none back.
    @Test func thePagesOnTheWayToAColumnCount() async throws {
        let url = try places()
        try nameTwoRowsAgainAndAgain("places", in: url)
        // Every row is in the box and none in the cone.
        try LayerFileWriter.execute("UPDATE places SET lon = 100", in: url)
        let cone = try BearingCone(origin: position, bearing: 0, halfAngle: 1, maxDistance: 1_000)
        #expect(try await Places(files: [url], limit: 800_000).places(in: cone).isEmpty)
        let texts = ["name", "name_it", "name_de", "name_fur", "name_sl", "name_fr", "wikidata"]
            .map { "\($0) = replace(hex(zeroblob(2048)), '0', 'n')" }
        try LayerFileWriter.execute("UPDATE places SET \(texts.joined(separator: ", "))", in: url)
        await expectDamaged("more data at one place") {
            _ = try await Places(files: [url], limit: 800_000).places(in: cone)
        }
    }

    // MARK: Texts that a query reads itself

    @Test func aConditionOnALongTextIsAnError() async throws {
        let url = try places()
        #expect(try await Places(files: [url]).places(in: world(), kinds: [.alpineHut]).isEmpty)
        try LayerFileWriter.execute("UPDATE places SET kind = \(long)", in: url)
        await expectDamaged("SQLite result code 18") {
            _ = try await Places(files: [url]).places(in: world(), kinds: [.alpineHut])
        }
    }

    @Test func aPieceOfRoadOfALongClassIsAnError() async throws {
        let url = directory.url.appending(path: "boundaries.sqlite")
        try LayerFileWriter.boundaries(
            areas: [AreaRow(id: 1, relationID: 1, level: "region", name: "R", polygons: ground)],
            pieces: [RoadPieceRow(wayID: 7, from: 0, to: 10, area: 1)],
            roads: [AreaRoadsRow(area: 1, highway: "secondary", length: 10)], to: url)
        try LayerFileWriter.execute("""
            DROP INDEX road_pieces_way; UPDATE road_pieces SET highway = \(long); UPDATE area_roads SET highway = \(long);
            """, in: url)
        await expectDamaged("SQLite result code 18") {
            _ = try await Areas(files: [url]).coveredRoads(by: [RoadStretch(way: 7, from: 0, to: 10)])
        }
    }

    // MARK: Texts that a query compares

    @Test func aTrailBehindALongKeyIsAnError() async throws {
        let url = directory.url.appending(path: "trails.sqlite")
        let rows = (1...2).map { TrailRow(id: $0, name: "Alta Via", legs: [[position, position]]) }
        try LayerFileWriter.trails(rows, to: url)
        let last = TrailID(source: rows[1].source, sourceID: rows[1].sourceID)
        #expect(try await Trails(files: [url]).trail(last) != nil)
        try LayerFileWriter.execute("UPDATE trails SET source = \(long) WHERE id = 1", in: url)
        await expectDamaged("SQLite result code 18") { _ = try await Trails(files: [url]).trail(last) }
    }

    @Test(arguments: [true, false])
    func anOutlineBehindALongKeyIsAnError(simplified: Bool) async throws {
        let url = directory.url.appending(path: "boundaries.sqlite")
        let areas = (1...2).map { AreaRow(id: $0, relationID: $0, level: "region", name: "R", polygons: ground) }
        try LayerFileWriter.boundaries(areas: areas, to: url)
        #expect(try await Areas(files: [url]).outline(of: 2, simplified: simplified) != nil)
        // The same table without the index on the relation ids, so that a search goes through the rows.
        try LayerFileWriter.execute("""
            CREATE TABLE plain (
              id INTEGER PRIMARY KEY, osm_relation_id, level, name, name_it, name_de, name_fr, name_fur, name_sl,
              name_en, parent_relation_id, min_lon, min_lat, max_lon, max_lat, outline, outline_simple);
            INSERT INTO plain SELECT * FROM areas;
            DROP TABLE areas;
            ALTER TABLE plain RENAME TO areas;
            """, in: url)
        try LayerFileWriter.execute("UPDATE areas SET osm_relation_id = \(long) WHERE id = 1", in: url)
        await expectDamaged("SQLite result code 18") {
            _ = try await Areas(files: [url]).outline(of: 2, simplified: simplified)
        }
    }

    @Test("a table whose id is not its key is refused", arguments: ["places", "trails", "curvature", "boundaries"])
    func aTableWithoutItsKeyIsRefused(layer: String) async throws {
        let url = directory.url.appending(path: "\(layer).sqlite")
        try FileManager.default.copyItem(at: Fixtures.url("test/test-\(layer).v1.sqlite"), to: url)
        let table = ["curvature": "segments", "boundaries": "areas"][layer] ?? layer
        try LayerFileWriter.execute("""
            CREATE TABLE copy AS SELECT * FROM \(table);
            DROP TABLE \(table);
            ALTER TABLE copy RENAME TO \(table);
            """, in: url)
        await expectDamaged("\(table).id is not the table's integer key") {
            switch layer {
            case "places": _ = try Places(files: [url])
            case "trails": _ = try Trails(files: [url])
            case "curvature": _ = try Roads(files: [url])
            default: _ = try Areas(files: [url])
            }
        }
    }

    // MARK: Tags along a road

    /// A straight road of 6 km that a side road leaves every 100 m, with a name of a million characters.
    @Test func theTagsOfALongRoadCountOnce() async throws {
        typealias Way = RoadNetwork.Way
        let road = Way(100, (0...60).map { (Int64($0), Double($0) * 100, 0.0) })
        let sides = (1..<60).map { index -> Way in
            let (id, x) = (Int64(index), Double(index) * 100)
            return Way(1_000 + id, [(id, x, 0), (1_000 + id, x, 80)])
        }
        let url = directory.url.appending(path: "roads.sqlite")
        try RoadNetwork([road] + sides).write(to: url, junctions: .derived)
        try LayerFileWriter.execute(
            "UPDATE segments SET name = replace(hex(zeroblob(500000)), '0', 'n') WHERE osm_way_id = 100", in: url)
        let segment = try #require(try await Roads(files: [url]).segment(100))
        let start = RoadPosition(segment: segment, direction: .forward, along: 0)
        // Reading the name takes 3 million units, the walk without it under 2, and normalising it 10.
        await expectDamaged("more data at one place") {
            _ = try await Roads(files: [url], limit: 8_000_000).cornersAhead(from: start, distance: 6_000)
        }
        // At each of the 59 junctions it is compared, which takes a million, and not normalised again, which would take 10.
        let ahead = try await Roads(files: [url], limit: 100_000_000).cornersAhead(from: start, distance: 6_000)
        #expect(ahead.path.map(\.segment) == [100])
        #expect(ahead.forks.count == 59)
        #expect(ahead.forks.allSatisfy { $0.reason == .sameName && $0.chosen.segment == 100 })
    }
}
