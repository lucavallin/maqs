/// What one call of a reader, or one step of a match, may read and keep, whatever its files hold.
///
/// A layer file is untrusted, also after its checksum was verified (ADR 0026). Nothing stops a crafted one from putting
/// a million roads under one position or at one junction, and a call that read them all would hold the reader for
/// minutes and fill the memory. So everything is counted here in one unit, about a byte of memory or a nanosecond of
/// work, whichever is more: each value read, each row, what is kept of it, each step of a search, and, through
/// SQLite's progress handler, the instructions and pages inside a query that gives no row, the search of an R*Tree
/// included. A call over the limit fails with ``QueryError/corruptData(file:detail:)``: an answer from part of the data
/// could be a wrong one.
///
/// The files of one reader share a budget. A call about one place, as every one of ``Roads`` is, starts it once: the
/// roads there are the same few whether one region is open or twenty. The searches and lists of ``Trails``, ``Places``
/// and ``Areas`` start it for each file, because their work grows with what is installed.
///
/// Not `Sendable`: it belongs to the reader actor that owns the files.
final class ReadBudget {
    /// The limit of one call. ADR 0041 has the largest calls on real data and what the limit is in memory and time.
    static let call = 200_000_000

    /// Units for a row, beside its values: a small struct in an array that may just have doubled.
    static let row = 200
    /// Units for each byte of text. SQLite holds it too while it is copied, and the system can keep the memory of a long
    /// one for a while after it is freed.
    static let character = 3
    /// Units for a road that is kept, beside its texts, vertices, junction points and corners.
    static let road = 1_000
    /// Units for a branch at a junction or an entry of a search, with its places in the tables of what was seen.
    static let branch = 300
    /// Units for each byte of a tag that is normalised, which goes through its characters several times.
    static let normalisedCharacter = 10
    /// Units for one instruction of SQLite's virtual machine.
    static let instruction = 4
    /// Units for a page of the file that SQLite goes through. An ordinary row takes about two.
    static let page = 40

    private let limit: Int
    private var allowed: Int
    private(set) var spent = 0

    init(limit: Int = ReadBudget.call) {
        self.limit = limit
        allowed = limit
    }

    /// Whether the call went over its limit.
    var isExceeded: Bool { spent > allowed }

    /// Starts the next call.
    ///
    /// - Parameters:
    ///   - spent: What the call has used already, for one that comes in pieces with other calls in between.
    ///   - extra: Units on top of the limit, for a call whose work grows with what the caller asked for.
    func restart(after spent: Int = 0, adding extra: Int = 0) {
        self.spent = spent
        allowed = limit + extra
    }

    /// Does `work` on a budget of its own, and then goes on with this call's as it was.
    func apart<Answer>(_ work: () throws(QueryError) -> Answer) throws(QueryError) -> Answer {
        let call = (spent, allowed)
        restart()
        defer { (spent, allowed) = call }
        return try work()
    }

    /// Counts `amount` units. The next row read, or the next ``LayerFile/spend(_:)``, fails when that was too much.
    func count(_ amount: Int) {
        spent += amount
    }
}
