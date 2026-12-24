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
    /// Parameters 1...4 are the box (``QueryArea/rtreeCondition``); column 10 is the row id.
    static let boxSQL = """
        SELECT \(columns), a.id FROM areas a JOIN areas_rtree r ON r.id = a.id WHERE \(QueryArea.rtreeCondition)
        """
    /// Parameter 1 is the `MATCH` expression.
    static let searchSQL = """
        SELECT \(columns) FROM areas a JOIN areas_fts ON areas_fts.rowid = a.id WHERE areas_fts MATCH ?1
        """
    /// Parameter 1 is the relation id.
    static let roadLengthsSQL = "SELECT highway, length_m FROM area_roads WHERE area_relation_id = ?1"
    /// Parameter 1 is the relation id.
    static let parentSQL = "SELECT level, parent_relation_id FROM areas WHERE osm_relation_id = ?1"
    /// Parameter 1 is the way id. Pieces of one way don't overlap, and come in any order.
    static let piecesSQL = "SELECT from_m, to_m, area_relation_id, highway FROM road_pieces WHERE osm_way_id = ?1"

    /// Parameter 1 is the relation id; column 0 is the outline.
    static func outlineSQL(simplified: Bool) -> String {
        "SELECT \(simplified ? "outline_simple" : "outline") FROM areas WHERE osm_relation_id = ?1"
    }

    /// The polygons of the full outline of area `id`, which is row `rowID` of `file`.
    static func polygons(
        ofRow rowID: Int64, of id: Area.ID, in file: LayerFile
    ) throws(QueryError) -> [[[CLLocationCoordinate2D]]] {
        let statement = try file.connection.prepare(
            "SELECT outline FROM areas WHERE id = ?1", longest: Connection.maximumValueBytes)
        defer { statement.reset() }
        try statement.bind(rowID, at: 1)
        return try polygons(try statement.step() ? statement.text(at: 0) ?? "" : "", of: id, in: file)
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
        let level = try level(statement, at: 1, of: id, in: file)
        var names: [String: String] = [:]
        for (key, column) in [("it", 3), ("de", 4), ("fr", 5), ("fur", 6), ("sl", 7), ("en", 8)] as [(String, Int32)] {
            if let value = statement.text(at: column) { names[key] = value }
        }
        return Area(
            id: id, level: level, name: statement.text(at: 2) ?? "", localizedNames: names,
            parent: statement.isNull(at: 9) ? nil : statement.int64(at: 9))
    }

    /// The level of area `id` in `column` of the current row.
    static func level(
        _ statement: Statement, at column: Int32, of id: Area.ID, in file: LayerFile
    ) throws(QueryError) -> Area.Level {
        guard let level = Area.Level(rawValue: statement.text(at: column) ?? "") else {
            throw .corruptData(file: file.fileName, detail: "area \(id) has no known level")
        }
        return level
    }

    /// The polygons of a stored outline: `,` between polygons, `;` between the rings of one (neither is in the
    /// polyline alphabet). An outline without a polygon, or with a ring that is not closed, is damaged like one that
    /// cannot be decoded: a point test on it would give a wrong answer, not an error. It reads ring by ring and stops at
    /// the first damaged one, an empty one included, so 16 MiB of separators cost nothing.
    static func polygons(
        _ outline: String, of id: Area.ID, in file: LayerFile
    ) throws(QueryError) -> [[[CLLocationCoordinate2D]]] {
        try file.spend(Polyline6.decodedSize(outline))
        var polygons: [[[CLLocationCoordinate2D]]] = [[]]
        let bytes = outline.utf8
        var start = bytes.startIndex
        while true {
            let end = bytes[start...].firstIndex { $0 == UInt8(ascii: ",") || $0 == UInt8(ascii: ";") } ?? bytes.endIndex
            let ring: [CLLocationCoordinate2D]
            do throws(PolylineError) {
                ring = try Polyline6.decode(outline[start..<end])
            } catch {
                throw .corruptData(file: file.fileName, detail: "the outline of area \(id) is not a valid polyline")
            }
            guard isClosed(ring) else {
                throw .corruptData(file: file.fileName, detail: "the outline of area \(id) has a ring that is not closed")
            }
            polygons[polygons.count - 1].append(ring)
            guard end < bytes.endIndex else { return polygons }
            if bytes[end] == UInt8(ascii: ",") { polygons.append([]) }
            start = bytes.index(after: end)
        }
    }

    /// Whether the last point repeats the first, with at least two others between them.
    private static func isClosed(_ ring: [CLLocationCoordinate2D]) -> Bool {
        guard ring.count >= 4, let first = ring.first, let last = ring.last else { return false }
        return first.latitude == last.latitude && first.longitude == last.longitude
    }

    // MARK: Order

    /// Whether a name of `area`, in any of its languages, is `folded` (``FullText/folded(_:)``).
    static func isNamed(_ folded: String, _ area: Area) -> Bool {
        FullText.folded(area.name) == folded || area.localizedNames.values.contains { FullText.folded($0) == folded }
    }

    /// Region, district, municipality, then by name in Unicode order, then by relation id.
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

    /// 0 for the largest level.
    static func depth(_ level: Area.Level) -> Int {
        switch level {
        case .region: 0
        case .district: 1
        case .municipality: 2
        }
    }
}
