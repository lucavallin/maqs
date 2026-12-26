import CoreLocation
import Foundation

/// Peaks, passes, huts and villages from the installed places files: what lies in a bearing cone or an area.
///
/// Several files are read together (Triveneto and Veneto may both be installed); a place found in more than one
/// comes back once, from the first file in the order given. With no files every query answers empty.
public actor Places {
    private var files: [LayerFile]

    /// Opens every file or none.
    ///
    /// It opens and checks the files synchronously, on the caller's thread. On the main actor, pass `[]` and then
    /// `await` ``setFiles(_:)`` with the files, which opens them on the reader.
    ///
    /// - Throws: ``QueryError`` naming the first file that cannot be opened, is not a places file, is damaged, or
    ///   repeats another file's region.
    public init(files: [URL]) throws(QueryError) {
        try self.init(files: files, limit: ReadBudget.call)
    }

    /// ``init(files:)`` with another limit for each call's ``ReadBudget``, for tests.
    init(files: [URL], limit: Int) throws(QueryError) {
        self.files = try LayerFile.openAll(files, as: .places, limit: limit)
    }

    /// Replaces the files this reader answers from, opening every one or none: when one fails the previous files
    /// stay in place.
    ///
    /// Call it after `MaqsCore` installs, updates or removes a pack. Apple's SQLite cannot read an open file after
    /// it is deleted or renamed over, so until you call it, queries on a replaced file may throw
    /// ``QueryError/unreadable(file:)``.
    ///
    /// - Throws: what ``init(files:)`` throws.
    public func setFiles(_ urls: [URL]) throws(QueryError) {
        files = try LayerFile.openAll(urls, as: .places)
    }

    /// The places inside `cone`, nearest first.
    ///
    /// A place counts when its great-circle distance from the origin is at most the cone's `maxDistance` and its
    /// bearing is within `halfAngle` of the cone's, both limits inclusive. A place less than 1 m from the origin has
    /// no direction and is left out. With `limit`, the places with the highest `rank_score` (ties by lower
    /// `featureID`) are kept, then sorted nearest first. To check what a place can see, build a line-of-sight
    /// target from ``Place/coordinate`` and ``Place/elevation``.
    ///
    /// - Parameters:
    ///   - cone: Where to look.
    ///   - kinds: Only these kinds; nil for all, an empty set finds nothing.
    ///   - limit: At least 1; nil returns every place within the cone's `maxDistance` (at most 500 km), which for a
    ///     full circle can be every place in the open files.
    /// - Returns: The places in the cone with their distance, bearing and offset from the cone's bearing, nearest
    ///   first.
    /// - Throws: ``QueryError/invalidInput(_:)`` for a limit under 1, before any file is read;
    ///   ``QueryError/unreadable(file:)`` when SQLite cannot read a file and ``QueryError/corruptData(file:detail:)``
    ///   when it finds one damaged.
    public func places(in cone: BearingCone, kinds: Set<PlaceKind>? = nil, limit: Int? = nil) throws(QueryError) -> [PlaceInCone] {
        if let limit, limit < 1 { throw .invalidInput("limit must be at least 1") }
        if kinds?.isEmpty == true { return [] }
        let box = QueryArea(circleAround: cone.origin, radius: cone.maxDistance)
        var found: [(result: PlaceInCone, fileIndex: Int)] = []
        var seen: Set<PlaceID> = []
        var rows = 0
        let interval = signposter.beginInterval(
            "cone", id: signposter.makeSignpostID(), "\(self.files.count, privacy: .public) files")
        defer {
            signposter.endInterval(
                "cone", interval, "\(rows, privacy: .public) rows, \(found.count, privacy: .public) found")
        }
        for (index, file) in files.enumerated() {
            file.connection.budget.restart()
            let statement = try file.connection.prepare(Self.boxSQL(Self.columns(of: file), kinds: kinds))
            defer { statement.reset() }
            try Self.bind(box, kinds: kinds, to: statement)
            while try statement.step() {
                rows += 1
                // Most rows of the box lie outside a narrow cone: test the point before reading the names.
                let coordinate = CLLocationCoordinate2D(
                    latitude: statement.double(at: 12), longitude: statement.double(at: 11))
                guard let sight = Self.sight(of: coordinate, in: cone) else { continue }
                let place = Self.place(statement, region: file.region)
                // The pipeline writes a place once per file; only a second file repeats one, and hashing every id of
                // a 30,000-place cone costs about 7 ms in a debug build.
                if files.count > 1, !seen.insert(place.id).inserted { continue }
                found.append((PlaceInCone(place: place, distance: sight.distance, bearing: sight.bearing,
                                          offset: sight.offset), index))
            }
        }
        if let limit, found.count > limit {
            found.sort { a, b in
                if a.result.place.rankScore != b.result.place.rankScore { return a.result.place.rankScore > b.result.place.rankScore }
                return a.result.place.featureID < b.result.place.featureID
            }
            found.removeLast(found.count - limit)
        }
        // Sorted by plain-number keys, then mapped back: comparing whole results copies each place's strings and
        // names on every comparison, which dominated a 30,000-place cone.
        let keys = found.enumerated().map { position, entry in
            (distance: entry.result.distance, fileIndex: entry.fileIndex, featureID: entry.result.place.featureID,
             position: position)
        }.sorted { a, b in
            if a.distance != b.distance { return a.distance < b.distance }
            if a.fileIndex != b.fileIndex { return a.fileIndex < b.fileIndex }
            return a.featureID < b.featureID
        }
        return keys.map { found[$0.position].result }
    }

    /// The places whose point lies in `area` (edges included), highest `rank_score` first.
    ///
    /// - Parameters:
    ///   - area: The box to look in.
    ///   - kinds: Only these kinds; nil for all, an empty set finds nothing.
    ///   - limit: 1...5000.
    /// - Returns: At most `limit` places, highest `rank_score` first.
    /// - Throws: ``QueryError/invalidInput(_:)`` for a limit out of range, before any file is read;
    ///   ``QueryError/unreadable(file:)`` when SQLite cannot read a file and ``QueryError/corruptData(file:detail:)``
    ///   when it finds one damaged.
    public func places(in area: QueryArea, kinds: Set<PlaceKind>? = nil, limit: Int = 500) throws(QueryError) -> [Place] {
        guard (1...5000).contains(limit) else { throw .invalidInput("limit must be within 1...5000") }
        if kinds?.isEmpty == true { return [] }
        var found: [(place: Place, fileIndex: Int)] = []
        var seen: Set<PlaceID> = []
        for (index, file) in files.enumerated() {
            file.connection.budget.restart()
            let statement = try file.connection.prepare(Self.boxSQL(Self.rankColumns, kinds: kinds))
            defer { statement.reset() }
            try Self.bind(area, kinds: kinds, to: statement)
            for row in try statement.highestRows(limit) {
                let place = try Self.place(row, in: file)
                if seen.insert(place.id).inserted { found.append((place, index)) }
            }
        }
        found.sort(by: Self.byRank)
        return found.prefix(limit).map(\.place)
    }

    /// The places whose name, in any of its languages, matches `text`, highest `rank_score` first.
    ///
    /// Each word of `text` must be a word of the name, the last only its beginning, so `col can` finds Col Canil and
    /// `drei zin` finds a place whose German name is Drei Zinnen. Case and accents are ignored (the index's `unicode61
    /// remove_diacritics 2` tokenizer), `ss` and `ß` find each other, and punctuation is never search syntax. Ties go to the lower `featureID`; a place in more than one
    /// file comes back once, from the first file in the order given.
    ///
    /// - Parameters:
    ///   - text: What the user typed; blank text finds nothing.
    ///   - kinds: Only these kinds; nil for all, an empty set finds nothing.
    ///   - limit: 1...500.
    /// - Returns: At most `limit` places, highest `rank_score` first; empty for blank text.
    /// - Throws: ``QueryError/invalidInput(_:)`` for a limit out of range, before any file is read, and for a `text`
    ///   longer than 16 MiB once quoted for full-text search; ``QueryError/unreadable(file:)`` when SQLite cannot
    ///   read a file and ``QueryError/corruptData(file:detail:)`` when it finds one damaged.
    public func search(_ text: String, kinds: Set<PlaceKind>? = nil, limit: Int = 50) throws(QueryError) -> [Place] {
        guard (1...500).contains(limit) else { throw .invalidInput("limit must be within 1...500") }
        let words = FullText.words(text)
        if words.isEmpty || kinds?.isEmpty == true { return [] }
        let expression = FullText.matchExpression(words)
        var found: [(place: Place, fileIndex: Int)] = []
        var seen: Set<PlaceID> = []
        for (index, file) in files.enumerated() {
            file.connection.budget.restart()
            let statement = try file.connection.prepare(Self.searchSQL(kinds: kinds))
            defer { statement.reset() }
            let rows: [Int64]
            do throws(QueryError) {
                try statement.bind(expression as String?, at: 1)
                for (offset, kind) in (kinds ?? []).enumerated() {
                    try statement.bind(kind.column as String?, at: 2 + Int32(offset))
                }
                rows = try statement.highestRows(limit)
            } catch {
                if FullText.rejected(statement) { continue }
                throw error
            }
            for row in rows {
                let place = try Self.place(row, in: file)
                if seen.insert(place.id).inserted { found.append((place, index)) }
            }
        }
        found.sort(by: Self.byRank)
        return found.prefix(limit).map(\.place)
    }

    /// The place with the stable key `id`, from the first file that holds it; nil when none does.
    ///
    /// - Throws: ``QueryError/invalidInput(_:)`` for an `osmType` longer than 16 MiB;
    ///   ``QueryError/unreadable(file:)`` when SQLite cannot read a file and ``QueryError/corruptData(file:detail:)``
    ///   when it finds one damaged.
    public func place(_ id: PlaceID) throws(QueryError) -> Place? {
        for file in files {
            file.connection.budget.restart()
            guard try Connection.canBeStored(id.osmType) else { continue }
            let statement = try file.connection.prepare(
                "SELECT \(Self.columns(of: file)) FROM places p WHERE p.osm_type = ?1 AND p.osm_id = ?2")
            defer { statement.reset() }
            try statement.bind(id.osmType as String?, at: 1)
            try statement.bind(id.osmID, at: 2)
            if try statement.step() { return Self.place(statement, region: file.region) }
        }
        return nil
    }

    /// The place with row id `featureID` in the file of `region`; nil when the region is not installed or has no
    /// such row.
    ///
    /// - Throws: ``QueryError/unreadable(file:)`` when SQLite cannot read the region's file and
    ///   ``QueryError/corruptData(file:detail:)`` when it finds the file damaged.
    public func place(region: String, featureID: Int64) throws(QueryError) -> Place? {
        guard let file = files.first(where: { $0.region == region }) else { return nil }
        files.budget?.restart()
        let statement = try file.connection.prepare(Self.rowSQL(file))
        defer { statement.reset() }
        try statement.bind(featureID, at: 1)
        return try statement.step() ? Self.place(statement, region: file.region) : nil
    }

    /// Highest `rank_score` first, then the earlier file, then the lower `featureID`.
    private static func byRank(_ a: (place: Place, fileIndex: Int), _ b: (place: Place, fileIndex: Int)) -> Bool {
        if a.place.rankScore != b.place.rankScore { return a.place.rankScore > b.place.rankScore }
        if a.fileIndex != b.fileIndex { return a.fileIndex < b.fileIndex }
        return a.place.featureID < b.place.featureID
    }

    // MARK: Cone geometry

    /// The least that counts as a direction: nearer than this the bearing is noise.
    private static let minimumDistance = 1.0
    /// Slack for the inclusive limits, far below anything a position can express (about a micrometre, and a
    /// nanodegree): a place put exactly on an edge is not lost to rounding in the haversine.
    private static let distanceTolerance = 1e-6
    private static let angleTolerance = 1e-9

    /// `coordinate` seen from the cone's origin (the values of a ``PlaceInCone``), or nil when it is outside the cone
    /// or too close to have a direction.
    private static func sight(of coordinate: CLLocationCoordinate2D, in cone: BearingCone)
        -> (distance: Double, bearing: Double, offset: Double)? {
        let distance = Geodesy.distance(cone.origin, coordinate)
        guard distance >= minimumDistance, distance <= cone.maxDistance + distanceTolerance else { return nil }
        let bearing = Geodesy.initialBearing(from: cone.origin, to: coordinate)
        var offset = (bearing - cone.bearing).truncatingRemainder(dividingBy: 360)
        if offset > 180 { offset -= 360 }
        if offset < -180 { offset += 360 }
        guard abs(offset) <= cone.halfAngle + angleTolerance else { return nil }
        return (distance, bearing, offset)
    }

    // MARK: SQL

    /// The columns of a place, in one order for every file; a file built before `name_fr` gives NULL for it.
    private static func columns(of file: LayerFile) -> String {
        """
        p.id, p.osm_type, p.osm_id, p.kind, p.name, p.name_it, p.name_de, p.name_fur, p.name_sl, p.ele, \
        p.wikidata, p.lon, p.lat, p.rank_score, \(file.hasFrenchNames ? "p.name_fr" : "NULL")
        """
    }

    /// What ``Statement/highestRows(_:)`` reads.
    private static let rankColumns = "p.id, p.rank_score"

    /// One place: parameter 1 is its row id.
    private static func rowSQL(_ file: LayerFile) -> String {
        "SELECT \(columns(of: file)) FROM places p WHERE p.id = ?1"
    }

    /// The R*Tree box query: parameters 1...4 are the box (``QueryArea/rtreeCondition``), the kinds are 5 onward.
    private static func boxSQL(_ columns: String, kinds: Set<PlaceKind>?) -> String {
        "SELECT \(columns) FROM places p JOIN places_rtree r ON r.id = p.id WHERE \(QueryArea.rtreeCondition)"
            + condition(on: kinds, from: 5)
    }

    /// The full-text query for ``rankColumns``: parameter 1 is the `MATCH` expression, the kinds are 2 onward.
    private static func searchSQL(kinds: Set<PlaceKind>?) -> String {
        "SELECT \(rankColumns) FROM places p JOIN places_fts ON places_fts.rowid = p.id WHERE places_fts MATCH ?1"
            + condition(on: kinds, from: 2)
    }

    /// The end of a query that leaves only `kinds`, whose parameters start at `first`; empty for all kinds.
    private static func condition(on kinds: Set<PlaceKind>?, from first: Int) -> String {
        guard let kinds else { return "" }
        return " AND p.kind IN (\((first..<first + kinds.count).map { "?\($0)" }.joined(separator: ", ")))"
    }

    /// Row `rowID` of `file`, which another query found.
    private static func place(_ rowID: Int64, in file: LayerFile) throws(QueryError) -> Place {
        let statement = try file.connection.prepare(rowSQL(file))
        defer { statement.reset() }
        try statement.bind(rowID, at: 1)
        guard try statement.step() else {
            throw .corruptData(file: file.fileName, detail: "place \(rowID) is gone")
        }
        return place(statement, region: file.region)
    }

    /// Binds the box to parameters 1...4 and the kinds from 5; a set iterates in one order, so the placeholders and
    /// the values agree.
    private static func bind(_ box: QueryArea, kinds: Set<PlaceKind>?, to statement: Statement) throws(QueryError) {
        try box.bind(to: statement)
        for (offset, kind) in (kinds ?? []).enumerated() {
            try statement.bind(kind.column as String?, at: 5 + Int32(offset))
        }
    }

    /// The place in the current row of a statement that selected the columns of ``columns(of:)``.
    private static func place(_ statement: Statement, region: String) -> Place {
        var names: [String: String] = [:]
        for (key, column) in [("it", 5), ("de", 6), ("fur", 7), ("sl", 8), ("fr", 14)] as [(String, Int32)] {
            if let value = statement.text(at: column) { names[key] = value }
        }
        return Place(
            id: PlaceID(osmType: statement.text(at: 1) ?? "", osmID: statement.int64(at: 2)),
            region: region, featureID: statement.int64(at: 0), kind: PlaceKind(column: statement.text(at: 3) ?? ""),
            name: statement.text(at: 4), localizedNames: names,
            elevation: statement.isNull(at: 9) ? nil : statement.double(at: 9), wikidata: statement.text(at: 10),
            coordinate: CLLocationCoordinate2D(latitude: statement.double(at: 12), longitude: statement.double(at: 11)),
            rankScore: statement.double(at: 13))
    }
}
