import Foundation
import SQLite3
import TrailDomain

enum SQLValue {
    case text(String), integer(Int64), blob(Data), null

    init(_ value: Int?) {
        self = value.map { .integer(Int64($0)) } ?? .null
    }

    init(_ value: String?) {
        self = value.map(Self.text) ?? .null
    }
}

final class SQLiteStore {
    private let database: OpaquePointer

    init(_ url: URL) throws {
        var connection: OpaquePointer?
        #if os(iOS) || os(watchOS)
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_FILEPROTECTION_COMPLETEUNTILFIRSTUSERAUTHENTICATION
        #else
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        #endif
        guard sqlite3_open_v2(url.path, &connection, flags, nil) == SQLITE_OK,
              let connection else {
            sqlite3_close(connection)
            throw TrailError.message("打不开手机里的学习记录。")
        }
        database = connection
        sqlite3_busy_timeout(database, 2500)
        _ = sqlite3_exec(database, "PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL;", nil, nil, nil)
    }

    deinit { sqlite3_close(database) }

    func executeScript(_ sql: String) throws {
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else { throw failure }
    }

    func transaction<T>(_ work: () throws -> T) throws -> T {
        try executeScript("BEGIN IMMEDIATE")
        do {
            let value = try work()
            try executeScript("COMMIT")
            return value
        } catch {
            try? executeScript("ROLLBACK")
            throw error
        }
    }

    func execute(_ sql: String, _ arguments: [SQLValue] = []) throws {
        try withStatement(sql, arguments) { statement in
            guard sqlite3_step(statement) == SQLITE_DONE else { throw failure }
        }
    }

    func read<T>(_ sql: String, _ arguments: [SQLValue] = [], map: (Row) throws -> T) throws -> [T] {
        try withStatement(sql, arguments) { statement in
            var rows = [T]()
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW {
                rows.append(try map(Row(statement: statement)))
                status = sqlite3_step(statement)
            }
            guard status == SQLITE_DONE else { throw failure }
            return rows
        }
    }

    private func withStatement<T>(_ sql: String, _ arguments: [SQLValue], _ work: (OpaquePointer) throws -> T) throws -> T {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { throw failure }
        defer { sqlite3_finalize(statement) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, argument) in arguments.enumerated() {
            let column = Int32(index + 1)
            let result: Int32
            switch argument {
            case .text(let value):
                result = sqlite3_bind_text(statement, column, value, -1, copy)
            case .integer(let value):
                result = sqlite3_bind_int64(statement, column, value)
            case .blob(let value):
                result = value.withUnsafeBytes {
                    sqlite3_bind_blob(statement, column, $0.baseAddress, Int32($0.count), copy)
                }
            case .null:
                result = sqlite3_bind_null(statement, column)
            }
            guard result == SQLITE_OK else { throw failure }
        }
        return try work(statement)
    }

    private var failure: TrailError {
        if sqlite3_errcode(database) == SQLITE_FULL {
            return .message("手机空间不足，未能保存。请腾出空间后重试。")
        }
        return .message("手机未能读写学习记录，请重试。")
    }

    struct Row {
        fileprivate let statement: OpaquePointer

        func text(_ index: Int32) -> String? {
            sqlite3_column_text(statement, index).map { String(cString: $0) }
        }

        func data(_ index: Int32) -> Data? {
            sqlite3_column_blob(statement, index).map {
                Data(bytes: $0, count: Int(sqlite3_column_bytes(statement, index)))
            }
        }

        func integer(_ index: Int32) -> Int64? {
            guard sqlite3_column_type(statement, index) != SQLITE_NULL else { return nil }
            return sqlite3_column_int64(statement, index)
        }

        func required<T>(_ value: T?) throws -> T {
            guard let value else { throw TrailError.message("手机里的学习记录缺少必要内容。") }
            return value
        }
    }
}
