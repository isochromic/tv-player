import Foundation
import SQLite3

/// The saved Movies and Series catalog of one playlist, in a small SQLite database.
///
/// Opened only when Movies/Series (or Settings > Library) needs it, never at launch.
/// WAL mode plus a separate reading connection means screens keep reading the old catalog while a
/// sync writes the new one in a single transaction: the new list appears all at once when it
/// commits, and a cancelled sync leaves the old one untouched.
public final class VodStore: @unchecked Sendable {
    public let url: URL
    private let reader: Connection
    private let writer: Connection

    public static func fileURL(playlistId: String, directory: URL? = nil) -> URL {
        (directory ?? LiveCacheStore().directory).appendingPathComponent("vod_\(playlistId).sqlite")
    }

    public init(playlistId: String, directory: URL? = nil) throws {
        url = Self.fileURL(playlistId: playlistId, directory: directory)
        writer = try Connection(url)
        try writer.exec("PRAGMA journal_mode=WAL")
        try writer.exec("PRAGMA synchronous=NORMAL")
        try writer.exec("""
            CREATE TABLE IF NOT EXISTS items(
              kind TEXT NOT NULL, id TEXT NOT NULL, name TEXT NOT NULL, words TEXT NOT NULL,
              category TEXT NOT NULL, poster TEXT, rating REAL, year INTEGER, added REAL, ext TEXT,
              PRIMARY KEY(kind, id)) WITHOUT ROWID;
            CREATE INDEX IF NOT EXISTS items_cat ON items(kind, category);
            CREATE INDEX IF NOT EXISTS items_added ON items(kind, added);
            CREATE TABLE IF NOT EXISTS categories(
              kind TEXT NOT NULL, id TEXT NOT NULL, name TEXT NOT NULL, pos INTEGER NOT NULL,
              PRIMARY KEY(kind, id));
            CREATE TABLE IF NOT EXISTS meta(kind TEXT PRIMARY KEY, synced_at REAL, count INTEGER);
            """)
        reader = try Connection(url)
    }

    /// Deletes a playlist's saved catalog (when the playlist is removed).
    public static func remove(playlistId: String, directory: URL? = nil) {
        let u = fileURL(playlistId: playlistId, directory: directory)
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: u.path + suffix))
        }
    }

    // MARK: Reading (safe from any thread)

    public struct Summary: Sendable, Equatable {
        public var syncedAt: Date?
        public var count: Int
    }

    /// When the full catalog was last saved, and how many titles it has. Nil if never synced.
    public func summary(_ kind: ContentKind) -> Summary? {
        reader.query("SELECT synced_at, count FROM meta WHERE kind = ?", [.text(kind.rawValue)]) { s in
            Summary(syncedAt: s.double(0).map { Date(timeIntervalSince1970: $0) }, count: s.int(1) ?? 0)
        }.first
    }

    public func categories(_ kind: ContentKind) -> [ChannelCategory] {
        reader.query("SELECT id, name FROM categories WHERE kind = ? ORDER BY pos", [.text(kind.rawValue)]) { s in
            ChannelCategory(id: s.text(0) ?? "", name: s.text(1) ?? "")
        }
    }

    public func items(_ kind: ContentKind, category: String, limit: Int = 200, offset: Int = 0) -> [VodItem] {
        reader.query("SELECT \(Self.columns) FROM items WHERE kind = ? AND category = ? ORDER BY added DESC, name LIMIT ? OFFSET ?",
                     [.text(kind.rawValue), .text(category), .int(limit), .int(offset)], Self.row(kind))
    }

    public func recentlyAdded(_ kind: ContentKind, limit: Int = 40) -> [VodItem] {
        reader.query("SELECT \(Self.columns) FROM items WHERE kind = ? AND added IS NOT NULL ORDER BY added DESC LIMIT ?",
                     [.text(kind.rawValue), .int(limit)], Self.row(kind))
    }

    /// Best-rated titles with a poster, for the featured slider when TMDB isn't available.
    public func topRated(_ kind: ContentKind, limit: Int = 60) -> [VodItem] {
        reader.query("SELECT \(Self.columns) FROM items WHERE kind = ? AND rating IS NOT NULL AND rating <= 10 AND poster IS NOT NULL AND poster != '' ORDER BY rating DESC, added DESC LIMIT ?",
                     [.text(kind.rawValue), .int(limit)], Self.row(kind))
    }

    public func item(_ kind: ContentKind, id: String) -> VodItem? {
        reader.query("SELECT \(Self.columns) FROM items WHERE kind = ? AND id = ?", [.text(kind.rawValue), .text(id)], Self.row(kind)).first
    }

    /// Whole-word search: every word typed must start a word of the title.
    public func search(_ kind: ContentKind, _ query: String, limit: Int = 100) -> [VodItem] {
        let words = VodSearch.queryWords(query)
        guard !words.isEmpty else { return [] }
        var sql = "SELECT \(Self.columns) FROM items WHERE kind = ?"
        var args: [SQLValue] = [.text(kind.rawValue)]
        for w in words {
            sql += " AND words LIKE ?"
            args.append(.text("% \(w)%"))
        }
        sql += " ORDER BY added DESC LIMIT ?"
        args.append(.int(limit))
        return reader.query(sql, args, Self.row(kind))
    }

    private static let columns = "id, name, category, poster, rating, year, added, ext"

    private static func row(_ kind: ContentKind) -> (Statement) -> VodItem {
        { s in
            VodItem(kind: kind, itemId: s.text(0) ?? "", name: s.text(1) ?? "", categoryId: s.text(2) ?? "",
                    poster: s.text(3), rating: s.double(4), year: s.int(5),
                    added: s.double(6).map { Date(timeIntervalSince1970: $0) }, ext: s.text(7))
        }
    }

    // MARK: Writing (one sync at a time)

    /// Replaces one category's titles (a shelf loaded on its own, before the full catalog exists).
    public func replaceCategory(_ kind: ContentKind, category: String, items: [VodItem]) throws {
        try writer.exec("BEGIN IMMEDIATE")
        do {
            try writer.run("DELETE FROM items WHERE kind = ? AND category = ?", [.text(kind.rawValue), .text(category)])
            try insert(items)
            try writer.exec("COMMIT")
        } catch {
            try? writer.exec("ROLLBACK")
            throw error
        }
    }

    public func saveCategories(_ kind: ContentKind, _ cats: [ChannelCategory]) throws {
        try writer.exec("BEGIN IMMEDIATE")
        do {
            try writer.run("DELETE FROM categories WHERE kind = ?", [.text(kind.rawValue)])
            for (i, c) in cats.enumerated() {
                try writer.run("INSERT OR REPLACE INTO categories(kind, id, name, pos) VALUES(?, ?, ?, ?)",
                               [.text(kind.rawValue), .text(c.id), .text(c.name), .int(i)])
            }
            try writer.exec("COMMIT")
        } catch {
            try? writer.exec("ROLLBACK")
            throw error
        }
    }

    /// A full catalog replacement. Readers see the old catalog until `commit()`.
    public final class Replacement {
        private let store: VodStore
        private let kind: ContentKind
        public private(set) var count = 0
        private var open = true

        init(store: VodStore, kind: ContentKind) throws {
            self.store = store
            self.kind = kind
            try store.writer.exec("BEGIN IMMEDIATE")
            try store.writer.run("DELETE FROM items WHERE kind = ?", [.text(kind.rawValue)])
        }

        public func add(_ items: [VodItem]) throws {
            try store.insert(items)
            count += items.count
        }

        public func commit(at date: Date = Date()) throws {
            guard open else { return }
            try store.writer.run("INSERT OR REPLACE INTO meta(kind, synced_at, count) VALUES(?, ?, ?)",
                                 [.text(kind.rawValue), .real(date.timeIntervalSince1970), .int(count)])
            try store.writer.exec("COMMIT")
            open = false
        }

        public func cancel() {
            guard open else { return }
            try? store.writer.exec("ROLLBACK")
            open = false
        }

        deinit { cancel() }
    }

    public func beginReplacement(_ kind: ContentKind) throws -> Replacement {
        try Replacement(store: self, kind: kind)
    }

    fileprivate func insert(_ items: [VodItem]) throws {
        let sql = "INSERT OR REPLACE INTO items(kind, id, name, words, category, poster, rating, year, added, ext) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
        try writer.withStatement(sql) { s in
            for it in items {
                try s.bindAndStep([.text(it.kind.rawValue), .text(it.itemId), .text(it.name), .text(VodSearch.words(it.name)),
                                   .text(it.categoryId), .text(it.poster), .real(it.rating), .int(it.year),
                                   .real(it.added?.timeIntervalSince1970), .text(it.ext)])
            }
        }
    }
}

// MARK: - A tiny SQLite wrapper

public struct VodStoreError: LocalizedError {
    public let message: String
    public var errorDescription: String? { "Couldn't save the catalog (\(message))." }
}

/// A value bound to a statement; nil binds NULL.
enum SQLValue {
    case text(String?)
    case int(Int?)
    case real(Double?)
}

private let SQLITE_TRANSIENT_PTR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class Connection {
    private var db: OpaquePointer?
    private let lock = NSLock()

    init(_ url: URL) throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        if sqlite3_open_v2(url.path, &db, flags, nil) != SQLITE_OK {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(db)
            db = nil
            throw VodStoreError(message: msg)
        }
        sqlite3_busy_timeout(db, 5000)
    }

    deinit { sqlite3_close(db) }

    private func error() -> VodStoreError {
        VodStoreError(message: db.map { String(cString: sqlite3_errmsg($0)) } ?? "no database")
    }

    func exec(_ sql: String) throws {
        lock.lock(); defer { lock.unlock() }
        if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK { throw error() }
    }

    func run(_ sql: String, _ args: [SQLValue]) throws {
        try withStatement(sql) { try $0.bindAndStep(args) }
    }

    func withStatement(_ sql: String, _ body: (Statement) throws -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw error() }
        defer { sqlite3_finalize(stmt) }
        try body(Statement(stmt: stmt, db: db))
    }

    /// Runs a query; returns no rows on any error (a missing catalog just looks empty).
    func query<T>(_ sql: String, _ args: [SQLValue], _ map: (Statement) -> T) -> [T] {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        let s = Statement(stmt: stmt, db: db)
        s.bind(args)
        var out: [T] = []
        while sqlite3_step(stmt) == SQLITE_ROW { out.append(map(s)) }
        return out
    }
}

final class Statement {
    let stmt: OpaquePointer
    let db: OpaquePointer?

    init(stmt: OpaquePointer, db: OpaquePointer?) {
        self.stmt = stmt
        self.db = db
    }

    func bind(_ args: [SQLValue]) {
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        for (i, a) in args.enumerated() {
            let idx = Int32(i + 1)
            switch a {
            case .text(let v?): sqlite3_bind_text(stmt, idx, v, -1, SQLITE_TRANSIENT_PTR)
            case .int(let v?): sqlite3_bind_int64(stmt, idx, Int64(v))
            case .real(let v?): sqlite3_bind_double(stmt, idx, v)
            default: sqlite3_bind_null(stmt, idx)
            }
        }
    }

    func bindAndStep(_ args: [SQLValue]) throws {
        bind(args)
        let rc = sqlite3_step(stmt)
        if rc != SQLITE_DONE && rc != SQLITE_ROW {
            throw VodStoreError(message: db.map { String(cString: sqlite3_errmsg($0)) } ?? "step failed")
        }
    }

    func text(_ i: Int32) -> String? {
        guard sqlite3_column_type(stmt, i) != SQLITE_NULL, let c = sqlite3_column_text(stmt, i) else { return nil }
        return String(cString: c)
    }

    func double(_ i: Int32) -> Double? {
        sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, i)
    }

    func int(_ i: Int32) -> Int? {
        sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(stmt, i))
    }
}
