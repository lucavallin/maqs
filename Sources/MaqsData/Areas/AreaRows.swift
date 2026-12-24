import CoreLocation

/// The boundaries SQL and the decoding of an `areas` row. An error names an area by its OSM relation id.
enum AreaRows {
    /// The columns of an ``Area``, in the order ``area(_:in:)`` reads them (0...9).
    private static let columns = """
        a.osm_relation_id, a.level, a.name, a.name_it, a.name_de, a.name_fr, a.name_fur, a.name_sl, a.name_en, \
        a.parent_relation_id
        """

    /// Parameter 1 is the relation id.
    static let areaSQL = "SELECT \(columns) FROM areas a WHERE a.osm_relation_id = ?1"
    /// Parameter 1 is the parent's relation id.
    static let childrenSQL = "SELECT \(columns) FROM areas a WHERE a.parent_relation_id = ?1"
    /// Parameters 1...4 are the box (``QueryArea/rtreeCondition``), 5 the level.
    static let levelSQL = """
        SELECT \(columns) FROM areas a JOIN areas_rtree r ON r.id = a.id \
        WHERE \(QueryArea.rtreeCondition) AND a.level = ?5
        """
    /// Parameters 1...4 are the box (``QueryArea/rtreeCondition``); column 10 is the full outline.
    static let boxSQL = """
        SELECT \(columns), a.outline FROM areas a JOIN areas_rtree r ON r.id = a.id WHERE \(QueryArea.rtreeCondition)
        """
    /// Parameter 1 is the `MATCH` expression.
    static let searchSQL = """
        SELECT \(columns) FROM areas a JOIN areas_fts ON areas_fts.rowid = a.id WHERE areas_fts MATCH ?1
        """
    /// Parameter 1 is the relation id.
    static let roadLengthsSQL = "SELECT highway, length_m FROM area_roads WHERE area_relation_id = ?1"

    /// Parameter 1 is the relation id; column 0 is the outline.
    static func outlineSQL(simplified: Bool) -> String {
        "SELECT \(simplified ? "outline_simple" : "outline") FROM areas WHERE osm_relation_id = ?1"
    }

    /// Whether `file` holds area `id`.
    static func holds(_ id: Area.ID, in file: LayerFile) throws(QueryError) -> Bool {
        let statement = try file.connection.prepare("SELECT 1 FROM areas WHERE osm_relation_id = ?1")
        defer { statement.reset() }
        try statement.bind(id, at: 1)
        return try statement.step()
    }

    /// The area in the current row of a statement that selected ``columns`` first.
    static func area(_ statement: Statement, in file: LayerFile) throws(QueryError) -> Area {
        let id = statement.int64(at: 0)
        guard let level = Area.Level(rawValue: statement.text(at: 1) ?? "") else {
            throw .corruptData(file: file.fileName, detail: "area \(id) has no known level")
        }
        var names: [String: String] = [:]
        for (key, column) in [("it", 3), ("de", 4), ("fr", 5), ("fur", 6), ("sl", 7), ("en", 8)] as [(String, Int32)] {
            if let value = statement.text(at: column) { names[key] = value }
        }
        return Area(
            id: id, level: level, name: statement.text(at: 2) ?? "", localizedNames: names,
            parent: statement.isNull(at: 9) ? nil : statement.int64(at: 9))
    }

    /// The polygons of a stored outline: `,` between polygons, `;` between the rings of one (neither is in the
    /// polyline alphabet). An outline without a polygon, or with a ring that is not closed, is damaged like one that
    /// cannot be decoded: a point test on it would give a wrong answer, not an error.
    static func polygons(
        _ outline: String, of id: Area.ID, in file: LayerFile
    ) throws(QueryError) -> [[[CLLocationCoordinate2D]]] {
        var polygons: [[[CLLocationCoordinate2D]]] = []
        do throws(PolylineError) {
            for polygon in outline.split(separator: ",", omittingEmptySubsequences: false) {
                polygons.append(try Polyline6.decodeLegs(String(polygon)))
            }
        } catch {
            throw .corruptData(file: file.fileName, detail: "the outline of area \(id) is not a valid polyline")
        }
        guard polygons.allSatisfy({ !$0.isEmpty && $0.allSatisfy(isClosed) }) else {
            throw .corruptData(file: file.fileName, detail: "the outline of area \(id) has a ring that is not closed")
        }
        return polygons
    }

    /// Whether the last point repeats the first, with at least two others between them.
    private static func isClosed(_ ring: [CLLocationCoordinate2D]) -> Bool {
        guard ring.count >= 4, let first = ring.first, let last = ring.last else { return false }
        return first.latitude == last.latitude && first.longitude == last.longitude
    }

    // MARK: Order

    /// Region, district, municipality, then by name, then by relation id.
    static func largestFirst(_ a: Area, _ b: Area) -> Bool {
        if a.level != b.level { return depth(a.level) < depth(b.level) }
        if a.name != b.name { return a.name < b.name }
        return a.id < b.id
    }

    /// Municipality, district, region, then by relation id.
    static func smallestFirst(_ a: Area, _ b: Area) -> Bool {
        if a.level != b.level { return depth(a.level) > depth(b.level) }
        return a.id < b.id
    }

    private static func depth(_ level: Area.Level) -> Int {
        switch level {
        case .region: 0
        case .district: 1
        case .municipality: 2
        }
    }
}
