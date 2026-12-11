import Foundation
import SQLite3

/// SQLite FTS5 full-text index mirroring CoreData content.
/// Updated after each successful CoreData save.
public final class SearchIndex: @unchecked Sendable {
    struct Entry: Equatable, Sendable {
        let text: String
        let app: String
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private let path: String
    private var db: OpaquePointer?

    public convenience init(directory: URL) throws {
        try self.init(path: directory.appendingPathComponent("search.sqlite").path,
                      flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        try execute("PRAGMA journal_mode = WAL")
        try execute("""
            CREATE VIRTUAL TABLE IF NOT EXISTS item_fts
            USING fts5(text, app, item_id UNINDEXED)
            """)
    }

    private init(path: String, flags: Int32) throws {
        self.path = path
        var connection: OpaquePointer?
        if sqlite3_open_v2(path, &connection, flags, nil) != SQLITE_OK {
            sqlite3_close(connection)
            throw NSError(domain: "ClipDeck.SearchIndex", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Cannot open search index at \(path)"])
        }
        db = connection
    }

    deinit { sqlite3_close(db) }

    private func execute(_ sql: String) throws {
        if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK {
            throw databaseError()
        }
    }

    private func databaseError() -> NSError {
        let message = sqlite3_errmsg(db).map { String(cString: $0) } ?? "unknown sqlite error"
        return NSError(domain: "ClipDeck.SearchIndex", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static func bind(_ value: String, to statement: OpaquePointer?, at column: Int32) {
        sqlite3_bind_text(statement, column, value, Int32(value.utf8.count), transient)
    }

    private static func text(in statement: OpaquePointer?, at column: Int32) -> String {
        guard let bytes = sqlite3_column_text(statement, column) else { return "" }
        let count = Int(sqlite3_column_bytes(statement, column))
        return String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
    }

    public func upsert(itemID: UUID, text: String, app: String) {
        delete(itemID: itemID)
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "INSERT INTO item_fts (text, app, item_id) VALUES (?, ?, ?)", -1, &stmt, nil) == SQLITE_OK else { return }
        Self.bind(text, to: stmt, at: 1)
        Self.bind(app, to: stmt, at: 2)
        Self.bind(itemID.uuidString, to: stmt, at: 3)
        sqlite3_step(stmt)
    }

    public func delete(itemID: UUID) {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "DELETE FROM item_fts WHERE item_id = ?", -1, &stmt, nil) == SQLITE_OK else { return }
        Self.bind(itemID.uuidString, to: stmt, at: 1)
        sqlite3_step(stmt)
    }

    /// Uses a separate connection so the snapshot can be read off the main actor.
    func itemsNeedingRepair(expected: [UUID: Entry]) throws -> Set<UUID> {
        let reader = try SearchIndex(path: path, flags: SQLITE_OPEN_READONLY)
        var missing = expected
        var changed: Set<UUID> = []
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(reader.db, "SELECT item_id, text, app FROM item_fts", -1, &stmt, nil) == SQLITE_OK
        else { throw reader.databaseError() }
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_DONE:
                return changed.union(missing.keys)
            case SQLITE_ROW:
                guard let id = UUID(uuidString: Self.text(in: stmt, at: 0)) else { continue }
                let row = Entry(text: Self.text(in: stmt, at: 1), app: Self.text(in: stmt, at: 2))
                if missing.removeValue(forKey: id) != row { changed.insert(id) }
            default:
                throw reader.databaseError()
            }
        }
    }

    /// Prefix-matching AND query. Each user token becomes `"token"*`; tokens are ANDed.
    public func search(_ query: String, limit: Int? = 200) -> [UUID] {
        let tokens = query
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .map { $0.replacingOccurrences(of: "\"", with: "\"\"") }
        guard !tokens.isEmpty else { return [] }
        let match = tokens.map { "\"\($0)\"*" }.joined(separator: " ")

        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = "SELECT item_id FROM item_fts WHERE item_fts MATCH ?" + (limit.map { " LIMIT \($0)" } ?? "")
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        Self.bind(match, to: stmt, at: 1)
        var result: [UUID] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let uuid = UUID(uuidString: Self.text(in: stmt, at: 0)) { result.append(uuid) }
        }
        return result
    }
}
