import CoreLocation
import Foundation

/// The three search tiers of ``Trails/search(_:near:difficulty:limit:)`` (ADR 0016, decision 4).
enum TrailSearch {
    /// A trail that matched in a scan, with what ordering needs; the summary is loaded for the winners only.
    struct Candidate {
        let fileIndex: Int
        let rowID: Int64
        let id: TrailID
        let ref: String?
        let refREI: String?
        let name: String?
        let area: QueryArea?
    }

    private static let scanColumns = "t.id, t.source, t.source_id, t.ref, t.ref_rei, t.name, t.difficulty, t.min_lon, t.min_lat, t.max_lon, t.max_lat"
    private static let plainSQL = "SELECT \(scanColumns) FROM trails t WHERE t.secondary_of IS NULL ORDER BY t.id"
    /// Parameter 1 is the `MATCH` expression.
    private static let fullTextSQL = """
        SELECT \(scanColumns) FROM trails_fts JOIN trails t ON t.id = trails_fts.rowid \
        WHERE trails_fts MATCH ?1 AND t.secondary_of IS NULL ORDER BY t.id
        """

    /// `near` and the arguments are checked by the caller.
    static func search(
        _ text: String, near: CLLocationCoordinate2D?, difficulty: ClosedRange<Int>?, limit: Int, in files: [LayerFile]
    ) throws(QueryError) -> [TrailSummary] {
        let words = FullText.words(text)
        guard !words.isEmpty, !files.isEmpty else { return [] }
        let query = words.joined(separator: " ")

        // Tiers 1 and 2 read the same rows: one scan per file, kept for both.
        var plain: [Candidate] = []
        for (index, file) in files.enumerated() {
            file.connection.budget.restart()
            plain += try scan(plainSQL, in: file, index: index, difficulty: difficulty)
        }
        var tiers = TierCollector()
        tiers.add(plain.filter { equals($0, query) }, near: near)
        if tiers.chosen.count < limit, query.allSatisfy({ $0.isASCII && $0.isNumber }) {
            tiers.add(plain.filter { containsNumber($0, query) }, near: near)
        }
        if tiers.chosen.count < limit {
            let expression = FullText.matchExpression(words)
            var matches: [Candidate] = []
            for (index, file) in files.enumerated() {
                file.connection.budget.restart()
                matches += try fullText(expression, in: file, index: index, difficulty: difficulty)
            }
            tiers.add(matches, near: near)
        }

        var summaries: [TrailSummary] = []
        for candidate in tiers.chosen.prefix(limit) {
            summaries.append(try summary(of: candidate, in: files[candidate.fileIndex]))
        }
        return summaries
    }

    /// The trails chosen tier by tier, each once, in the first tier it qualifies for.
    private struct TierCollector {
        private(set) var chosen: [Candidate] = []
        private var seen: Set<TrailID> = []

        /// Appends one tier: the candidates no earlier tier chose, each once, ordered by
        /// ``TrailSearch/ordered(_:near:)``.
        mutating func add(_ candidates: [Candidate], near: CLLocationCoordinate2D?) {
            chosen += TrailSearch.ordered(candidates.filter { seen.insert($0.id).inserted }, near: near)
        }
    }

    // MARK: Tiers

    /// `ref`, `ref:REI` or name equal to the text; `caseInsensitiveCompare` is accent-sensitive, like the column text.
    private static func equals(_ candidate: Candidate, _ query: String) -> Bool {
        [candidate.ref, candidate.refREI, candidate.name].contains { $0?.caseInsensitiveCompare(query) == .orderedSame }
    }

    /// `ref` or `ref:REI` holding the number as a whole run of ASCII digits.
    private static func containsNumber(_ candidate: Candidate, _ number: String) -> Bool {
        [candidate.ref, candidate.refREI].contains { value in
            guard let value else { return false }
            return value.split(whereSeparator: { !($0.isASCII && $0.isNumber) }).contains { $0 == number }
        }
    }

    /// A syntax error from FTS5 (`SQLITE_ERROR`) is no match; a damaged or unreadable file still throws.
    static func fullText(
        _ expression: String, in file: LayerFile, index: Int, difficulty: ClosedRange<Int>?
    ) throws(QueryError) -> [Candidate] {
        let statement = try file.connection.prepare(fullTextSQL)
        defer { statement.reset() }
        do throws(QueryError) {
            try statement.bind(expression as String?, at: 1)
            return try rows(of: statement, index: index, difficulty: difficulty)
        } catch {
            if FullText.rejected(statement) { return [] }
            throw error
        }
    }

    private static func scan(
        _ sql: String, in file: LayerFile, index: Int, difficulty: ClosedRange<Int>?
    ) throws(QueryError) -> [Candidate] {
        let statement = try file.connection.prepare(sql)
        defer { statement.reset() }
        return try rows(of: statement, index: index, difficulty: difficulty)
    }

    private static func rows(
        of statement: Statement, index: Int, difficulty: ClosedRange<Int>?
    ) throws(QueryError) -> [Candidate] {
        var candidates: [Candidate] = []
        while try statement.step() {
            if let difficulty {
                guard !statement.isNull(at: 6), difficulty.contains(Int(clamping: statement.int64(at: 6))) else { continue }
            }
            candidates.append(Candidate(
                fileIndex: index, rowID: statement.int64(at: 0), id: TrailRows.id(in: statement, at: 1),
                ref: statement.text(at: 3), refREI: statement.text(at: 4), name: statement.text(at: 5),
                area: TrailRows.area(in: statement, from: 7)))
        }
        return candidates
    }

    // MARK: Order

    /// Nearest bounding box first (0 inside it), trails without one last; without `near`, file order then id.
    private static func ordered(_ candidates: [Candidate], near: CLLocationCoordinate2D?) -> [Candidate] {
        let keyed = candidates.map { candidate in
            (candidate, near.map { point in candidate.area.map { distance(from: point, to: $0) } ?? .infinity } ?? 0)
        }
        return keyed.sorted { a, b in
            if a.1 != b.1 { return a.1 < b.1 }
            if a.0.fileIndex != b.0.fileIndex { return a.0.fileIndex < b.0.fileIndex }
            return a.0.rowID < b.0.rowID
        }.map(\.0)
    }

    /// Metres from `point` to the nearest point of `area`: 0 inside it, otherwise to the point with the longitude
    /// and latitude clamped into the box.
    private static func distance(from point: CLLocationCoordinate2D, to area: QueryArea) -> Double {
        let nearest = CLLocationCoordinate2D(
            latitude: min(max(point.latitude, area.minLatitude), area.maxLatitude),
            longitude: min(max(point.longitude, area.minLongitude), area.maxLongitude))
        return Geodesy.distance(point, nearest)
    }

    private static func summary(of candidate: Candidate, in file: LayerFile) throws(QueryError) -> TrailSummary {
        let statement = try file.connection.prepare("SELECT \(TrailRows.summaryColumns) FROM trails t WHERE t.id = ?1")
        defer { statement.reset() }
        try statement.bind(candidate.rowID, at: 1)
        guard try statement.step() else {
            throw .corruptData(file: file.fileName, detail: "trail \(candidate.rowID) vanished during a search")
        }
        return TrailRows.summary(statement, region: file.region)
    }
}
