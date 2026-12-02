import SQLite3

extension LayerFileWriter {
    /// A column value; a `nil` payload is NULL.
    enum Value {
        case integer(Int64?)
        case real(Double?)
        case text(String?)
    }

    /// A read-write connection used only while a file is written.
    final class Database {
        private let handle: OpaquePointer
        private let path: String

        init(path: String, create: Bool) throws {
            var handle: OpaquePointer?
            let flags = SQLITE_OPEN_READWRITE | (create ? SQLITE_OPEN_CREATE : 0)
            let code = sqlite3_open_v2(path, &handle, flags, nil)
            guard code == SQLITE_OK, let handle else {
                sqlite3_close_v2(handle)
                throw Failure(description: "cannot open \(path): SQLite result code \(code)")
            }
            self.handle = handle
            self.path = path
        }

        deinit { sqlite3_close_v2(handle) }

        func execute(_ sql: String) throws {
            var message: UnsafeMutablePointer<CChar>?
            let code = sqlite3_exec(handle, sql, nil, nil, &message)
            defer { sqlite3_free(message) }
            guard code == SQLITE_OK else {
                throw Failure(description: "\(sql.prefix(60))…: \(message.map { String(cString: $0) } ?? "result code \(code)")")
            }
        }

        /// Column names in table order; empty when there is no such table.
        func columns(of table: String) throws -> [String] {
            let statement = try prepare("SELECT name FROM pragma_table_info(?1) ORDER BY cid")
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_text(statement, 1, table, -1, Self.transient)
            var names: [String] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                names.append(sqlite3_column_text(statement, 0).map { String(cString: $0) } ?? "")
            }
            return names
        }

        /// The `rootpage` and `sql` of the `sqlite_schema` row of `table`.
        func schemaRow(of table: String) throws -> (rootPage: Int64, sql: String) {
            let statement = try prepare("SELECT rootpage, sql FROM sqlite_schema WHERE type = 'table' AND name = ?1")
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_text(statement, 1, table, -1, Self.transient)
            guard sqlite3_step(statement) == SQLITE_ROW, let sql = sqlite3_column_text(statement, 1) else {
                throw Failure(description: "no table \(table) in the schema")
            }
            return (sqlite3_column_int64(statement, 0), String(cString: sql))
        }

        func insert(into table: String, _ values: [(String, Value)]) throws {
            let columns = values.map { "\"\($0.0)\"" }.joined(separator: ", ")
            let placeholders = values.indices.map { "?\($0 + 1)" }.joined(separator: ", ")
            let statement = try prepare("INSERT INTO \"\(table)\" (\(columns)) VALUES (\(placeholders))")
            defer { sqlite3_finalize(statement) }
            for (offset, (_, value)) in values.enumerated() {
                let index = Int32(offset + 1)
                switch value {
                case .integer(let number?): sqlite3_bind_int64(statement, index, number)
                case .real(let number?): sqlite3_bind_double(statement, index, number)
                case .text(let text?): sqlite3_bind_text(statement, index, text, -1, Self.transient)
                case .integer(nil), .real(nil), .text(nil): sqlite3_bind_null(statement, index)
                }
            }
            let code = sqlite3_step(statement)
            guard code == SQLITE_DONE else {
                throw Failure(description: "insert into \(table): \(String(cString: sqlite3_errmsg(handle)))")
            }
        }

        func insertBox(into table: String, id: Int64, _ box: RowBox) throws {
            try insert(into: table, [
                ("id", .integer(id)), ("min_lon", .real(box.minLon)), ("max_lon", .real(box.maxLon)),
                ("min_lat", .real(box.minLat)), ("max_lat", .real(box.maxLat)),
            ])
        }

        private func prepare(_ sql: String) throws -> OpaquePointer {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                sqlite3_finalize(statement)
                throw Failure(description: "prepare \(sql.prefix(60))…: \(String(cString: sqlite3_errmsg(handle)))")
            }
            return statement
        }

        /// `SQLITE_TRANSIENT`, which Swift does not import: SQLite copies the bound bytes.
        private static var transient: sqlite3_destructor_type { unsafeBitCast(-1, to: sqlite3_destructor_type.self) }
    }
}
