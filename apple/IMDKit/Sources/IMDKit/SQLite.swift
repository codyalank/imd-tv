import Foundation
import SQLite3

/// Minimal SQLite wrapper (system libsqlite3, no dependencies).
public final class SQLiteDB: @unchecked Sendable {
    let db: OpaquePointer
    let lock = NSRecursiveLock()

    public struct Failure: Error, CustomStringConvertible { public var description: String }

    public init(path: String) throws {
        var h: OpaquePointer?
        guard sqlite3_open_v2(path, &h, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let h else {
            throw Failure(description: "open \(path) failed")
        }
        db = h
        try exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON;")
    }

    deinit { sqlite3_close_v2(db) }

    var error: String { String(cString: sqlite3_errmsg(db)) }

    public func exec(_ sql: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Failure(description: "\(error) in: \(sql.prefix(120))") }
    }

    public enum Value: Equatable { case null, int(Int64), double(Double), text(String) }

    public final class Row {
        let stmt: OpaquePointer
        init(_ s: OpaquePointer) { stmt = s }
        public func int(_ i: Int32) -> Int? { sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(stmt, i)) }
        public func int64(_ i: Int32) -> Int64? { sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, i) }
        public func double(_ i: Int32) -> Double? { sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, i) }
        public func text(_ i: Int32) -> String? { sqlite3_column_text(stmt, i).map { String(cString: $0) } }
    }

    static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    func bind(_ s: OpaquePointer, _ args: [Value]) {
        for (i, a) in args.enumerated() {
            let n = Int32(i + 1)
            switch a {
            case .null: sqlite3_bind_null(s, n)
            case .int(let v): sqlite3_bind_int64(s, n, v)
            case .double(let v): sqlite3_bind_double(s, n, v)
            case .text(let v): sqlite3_bind_text(s, n, v, -1, Self.transient)
            }
        }
    }

    func prepare(_ sql: String) throws -> OpaquePointer {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else { throw Failure(description: "\(error) in: \(sql.prefix(120))") }
        return s
    }

    public func run(_ sql: String, _ args: [Value] = []) throws {
        lock.lock(); defer { lock.unlock() }
        let s = try prepare(sql); defer { sqlite3_finalize(s) }
        bind(s, args)
        let rc = sqlite3_step(s)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw Failure(description: "\(error) in: \(sql.prefix(120))") }
    }

    public func query<T>(_ sql: String, _ args: [Value] = [], _ map: (Row) -> T) throws -> [T] {
        lock.lock(); defer { lock.unlock() }
        let s = try prepare(sql); defer { sqlite3_finalize(s) }
        bind(s, args)
        var out: [T] = []
        let row = Row(s)
        while true {
            let rc = sqlite3_step(s)
            if rc == SQLITE_ROW { out.append(map(row)) }
            else if rc == SQLITE_DONE { break }
            else { throw Failure(description: "\(error) in: \(sql.prefix(120))") }
        }
        return out
    }

    /// Runs `body` with one prepared statement inside a transaction (bulk inserts).
    public func bulk(_ sql: String, _ body: ((([Value]) throws -> Void)) throws -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE")
        do {
            let s = try prepare(sql); defer { sqlite3_finalize(s) }
            try body { args in
                sqlite3_reset(s); sqlite3_clear_bindings(s)
                self.bind(s, args)
                guard sqlite3_step(s) == SQLITE_DONE else { throw Failure(description: "\(self.error) in: \(sql.prefix(120))") }
            }
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    public func transaction(_ body: () throws -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE")
        do { try body(); try exec("COMMIT") } catch { try? exec("ROLLBACK"); throw error }
    }
}

extension SQLiteDB.Value {
    static func of(_ s: String?) -> Self { s.map { .text($0) } ?? .null }
    static func of(_ i: Int?) -> Self { i.map { .int(Int64($0)) } ?? .null }
    static func of(_ i: Int64?) -> Self { i.map { .int($0) } ?? .null }
    static func of(_ d: Double?) -> Self { d.map { .double($0) } ?? .null }
}
