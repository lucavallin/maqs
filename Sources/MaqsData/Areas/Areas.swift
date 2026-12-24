import CoreLocation
import Foundation

/// The administrative areas of the installed boundaries files: which ones a position is in, their outlines, and how
/// much road each has.
///
/// Several files are read together (Triveneto and Veneto may both be installed); an area found in more than one comes
/// back once, and everything about it from the first file in the order given that holds it. With no files every query
/// answers empty.
///
/// Areas form a tree: a municipality's ``Area/parent`` is its district, or its region where there is no district. An
/// area whose file holds nothing larger has no parent, so there can be several roots, at any level.
public actor Areas {
    private(set) var files: [LayerFile]

    /// Opens every file or none.
    ///
    /// It opens and checks the files synchronously, on the caller's thread. On the main actor, pass `[]` and then
    /// `await` ``setFiles(_:)`` with the files, which opens them on the reader.
    ///
    /// - Throws: ``QueryError`` naming the first file that cannot be opened, is not a boundaries file, is damaged, or
    ///   repeats another file's region.
    public init(files: [URL]) throws(QueryError) {
        try self.init(files: files, limit: ReadBudget.call)
    }

    /// ``init(files:)`` with another limit for each call's ``ReadBudget``, for tests.
    init(files: [URL], limit: Int) throws(QueryError) {
        self.files = try LayerFile.openAll(files, as: .boundaries, limit: limit)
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
        files = try LayerFile.openAll(urls, as: .boundaries)
    }

    /// The areas `position` is in, smallest first: its municipality, its district, its region.
    ///
    /// The test uses the full outlines, with the position rounded to their six decimals (about 0.1 m). A position on
    /// the border between two municipalities is in one of them, the one to the east, or to the north where the border
    /// runs east to west; the same holds for districts and for regions. That is so across files too, when they are
    /// built from the same OpenStreetMap data.
    ///
    /// Outside the installed regions the answer is empty, and off the shore usually too. Lagoons count as land, though,
    /// and sea that no coastline in the area touches is still part of it (`docs/data-format.md`, Boundaries).
    ///
    /// Levels can be missing, and two areas of one level can overlap where OpenStreetMap's do, as two Swiss districts
    /// do. Areas of one level come in the order of their ids, so the order never depends on that of the files.
    ///
    /// Within about 5 m of a border this can name another municipality than the one the file counts a road in: a road
    /// drawn along a border stays in the area it comes from (`road_pieces` in the data format).
    ///
    /// - Parameter position: A real position; the no-fix value and non-finite values are rejected.
    /// - Returns: The areas, municipalities first and regions last.
    /// - Throws: ``QueryError/invalidInput(_:)`` for a position that is not real, before any file is read;
    ///   ``QueryError/corruptData(file:detail:)`` for an outline near the position that cannot be decoded, a stored
    ///   value longer than 16 MiB or a file SQLite finds damaged; ``QueryError/unreadable(file:)`` when SQLite cannot
    ///   read a file.
    public func areas(containing position: CLLocationCoordinate2D) throws(QueryError) -> [Area] {
        guard Geodesy.isValid(position) else { throw .invalidInput("position must be a real coordinate") }
        let margin = QueryArea.rtreeMargin
        let box = QueryArea(stored: position.longitude - margin, position.latitude - margin,
                            position.longitude + margin, position.latitude + margin)
        var found: [Area] = []
        for (index, file) in files.enumerated() {
            file.connection.budget.restart()
            let statement = try file.connection.prepare(AreaRows.boxSQL)
            defer { statement.reset() }
            try box.bind(to: statement)
            while try statement.step() {
                let area = try AreaRows.area(statement, in: file)
                guard try isFirst(index, toHold: area.id) else { continue }
                let polygons = try AreaRows.polygons(ofRow: statement.int64(at: 10), of: area.id, in: file)
                if PolygonContains.contains(position, in: polygons) { found.append(area) }
            }
        }
        return found.sorted(by: AreaRows.smallestFirst)
    }

    /// The area with the OSM relation id `id`, from the first file that holds it; nil when none does.
    ///
    /// - Throws: ``QueryError/unreadable(file:)`` when SQLite cannot read a file and
    ///   ``QueryError/corruptData(file:detail:)`` when it finds one damaged.
    public func area(_ id: Area.ID) throws(QueryError) -> Area? {
        for file in files {
            file.connection.budget.restart()
            let statement = try file.connection.prepare(AreaRows.areaSQL)
            defer { statement.reset() }
            try statement.bind(id, at: 1)
            if try statement.step() { return try AreaRows.area(statement, in: file) }
        }
        return nil
    }

    /// The areas whose ``Area/parent`` is `id`, larger levels first, then by name in Unicode order: sort them again for
    /// display (``search(_:limit:)``).
    ///
    /// These are the areas one step down the tree. A region's children are its districts and the municipalities that
    /// have no district.
    ///
    /// - Returns: The children; empty for an area without any, and for an id in none of the open files.
    /// - Throws: ``QueryError/unreadable(file:)`` when SQLite cannot read a file and
    ///   ``QueryError/corruptData(file:detail:)`` when it finds one damaged.
    public func children(of id: Area.ID) throws(QueryError) -> [Area] {
        try areas(AreaRows.childrenSQL) { statement throws(QueryError) in
            try statement.bind(id, at: 1)
        }
    }

    /// The areas of `level` whose bounding box meets `box`, by name in Unicode order: sort them again for display
    /// (``search(_:limit:)``).
    ///
    /// An area whose bounding box meets `box` may itself lie just outside it.
    ///
    /// - Returns: Every such area: at most all of the level in the open files, a few thousand municipalities for a
    ///   large region.
    /// - Throws: ``QueryError/unreadable(file:)`` when SQLite cannot read a file and
    ///   ``QueryError/corruptData(file:detail:)`` when it finds one damaged.
    public func areas(level: Area.Level, in box: QueryArea) throws(QueryError) -> [Area] {
        try areas(AreaRows.levelSQL) { statement throws(QueryError) in
            try box.bind(to: statement)
            try statement.bind(level.rawValue as String?, at: 5)
        }
    }

    /// The areas whose name, in any of its languages, matches `text`: those named exactly so first, then the others,
    /// each with larger levels first, then by name.
    ///
    /// Each word of `text` must be a word of the name, the last only its beginning, so `bolz` and `boz` both find
    /// Bolzano - Bozen. Case and accents are ignored, `ss` and `ß` find each other, and punctuation is never search
    /// syntax.
    ///
    /// Names are in Unicode order, which puts Ä after Z and knows no language. An app that shows a list in alphabetical
    /// order sorts it again, for example with `localizedStandardCompare(_:)`.
    ///
    /// - Parameters:
    ///   - text: What the user typed; blank text finds nothing.
    ///   - limit: 1...500.
    /// - Returns: At most `limit` areas; empty for blank text.
    /// - Throws: ``QueryError/invalidInput(_:)`` for a limit out of range, before any file is read, and for a `text`
    ///   longer than 16 MiB once quoted for full-text search; ``QueryError/unreadable(file:)`` when SQLite cannot
    ///   read a file and ``QueryError/corruptData(file:detail:)`` when it finds one damaged.
    public func search(_ text: String, limit: Int = 20) throws(QueryError) -> [Area] {
        guard (1...500).contains(limit) else { throw .invalidInput("limit must be within 1...500") }
        let words = FullText.words(text)
        guard !words.isEmpty else { return [] }
        let expression = FullText.matchExpression(words)
        var found: [Area] = []
        for (index, file) in files.enumerated() {
            file.connection.budget.restart()
            // No LIMIT: an area an earlier file holds would take a place in it. A file has a few thousand areas at most.
            let statement = try file.connection.prepare(AreaRows.searchSQL)
            defer { statement.reset() }
            do throws(QueryError) {
                try statement.bind(expression as String?, at: 1)
                found += try rows(of: statement, in: file, at: index)
            } catch {
                if FullText.rejected(statement) { continue }
                throw error
            }
        }
        let ordered = found.sorted(by: AreaRows.largestFirst)
        let wanted = FullText.folded(text)
        let exact = Set(ordered.filter { AreaRows.isNamed(wanted, $0) }.map(\.id))
        return Array((ordered.filter { exact.contains($0.id) } + ordered.filter { !exact.contains($0.id) }).prefix(limit))
    }

    /// The outline of area `id`, from the first file that holds it; nil when none does.
    ///
    /// The simplified outline is for drawing: it has fewer points and can be some hundred metres off. Simplified
    /// neighbours of one level still share their border, without gaps; a municipality's border and its district's can
    /// differ along the same stretch. To ask which area a position is in, use ``areas(containing:)``.
    ///
    /// - Parameters:
    ///   - id: The area's OSM relation id.
    ///   - simplified: Whether to read the outline for drawing or the full one.
    /// - Throws: ``QueryError/corruptData(file:detail:)`` for an outline that cannot be decoded or is longer than
    ///   16 MiB, or a file SQLite finds damaged; ``QueryError/unreadable(file:)`` when SQLite cannot read a file.
    public func outline(of id: Area.ID, simplified: Bool = true) throws(QueryError) -> AreaOutline? {
        for file in files {
            file.connection.budget.restart()
            let statement = try file.connection.prepare(
                AreaRows.outlineSQL(simplified: simplified), longest: Connection.maximumValueBytes)
            defer { statement.reset() }
            try statement.bind(id, at: 1)
            guard try statement.step() else { continue }
            return AreaOutline(polygons: try AreaRows.polygons(statement.text(at: 0) ?? "", of: id, in: file))
        }
        return nil
    }

    /// The length of road in area `id` and every area below it, in metres by `highway` class (`secondary`,
    /// `unclassified`, …).
    ///
    /// The roads are those of the curvature layer, so classes it leaves out, such as residential streets, are missing
    /// here too. A dual carriageway counts as two roads.
    ///
    /// - Returns: The lengths, without the classes the area has no road of; empty for an area without roads and for
    ///   an id in none of the open files.
    /// - Throws: ``QueryError/unreadable(file:)`` when SQLite cannot read a file and
    ///   ``QueryError/corruptData(file:detail:)`` when it finds one damaged.
    public func roadLengths(in id: Area.ID) throws(QueryError) -> [String: Double] {
        files.budget?.restart()
        guard let file = try firstFile(holding: id) else { return [:] }
        return try Self.roadLengths(in: id, of: file)
    }

    /// ``roadLengths(in:)`` from `file`.
    static func roadLengths(in id: Area.ID, of file: LayerFile) throws(QueryError) -> [String: Double] {
        let statement = try file.connection.prepare(AreaRows.roadLengthsSQL)
        defer { statement.reset() }
        try statement.bind(id, at: 1)
        var lengths: [String: Double] = [:]
        while try statement.step() {
            lengths[statement.text(at: 0) ?? ""] = statement.double(at: 1)
        }
        return lengths
    }

    // MARK: Several files

    /// The areas `sql` selects in every file, each from the first file that holds it, in the order of
    /// ``AreaRows/largestFirst(_:_:)``.
    private func areas(_ sql: String, bind: (Statement) throws(QueryError) -> Void) throws(QueryError) -> [Area] {
        var found: [Area] = []
        for (index, file) in files.enumerated() {
            file.connection.budget.restart()
            let statement = try file.connection.prepare(sql)
            defer { statement.reset() }
            try bind(statement)
            found += try rows(of: statement, in: file, at: index)
        }
        return found.sorted(by: AreaRows.largestFirst)
    }

    /// The remaining rows of `statement`, without the areas an earlier file holds.
    private func rows(of statement: Statement, in file: LayerFile, at index: Int) throws(QueryError) -> [Area] {
        var areas: [Area] = []
        while try statement.step() {
            let area = try AreaRows.area(statement, in: file)
            if try isFirst(index, toHold: area.id) { areas.append(area) }
        }
        return areas
    }

    /// The file that answers for area `id`; nil when none holds it.
    func firstFile(holding id: Area.ID) throws(QueryError) -> LayerFile? {
        for file in files {
            if try AreaRows.holds(id, in: file) { return file }
        }
        return nil
    }

    /// Whether no file before the one at `index` holds area `id`. It asks the files, not the results so far: an earlier
    /// file's copy may have another name, parent or place, and then it still answers for the area.
    func isFirst(_ index: Int, toHold id: Area.ID) throws(QueryError) -> Bool {
        for file in files.prefix(index) {
            if try AreaRows.holds(id, in: file) { return false }
        }
        return true
    }
}
