import Foundation
import SQLite3

/// The library prepares statements per operation. A connection belongs to one writer, never to model processes.
final class LibraryDatabase {
    enum Value {
        case text(String)
        case real(Double)
        case integer(Int64)
        case blob(Data)
        case null
    }

    struct Failure: LocalizedError {
        let detail: String
        var errorDescription: String? { detail }
    }

    private let handle: OpaquePointer

    init(_ file: URL) throws {
        let descriptor = open(file.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        if descriptor >= 0 {
            close(descriptor)
        } else if errno != EEXIST {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var opened: OpaquePointer?
        let code = sqlite3_open_v2(file.path, &opened, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard code == SQLITE_OK, let opened else {
            let error = opened.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite error \(code)"
            sqlite3_close(opened)
            throw Failure(detail: error)
        }
        handle = opened
        sqlite3_busy_timeout(handle, 5000)
        try execute("PRAGMA foreign_keys = ON")
    }

    deinit { sqlite3_close(handle) }

    @discardableResult
    func execute(_ sql: String, _ values: [Value] = []) throws -> Int {
        try statement(sql, values) { stmt in
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw failure() }
            return Int(sqlite3_changes(handle))
        }
    }

    func rows<T>(_ sql: String, _ values: [Value] = [], read: (OpaquePointer) throws -> T) throws -> [T] {
        try statement(sql, values) { stmt in
            var result: [T] = []
            var status = sqlite3_step(stmt)
            while status == SQLITE_ROW {
                result.append(try read(stmt))
                status = sqlite3_step(stmt)
            }
            guard status == SQLITE_DONE else { throw failure() }
            return result
        }
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            // Preserve the original operation's error; ROLLBACK may already have happened.
            _ = try? execute("ROLLBACK")
            throw error
        }
    }

    private func failure() -> Failure { Failure(detail: String(cString: sqlite3_errmsg(handle))) }

    private func statement<T>(_ sql: String, _ values: [Value], use: (OpaquePointer) throws -> T) throws -> T {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &prepared, nil) == SQLITE_OK, let prepared else { throw failure() }
        defer { sqlite3_finalize(prepared) }
        guard sqlite3_bind_parameter_count(prepared) == values.count else {
            throw Failure(detail: "Wrong number of SQLite parameters")
        }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, value) in values.enumerated() {
            let index = Int32(i + 1)
            let status: Int32
            switch value {
            case .text(let text):
                status = sqlite3_bind_text(prepared, index, text, Int32(text.utf8.count), copy)
            case .real(let number):
                status = sqlite3_bind_double(prepared, index, number)
            case .integer(let number):
                status = sqlite3_bind_int64(prepared, index, number)
            case .blob(let data):
                status = data.withUnsafeBytes { sqlite3_bind_blob(prepared, index, $0.baseAddress, Int32($0.count), copy) }
            case .null:
                status = sqlite3_bind_null(prepared, index)
            }
            guard status == SQLITE_OK else { throw failure() }
        }
        return try use(prepared)
    }

    static func text(_ row: OpaquePointer, _ index: Int32) -> String? {
        guard let bytes = sqlite3_column_text(row, index) else { return nil }
        return String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(row, index))), as: UTF8.self)
    }

    static func blob(_ row: OpaquePointer, _ index: Int32) -> Data? {
        guard let bytes = sqlite3_column_blob(row, index) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(row, index)))
    }
}
