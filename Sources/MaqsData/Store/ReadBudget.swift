import Darwin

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
/// Some of SQLite's work shows in no count: a comparison in an index loads the whole key, however long. So a call also
/// has a limit on the processor time of its thread, far above what a real call takes on a slow phone. Units end
/// everything they can see first, and always at the same point.
///
/// The files of one reader share a budget. A call about one place, as every one of ``Roads`` is, starts it once: the
/// roads there are the same few whether one region is open or twenty. The searches and lists of ``Trails``, ``Places``
/// and ``Areas`` start it for each file, because their work grows with what is installed.
///
/// Not `Sendable`: it belongs to the reader actor that owns the files.
final class ReadBudget {
    /// The limit of one call. ADR 0041 has the largest calls on real data and what the limit is in memory and time.
    static let call = 200_000_000
    /// The limit of one call in nanoseconds of processor time, more than 50 times what the longest on real data took on a
    /// Mac (ADR 0041).
    static let time: UInt64 = 20_000_000_000
    /// The nanoseconds that come with each unit a call gets on top, by the same measure.
    static let timePerUnitAdded: UInt64 = 50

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

    /// What a call has used.
    struct Use {
        var units = 0
        var nanoseconds: UInt64 = 0
    }

    private let limit: Int
    private let clock: @Sendable () -> UInt64
    private var allowed: Int
    private(set) var spent = 0
    private var allowedTime = ReadBudget.time
    /// The time used before ``startedAt``.
    private var timeBefore: UInt64 = 0
    private var startedAt: UInt64
    private var isOverTime = false

    /// - Parameter clock: The processor time of the current thread in nanoseconds; tests pass their own.
    init(limit: Int = ReadBudget.call, clock: @escaping @Sendable () -> UInt64 = ReadBudget.threadTime) {
        self.limit = limit
        self.clock = clock
        allowed = limit
        startedAt = clock()
    }

    static let threadTime: @Sendable () -> UInt64 = { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }

    /// Whether the call went over one of its limits; over that of time, once ``checkTime()`` has seen it.
    var isExceeded: Bool { spent > allowed || isOverTime }

    /// What the call has used so far.
    var use: Use {
        let now = clock()
        return Use(units: spent, nanoseconds: timeBefore + (now > startedAt ? now - startedAt : 0))
    }

    /// Looks at the clock. That takes a tenth of a microsecond, so it is done when a query starts and in SQLite's
    /// progress handler, and not for every row.
    func checkTime() {
        if use.nanoseconds > allowedTime { isOverTime = true }
    }

    /// Starts the next call.
    ///
    /// The clock is that of the thread, and a call can change threads only where it waits. So a call that does goes on
    /// afterwards with ``use`` of before: each piece is timed on its own thread, and what others do in between isn't.
    ///
    /// - Parameters:
    ///   - use: What the call has used already, for one that comes in pieces with other calls in between.
    ///   - extra: Units on top of the limit, for a call whose work grows with what the caller asked for. The time grows
    ///     with them.
    func restart(after use: Use = Use(), adding extra: Int = 0) {
        spent = use.units
        allowed = limit + extra
        timeBefore = use.nanoseconds
        startedAt = clock()
        allowedTime = Self.time + UInt64(extra) * Self.timePerUnitAdded
        isOverTime = false
    }

    /// Does `work` on a budget of its own, and then goes on with this call's as it was.
    func apart<Answer>(_ work: () throws(QueryError) -> Answer) throws(QueryError) -> Answer {
        let call = (use, allowed, allowedTime, isOverTime)
        restart()
        defer {
            restart(after: call.0)
            (allowed, allowedTime, isOverTime) = (call.1, call.2, call.3)
        }
        return try work()
    }

    /// Counts `amount` units. The next row read, or the next ``LayerFile/spend(_:)``, fails when that was too much.
    func count(_ amount: Int) {
        spent += amount
    }
}
