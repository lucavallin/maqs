import CoreLocation
import Foundation

/// The trails SQL and the decoding of a `trails` row, shared by search and lookup.
enum TrailRows {
    /// The columns of a ``TrailSummary``, in the order ``summary(_:region:)`` reads them (0...21).
    static let summaryColumns = """
        t.id, t.source, t.source_id, t.ref, t.ref_rei, t.name, t.difficulty, t.difficulty_scheme, t.difficulty_value, \
        t.network, t.operator, t.osmc_symbol, t.from_name, t.to_name, t.length_m, t.ascent_m, t.descent_m, \
        t.min_lon, t.min_lat, t.max_lon, t.max_lat, t.geometry_status
        """

    /// The columns a ``Trail`` adds to its summary (22...30).
    static let detailColumns = """
        t.roundtrip, t.survey_date, t.website, t.source_licence, t.source_date, t.osm_type, t.osm_id, t.secondary_of, \
        t.geometry
        """

    /// What ``Statement/highestRows(_:)`` reads. Parameters 1...4 are the box (``QueryArea/rtreeCondition``), 5 and 6
    /// the difficulty range (NULL for none).
    static let areaSQL = """
        SELECT t.id, t.length_m FROM trails t JOIN trails_rtree r ON r.id = t.id \
        WHERE \(QueryArea.rtreeCondition) \
        AND t.secondary_of IS NULL AND (?5 IS NULL OR t.difficulty BETWEEN ?5 AND ?6)
        """

    /// The row of the trail with key `id`, or nil when the file has none.
    static func row(of id: TrailID, in file: LayerFile) throws(QueryError) -> Int64? {
        guard try Connection.canBeStored(id.source), try Connection.canBeStored(id.sourceID) else { return nil }
        let statement = try file.connection.prepare("SELECT id FROM trails WHERE source = ?1 AND source_id = ?2")
        defer { statement.reset() }
        try statement.bind(id.source as String?, at: 1)
        try statement.bind(id.sourceID as String?, at: 2)
        return try statement.step() ? statement.int64(at: 0) : nil
    }

    /// The trail in row `rowID` with its path, or nil when the file has no such row.
    static func trail(atRow rowID: Int64, in file: LayerFile) throws(QueryError) -> Trail? {
        let statement = try file.connection.prepare(
            "SELECT \(summaryColumns), \(detailColumns) FROM trails t WHERE t.id = ?1",
            longest: Connection.maximumValueBytes)
        defer { statement.reset() }
        try statement.bind(rowID, at: 1)
        guard try statement.step() else { return nil }
        let summary = summary(statement, region: file.region)
        let geometry = statement.text(at: 30) ?? ""
        let secondaryRow = statement.isNull(at: 29) ? nil : statement.int64(at: 29)
        var secondaryOf: TrailID?
        if let secondaryRow { secondaryOf = try id(ofRow: secondaryRow, in: file) }
        return Trail(
            summary: summary,
            roundtrip: statement.isNull(at: 22) ? nil : statement.int64(at: 22) != 0,
            surveyDate: statement.text(at: 23), website: statement.text(at: 24),
            sourceLicence: statement.text(at: 25), sourceDate: statement.text(at: 26),
            osmType: statement.text(at: 27), osmID: statement.isNull(at: 28) ? nil : statement.int64(at: 28),
            secondaryOf: secondaryOf, path: try path(geometry, of: summary.featureID, in: file)
        )
    }

    /// The summary of row `rowID`, which another query found.
    static func summary(ofRow rowID: Int64, in file: LayerFile) throws(QueryError) -> TrailSummary {
        let statement = try file.connection.prepare("SELECT \(summaryColumns) FROM trails t WHERE t.id = ?1")
        defer { statement.reset() }
        try statement.bind(rowID, at: 1)
        guard try statement.step() else {
            throw .corruptData(file: file.fileName, detail: "trail \(rowID) vanished during a search")
        }
        return summary(statement, region: file.region)
    }

    /// The summary in the current row of a statement that selected ``summaryColumns`` first.
    static func summary(_ statement: Statement, region: String) -> TrailSummary {
        TrailSummary(
            id: id(in: statement, at: 1), region: region, featureID: statement.int64(at: 0),
            ref: statement.text(at: 3), refREI: statement.text(at: 4), name: statement.text(at: 5),
            from: statement.text(at: 12), to: statement.text(at: 13),
            difficulty: TrailDifficulty(
                grade: statement.isNull(at: 6) ? nil : Int(clamping: statement.int64(at: 6)),
                scheme: statement.text(at: 7), originalValue: statement.text(at: 8)),
            network: statement.text(at: 9), operator: statement.text(at: 10), osmcSymbol: statement.text(at: 11),
            length: statement.double(at: 14),
            ascent: statement.isNull(at: 15) ? nil : statement.double(at: 15),
            descent: statement.isNull(at: 16) ? nil : statement.double(at: 16),
            area: area(in: statement, from: 17), geometryStatus: GeometryStatus(statement.text(at: 21) ?? ""))
    }

    /// The `source` and `source_id` columns at `column` and the next as a key.
    static func id(in statement: Statement, at column: Int32) -> TrailID {
        TrailID(source: statement.text(at: column) ?? "", sourceID: statement.text(at: column + 1) ?? "")
    }

    /// The `min_lon`, `min_lat`, `max_lon` and `max_lat` columns from `column` on as a box; nil when one is NULL or
    /// not finite.
    static func area(in statement: Statement, from column: Int32) -> QueryArea? {
        let columns = column...column + 3
        guard columns.allSatisfy({ !statement.isNull(at: $0) }) else { return nil }
        let bounds = columns.map { statement.double(at: $0) }
        guard bounds.allSatisfy(\.isFinite) else { return nil }
        return QueryArea(stored: bounds[0], bounds[1], bounds[2], bounds[3])
    }

    /// A difficulty filter must lie within the grades 1...6.
    static func check(_ difficulty: ClosedRange<Int>?) throws(QueryError) {
        if let difficulty, difficulty.lowerBound < 1 || difficulty.upperBound > 6 {
            throw .invalidInput("difficulty must lie within 1...6")
        }
    }

    /// The key of row `rowID`, or nil when the file has no such row.
    private static func id(ofRow rowID: Int64, in file: LayerFile) throws(QueryError) -> TrailID? {
        let statement = try file.connection.prepare("SELECT source, source_id FROM trails WHERE id = ?1")
        defer { statement.reset() }
        try statement.bind(rowID, at: 1)
        guard try statement.step() else { return nil }
        return id(in: statement, at: 0)
    }

    private static func path(_ geometry: String, of rowID: Int64, in file: LayerFile) throws(QueryError) -> [[CLLocationCoordinate2D]] {
        try file.spend(Polyline6.decodedSize(geometry))
        do throws(PolylineError) {
            return try Polyline6.decodeLegs(geometry)
        } catch {
            throw .corruptData(file: file.fileName, detail: "the path of trail \(rowID) is not a valid polyline")
        }
    }
}
