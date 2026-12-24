import Foundation
internal import SQLite3

/// A read-only SQLite connection to one layer file, opened as an immutable URI: no locks, no journal, no `-wal` or
/// `-shm` file. No value it reads or binds is longer than ``maximumValueBytes``, and most queries read none longer than
/// ``shortValueBytes``.
///
/// Apple's libsqlite3 invalidates the connection's descriptor when the file is unlinked or renamed while open: reads
/// that miss SQLite's page cache then fail with `SQLITE_IOERR_VNODE`, which is ``QueryError/unreadable(file:)``.
///
/// Not `Sendable`: one reader actor owns each connection and runs every call to completion, so a connection and its
/// statements are never used from two threads.
final class Connection {
    /// The longest string or blob a query for an outline or the row of a trail or segment reads, and the longest that is
    /// bound (`SQLITE_LIMIT_LENGTH`; Apple's SQLite allows 2 GB).
    ///
    /// A layer file is untrusted, and a value is copied into a `String` and a geometry decoded into coordinates, so the
    /// cap bounds what one value can make the reader allocate, as the PMTiles reader caps its lengths. 16 MiB is over
    /// 200 times the longest value of the test region (a 70 KB trail path) and, as a polyline, millions of points. A
    /// step that meets a longer value fails with `SQLITE_TOOBIG`, which is ``QueryError/corruptData(file:detail:)``;
    /// the row's other columns and the file's other rows still read.
    static let maximumValueBytes: Int32 = 16 << 20

    /// The longest string or blob every other query reads: names, tags, numbers. OpenStreetMap's tags have at most 255
    /// characters, 1,020 bytes.
    ///
    /// SQLite can load a value many times before the reader gets a row, for a condition or a join that names one row
    /// again and again, and nothing counts its length then. So a longer value there fails like one over
    /// ``maximumValueBytes``, also when it stands where a number belongs.
    static let shortValueBytes: Int32 = 4_096

    /// The file's last path component, the only name an error or a log line carries.
    let fileName: String
    /// Counts what is read and the work inside each query.
    let budget: ReadBudget
    private let work: WorkLimit
    private let handle: OpaquePointer
    private var statements: [String: Statement] = [:]

    /// How many instructions of SQLite's virtual machine run between two looks at the budget: some 20 microseconds.
    private static let instructionsPerCheck = 1_000

    /// Opens `url` with `SQLITE_OPEN_READONLY | SQLITE_OPEN_URI` as `file:<percent-encoded path>?immutable=1` and
    /// limits its values to ``maximumValueBytes`` and its work to `budget`.
    ///
    /// SQLite reads nothing yet: a file that is not a database fails at the first statement, as ``QueryError/corruptData(file:detail:)``.
    /// - Throws: ``QueryError/cannotOpen(file:)`` when the URL is not a local file or SQLite cannot open it.
    init(url: URL, budget: ReadBudget) throws(QueryError) {
        let fileName = url.lastPathComponent
        guard url.isFileURL, let uri = Self.immutableURI(for: url) else { throw .cannotOpen(file: fileName) }
        var handle: OpaquePointer?
        let code = sqlite3_open_v2(uri, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
        guard code == SQLITE_OK, let handle else {
            // SQLite hands back a handle even when the open fails; it must still be closed.
            sqlite3_close_v2(handle)
            throw .cannotOpen(file: fileName)
        }
        // Extended codes tell a short read (a truncated file) from other I/O failures.
        sqlite3_extended_result_codes(handle, 1)
        // For the schema, which SQLite reads before the first statement runs. Each statement sets its own limit.
        sqlite3_limit(handle, SQLITE_LIMIT_LENGTH, Self.shortValueBytes)
        // A query that filters rows out gives none to count, so SQLite counts its own work, and ends it over the limit.
        let work = WorkLimit(handle: handle, budget: budget)
        sqlite3_progress_handler(handle, Int32(Self.instructionsPerCheck), { context in
            guard let context else { return 0 }
            let work = Unmanaged<WorkLimit>.fromOpaque(context).takeUnretainedValue()
            work.budget.count(Connection.instructionsPerCheck * ReadBudget.instruction)
            work.countPages()
            work.budget.checkTime()
            guard work.budget.isExceeded else { return 0 }
            // An R*Tree reads its nodes through small statements of its own. The result below ends only the one that
            // runs now, and the R*Tree tries again. The interrupt holds for every statement of the connection until none
            // runs any more, and each reader resets its own before a call returns, so the next call starts without it.
            sqlite3_interrupt(work.handle)
            return 1
        }, Unmanaged.passUnretained(work).toOpaque())
        // Pages of a mapped file are read past the counters ``WorkLimit`` looks at. This is Apple's default.
        sqlite3_exec(handle, "PRAGMA mmap_size = 0", nil, nil, nil)
        self.budget = budget
        self.work = work
        self.handle = handle
        self.fileName = fileName
    }

    deinit {
        // Statements finalize themselves when released; close_v2 waits for any still held elsewhere.
        statements.removeAll()
        sqlite3_close_v2(handle)
    }

    /// The prepared statement for `sql`, cached by its text and reset with its bindings cleared on every call.
    ///
    /// When the cached statement is still mid-read (a nested query of the same text while its rows are being
    /// stepped), the call returns a fresh statement that is not cached, so the outer read is never reset under it.
    ///
    /// - Parameter longest: The longest value the query may read, in bytes. A query that reads longer ones than
    ///   ``shortValueBytes`` must ask for one row by its `id` and nothing else: SQLite loads a value it compares or
    ///   joins by for every row it passes, and nothing counts its length.
    func prepare(_ sql: String, longest: Int32 = Connection.shortValueBytes) throws(QueryError) -> Statement {
        if let cached = statements[sql] {
            if !cached.isBusy {
                cached.reset()
                return cached
            }
            return try compile(sql, longest: longest, persistent: false)
        }
        let statement = try compile(sql, longest: longest, persistent: true)
        statements[sql] = statement
        return statement
    }

    private func compile(_ sql: String, longest: Int32, persistent: Bool) throws(QueryError) -> Statement {
        var pointer: OpaquePointer?
        let flags = persistent ? UInt32(SQLITE_PREPARE_PERSISTENT) : 0
        let code = sqlite3_prepare_v3(handle, sql, -1, flags, &pointer, nil)
        guard code == SQLITE_OK, let pointer else {
            sqlite3_finalize(pointer)
            // The first statement of a connection reads the schema.
            if code & 0xFF == SQLITE_INTERRUPT { throw .overBudget(file: fileName) }
            // SQL with no statement in it prepares to nothing with SQLITE_OK; that is a misuse, not a damaged file.
            throw .sqlite(code == SQLITE_OK ? SQLITE_MISUSE : code, file: fileName)
        }
        return Statement(handle: pointer, fileName: fileName, longest: longest, work: work)
    }

    /// Whether a query can find `key`: a file with a longer one is refused by the query that meets it.
    ///
    /// - Throws: ``QueryError/invalidInput(_:)`` as ``Statement`` does when it binds such a text.
    static func canBeStored(_ key: String) throws(QueryError) -> Bool {
        try checkLength(key)
        return key.utf8.count <= Int(shortValueBytes)
    }

    fileprivate static func checkLength(_ text: String) throws(QueryError) {
        guard text.utf8.count <= Int(maximumValueBytes) else { throw .invalidInput("text must be at most 16 MiB") }
    }

    /// The column names of `table` (`PRAGMA table_info`); empty when the file has no such table.
    func columns(of table: String) throws(QueryError) -> Set<String> {
        let statement = try prepare("SELECT name FROM pragma_table_info(?1)")
        defer { statement.reset() }
        try statement.bind(table, at: 1)
        var names: Set<String> = []
        while try statement.step() {
            if let name = statement.text(at: 0) { names.insert(name) }
        }
        return names
    }

    /// Whether column `id` is the integer primary key of `table`, so that a row is found by it without a search.
    func hasIDKey(_ table: String) throws(QueryError) -> Bool {
        let statement = try prepare(
            "SELECT 1 FROM pragma_table_info(?1) WHERE name = 'id' AND pk = 1 AND type = 'INTEGER'")
        defer { statement.reset() }
        try statement.bind(table, at: 1)
        return try statement.step()
    }

    /// `file:` with the path percent-encoded by `URLComponents`, so a space, `#`, `?` or `%` in a directory or
    /// file name stays part of the path instead of starting SQLite's query or fragment.
    private static func immutableURI(for url: URL) -> String? {
        var components = URLComponents()
        components.scheme = "file"
        components.host = ""
        components.path = url.path(percentEncoded: false)
        components.query = "immutable=1"
        return components.string
    }
}

/// What SQLite's progress handler works with. SQLite points to it without retaining it, so the connection and each of
/// its statements hold it: a statement can outlive its connection, and SQLite then still counts in it.
private final class WorkLimit {
    let handle: OpaquePointer
    let budget: ReadBudget
    /// SQLite's own count of pages when ``countPages()`` last looked.
    private var pagesSeen: Int32 = 0

    init(handle: OpaquePointer, budget: ReadBudget) {
        self.handle = handle
        self.budget = budget
    }

    /// Counts the pages SQLite has gone through since the last look, in its cache or in the file. A text of 16 MiB lies
    /// on 4,000 of them, and to reach a column behind it SQLite passes them all in one instruction.
    ///
    /// How many there are doesn't depend on how fast the device is. Reading the counters changes nothing on the
    /// connection, which a progress handler may not do.
    func countPages() {
        var (hits, misses, highest): (Int32, Int32, Int32) = (0, 0, 0)
        sqlite3_db_status(handle, SQLITE_DBSTATUS_CACHE_HIT, &hits, &highest, 0)
        sqlite3_db_status(handle, SQLITE_DBSTATUS_CACHE_MISS, &misses, &highest, 0)
        // Both start again at 0 after 2^31 pages.
        let pages = hits &+ misses
        budget.count(Int((pages &- pagesSeen) & Int32.max) * ReadBudget.page)
        pagesSeen = pages
    }
}

/// One prepared statement of a ``Connection``. Bind indexes start at 1 and column indexes at 0, as in SQLite.
final class Statement {
    private let handle: OpaquePointer
    private let fileName: String
    private let work: WorkLimit
    private var budget: ReadBudget { work.budget }
    /// The longest value the query may read, in bytes.
    private let longest: Int32
    /// The longest text bound, in bytes. SQLite holds parameters to the same limit as what it reads.
    private var longestBound: Int32 = 0
    /// The result code (extended codes are on) of the last `step` that failed; `SQLITE_OK` after ``reset()``.
    /// Its low byte is the primary code: `SQLITE_ERROR` for an FTS5 syntax error, never for a damaged file.
    private(set) var failureCode: Int32 = SQLITE_OK

    fileprivate init(handle: OpaquePointer, fileName: String, longest: Int32, work: WorkLimit) {
        self.handle = handle
        self.fileName = fileName
        self.longest = longest
        self.work = work
    }

    deinit { sqlite3_finalize(handle) }

    /// Binds an integer, or NULL when `value` is nil.
    func bind(_ value: Int64?, at index: Int32) throws(QueryError) {
        try check(value.map { sqlite3_bind_int64(handle, index, $0) } ?? sqlite3_bind_null(handle, index))
    }

    /// Binds a real, or NULL when `value` is nil.
    func bind(_ value: Double?, at index: Int32) throws(QueryError) {
        try check(value.map { sqlite3_bind_double(handle, index, $0) } ?? sqlite3_bind_null(handle, index))
    }

    /// Binds UTF-8 text, copied by SQLite, or NULL when `value` is nil.
    ///
    /// Text over ``Connection/shortValueBytes`` lets the query read stored values as long as itself. So a key that long is
    /// not looked for at all (``Connection/canBeStored(_:)``).
    ///
    /// - Throws: ``QueryError/invalidInput(_:)`` for text longer than ``Connection/maximumValueBytes``. The connection's
    ///   length limit would refuse it as `SQLITE_TOOBIG`, an error that reads as a damaged file, but text that long is a
    ///   query argument, such as a search or an id, not a stored value.
    func bind(_ value: String?, at index: Int32) throws(QueryError) {
        guard let value else { return try check(sqlite3_bind_null(handle, index)) }
        try Connection.checkLength(value)
        longestBound = max(longestBound, Int32(value.utf8.count))
        limitValues()
        let code = value.utf8CString.withUnsafeBufferPointer { buffer in
            // The count includes the terminating NUL, which SQLite must not store.
            sqlite3_bind_text64(handle, index, buffer.baseAddress, UInt64(buffer.count - 1), Self.transient, UInt8(SQLITE_UTF8))
        }
        try check(code)
    }

    /// Advances to the next row: `true` when there is one, `false` when the statement is done.
    ///
    /// - Throws: ``QueryError/overBudget(file:)`` when the call has read too much, here or before.
    func step() throws(QueryError) -> Bool {
        budget.count(ReadBudget.row)
        // An index search can take long without the progress handler looking, and a call can make thousands of them.
        if !isBusy { budget.checkTime() }
        guard !budget.isExceeded else { throw .overBudget(file: fileName) }
        limitValues()
        let code = sqlite3_step(handle)
        work.countPages()
        switch code {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        case _ where code & 0xFF == SQLITE_INTERRUPT:
            failureCode = code
            throw .overBudget(file: fileName)
        default:
            failureCode = code
            throw .sqlite(code, file: fileName)
        }
    }

    /// Limits what the connection reads to what this statement may read. Statements with other limits can be open too, so
    /// this is done for every step.
    private func limitValues() {
        sqlite3_limit(work.handle, SQLITE_LIMIT_LENGTH, max(longest, longestBound))
    }

    /// Whether the statement has stepped to a row but not finished or been reset.
    var isBusy: Bool { sqlite3_stmt_busy(handle) != 0 }

    /// The column as an integer; 0 for NULL.
    func int64(at column: Int32) -> Int64 {
        sqlite3_column_int64(handle, column)
    }

    /// The column as a real; 0 for NULL.
    func double(at column: Int32) -> Double {
        sqlite3_column_double(handle, column)
    }

    /// The column as text, or nil for NULL. Bytes that are not UTF-8 become replacement characters.
    func text(at column: Int32) -> String? {
        guard let bytes = sqlite3_column_text(handle, column) else { return nil }
        let count = Int(sqlite3_column_bytes(handle, column))
        budget.count(count * ReadBudget.character)
        return String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
    }

    /// Whether the column is NULL.
    func isNull(at column: Int32) -> Bool {
        sqlite3_column_type(handle, column) == SQLITE_NULL
    }

    /// Rewinds the statement and clears its bindings, ending its read.
    func reset() {
        // reset repeats the code of a failed step, which step already threw; there is nothing new to report.
        sqlite3_reset(handle)
        sqlite3_clear_bindings(handle)
        failureCode = SQLITE_OK
        longestBound = 0
    }

    private func check(_ code: Int32) throws(QueryError) {
        guard code == SQLITE_OK else { throw .sqlite(code, file: fileName) }
    }

    /// `SQLITE_TRANSIENT`, which Swift does not import: SQLite copies the bound bytes before the call returns.
    private static var transient: sqlite3_destructor_type { unsafeBitCast(-1, to: sqlite3_destructor_type.self) }
}
