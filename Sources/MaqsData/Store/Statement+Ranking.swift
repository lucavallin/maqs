extension Statement {
    /// The ids of the rows with the highest values, highest first and the lower id first at a tie. The statement
    /// selects an id and a number, nothing else.
    ///
    /// No query of this module lets SQLite sort: SQLite copies every column of a row for that, before the reader sees one
    /// and can count it. The rows are sorted here by their numbers, and those that are wanted are then read by id.
    func highestRows(_ limit: Int) throws(QueryError) -> [Int64] {
        var rows: [(id: Int64, value: Double)] = []
        while try step() { rows.append((int64(at: 0), double(at: 1))) }
        rows.sort { a, b in a.value != b.value ? a.value > b.value : a.id < b.id }
        return rows.prefix(limit).map(\.id)
    }
}
