import CoreLocation
import Foundation

/// Builds synthetic layer files with the pipeline's DDL (`SCHEMAS` in `pipeline/src/maqs/sqlite_out.py`, copied
/// verbatim; `LayerFileWriterTests` compares the result with the fixtures), FTS5 and R*Tree filled, so tests cover
/// cases the fixture lacks. Each file is written into a fresh path in a test's `TemporaryDirectory`, never into the
/// repository.
///
/// The options make broken variants: another `schemaVersion` or `layer`, a `metadataRows` count other than 1, a table
/// or `table.column` left out with `dropping`, for places no `name_fr` column, and for curvature no `junctions` table
/// (`nil`) or no `segments.junction` column, as in files built before them.
enum LayerFileWriter {
    /// A write that SQLite refused, or an option that names nothing in the schema.
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    // MARK: DDL, verbatim from pipeline/src/maqs/sqlite_out.py

    private static let metadataDDL = """
        CREATE TABLE metadata (
          schema_version INTEGER NOT NULL, layer TEXT NOT NULL, region TEXT NOT NULL,
          data_date TEXT NOT NULL, osm_timestamp TEXT, attribution TEXT NOT NULL
        );
        """

    private static let trailsDDL = metadataDDL + """

        CREATE TABLE trails (
          id INTEGER PRIMARY KEY, source TEXT NOT NULL, source_id TEXT NOT NULL,
          source_licence TEXT, source_date TEXT,
          osm_type TEXT, osm_id INTEGER, ref TEXT, ref_rei TEXT, name TEXT,
          difficulty INTEGER, difficulty_scheme TEXT, difficulty_value TEXT,
          network TEXT, operator TEXT, osmc_symbol TEXT, from_name TEXT, to_name TEXT, roundtrip INTEGER,
          survey_date TEXT, website TEXT,
          length_m REAL NOT NULL, ascent_m REAL, descent_m REAL,
          min_lon REAL, min_lat REAL, max_lon REAL, max_lat REAL,
          -- geometry: one encoded polyline per leg, legs joined by ';' (outside the polyline alphabet)
          geometry TEXT NOT NULL, geometry_status TEXT NOT NULL,
          secondary_of INTEGER REFERENCES trails(id)
        );
        CREATE VIRTUAL TABLE trails_fts USING fts5(ref, name, from_name, to_name, operator,
          content='trails', content_rowid='id', tokenize='unicode61 remove_diacritics 2');
        CREATE VIRTUAL TABLE trails_rtree USING rtree(id, min_lon, max_lon, min_lat, max_lat);
        """

    private static let placesDDL = metadataDDL + """

        CREATE TABLE places (
          id INTEGER PRIMARY KEY, osm_type TEXT NOT NULL, osm_id INTEGER NOT NULL, kind TEXT NOT NULL,
          name TEXT, name_it TEXT, name_de TEXT, name_fur TEXT, name_sl TEXT, name_fr TEXT,
          ele REAL, wikidata TEXT, lon REAL NOT NULL, lat REAL NOT NULL, rank_score REAL NOT NULL
        );
        CREATE VIRTUAL TABLE places_fts USING fts5(name, name_it, name_de, name_fur, name_sl, name_fr,
          content='places', content_rowid='id', tokenize='unicode61 remove_diacritics 2');
        CREATE VIRTUAL TABLE places_rtree USING rtree(id, min_lon, max_lon, min_lat, max_lat);
        """

    private static let curvatureDDL = metadataDDL + """

        CREATE TABLE segments (
          id INTEGER PRIMARY KEY, osm_way_id INTEGER NOT NULL, name TEXT, ref TEXT,
          highway TEXT NOT NULL, surface TEXT,
          oneway INTEGER NOT NULL DEFAULT 0, maxspeed TEXT, length_m REAL NOT NULL, score REAL NOT NULL,
          start_node INTEGER NOT NULL, end_node INTEGER NOT NULL,
          min_lon REAL, min_lat REAL, max_lon REAL, max_lat REAL, geometry TEXT NOT NULL,
          junction TEXT
        );
        CREATE TABLE corners (
          id INTEGER PRIMARY KEY, segment_id INTEGER NOT NULL REFERENCES segments(id),
          ordinal INTEGER NOT NULL,
          apex_lon REAL NOT NULL, apex_lat REAL NOT NULL, min_radius_m REAL NOT NULL,
          direction TEXT NOT NULL,
          entry_m REAL NOT NULL, apex_m REAL NOT NULL, exit_m REAL NOT NULL
        );
        CREATE INDEX corners_segment ON corners(segment_id, ordinal);
        CREATE TABLE junctions (
          segment_id INTEGER NOT NULL REFERENCES segments(id),
          node INTEGER NOT NULL,
          along_m REAL NOT NULL
        );
        CREATE INDEX junctions_node ON junctions(node);
        CREATE INDEX junctions_segment ON junctions(segment_id, along_m);
        CREATE VIRTUAL TABLE segments_rtree USING rtree(id, min_lon, max_lon, min_lat, max_lat);
        CREATE VIRTUAL TABLE corners_rtree USING rtree(id, min_lon, max_lon, min_lat, max_lat);
        """

    private static let boundariesDDL = metadataDDL + """

        CREATE TABLE areas (
          id INTEGER PRIMARY KEY, osm_relation_id INTEGER NOT NULL UNIQUE,
          level TEXT NOT NULL,              -- region | district | municipality
          name TEXT NOT NULL, name_it TEXT, name_de TEXT, name_fr TEXT, name_fur TEXT, name_sl TEXT,
          name_en TEXT,
          parent_relation_id INTEGER,       -- the smallest larger area that holds it, in this file
          min_lon REAL NOT NULL, min_lat REAL NOT NULL, max_lon REAL NOT NULL, max_lat REAL NOT NULL,
          -- polyline6 rings: ';' between the rings of a polygon (outer first), ',' between polygons
          outline TEXT NOT NULL, outline_simple TEXT NOT NULL
        );
        CREATE INDEX areas_parent ON areas(parent_relation_id);
        CREATE VIRTUAL TABLE areas_rtree USING rtree(id, min_lon, max_lon, min_lat, max_lat);
        CREATE VIRTUAL TABLE areas_fts USING fts5(name, name_it, name_de, name_fr, name_fur, name_sl,
          name_en, content='areas', content_rowid='id', tokenize='unicode61 remove_diacritics 2');
        CREATE TABLE road_pieces (
          osm_way_id INTEGER NOT NULL, from_m REAL NOT NULL, to_m REAL NOT NULL,
          area_relation_id INTEGER NOT NULL,    -- the smallest area that holds the piece
          highway TEXT NOT NULL                 -- the way's class, as area_roads counts it
        );
        CREATE INDEX road_pieces_way ON road_pieces(osm_way_id, from_m);
        CREATE TABLE area_roads (
          area_relation_id INTEGER NOT NULL, highway TEXT NOT NULL, length_m REAL NOT NULL,
          PRIMARY KEY (area_relation_id, highway)
        ) WITHOUT ROWID;                        -- the whole subtree
        """

    /// The last column of `segments`, cut from the DDL for a file built before it.
    private static let junctionColumnDDL = ",\n  junction TEXT\n"

    /// The `name_fr` column in the DDL of `places`, and in that of its full-text index, each cut for a file built
    /// before it.
    private static let frenchNamesDDL = [" name_fr TEXT,", " name_fr,"]

    // MARK: Layers

    /// Writes a trails file of `rows`.
    static func trails(
        _ rows: [TrailRow], to url: URL, schemaVersion: Int = 1, layer: String? = nil, metadataRows: Int = 1,
        region: String = "synthetic", dropping: String? = nil
    ) throws {
        let metadata = Metadata(schemaVersion: schemaVersion, layer: layer ?? "trails", rows: metadataRows, region: region)
        try write(to: url, ddl: trailsDDL, metadata: metadata, ftsTables: ["trails_fts"], dropping: dropping) { database in
            for row in rows {
                try database.insert(into: "trails", [
                    ("id", .integer(row.id)), ("source", .text(row.source)), ("source_id", .text(row.sourceID)),
                    ("source_licence", .text(row.sourceLicence)), ("source_date", .text(row.sourceDate)),
                    ("osm_type", .text(row.osmType)), ("osm_id", .integer(row.osmID)),
                    ("ref", .text(row.ref)), ("ref_rei", .text(row.refREI)), ("name", .text(row.name)),
                    ("difficulty", .integer(row.difficulty.map { Int64($0) })),
                    ("difficulty_scheme", .text(row.difficultyScheme)), ("difficulty_value", .text(row.difficultyValue)),
                    ("network", .text(row.network)), ("operator", .text(row.operator)),
                    ("osmc_symbol", .text(row.osmcSymbol)), ("from_name", .text(row.fromName)),
                    ("to_name", .text(row.toName)), ("roundtrip", .integer(row.roundtrip.map { $0 ? 1 : 0 })),
                    ("survey_date", .text(row.surveyDate)), ("website", .text(row.website)),
                    ("length_m", .real(row.length)), ("ascent_m", .real(row.ascent)), ("descent_m", .real(row.descent)),
                    ("min_lon", .real(row.bbox?.minLon)), ("min_lat", .real(row.bbox?.minLat)),
                    ("max_lon", .real(row.bbox?.maxLon)), ("max_lat", .real(row.bbox?.maxLat)),
                    ("geometry", .text(row.geometry)), ("geometry_status", .text(row.geometryStatus)),
                    ("secondary_of", .integer(row.secondaryOf)),
                ])
                if let box = row.bbox {
                    try database.insertBox(into: "trails_rtree", id: row.id, box)
                }
            }
        }
    }

    /// Writes a places file of `rows`. `frenchNames` false leaves out `name_fr`, in the table and in the full-text
    /// index, as in files built before it.
    static func places(
        _ rows: [PlaceRow], frenchNames: Bool = true, to url: URL, schemaVersion: Int = 1, layer: String? = nil,
        metadataRows: Int = 1, region: String = "synthetic", dropping: String? = nil
    ) throws {
        var ddl = placesDDL
        if !frenchNames {
            for column in frenchNamesDDL {
                guard ddl.contains(column) else { throw Failure(description: "no\(column) in the places DDL") }
                ddl = ddl.replacingOccurrences(of: column, with: "")
            }
        }
        let metadata = Metadata(schemaVersion: schemaVersion, layer: layer ?? "places", rows: metadataRows, region: region)
        try write(to: url, ddl: ddl, metadata: metadata, ftsTables: ["places_fts"], dropping: dropping) { database in
            for row in rows {
                var values: [(String, Value)] = [
                    ("id", .integer(row.id)), ("osm_type", .text(row.osmType)), ("osm_id", .integer(row.osmID)),
                    ("kind", .text(row.kind)), ("name", .text(row.name)), ("name_it", .text(row.nameIT)),
                    ("name_de", .text(row.nameDE)), ("name_fur", .text(row.nameFUR)), ("name_sl", .text(row.nameSL)),
                    ("ele", .real(row.ele)), ("wikidata", .text(row.wikidata)),
                    ("lon", .real(row.coordinate.longitude)), ("lat", .real(row.coordinate.latitude)),
                    ("rank_score", .real(row.rankScore)),
                ]
                if frenchNames {
                    values.append(("name_fr", .text(row.nameFR)))
                }
                try database.insert(into: "places", values)
                if let point = RowBox(around: [row.coordinate]) {
                    try database.insertBox(into: "places_rtree", id: row.id, point)
                }
            }
        }
    }

    /// Writes a curvature file. `junctions` nil leaves the table out and `junctionColumn` false leaves out
    /// `segments.junction`, as in files built before them (`data-2026-10`).
    static func curvature(
        segments: [SegmentRow], corners: [CornerRow] = [], junctions: [JunctionRow]? = [], junctionColumn: Bool = true,
        to url: URL, schemaVersion: Int = 1, layer: String? = nil, metadataRows: Int = 1,
        region: String = "synthetic", dropping: String? = nil
    ) throws {
        var ddl = curvatureDDL
        if !junctionColumn {
            guard ddl.contains(junctionColumnDDL) else { throw Failure(description: "no junction column in the DDL") }
            ddl = ddl.replacingOccurrences(of: junctionColumnDDL, with: "\n")
        }
        let metadata = Metadata(schemaVersion: schemaVersion, layer: layer ?? "curvature", rows: metadataRows, region: region)
        try write(to: url, ddl: ddl, metadata: metadata, ftsTables: [], dropping: dropping) { database in
            for row in segments {
                var values: [(String, Value)] = [
                    ("id", .integer(row.id)), ("osm_way_id", .integer(row.osmWayID)),
                    ("name", .text(row.name)), ("ref", .text(row.ref)), ("highway", .text(row.highway)),
                    ("surface", .text(row.surface)), ("oneway", .integer(Int64(row.oneway))),
                    ("maxspeed", .text(row.maxspeed)), ("length_m", .real(row.length)), ("score", .real(row.score)),
                    ("start_node", .integer(row.startNode)), ("end_node", .integer(row.endNode)),
                    ("min_lon", .real(row.bbox?.minLon)), ("min_lat", .real(row.bbox?.minLat)),
                    ("max_lon", .real(row.bbox?.maxLon)), ("max_lat", .real(row.bbox?.maxLat)),
                    ("geometry", .text(row.geometry)),
                ]
                if junctionColumn {
                    values.append(("junction", .text(row.junction)))
                }
                try database.insert(into: "segments", values)
                if let box = row.bbox {
                    try database.insertBox(into: "segments_rtree", id: row.id, box)
                }
            }
            for row in corners {
                try database.insert(into: "corners", [
                    ("id", .integer(row.id)), ("segment_id", .integer(row.segmentID)),
                    ("ordinal", .integer(Int64(row.ordinal))),
                    ("apex_lon", .real(row.apex.longitude)), ("apex_lat", .real(row.apex.latitude)),
                    ("min_radius_m", .real(row.minRadius)), ("direction", .text(row.direction)),
                    ("entry_m", .real(row.entry)), ("apex_m", .real(row.apexDistance)), ("exit_m", .real(row.exit)),
                ])
                if let point = RowBox(around: [row.apex]) {
                    try database.insertBox(into: "corners_rtree", id: row.id, point)
                }
            }
            for row in junctions ?? [] {
                try database.insert(into: "junctions", [
                    ("segment_id", .integer(row.segmentID)), ("node", .integer(row.node)), ("along_m", .real(row.along)),
                ])
            }
            if junctions == nil {
                try database.execute("DROP TABLE junctions")
            }
        }
    }

    /// Writes a boundaries file.
    static func boundaries(
        areas: [AreaRow], pieces: [RoadPieceRow] = [], roads: [AreaRoadsRow] = [], to url: URL, schemaVersion: Int = 1,
        layer: String? = nil, metadataRows: Int = 1, region: String = "synthetic", dropping: String? = nil
    ) throws {
        let metadata = Metadata(
            schemaVersion: schemaVersion, layer: layer ?? "boundaries", rows: metadataRows, region: region)
        try write(
            to: url, ddl: boundariesDDL, metadata: metadata, ftsTables: ["areas_fts"], dropping: dropping
        ) { database in
            for row in areas {
                try database.insert(into: "areas", [
                    ("id", .integer(row.id)), ("osm_relation_id", .integer(row.relationID)), ("level", .text(row.level)),
                    ("name", .text(row.name)), ("name_it", .text(row.nameIT)), ("name_de", .text(row.nameDE)),
                    ("name_fr", .text(row.nameFR)), ("name_fur", .text(row.nameFUR)), ("name_sl", .text(row.nameSL)),
                    ("name_en", .text(row.nameEN)), ("parent_relation_id", .integer(row.parent)),
                    ("min_lon", .real(row.bbox?.minLon)), ("min_lat", .real(row.bbox?.minLat)),
                    ("max_lon", .real(row.bbox?.maxLon)), ("max_lat", .real(row.bbox?.maxLat)),
                    ("outline", .text(row.outline)), ("outline_simple", .text(row.simpleOutline)),
                ])
                if let box = row.bbox {
                    try database.insertBox(into: "areas_rtree", id: row.id, box)
                }
            }
            for row in pieces {
                try database.insert(into: "road_pieces", [
                    ("osm_way_id", .integer(row.wayID)), ("from_m", .real(row.from)), ("to_m", .real(row.to)),
                    ("area_relation_id", .integer(row.area)), ("highway", .text(row.highway)),
                ])
            }
            for row in roads {
                try database.insert(into: "area_roads", [
                    ("area_relation_id", .integer(row.area)), ("highway", .text(row.highway)),
                    ("length_m", .real(row.length)),
                ])
            }
        }
    }

    /// Runs `sql` against an existing file, for variants the options do not make (an extra column, a new table).
    static func execute(_ sql: String, in url: URL) throws {
        let database = try Database(path: url.path(percentEncoded: false), create: false)
        try database.execute(sql)
    }

    /// The `type` value of a crafted `sqlite_schema` record, stored as text or as a blob of the string's UTF-8 bytes.
    enum SchemaType: Sendable {
        case text(String)
        case blob(String)
    }

    /// Turns the `sqlite_schema` row of `table` into a view of the same name, `CREATE VIEW "<table>" AS <select>`, as
    /// a crafted file can (a shadow table of an FTS5 or R*Tree index included, which SQL cannot drop). `type` is the
    /// row's stored type: SQLite loads the row as a view whenever that type, read as text up to its first NUL, is
    /// `view` in any ASCII case.
    ///
    /// Apple's SQLite runs in defensive mode, where `PRAGMA writable_schema` cannot change the schema table, so the
    /// row's record is patched in the file's bytes. The view's SQL is padded with spaces to keep the record's length,
    /// and the file is vacuumed first so the record is stored exactly once.
    static func rewriteAsView(
        _ table: String, selecting select: String, typed type: SchemaType = .text("view"), in url: URL
    ) throws {
        let row: (rootPage: Int64, sql: String)
        do {
            let database = try Database(path: url.path(percentEncoded: false), create: false)
            try database.execute("VACUUM")
            row = try database.schemaRow(of: table)
        }
        let old = try schemaRecord(type: .text("table"), name: table, rootPage: row.rootPage, sql: row.sql)
        let view = "CREATE VIEW \"\(table)\" AS \(select)"
        let padding = old.count - (try schemaRecord(type: type, name: table, rootPage: 0, sql: view)).count
        guard padding >= 0 else { throw Failure(description: "the view of \(table) is longer than its table's SQL") }
        // Padding can widen the SQL's serial type from a one-byte to a two-byte varint; one space less then fits.
        var new: [UInt8] = []
        for spaces in [padding, padding - 1] where spaces >= 0 && new.count != old.count {
            new = try schemaRecord(type: type, name: table, rootPage: 0, sql: view + String(repeating: " ", count: spaces))
        }
        guard new.count == old.count else { throw Failure(description: "the view of \(table) changes the record length") }
        var data = try Data(contentsOf: url)
        guard let range = data.firstRange(of: Data(old)), data[range.upperBound...].firstRange(of: Data(old)) == nil else {
            throw Failure(description: "the schema record of \(table) is not in the file exactly once")
        }
        data.replaceSubrange(range, with: new)
        try data.write(to: url)
    }

    /// A `sqlite_schema` record (type, name, tbl_name, rootpage, sql) in SQLite's record format: a header of serial
    /// types, then the values. Text is serial type 13 + 2 × its length, a blob 12 + 2 × its length, a root page of 0
    /// type 8 (no bytes) and one under 128 type 1 (one byte); every serial type fits a two-byte varint.
    private static func schemaRecord(type: SchemaType, name: String, rootPage: Int64, sql: String) throws -> [UInt8] {
        guard (0..<128).contains(rootPage) else { throw Failure(description: "root page \(rootPage) needs a wider integer") }
        let (typeBytes, typeSerial) = switch type {
        case .text(let text): (Array(text.utf8), 13 + 2 * text.utf8.count)
        case .blob(let blob): (Array(blob.utf8), 12 + 2 * blob.utf8.count)
        }
        let nameBytes = Array(name.utf8)
        let sqlBytes = Array(sql.utf8)
        let types = [typeSerial, 13 + 2 * nameBytes.count, 13 + 2 * nameBytes.count, rootPage == 0 ? 8 : 1,
                     13 + 2 * sqlBytes.count]
        guard types.allSatisfy({ $0 < 1 << 14 }) else { throw Failure(description: "a schema value of \(name) is too long") }
        let header = types.flatMap { $0 < 0x80 ? [UInt8($0)] : [UInt8(0x80 | ($0 >> 7)), UInt8($0 & 0x7F)] }
        // The header's length counts its own varint, one byte while the header is under 128 bytes.
        var record = [UInt8(header.count + 1)] + header + typeBytes + nameBytes + nameBytes
        if rootPage != 0 { record.append(UInt8(rootPage)) }
        return record + sqlBytes
    }

    // MARK: Writing

    private struct Metadata {
        let schemaVersion: Int
        let layer: String
        let rows: Int
        let region: String
    }

    /// The pipeline's order (`write_sqlite`): schema, rows, metadata, FTS rebuild; then the variant's drop and VACUUM.
    private static func write(
        to url: URL, ddl: String, metadata: Metadata, ftsTables: [String], dropping: String?,
        fill: (Database) throws -> Void
    ) throws {
        let path = url.path(percentEncoded: false)
        guard !FileManager.default.fileExists(atPath: path) else {
            throw Failure(description: "\(url.lastPathComponent) exists; write each synthetic file to a new path")
        }
        let database = try Database(path: path, create: true)
        try database.execute(ddl)
        try database.execute("BEGIN")
        try fill(database)
        for _ in 0..<metadata.rows {
            try database.insert(into: "metadata", [
                ("schema_version", .integer(Int64(metadata.schemaVersion))), ("layer", .text(metadata.layer)),
                ("region", .text(metadata.region)), ("data_date", .text("2026-10-27")),
                ("osm_timestamp", .text("2026-10-14T20:21:12Z")),
                ("attribution", .text("© OpenStreetMap contributors (ODbL)")),
            ])
        }
        for table in ftsTables {
            try database.execute("INSERT INTO \(table)(\(table)) VALUES ('rebuild')")
        }
        try database.execute("COMMIT")
        if let dropping {
            try drop(dropping, in: database)
        }
        try database.execute("VACUUM")
    }

    /// Leaves out a table (`DROP TABLE`) or a column (the table rebuilt without it, since `DROP COLUMN` refuses
    /// indexed, key and foreign-key columns).
    private static func drop(_ name: String, in database: Database) throws {
        let parts = name.split(separator: ".", maxSplits: 1).map(String.init)
        let table = parts[0]
        let columns = try database.columns(of: table)
        guard !columns.isEmpty else { throw Failure(description: "no table \(table) to drop") }
        guard parts.count == 2 else {
            try database.execute("DROP TABLE \"\(table)\"")
            return
        }
        let column = parts[1]
        guard columns.contains(column) else { throw Failure(description: "no column \(name) to drop") }
        let kept = columns.filter { $0 != column }.map { "\"\($0)\"" }.joined(separator: ", ")
        try database.execute("""
            CREATE TABLE "\(table)__kept" AS SELECT \(kept) FROM "\(table)";
            DROP TABLE "\(table)";
            ALTER TABLE "\(table)__kept" RENAME TO "\(table)";
            """)
    }
}
