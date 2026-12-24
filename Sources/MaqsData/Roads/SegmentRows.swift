import CoreLocation

/// The segments SQL and the decoding of a `segments` row, shared by ``Roads`` and the lookahead walk.
enum SegmentRows {
    /// One `segments` row before its corners are read.
    struct Row {
        var rowID: Int64
        var wayID: Int64
        var name: String?
        var ref: String?
        var highway: String
        var surface: String?
        var junction: String?
        var maxspeed: String?
        var oneway: OneWay
        var length: Double
        var score: Double
        var startNode: Int64
        var endNode: Int64
        var encodedGeometry: String
    }

    /// What a junction asks of a `segments` row.
    struct Ends {
        static let columns = "s.id, s.osm_way_id, s.length_m, s.start_node, s.end_node"

        let rowID: Int64
        let wayID: Int64
        let length: Double
        let startNode: Int64
        let endNode: Int64

        /// The current row of a statement that selected ``columns`` first.
        init(_ statement: Statement) {
            rowID = statement.int64(at: 0)
            wayID = statement.int64(at: 1)
            length = statement.double(at: 2)
            startNode = statement.int64(at: 3)
            endNode = statement.int64(at: 4)
        }
    }

    /// A segment with the file and row it was read from, so the lookahead can read the row's other tables.
    ///
    /// A class, because a walk holds each road several times: in what it has read, and once for each way along it.
    final class StoredSegment {
        let segment: RoadSegment
        let rowID: Int64
        let file: LayerFile
        /// The place of ``file`` among the reader's files.
        let fileIndex: Int
        /// The tags the fork rule compares, once it has asked for them. The matcher, which keeps segments, never does.
        private var forkTags: ForkTags?

        init(segment: RoadSegment, rowID: Int64, file: LayerFile, fileIndex: Int) {
            self.segment = segment
            self.rowID = rowID
            self.file = file
            self.fileIndex = fileIndex
        }

        /// The segment's tags as the fork rule compares them. A walk asks for them again on every stretch, so they are
        /// normalised, and counted, once.
        func tagsForForks() throws(QueryError) -> ForkTags {
            if let forkTags { return forkTags }
            let length = [segment.ref, segment.name, segment.highway].reduce(0) { $0 + ($1?.utf8.count ?? 0) }
            try file.spend(length * ReadBudget.normalisedCharacter)
            let tags = ForkTags(segment)
            forkTags = tags
            return tags
        }
    }

    /// The segment of way `id` from the first file that holds it, with where it is stored; nil when none does.
    ///
    /// `osm_way_id` has no index, so this reads every row of a file. That is no more than the file's own size, and with
    /// many regions installed a user's few roads that are gone would use up a step's budget. So each file's scan has a
    /// budget of its own.
    static func lookUp(_ id: RoadSegment.ID, in files: [LayerFile]) throws(QueryError) -> StoredSegment? {
        for (index, file) in files.enumerated() {
            let found = try file.connection.budget.apart { () throws(QueryError) -> Int64? in
                let scan = try file.connection.prepare(
                    "SELECT id FROM segments WHERE osm_way_id = ?1 ORDER BY id LIMIT 1")
                defer { scan.reset() }
                try scan.bind(id, at: 1)
                return try scan.step() ? scan.int64(at: 0) : nil
            }
            if let found { return try stored(found, ofFile: index, in: files) }
        }
        return nil
    }

    /// The stored segment a caller's `segment` stands for, found through the R*Tree on the bounds of its geometry and
    /// filtered by way id, which beats the full scan of ``lookUp(_:in:)`` on a large file (`osm_way_id` has no index
    /// and the files are immutable). The first file with a hit wins. When no file answers the probe, for example
    /// for a segment read before `Roads.setFiles(_:)` replaced its file with one that draws the way elsewhere, it
    /// falls back to the scan.
    static func start(of segment: RoadSegment, in files: [LayerFile]) throws(QueryError) -> StoredSegment? {
        if let first = segment.geometry.first {
            var minLon = first.longitude, maxLon = first.longitude
            var minLat = first.latitude, maxLat = first.latitude
            for point in segment.geometry {
                minLon = min(minLon, point.longitude)
                maxLon = max(maxLon, point.longitude)
                minLat = min(minLat, point.latitude)
                maxLat = max(maxLat, point.latitude)
            }
            let margin = QueryArea.rtreeMargin
            let box = QueryArea(stored: minLon - margin, minLat - margin, maxLon + margin, maxLat + margin)
            for (index, file) in files.enumerated() {
                guard let found = try rows(in: box, of: file).first(where: { $0.way == segment.id }) else { continue }
                return try stored(found.row, ofFile: index, in: files)
            }
        }
        return try lookUp(segment.id, in: files)
    }

    /// The rows whose box meets `box`, in the order of their ids, each with its way id.
    static func rows(in box: QueryArea, of file: LayerFile) throws(QueryError) -> [(row: Int64, way: Int64)] {
        let statement = try file.connection.prepare("SELECT s.id, s.osm_way_id FROM segments s "
            + "JOIN segments_rtree r ON r.id = s.id WHERE \(QueryArea.rtreeCondition)")
        defer { statement.reset() }
        try box.bind(to: statement)
        var rows: [(row: Int64, way: Int64)] = []
        while try statement.step() { rows.append((statement.int64(at: 0), statement.int64(at: 1))) }
        return rows.sorted { $0.row < $1.row }
    }

    /// Row `rowID` of file `index`, with its geometry decoded and its corners read.
    static func stored(
        _ rowID: Int64, ofFile index: Int, in files: [LayerFile]
    ) throws(QueryError) -> StoredSegment {
        let file = files[index]
        let row = try row(rowID, in: file)
        return StoredSegment(
            segment: try segment(row, geometry: decode(row, in: file), in: file), rowID: rowID, file: file,
            fileIndex: index)
    }

    /// Row `rowID`, which another query found. A query for many rows asks for their ids only, so that no text is read
    /// before the ones of the row before it are counted.
    static func row(_ rowID: Int64, in file: LayerFile) throws(QueryError) -> Row {
        // `junction` is NULL in a file without the column.
        let statement = try file.connection.prepare(
            "SELECT id, osm_way_id, name, ref, highway, surface, \(file.hasJunctionColumn ? "junction" : "NULL"), "
                + "maxspeed, oneway, length_m, score, start_node, end_node, geometry FROM segments WHERE id = ?1",
            longest: Connection.maximumValueBytes)
        defer { statement.reset() }
        try statement.bind(rowID, at: 1)
        guard try statement.step() else {
            throw .corruptData(file: file.fileName, detail: "segment \(rowID) is gone")
        }
        let highway = statement.text(at: 4) ?? ""
        let junction = statement.text(at: 6)
        return Row(
            rowID: statement.int64(at: 0), wayID: statement.int64(at: 1), name: statement.text(at: 2),
            ref: statement.text(at: 3), highway: highway, surface: statement.text(at: 5), junction: junction,
            maxspeed: statement.text(at: 7),
            oneway: effectiveOneWay(column: statement.int64(at: 8), junction: junction, highway: highway),
            length: statement.double(at: 9), score: statement.double(at: 10),
            startNode: statement.int64(at: 11), endNode: statement.int64(at: 12),
            encodedGeometry: statement.text(at: 13) ?? "")
    }

    /// The `oneway` column when it is set (1 forward, -1 backward), otherwise forward for roundabouts and motorways.
    static func effectiveOneWay(column: Int64, junction: String?, highway: String) -> OneWay {
        if column == 1 { return .forward }
        if column == -1 { return .backward }
        return junction == "roundabout" || highway == "motorway" ? .forward : .none
    }

    static func decode(_ row: Row, in file: LayerFile) throws(QueryError) -> [CLLocationCoordinate2D] {
        // Three times, for the distances along the line that every use of it works out.
        try file.spend(3 * Polyline6.decodedSize(row.encodedGeometry))
        do throws(PolylineError) {
            return try Polyline6.decode(row.encodedGeometry[...])
        } catch {
            throw .corruptData(file: file.fileName, detail: "the geometry of segment \(row.rowID) is not a valid polyline")
        }
    }

    /// The public segment of `row`, with its corners read by `segment_id` in ordinal order.
    static func segment(_ row: Row, geometry: [CLLocationCoordinate2D], in file: LayerFile) throws(QueryError) -> RoadSegment {
        try file.spend(ReadBudget.road)
        return RoadSegment(
            id: row.wayID, name: row.name, ref: row.ref, highway: row.highway, surface: row.surface,
            junction: row.junction, maxspeed: row.maxspeed, oneway: row.oneway, length: row.length, score: row.score,
            startNode: row.startNode, endNode: row.endNode, geometry: geometry,
            corners: try corners(ofRow: row.rowID, in: file))
    }

    private static func corners(ofRow rowID: Int64, in file: LayerFile) throws(QueryError) -> [Corner] {
        let statement = try file.connection.prepare(
            "SELECT ordinal, apex_lon, apex_lat, min_radius_m, direction, entry_m, apex_m, exit_m "
                + "FROM corners WHERE segment_id = ?1")
        defer { statement.reset() }
        try statement.bind(rowID, at: 1)
        var corners: [Corner] = []
        while try statement.step() {
            guard let direction = statement.text(at: 4), let turn = Turn(rawValue: direction) else {
                throw .corruptData(file: file.fileName, detail: "a corner of segment \(rowID) has no left or right direction")
            }
            corners.append(Corner(
                ordinal: Int(clamping: statement.int64(at: 0)),
                apex: CLLocationCoordinate2D(latitude: statement.double(at: 2), longitude: statement.double(at: 1)),
                minRadius: statement.double(at: 3), turn: turn,
                entry: statement.double(at: 5), apexDistance: statement.double(at: 6), exit: statement.double(at: 7)))
        }
        return corners.sorted { $0.ordinal < $1.ordinal }
    }
}
