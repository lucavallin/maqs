import Foundation
import os

/// The SQLite layers `MaqsData` reads, by their `metadata.layer` value.
enum Layer: String, Sendable {
    case trails, places, curvature, boundaries

    /// Every table this module reads, the layer's main table first, in check order, with the columns it selects by
    /// name. A virtual table lists no columns: it only has to exist. The curvature `junctions` table and
    /// `segments.junction` column and the `places.name_fr` column are optional (files built before them are valid v1
    /// files) and checked apart.
    var requiredTables: [(table: String, columns: [String])] {
        switch self {
        case .trails:
            [
                ("trails", [
                    "id", "source", "source_id", "source_licence", "source_date", "osm_type", "osm_id", "ref", "ref_rei",
                    "name", "difficulty", "difficulty_scheme", "difficulty_value", "network", "operator", "osmc_symbol",
                    "from_name", "to_name", "roundtrip", "survey_date", "website", "length_m", "ascent_m", "descent_m",
                    "min_lon", "min_lat", "max_lon", "max_lat", "geometry", "geometry_status", "secondary_of",
                ]),
                ("trails_fts", []),
                ("trails_rtree", []),
            ]
        case .places:
            [
                ("places", [
                    "id", "osm_type", "osm_id", "kind", "name", "name_it", "name_de", "name_fur", "name_sl", "ele",
                    "wikidata", "lon", "lat", "rank_score",
                ]),
                ("places_fts", []),
                ("places_rtree", []),
            ]
        case .curvature:
            [
                ("segments", [
                    "id", "osm_way_id", "name", "ref", "highway", "surface", "oneway", "maxspeed", "length_m", "score",
                    "start_node", "end_node", "min_lon", "min_lat", "max_lon", "max_lat", "geometry",
                ]),
                ("corners", [
                    "id", "segment_id", "ordinal", "apex_lon", "apex_lat", "min_radius_m", "direction", "entry_m",
                    "apex_m", "exit_m",
                ]),
                ("segments_rtree", []),
            ]
        case .boundaries:
            [
                ("areas", [
                    "id", "osm_relation_id", "level", "name", "name_it", "name_de", "name_fr", "name_fur", "name_sl",
                    "name_en", "parent_relation_id", "min_lon", "min_lat", "max_lon", "max_lat", "outline",
                    "outline_simple",
                ]),
                ("areas_fts", []),
                ("areas_rtree", []),
                ("road_pieces", ["osm_way_id", "from_m", "to_m", "area_relation_id", "highway"]),
                ("area_roads", ["area_relation_id", "highway", "length_m"]),
            ]
        }
    }
}

/// One opened and checked layer file. Not `Sendable`: its connection belongs to the reader actor that opened it.
struct LayerFile {
    private static let metadataColumns = ["schema_version", "layer", "region"]
    private static let junctionColumns = ["segment_id", "node", "along_m"]

    let connection: Connection
    /// The file's last path component.
    let fileName: String
    /// `metadata.region`, unique among one reader's files.
    let region: String
    /// Curvature only: the `junctions` table exists.
    let hasJunctions: Bool
    /// Curvature only: the `segments.junction` column exists.
    let hasJunctionColumn: Bool
    /// Places only: the `places.name_fr` column exists.
    let hasFrenchNames: Bool

    /// Opens `url` and checks, in order: the file defines no view, the `metadata` table exists, it has exactly one
    /// row, its `layer` is `layer`, its `schema_version` is 1, every table and column this module reads exists, and the
    /// rows of the layer's main table have their `id` as key: they are read by it one at a time.
    /// Unknown tables and columns are ignored. The layer's rows are not read: a damaged table fails at the first
    /// query that reaches it, and counting them would read every page of the table.
    ///
    /// The pipeline writes no view. A view named like a table this module reads, or like an FTS5 shadow table, passes
    /// the column checks and then runs whatever query it holds, an endless one included, inside the first query; so
    /// any view rejects the file before the layer's tables are read.
    ///
    /// - Throws: ``QueryError/cannotOpen(file:)``, ``QueryError/incompatibleFile(file:missing:)``,
    ///   ``QueryError/corruptData(file:detail:)``, ``QueryError/wrongLayer(file:expected:found:)``,
    ///   ``QueryError/unsupportedSchemaVersion(file:version:)`` or ``QueryError/unreadable(file:)``.
    static func open(_ url: URL, as layer: Layer, budget: ReadBudget = ReadBudget()) throws(QueryError) -> LayerFile {
        let connection = try Connection(url: url, budget: budget)
        let file = connection.fileName
        // SQLite loads a schema row as a view whenever its stored type, read as text up to the first NUL, is `view` in
        // any ASCII case (it refuses any other spelling of a view as a malformed schema), and LIKE reads it the same
        // way; `=`, `COLLATE NOCASE` and `lower()` miss a blob or a NUL. `pragma_table_list` would give the parsed type,
        // but it connects every virtual table first and FTS5 reads `_config` when it connects, so a view there would
        // run inside this check.
        let views = try connection.prepare("SELECT 1 FROM sqlite_schema WHERE type LIKE 'view' LIMIT 1")
        defer { views.reset() }
        guard try !views.step() else { throw .corruptData(file: file, detail: "the file defines a view") }
        try require("metadata", columns: metadataColumns, in: connection)
        let metadataRows = try count("metadata", in: connection)
        guard metadataRows == 1 else {
            throw .corruptData(file: file, detail: "metadata has \(metadataRows) rows, not 1")
        }
        let metadata = try connection.prepare("SELECT layer, schema_version, region FROM metadata")
        defer { metadata.reset() }
        guard try metadata.step(), let found = metadata.text(at: 0), !metadata.isNull(at: 1),
              let region = metadata.text(at: 2) else {
            throw .corruptData(file: file, detail: "metadata has a NULL layer, schema_version or region")
        }
        guard found == layer.rawValue else {
            throw .wrongLayer(file: file, expected: layer.rawValue, found: found)
        }
        let version = metadata.int64(at: 1)
        guard version == 1 else {
            throw .unsupportedSchemaVersion(file: file, version: Int(clamping: version))
        }
        for (table, columns) in layer.requiredTables {
            try require(table, columns: columns, in: connection)
        }
        if let table = layer.requiredTables.first?.table, try !connection.hasIDKey(table) {
            throw .corruptData(file: file, detail: "\(table).id is not the table's integer key")
        }
        var hasJunctions = false
        var hasJunctionColumn = false
        if layer == .curvature {
            let junctions = try connection.columns(of: "junctions")
            hasJunctions = !junctions.isEmpty
            if hasJunctions, let column = junctionColumns.first(where: { !junctions.contains($0) }) {
                throw .incompatibleFile(file: file, missing: "junctions.\(column)")
            }
            hasJunctionColumn = try connection.columns(of: "segments").contains("junction")
        }
        var hasFrenchNames = false
        if layer == .places {
            hasFrenchNames = try connection.columns(of: "places").contains("name_fr")
        }
        return LayerFile(connection: connection, fileName: file, region: region, hasJunctions: hasJunctions,
                         hasJunctionColumn: hasJunctionColumn, hasFrenchNames: hasFrenchNames)
    }

    /// Counts `amount` units of the reader's ``ReadBudget`` for something found in this file.
    ///
    /// - Throws: ``QueryError/overBudget(file:)`` when the call is over its limit.
    func spend(_ amount: Int) throws(QueryError) {
        connection.budget.count(amount)
        guard !connection.budget.isExceeded else { throw .overBudget(file: fileName) }
    }

    /// `metadata.data_date`, the day the file was built from its sources (`YYYY-MM-DD`). Opening a file doesn't ask for
    /// it, because most queries don't.
    ///
    /// - Throws: ``QueryError/incompatibleFile(file:missing:)`` for a file without the column, and
    ///   ``QueryError/corruptData(file:detail:)`` for one without a value in it.
    func dataDate() throws(QueryError) -> String {
        try Self.require("metadata", columns: ["data_date"], in: connection)
        let statement = try connection.prepare("SELECT data_date FROM metadata")
        defer { statement.reset() }
        guard try statement.step(), let date = statement.text(at: 0) else {
            throw .corruptData(file: fileName, detail: "metadata has a NULL data_date")
        }
        return date
    }

    /// Opens every file or none. Each rejection is logged with the file name and the error case before it is thrown;
    /// each file is logged once the whole set has opened. Values read from the file (a `layer` or `region` in an
    /// error, the region opened) are logged private: the file is untrusted, so they are not a package-defined domain.
    ///
    /// The files share a ``ReadBudget`` of `limit` units, which each file is opened with anew.
    ///
    /// - Throws: what ``open(_:as:budget:)`` throws, and ``QueryError/duplicateRegion(_:)`` when two files hold one
    ///   region.
    static func openAll(
        _ urls: [URL], as layer: Layer, limit: Int = ReadBudget.call
    ) throws(QueryError) -> [LayerFile] {
        let budget = ReadBudget(limit: limit)
        let interval = signposter.beginInterval(
            "open", id: signposter.makeSignpostID(), "\(urls.count, privacy: .public) files")
        defer { signposter.endInterval("open", interval) }
        var files: [LayerFile] = []
        var regions: Set<String> = []
        for url in urls {
            let name = url.lastPathComponent
            let file: LayerFile
            do throws(QueryError) {
                budget.restart()
                file = try open(url, as: layer, budget: budget)
            } catch {
                logger.error("\(layer.rawValue, privacy: .public) file \(name, privacy: .public) rejected: \(caseName(of: error), privacy: .public), \(String(describing: error), privacy: .private)")
                throw error
            }
            guard regions.insert(file.region).inserted else {
                let error = QueryError.duplicateRegion(file.region)
                logger.error("\(layer.rawValue, privacy: .public) file \(name, privacy: .public) rejected: \(caseName(of: error), privacy: .public), \(String(describing: error), privacy: .private)")
                throw error
            }
            files.append(file)
        }
        for file in files {
            logger.info("\(layer.rawValue, privacy: .public) file \(file.fileName, privacy: .public) opened: region \(file.region, privacy: .private)")
        }
        return files
    }

    /// The case of `error` without its values, the part of a rejection a log may show publicly.
    private static func caseName(of error: QueryError) -> String {
        switch error {
        case .cannotOpen: "cannotOpen"
        case .wrongLayer: "wrongLayer"
        case .unsupportedSchemaVersion: "unsupportedSchemaVersion"
        case .incompatibleFile: "incompatibleFile"
        case .duplicateRegion: "duplicateRegion"
        case .corruptData: "corruptData"
        case .unreadable: "unreadable"
        case .invalidInput: "invalidInput"
        case .unknownSegment: "unknownSegment"
        case .cancelled: "cancelled"
        }
    }

    /// Throws ``QueryError/incompatibleFile(file:missing:)`` naming the table, or `table.column`, that is missing.
    private static func require(_ table: String, columns: [String], in connection: Connection) throws(QueryError) {
        let present = try connection.columns(of: table)
        guard !present.isEmpty else { throw .incompatibleFile(file: connection.fileName, missing: table) }
        if let column = columns.first(where: { !present.contains($0) }) {
            throw .incompatibleFile(file: connection.fileName, missing: "\(table).\(column)")
        }
    }

    /// The rows of `table`, one of this module's own table names.
    private static func count(_ table: String, in connection: Connection) throws(QueryError) -> Int {
        let statement = try connection.prepare("SELECT count(*) FROM \"\(table)\"")
        defer { statement.reset() }
        guard try statement.step() else {
            throw .corruptData(file: connection.fileName, detail: "count(*) of \(table) returned no row")
        }
        return Int(clamping: statement.int64(at: 0))
    }
}

extension [LayerFile] {
    /// What the current call has read, of all files of the reader together; nil without files, which read nothing.
    var budget: ReadBudget? { first?.connection.budget }
}
