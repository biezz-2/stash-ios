import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

public struct DatabaseError: Error, CustomStringConvertible { public let description: String }

/// A thin layer over SQLite: prepared statements, bound values, typed columns. Used from one thread at a time.
final class Database {
    enum Value { case int(Int64), real(Double), text(String), null }

    struct Row {
        fileprivate let statement: OpaquePointer?
        func int(_ i: Int32) -> Int64 { sqlite3_column_int64(statement, i) }
        func real(_ i: Int32) -> Double? { sqlite3_column_type(statement, i) == SQLITE_NULL ? nil : sqlite3_column_double(statement, i) }
        func text(_ i: Int32) -> String? { sqlite3_column_text(statement, i).map { String(cString: $0) } }
    }

    private var handle: OpaquePointer?
    private static let copied = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(path: String) throws {
        guard sqlite3_open(path, &handle) == SQLITE_OK else { throw failure() }
        // A sync writes over a connection of its own: wait for it, up to 5 seconds, instead of failing.
        try run("PRAGMA busy_timeout = 5000")
        try run("PRAGMA journal_mode = WAL")
        try run("PRAGMA foreign_keys = ON")
    }

    deinit { sqlite3_close_v2(handle) }

    private func failure() -> DatabaseError { DatabaseError(description: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "no database") }

    func query<T>(_ sql: String, _ values: [Value] = [], _ read: (Row) -> T) throws -> [T] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw failure() }
        defer { sqlite3_finalize(statement) }
        for (n, value) in values.enumerated() {
            let i = Int32(n + 1)
            switch value {
            case .int(let v): sqlite3_bind_int64(statement, i, v)
            case .real(let v): sqlite3_bind_double(statement, i, v)
            case .text(let v): sqlite3_bind_text(statement, i, v, -1, Self.copied)
            case .null: sqlite3_bind_null(statement, i)
            }
        }
        var rows: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: rows.append(read(Row(statement: statement)))
            case SQLITE_DONE: return rows
            default: throw failure()
            }
        }
    }

    func run(_ sql: String, _ values: [Value] = []) throws { _ = try query(sql, values) { _ in } }

    var lastInsertedID: Int64 { sqlite3_last_insert_rowid(handle) }

    func transaction<T>(_ work: () throws -> T) throws -> T {
        try run("BEGIN IMMEDIATE")
        do { let result = try work(); try run("COMMIT"); return result } catch { try? run("ROLLBACK"); throw error }
    }
}
