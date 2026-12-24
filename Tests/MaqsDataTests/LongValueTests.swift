import CoreLocation
import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsData

/// Long texts in a crafted file, which SQLite goes through before a reader sees a row.
@Suite struct LongValueTests {
    private let directory: TemporaryDirectory
    private let position = CLLocationCoordinate2D(latitude: 46, longitude: 12)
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
        let ground = [[[(46.0, 12.0), (46, 13), (47, 13), (46, 12)].map {
            CLLocationCoordinate2D(latitude: $0.0, longitude: $0.1)
        }]]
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
}
