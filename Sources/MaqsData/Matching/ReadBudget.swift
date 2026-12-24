/// What one step of a match may read and follow, whatever the files hold.
///
/// A layer file is untrusted, also after its checksum was verified (ADR 0026). Nothing stops a crafted one from putting
/// a million roads under one position or at one junction, and a step that read them all would hold the reader for
/// minutes and fill the memory. Everything a step reads or follows is counted here, about a unit for each byte it takes
/// in memory, and a step that goes over the limit fails: an answer from part of the roads could be a wrong one.
final class ReadBudget {
    /// The limit of one step. ADR 0041 has the largest steps on real roads: far below it.
    static let step = 128_000_000

    /// Units for a row, a junction point or a branch, beside its texts.
    static let row = 100

    private let limit: Int
    private(set) var spent = 0

    init(limit: Int) {
        self.limit = limit
    }

    /// Starts the next step.
    func restart() {
        spent = 0
    }

    /// Counts `amount` units, for something read from `file` or found in it.
    ///
    /// - Throws: ``QueryError/corruptData(file:detail:)`` when the step is over its limit.
    func spend(_ amount: Int, in file: LayerFile) throws(QueryError) {
        spent += amount
        guard spent <= limit else {
            throw .corruptData(file: file.fileName, detail: "more roads at one place than any real map has")
        }
    }
}
