import Foundation
import SQLite3

/// SQLite FTS5 full-text index mirroring CoreData content.
/// Updated after each successful CoreData save; `rebuild` repairs any drift.
public final class SearchIndex: @unchecked Sendable {
    private var db: OpaquePointer?

    public init(directory: URL) throws {
        let path = directory.appendingPathComponent("search.sqlite").path
        if sqlite3_open(path, &db) != SQLITE_OK {
            throw NSError(domain: "ClipDeck.SearchIndex", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Cannot open search index at \(path)"])
        }
        try execute("""
            CREATE VIRTUAL TABLE IF NOT EXISTS item_fts
            USING fts5(text, app, item_id UNINDEXED)
            """)
    }

    deinit { sqlite3_close(db) }

    private func execute(_ sql: String) throws {
        if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK {
            throw NSError(domain: "ClipDeck.SearchIndex", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: lastErrorMessage()])
        }
    }

    private func lastErrorMessage() -> String {
        if let cString = sqlite3_errmsg(db) { return String(cString: cString) }
        return "unknown sqlite error"
    }

    public func upsert(itemID: UUID, text: String, app: String) {
        delete(itemID: itemID)
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "INSERT INTO item_fts (text, app, item_id) VALUES (?, ?, ?)", -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_text(stmt, 1, (text as NSString).utf8String, -1, nil)
        sqlite3_bind_text(stmt, 2, (app as NSString).utf8String, -1, nil)
        sqlite3_bind_text(stmt, 3, (itemID.uuidString as NSString).utf8String, -1, nil)
        sqlite3_step(stmt)
    }

    public func delete(itemID: UUID) {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "DELETE FROM item_fts WHERE item_id = ?", -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_text(stmt, 1, (itemID.uuidString as NSString).utf8String, -1, nil)
        sqlite3_step(stmt)
    }

    public func clear() { try? execute("DELETE FROM item_fts") }

    /// Prefix-matching AND query. Each user token becomes `"token"*`; tokens are ANDed.
    public func search(_ query: String, limit: Int = 200) -> [UUID] {
        let tokens = query
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .map { $0.replacingOccurrences(of: "\"", with: "\"\"") }
        guard !tokens.isEmpty else { return [] }
        let match = tokens.map { "\"\($0)\"*" }.joined(separator: " ")

        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = "SELECT item_id FROM item_fts WHERE item_fts MATCH ? LIMIT \(Int(limit))"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        sqlite3_bind_text(stmt, 1, (match as NSString).utf8String, -1, nil)
        var result: [UUID] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cString = sqlite3_column_text(stmt, 0) {
                let raw = String(cString: cString)
                if let uuid = UUID(uuidString: raw) { result.append(uuid) }
            }
        }
        return result
    }
}
