import CryptoKit
import Foundation
import SQLite3

/// SQLite FTS5 full-text index mirroring CoreData content.
/// Updated after each successful CoreData save.
public final class SearchIndex: @unchecked Sendable {
    struct Entry: Sendable {
        let text: String
        let app: String

        // Bound the background snapshot even if many items have large external bodies.
        var fingerprint: SHA256.Digest {
            var hash = SHA256()
            hash.update(data: Data(text.utf8))
            hash.update(data: Data([0]))
            hash.update(data: Data(app.utf8))
            return hash.finalize()
        }
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private let path: String
    private var db: OpaquePointer?

    static func open(in directory: URL) throws -> SearchIndex {
        do {
            return try SearchIndex(directory: directory)
        } catch let error as NSError where error.domain == "ClipDeck.SearchIndex"
            && [Int(SQLITE_CORRUPT), Int(SQLITE_NOTADB)].contains(error.code) {
            // Only discard the derived index on confirmed corruption, never on a lock or I/O error.
            for suffix in ["-wal", "-shm", "-journal", ""] {
                let file = directory.appendingPathComponent("search.sqlite" + suffix)
                if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            }
            return try SearchIndex(directory: directory)
        }
    }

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
        return NSError(domain: "ClipDeck.SearchIndex", code: Int(sqlite3_errcode(db)), userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static func bind(_ value: String, to statement: OpaquePointer?, at column: Int32) {
        sqlite3_bind_text(statement, column, value, Int32(value.utf8.count), transient)
    }

    private static func text(in statement: OpaquePointer?, at column: Int32) -> String {
        guard let bytes = sqlite3_column_text(statement, column) else { return "" }
        let count = Int(sqlite3_column_bytes(statement, column))
        return String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
    }

    public func upsert(itemID: UUID, text: String, app: String, inserting: Bool = false) {
        do {
            if !inserting {
                try execute("BEGIN IMMEDIATE")
                try remove([itemID])
            }
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, "INSERT INTO item_fts (text, app, item_id) VALUES (?, ?, ?)", -1, &stmt, nil) == SQLITE_OK
            else { throw databaseError() }
            Self.bind(text, to: stmt, at: 1)
            Self.bind(app, to: stmt, at: 2)
            Self.bind(itemID.uuidString, to: stmt, at: 3)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw databaseError() }
            if !inserting { try execute("COMMIT") }
        } catch {
            if !inserting { try? execute("ROLLBACK") }
            NSLog("ClipDeck index update failed: %@", error.localizedDescription)
        }
    }

    public func delete(itemID: UUID) { delete(itemIDs: [itemID]) }

    func delete(itemIDs: [UUID]) {
        do { try remove(itemIDs) }
        catch { NSLog("ClipDeck index deletion failed: %@", error.localizedDescription) }
    }

    private func remove(_ ids: [UUID]) throws {
        guard !ids.isEmpty else { return }
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = "DELETE FROM item_fts WHERE item_id IN (\(placeholders))"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw databaseError() }
        for (offset, id) in ids.enumerated() { Self.bind(id.uuidString, to: stmt, at: Int32(offset + 1)) }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw databaseError() }
    }

    func reader() throws -> SearchIndex {
        try SearchIndex(path: path, flags: SQLITE_OPEN_READONLY)
    }

    /// Uses a separate connection so the snapshot can be read off the main actor.
    func itemsNeedingRepair(expected: [UUID: SHA256.Digest]) throws -> (missing: Set<UUID>, changed: Set<UUID>) {
        let reader = try reader()
        var missing = expected
        var changed: Set<UUID> = []
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(reader.db, "SELECT item_id, text, app FROM item_fts", -1, &stmt, nil) == SQLITE_OK
        else { throw reader.databaseError() }
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_DONE:
                return (Set(missing.keys), changed)
            case SQLITE_ROW:
                guard let id = UUID(uuidString: Self.text(in: stmt, at: 0)) else { continue }
                let row = Entry(text: Self.text(in: stmt, at: 1), app: Self.text(in: stmt, at: 2))
                if missing.removeValue(forKey: id) != row.fingerprint { changed.insert(id) }
            default:
                throw reader.databaseError()
            }
        }
    }

    /// Prefix-matching AND query. Each user token becomes `"token"*`; tokens are ANDed.
    public func search(_ query: String, limit: Int? = 200, newestFirst: Bool = false) -> [UUID] {
        let tokens = query
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .map { $0.replacingOccurrences(of: "\"", with: "\"\"") }
        guard !tokens.isEmpty else { return [] }
        let match = tokens.map { "\"\($0)\"*" }.joined(separator: " ")

        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let order = newestFirst ? " ORDER BY rowid DESC" : ""
        let sql = "SELECT item_id FROM item_fts WHERE item_fts MATCH ?" + order + (limit.map { " LIMIT \($0)" } ?? "")
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        Self.bind(match, to: stmt, at: 1)
        var result: [UUID] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if result.count % 256 == 0, Task.isCancelled { return [] }
            if let uuid = UUID(uuidString: Self.text(in: stmt, at: 0)) { result.append(uuid) }
        }
        return result
    }
}
