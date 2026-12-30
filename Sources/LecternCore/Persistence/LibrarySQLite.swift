import Darwin
import Foundation
import SQLite3

/// One connection scoped to an operation. Assets and process locks are managed by the caller.
final class LibrarySQLite {
    private static let applicationID: Int32 = 0x4C435452 // LCTR
    static let filename = "library.sqlite"
    static let schemaVersion = 6
    // Only used to diff a read-modify-write on this operation's connection.
    var lastLecture: Lecture?

    private let handle: OpaquePointer

    private static func open(_ url: URL, access: Access) throws -> OpaquePointer {
        // Foundation can shorten /private/tmp to the /tmp symlink. NOFOLLOW needs the real parent path.
        let parent = url.deletingLastPathComponent()
        guard let resolved = realpath(parent.path, nil) else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let path = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
            .appendingPathComponent(url.lastPathComponent).path
        free(resolved)
        var connection: OpaquePointer?
        let status = sqlite3_open_v2(path, &connection, access.flags | SQLITE_OPEN_NOFOLLOW, nil)
        guard status == SQLITE_OK, let connection else {
            defer { sqlite3_close(connection) }
            throw Self.error(connection)
        }
        return connection
    }

    /// A fresh database in a private staging directory, with its own interchange schema.
    init(creatingExportAt url: URL) throws {
        try Data().write(to: url, options: .withoutOverwriting)
        handle = try Self.open(url, access: .readWrite)
    }

    init(url: URL, access: Access) throws {
        handle = try Self.open(url, access: access)
        do {
            try execute("PRAGMA foreign_keys = ON; PRAGMA trusted_schema = OFF")
            sqlite3_busy_timeout(handle, 5_000)
            if access != .readOnly { try execute("PRAGMA synchronous = FULL") }
            if access == .create {
                try transaction {
                    try execute("PRAGMA application_id = \(Self.applicationID)")
                    try execute("PRAGMA user_version = \(Self.schemaVersion)")
                    try execute(Self.schema)
                    try execute(Self.entitySchema)
                    try execute(Self.contentSchema)
                    try execute(Self.workspaceSchema)
                }
            } else {
                guard try rows("PRAGMA application_id", map: { $0.int(0) }).first == Int(Self.applicationID) else {
                    throw LibraryError.invalid("This file is not a Lectern library database.")
                }
                let version = try rows("PRAGMA user_version", map: { $0.int(0) }).first ?? 0
                guard version == Self.schemaVersion || ([1,2,3,4,5].contains(version) && access == .upgrade) else { throw LibraryError.unsupportedSchema(version) }
            }
            guard try rows("PRAGMA journal_mode", map: { try $0.text(0) }).first == "delete" else {
                throw LibraryError.invalid("The Lectern library database has an unsupported journal mode.")
            }
        } catch {
            closeConnection()
            throw error
        }
    }

    // Reuse bound statements only within this operation. No cursor or connection
    // survives the library lock. Nested reads check a statement out of the pool.
    private var statements: [String: OpaquePointer] = [:]

    private func closeConnection() {
        for statement in statements.values { sqlite3_finalize(statement) }
        statements.removeAll()
        sqlite3_close(handle)
    }

    deinit { closeConnection() }

    enum Access {
        case create, readOnly, readWrite, upgrade
        var flags: Int32 {
            switch self {
            case .create: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_EXRESCODE
            case .readWrite, .upgrade: SQLITE_OPEN_READWRITE | SQLITE_OPEN_EXRESCODE
            case .readOnly: SQLITE_OPEN_READONLY | SQLITE_OPEN_EXRESCODE
            }
        }
    }

    enum Value {
        case text(String), integer(Int), real(Double), blob(Data), null

        func bind(to statement: OpaquePointer, at index: Int32) -> Int32 {
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            switch self {
            case .text(let string):
                return string.withCString {
                    sqlite3_bind_text64(statement, index, $0, UInt64(string.utf8.count), transient, UInt8(SQLITE_UTF8))
                }
            case .integer(let integer): return sqlite3_bind_int64(statement, index, Int64(integer))
            case .real(let real): return sqlite3_bind_double(statement, index, real)
            case .blob(let data):
                if data.isEmpty { return sqlite3_bind_zeroblob(statement, index, 0) }
                return data.withUnsafeBytes {
                    sqlite3_bind_blob64(statement, index, $0.baseAddress, UInt64($0.count), transient)
                }
            case .null: return sqlite3_bind_null(statement, index)
            }
        }
    }

    struct Row {
        fileprivate let statement: OpaquePointer

        func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
        func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }
        func date(_ column: Int32) -> Date? {
            isNull(column) ? nil : Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, column))
        }

        func text(_ column: Int32) throws -> String {
            guard let pointer = sqlite3_column_text(statement, column),
                  let value = String(bytes: UnsafeBufferPointer(start: pointer, count: Int(sqlite3_column_bytes(statement, column))),
                                     encoding: .utf8) else {
                throw LibraryError.invalid("A library database text value is missing or invalid.")
            }
            return value
        }

        func id(_ column: Int32) throws -> UUID {
            guard let id = UUID(uuidString: try text(column)) else {
                throw LibraryError.invalid("A library database identity is invalid.")
            }
            return id
        }

        func data(_ column: Int32) throws -> Data {
            guard sqlite3_column_type(statement, column) == SQLITE_BLOB else {
                throw LibraryError.invalid("A library database payload is missing or invalid.")
            }
            let size = Int(sqlite3_column_bytes(statement, column))
            guard size > 0 else { return Data() }
            guard let pointer = sqlite3_column_blob(statement, column) else {
                throw LibraryError.invalid("A library database payload cannot be read.")
            }
            return Data(bytes: pointer, count: size)
        }

        func decode<T: Decodable>(_ type: T.Type, column: Int32, version: Int32) throws -> T {
            guard int(version) == 1 else { throw LibraryError.unsupportedSchema(int(version)) }
            return try JSONDecoder().decode(type, from: data(column))
        }
    }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw Self.error(handle) }
    }

    func execute(_ sql: String, _ values: [Value]) throws {
        try withStatement(sql, values) { statement in
            guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.error(handle) }
        }
    }

    func rows<T>(_ sql: String, _ values: [Value] = [], map: (Row) throws -> T) throws -> [T] {
        try withStatement(sql, values) { statement in
            var result: [T] = []
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW: result.append(try map(Row(statement: statement)))
                case SQLITE_DONE: return result
                default: throw Self.error(handle)
                }
            }
        }
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            lastLecture = nil
            try? execute("ROLLBACK")
            throw error
        }
    }

    func validateIntegrity() throws {
        guard try rows("PRAGMA integrity_check", map: { try $0.text(0) }) == ["ok"],
              try rows("PRAGMA foreign_key_check", map: { _ in true }).isEmpty else {
            throw LibraryError.invalid("The SQLite library failed its integrity check.")
        }
    }

    private func withStatement<T>(_ sql: String, _ values: [Value], _ body: (OpaquePointer) throws -> T) throws -> T {
        let statement: OpaquePointer
        if let cached = statements.removeValue(forKey: sql) {
            statement = cached
        } else {
            var prepared: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &prepared, nil) == SQLITE_OK, let prepared else {
                throw Self.error(handle)
            }
            statement = prepared
        }
        defer {
            if !values.isEmpty, statements[sql] == nil, sqlite3_reset(statement) == SQLITE_OK,
               sqlite3_clear_bindings(statement) == SQLITE_OK {
                statements[sql] = statement
            } else {
                sqlite3_finalize(statement)
            }
        }
        guard Int(sqlite3_bind_parameter_count(statement)) == values.count else {
            throw LibraryError.invalid("A library database statement has an incorrect parameter count.")
        }
        for (index, value) in values.enumerated() {
            guard value.bind(to: statement, at: Int32(index + 1)) == SQLITE_OK else { throw Self.error(handle) }
        }
        return try body(statement)
    }

    private static func error(_ connection: OpaquePointer?) -> LibraryError {
        guard let connection, let message = sqlite3_errmsg(connection) else {
            return .unavailable("Cannot open the SQLite library.")
        }
        return .unavailable("SQLite library error: \(String(cString: message))")
    }

    private static let schema = """
        CREATE TABLE modules (
            id TEXT PRIMARY KEY NOT NULL,
            name TEXT NOT NULL,
            instructions TEXT NOT NULL,
            planned_count INTEGER NOT NULL CHECK (planned_count BETWEEN 0 AND 10000),
            exam_date BLOB,
            archived_at REAL
        ) STRICT;
        CREATE TABLE lectures (
            module_id TEXT NOT NULL REFERENCES modules(id),
            id TEXT NOT NULL,
            applied_pdf_edit TEXT,
            PRIMARY KEY (module_id, id)
        ) STRICT, WITHOUT ROWID;
        CREATE TABLE migrated_pdf_versions (
            module_id TEXT NOT NULL,
            lecture_id TEXT NOT NULL,
            legacy_identity TEXT NOT NULL,
            asset_hash TEXT NOT NULL,
            PRIMARY KEY (module_id, lecture_id),
            FOREIGN KEY (module_id, lecture_id) REFERENCES lectures(module_id, id)
        ) STRICT, WITHOUT ROWID;
        CREATE TABLE lecture_order (
            module_id TEXT NOT NULL,
            lecture_id TEXT NOT NULL,
            ordinal INTEGER NOT NULL CHECK (ordinal >= 0),
            slot INTEGER CHECK (slot > 0),
            PRIMARY KEY (module_id, lecture_id),
            UNIQUE (module_id, ordinal),
            UNIQUE (module_id, slot),
            FOREIGN KEY (module_id, lecture_id) REFERENCES lectures(module_id, id)
        ) STRICT, WITHOUT ROWID;
        CREATE TABLE slot_overrides (
            module_id TEXT NOT NULL REFERENCES modules(id),
            slot INTEGER NOT NULL CHECK (slot > 0),
            status TEXT NOT NULL,
            PRIMARY KEY (module_id, slot)
        ) STRICT, WITHOUT ROWID;
        CREATE TABLE study_preferences (
            singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
            payload_version INTEGER NOT NULL,
            payload BLOB NOT NULL
        ) STRICT;
        CREATE TABLE study_overrides (
            module_id TEXT PRIMARY KEY NOT NULL REFERENCES modules(id),
            payload_version INTEGER NOT NULL,
            payload BLOB NOT NULL
        ) STRICT, WITHOUT ROWID;
        CREATE TABLE review_events (
            module_id TEXT NOT NULL REFERENCES modules(id),
            sequence INTEGER NOT NULL CHECK (sequence > 0),
            event_id TEXT NOT NULL,
            payload_version INTEGER NOT NULL,
            payload BLOB NOT NULL,
            PRIMARY KEY (module_id, sequence),
            UNIQUE (module_id, event_id)
        ) STRICT, WITHOUT ROWID;
        CREATE TABLE study_projection (
            module_id TEXT PRIMARY KEY NOT NULL REFERENCES modules(id),
            event_count INTEGER NOT NULL CHECK (event_count >= 0),
            payload_version INTEGER NOT NULL,
            payload BLOB NOT NULL
        ) STRICT, WITHOUT ROWID;
        """
}
