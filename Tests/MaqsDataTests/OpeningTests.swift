import CoreLocation
import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsData

extension Layer {
    /// The table with one row per record of the layer.
    fileprivate var mainTable: String {
        switch self {
        case .trails: "trails"
        case .places: "places"
        case .curvature: "segments"
        case .boundaries: "areas"
        }
    }
}

@Suite struct OpeningTests {
    static let layers: [Layer] = [.trails, .places, .curvature, .boundaries]

    func fixture(_ layer: Layer) throws -> URL {
        try Fixtures.url("test/test-\(layer.rawValue).v1.sqlite")
    }

    /// Copies the layer's fixture into `directory` as `name`.
    func copy(_ layer: Layer, to directory: URL, as name: String) throws -> URL {
        let url = directory.appending(path: name)
        try FileManager.default.copyItem(at: fixture(layer), to: url)
        return url
    }

    func listing(_ directory: URL) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)))
    }

    func count(
        _ table: String, in file: LayerFile, sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> Int64 {
        let statement = try file.connection.prepare("SELECT count(*) FROM \(table)")
        defer { statement.reset() }
        #expect(try statement.step(), sourceLocation: sourceLocation)
        return statement.int64(at: 0)
    }

    private static func point(_ lon: Double, _ lat: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    /// The main-table rows `write` puts in a file of each layer.
    static func writtenRows(_ layer: Layer) -> Int64 {
        switch layer {
        case .trails: 2
        case .places: 3
        case .curvature: 2
        case .boundaries: 2
        }
    }

    /// A small synthetic file of `layer` with ``writtenRows(_:)`` rows in its main table.
    func write(
        _ layer: Layer, to url: URL, schemaVersion: Int = 1, metadataRows: Int = 1, region: String = "synthetic",
        dropping: String? = nil
    ) throws {
        switch layer {
        case .trails:
            try LayerFileWriter.trails([
                TrailRow(id: 1, ref: "801", name: "Alta Via", length: 160,
                         legs: [[Self.point(12.25, 46.1), Self.point(12.2501, 46.1002)]]),
                TrailRow(id: 2, name: "Sentiero senza geometria", geometryStatus: "incomplete"),
            ], to: url, schemaVersion: schemaVersion, metadataRows: metadataRows, region: region, dropping: dropping)
        case .places:
            try LayerFileWriter.places([
                PlaceRow(id: 1, name: "Col Visentin", ele: 1763, coordinate: Self.point(12.31, 46.07), rankScore: 1000),
                PlaceRow(id: 2, kind: "alpine_hut", name: "Rifugio", coordinate: Self.point(12.29, 46.08)),
                PlaceRow(id: 3, kind: "village", name: "Nevegal", coordinate: Self.point(12.28, 46.1)),
            ], to: url, schemaVersion: schemaVersion, metadataRows: metadataRows, region: region, dropping: dropping)
        case .curvature:
            try LayerFileWriter.curvature(
                segments: [
                    SegmentRow(id: 1, name: "Via Nevegal", length: 400, score: 12, startNode: 10, endNode: 11,
                               coordinates: [Self.point(12.25, 46.1), Self.point(12.254, 46.101)]),
                    SegmentRow(id: 2, ref: "SP31", startNode: 11, endNode: 12,
                               coordinates: [Self.point(12.254, 46.101), Self.point(12.26, 46.1)]),
                ],
                corners: [
                    CornerRow(id: 1, segmentID: 1, ordinal: 0, apex: Self.point(12.252, 46.1005), minRadius: 45,
                              direction: "left", entry: 100, apexDistance: 150, exit: 200),
                ],
                junctions: [JunctionRow(segmentID: 1, node: 20, along: 150)],
                to: url, schemaVersion: schemaVersion, metadataRows: metadataRows, region: region, dropping: dropping)
        case .boundaries:
            let square = [Self.point(12.2, 46), Self.point(12.3, 46), Self.point(12.3, 46.1), Self.point(12.2, 46.1),
                          Self.point(12.2, 46)]
            try LayerFileWriter.boundaries(
                areas: [
                    AreaRow(id: 1, relationID: 100, level: "region", name: "Veneto", polygons: [[square]]),
                    AreaRow(id: 2, relationID: 200, name: "Belluno", parent: 100, polygons: [[square]]),
                ],
                pieces: [RoadPieceRow(wayID: 7, from: 0, to: 400, area: 200)],
                roads: [AreaRoadsRow(area: 100, highway: "secondary", length: 400),
                        AreaRoadsRow(area: 200, highway: "secondary", length: 400)],
                to: url, schemaVersion: schemaVersion, metadataRows: metadataRows, region: region, dropping: dropping)
        }
    }

    // MARK: Layers and versions

    @Test("each fixture opens as its layer and is rejected as every other", arguments: layers)
    func fixtureLayers(layer: Layer) throws {
        let url = try fixture(layer)
        let file = try LayerFile.open(url, as: layer)
        #expect(file.fileName == "test-\(layer.rawValue).v1.sqlite")
        #expect(file.connection.fileName == file.fileName)
        #expect(file.region == "test")
        #expect(try count(layer.mainTable, in: file) > 0)
        #expect(file.hasJunctions == (layer == .curvature))
        #expect(file.hasJunctionColumn == (layer == .curvature))
        for other in Self.layers where other != layer {
            #expect(throws: QueryError.wrongLayer(file: file.fileName, expected: other.rawValue, found: layer.rawValue)) {
                _ = try LayerFile.open(url, as: other)
            }
        }
    }

    @Test("schema version 2 is unsupported", arguments: layers)
    func schemaVersionTwo(layer: Layer) throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "v2.sqlite")
        try write(layer, to: url, schemaVersion: 2)
        #expect(throws: QueryError.unsupportedSchemaVersion(file: "v2.sqlite", version: 2)) {
            _ = try LayerFile.open(url, as: layer)
        }
    }

    // MARK: Tables and columns

    @Test("a missing metadata table is incompatible", arguments: layers)
    func missingMetadata(layer: Layer) throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "no-metadata.sqlite")
        try write(layer, to: url, dropping: "metadata")
        #expect(throws: QueryError.incompatibleFile(file: "no-metadata.sqlite", missing: "metadata")) {
            _ = try LayerFile.open(url, as: layer)
        }
    }

    @Test("a missing table is incompatible", arguments: [
        (Layer.trails, "trails"), (.trails, "trails_fts"), (.trails, "trails_rtree"),
        (.places, "places"), (.places, "places_fts"), (.places, "places_rtree"),
        (.curvature, "segments"), (.curvature, "corners"), (.curvature, "segments_rtree"),
        (.boundaries, "areas"), (.boundaries, "areas_fts"), (.boundaries, "areas_rtree"),
        (.boundaries, "road_pieces"), (.boundaries, "area_roads"),
    ])
    func missingTable(layer: Layer, table: String) throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "no-table.sqlite")
        try write(layer, to: url, dropping: table)
        #expect(throws: QueryError.incompatibleFile(file: "no-table.sqlite", missing: table)) {
            _ = try LayerFile.open(url, as: layer)
        }
    }

    // A view can run any query, an endless one included, inside the reader's first query. These views are harmless
    // and give the same rows, so the file would open without the check and a regression fails, not hangs.

    @Test("a view in place of the main table is corrupt", arguments: layers)
    func mainTableView(layer: Layer) throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "view.sqlite")
        try write(layer, to: url)
        let table = layer.mainTable
        try LayerFileWriter.execute("""
            ALTER TABLE \(table) RENAME TO \(table)_rows;
            CREATE VIEW \(table) AS SELECT * FROM \(table)_rows;
            """, in: url)
        #expect(throws: QueryError.corruptData(file: "view.sqlite", detail: "the file defines a view")) {
            _ = try LayerFile.open(url, as: layer)
        }
    }

    @Test("a shadow table rewritten as a view is corrupt")
    func shadowTableView() throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "shadow-view.sqlite")
        try write(.places, to: url)
        // FTS5 reads its config table when it connects, so a view there runs inside the reader's own table checks.
        try LayerFileWriter.execute("CREATE TABLE config_rows AS SELECT * FROM places_fts_config", in: url)
        try LayerFileWriter.rewriteAsView("places_fts_config", selecting: "SELECT * FROM config_rows", in: url)
        #expect(throws: QueryError.corruptData(file: "shadow-view.sqlite", detail: "the file defines a view")) {
            _ = try LayerFile.open(url, as: .places)
        }
    }

    // SQLite loads a schema row as a view whenever its stored type, read as text up to the first NUL, is `view` in any
    // ASCII case, as text or as a blob; a check of the stored type must read it the same way.
    @Test("a view is corrupt however its stored type is spelled", arguments: [
        LayerFileWriter.SchemaType.text("VIEW"), .text("View"), .text("view\u{0}x"), .blob("view"),
    ])
    func viewTypeSpelling(type: LayerFileWriter.SchemaType) throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "spelled-view.sqlite")
        try write(.places, to: url)
        try LayerFileWriter.execute("CREATE TABLE places_rows AS SELECT * FROM places", in: url)
        try LayerFileWriter.rewriteAsView("places", selecting: "SELECT * FROM places_rows", typed: type, in: url)
        #expect(throws: QueryError.corruptData(file: "spelled-view.sqlite", detail: "the file defines a view")) {
            _ = try LayerFile.open(url, as: .places)
        }
    }

    @Test("a missing column is incompatible", arguments: [
        (Layer.trails, "metadata.region"), (.places, "metadata.layer"), (.curvature, "metadata.schema_version"),
        (.trails, "trails.ref_rei"), (.trails, "trails.secondary_of"), (.places, "places.rank_score"),
        (.curvature, "segments.start_node"), (.curvature, "corners.exit_m"), (.curvature, "junctions.along_m"),
        (.boundaries, "areas.outline_simple"), (.boundaries, "road_pieces.to_m"), (.boundaries, "area_roads.highway"),
    ])
    func missingColumn(layer: Layer, column: String) throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "no-column.sqlite")
        try write(layer, to: url, dropping: column)
        #expect(throws: QueryError.incompatibleFile(file: "no-column.sqlite", missing: column)) {
            _ = try LayerFile.open(url, as: layer)
        }
    }

    @Test("two metadata rows are corrupt, and so is none", arguments: [(2, "more than one row"), (0, "no row")])
    func metadataRows(rows: Int, found: String) throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "rows.sqlite")
        try write(.trails, to: url, metadataRows: rows)
        #expect(throws: QueryError.corruptData(file: "rows.sqlite", detail: "metadata has \(found)")) {
            _ = try LayerFile.open(url, as: .trails)
        }
    }

    @Test("a NULL layer, schema_version or region in metadata is corrupt", arguments: ["layer", "schema_version", "region"])
    func nullMetadata(column: String) throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "null.sqlite")
        try write(.trails, to: url)
        // The pipeline's columns are NOT NULL; a table made by CREATE TABLE … AS keeps the columns without it.
        try LayerFileWriter.execute("""
            CREATE TABLE metadata_rows AS SELECT * FROM metadata;
            DROP TABLE metadata;
            ALTER TABLE metadata_rows RENAME TO metadata;
            UPDATE metadata SET \(column) = NULL;
            """, in: url)
        let expected = QueryError.corruptData(
            file: "null.sqlite", detail: "metadata has a NULL layer, schema_version or region")
        #expect(throws: expected) { _ = try LayerFile.open(url, as: .trails) }
    }

    @Test("an extra column is accepted", arguments: layers)
    func extraColumn(layer: Layer) throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "extra.sqlite")
        try write(layer, to: url)
        try LayerFileWriter.execute("""
            ALTER TABLE \(layer.mainTable) ADD COLUMN colour TEXT;
            ALTER TABLE metadata ADD COLUMN build_host TEXT;
            CREATE TABLE future (id INTEGER PRIMARY KEY);
            """, in: url)
        let file = try LayerFile.open(url, as: layer)
        #expect(file.region == "synthetic")
        #expect(try count(layer.mainTable, in: file) == Self.writtenRows(layer))
    }

    @Test("a places file without French names opens", arguments: [false, true])
    func optionalFrenchNames(frenchNames: Bool) throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "older-places.v1.sqlite")
        try LayerFileWriter.places(
            [PlaceRow(id: 1, name: "Col", coordinate: Self.point(12.25, 46.1))], frenchNames: frenchNames, to: url)
        let file = try LayerFile.open(url, as: .places)
        #expect(file.hasFrenchNames == frenchNames)
        #expect(try count("places", in: file) == 1)
    }

    @Test("a curvature file without junctions or the junction column opens", arguments: [
        (false, false), (false, true), (true, false), (true, true),
    ])
    func optionalJunctions(table: Bool, column: Bool) throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "older-curvature.v1.sqlite")
        try LayerFileWriter.curvature(
            segments: [SegmentRow(id: 7, startNode: 1, endNode: 2, coordinates: [Self.point(12.25, 46.1), Self.point(12.26, 46.1)])],
            junctions: table ? [JunctionRow(segmentID: 7, node: 3, along: 10)] : nil, junctionColumn: column, to: url)
        let file = try LayerFile.open(url, as: .curvature)
        #expect(file.hasJunctions == table)
        #expect(file.hasJunctionColumn == column)
        #expect(try count("segments", in: file) == 1)
    }
}
