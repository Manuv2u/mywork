import Foundation
import SQLite3

typealias Row = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func str(_ k: String) -> String? { self[k] as? String }
    func dbl(_ k: String) -> Double? { (self[k] as? Double) ?? (self[k] as? Int64).map(Double.init) }
    func int(_ k: String) -> Int? { (self[k] as? Int64).map(Int.init) ?? (self[k] as? Double).map { Int($0) } }
    func date(_ k: String) -> Date? { dbl(k).map { Date(timeIntervalSince1970: $0) } }
    func bool(_ k: String) -> Bool { (int(k) ?? 0) != 0 }
}

/// Local SQLite store for the work modules. Every row carries user_id for future multi-user isolation.
final class WorkDB {
    static let shared = WorkDB()
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    private let TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    let userID: String = NSUserName()

    private static let migrations: [String] = [
        """
        CREATE TABLE IF NOT EXISTS users (id TEXT PRIMARY KEY, name TEXT, created REAL);
        CREATE TABLE IF NOT EXISTS settings (user_id TEXT, key TEXT, value TEXT, PRIMARY KEY(user_id, key));
        CREATE TABLE IF NOT EXISTS projects (id TEXT PRIMARY KEY, user_id TEXT NOT NULL, name TEXT NOT NULL, description TEXT, start REAL, target REAL,
            status TEXT, priority INTEGER, owner TEXT, goal_id TEXT, notes TEXT, created REAL, updated REAL);
        CREATE TABLE IF NOT EXISTS goals (id TEXT PRIMARY KEY, user_id TEXT NOT NULL, title TEXT NOT NULL, description TEXT, category TEXT, horizon TEXT,
            start REAL, target REAL, priority INTEGER, status TEXT, manual_progress REAL, created REAL, updated REAL);
        CREATE TABLE IF NOT EXISTS milestones (id TEXT PRIMARY KEY, user_id TEXT NOT NULL, title TEXT NOT NULL, due REAL, done INTEGER DEFAULT 0,
            project_id TEXT, goal_id TEXT, created REAL);
        CREATE TABLE IF NOT EXISTS tasks (id TEXT PRIMARY KEY, user_id TEXT NOT NULL, title TEXT NOT NULL, description TEXT, project_id TEXT, goal_id TEXT,
            priority INTEGER, status TEXT, due REAL, planned_day REAL, planned_start REAL, planned_end REAL, estimate_min INTEGER, actual_min INTEGER,
            assignee TEXT, notes TEXT, source TEXT, source_ref TEXT, created REAL, completed REAL, updated REAL);
        CREATE TABLE IF NOT EXISTS task_deps (task_id TEXT, depends_on TEXT, PRIMARY KEY(task_id, depends_on));
        CREATE TABLE IF NOT EXISTS events (id TEXT PRIMARY KEY, user_id TEXT NOT NULL, kind TEXT, title TEXT NOT NULL, notes TEXT, location TEXT, url TEXT,
            start REAL NOT NULL, end_ts REAL NOT NULL, all_day INTEGER DEFAULT 0, recurrence TEXT, recurrence_until REAL, reminder_min INTEGER,
            priority INTEGER, project_id TEXT, goal_id TEXT, task_id TEXT, attendees TEXT, completed INTEGER DEFAULT 0,
            source TEXT NOT NULL DEFAULT 'local', calendar_id TEXT NOT NULL DEFAULT '', external_id TEXT NOT NULL DEFAULT '',
            organizer TEXT, status TEXT, recurring_info TEXT, calendar_name TEXT, read_only INTEGER DEFAULT 0, created REAL, updated REAL,
            UNIQUE(user_id, source, calendar_id, external_id));
        CREATE TABLE IF NOT EXISTS calendar_connections (id TEXT PRIMARY KEY, user_id TEXT NOT NULL, provider TEXT, account TEXT, calendar_ids TEXT,
            enabled INTEGER DEFAULT 1, last_sync REAL, last_error TEXT, created REAL);
        CREATE TABLE IF NOT EXISTS journal (id TEXT PRIMARY KEY, user_id TEXT NOT NULL, day TEXT NOT NULL, accomplishments TEXT, in_progress TEXT,
            blockers TEXT, decisions TEXT, notes TEXT, tomorrow TEXT, created REAL, updated REAL, UNIQUE(user_id, day));
        CREATE TABLE IF NOT EXISTS day_summaries (user_id TEXT, day TEXT, meeting_min REAL, focus_min REAL, planned_min REAL, completed_tasks INTEGER,
            completed_est_min REAL, actual_min REAL, PRIMARY KEY(user_id, day));
        CREATE TABLE IF NOT EXISTS audit_log (ts REAL, user_id TEXT, action TEXT, entity TEXT, entity_id TEXT, detail TEXT);
        CREATE INDEX IF NOT EXISTS ix_tasks_user_status ON tasks(user_id, status);
        CREATE INDEX IF NOT EXISTS ix_tasks_due ON tasks(user_id, due);
        CREATE INDEX IF NOT EXISTS ix_tasks_planned ON tasks(user_id, planned_day);
        CREATE INDEX IF NOT EXISTS ix_events_user_start ON events(user_id, start);
        CREATE INDEX IF NOT EXISTS ix_events_source ON events(user_id, source, calendar_id);
        CREATE INDEX IF NOT EXISTS ix_goals_user ON goals(user_id, status);
        CREATE INDEX IF NOT EXISTS ix_projects_user ON projects(user_id, status);
        CREATE INDEX IF NOT EXISTS ix_milestones ON milestones(user_id, due);
        CREATE INDEX IF NOT EXISTS ix_audit ON audit_log(user_id, ts);
        """,
    ]

    init(path: URL? = nil) {
        let url = path ?? DiskCache.shared.dir.appendingPathComponent("work.sqlite")
        if sqlite3_open(url.path, &db) == SQLITE_OK {
            sqlite3_exec(db, "PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON;", nil, nil, nil)
            migrate()
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            try? exec("INSERT OR IGNORE INTO users(id, name, created) VALUES(?,?,?)", [userID, NSFullUserName(), Date()])
        }
    }

    private func migrate() {
        let current = query("PRAGMA user_version").first?.int("user_version") ?? 0
        for (i, m) in Self.migrations.enumerated() where i >= current {
            sqlite3_exec(db, "BEGIN; \(m) PRAGMA user_version=\(i + 1); COMMIT;", nil, nil, nil)
        }
    }

    private func bind(_ stmt: OpaquePointer?, _ args: [Any?]) {
        for (i, a) in args.enumerated() {
            let idx = Int32(i + 1)
            switch a {
            case nil: sqlite3_bind_null(stmt, idx)
            case let v as String: sqlite3_bind_text(stmt, idx, v, -1, TRANSIENT)
            case let v as Int: sqlite3_bind_int64(stmt, idx, Int64(v))
            case let v as Int64: sqlite3_bind_int64(stmt, idx, v)
            case let v as Double: sqlite3_bind_double(stmt, idx, v)
            case let v as Bool: sqlite3_bind_int64(stmt, idx, v ? 1 : 0)
            case let v as Date: sqlite3_bind_double(stmt, idx, v.timeIntervalSince1970)
            default: sqlite3_bind_text(stmt, idx, String(describing: a!), -1, TRANSIENT)
            }
        }
    }

    enum DBError: LocalizedError { case sql(String); var errorDescription: String? { if case .sql(let m) = self { return m }; return nil } }

    func exec(_ sql: String, _ args: [Any?] = []) throws {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw DBError.sql(String(cString: sqlite3_errmsg(db))) }
        defer { sqlite3_finalize(stmt) }
        bind(stmt, args)
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw DBError.sql(String(cString: sqlite3_errmsg(db))) }
    }

    func query(_ sql: String, _ args: [Any?] = []) -> [Row] {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        bind(stmt, args)
        var rows: [Row] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            var r: Row = [:]
            for c in 0..<sqlite3_column_count(stmt) {
                let name = String(cString: sqlite3_column_name(stmt, c))
                switch sqlite3_column_type(stmt, c) {
                case SQLITE_INTEGER: r[name] = sqlite3_column_int64(stmt, c)
                case SQLITE_FLOAT: r[name] = sqlite3_column_double(stmt, c)
                case SQLITE_TEXT: r[name] = String(cString: sqlite3_column_text(stmt, c))
                default: break
                }
            }
            rows.append(r)
        }
        return rows
    }

    func transaction(_ body: () throws -> Void) rethrows {
        lock.lock(); defer { lock.unlock() }
        sqlite3_exec(db, "BEGIN", nil, nil, nil)
        do { try body(); sqlite3_exec(db, "COMMIT", nil, nil, nil) } catch { sqlite3_exec(db, "ROLLBACK", nil, nil, nil); throw error }
    }

    /// INSERT … ON CONFLICT(id) DO UPDATE for user-owned rows.
    func upsert(_ table: String, _ values: [String: Any?]) throws {
        var v = values
        v["user_id"] = userID
        let cols = v.keys.sorted()
        let sql = "INSERT INTO \(table) (\(cols.joined(separator: ","))) VALUES (\(cols.map { _ in "?" }.joined(separator: ","))) " +
            "ON CONFLICT(id) DO UPDATE SET \(cols.filter { $0 != "id" && $0 != "created" }.map { "\($0)=excluded.\($0)" }.joined(separator: ","))"
        try exec(sql, cols.map { v[$0] ?? nil })
    }

    func delete(_ table: String, id: String) throws {
        try exec("DELETE FROM \(table) WHERE id=? AND user_id=?", [id, userID])
    }

    func audit(_ action: String, _ entity: String, _ id: String, _ detail: String = "") {
        try? exec("INSERT INTO audit_log(ts,user_id,action,entity,entity_id,detail) VALUES(?,?,?,?,?,?)",
                  [Date(), userID, action, entity, id, String(Redact.text(detail).prefix(300))])
    }

    func setting(_ key: String) -> String? { query("SELECT value FROM settings WHERE user_id=? AND key=?", [userID, key]).first?.str("value") }
    func setSetting(_ key: String, _ value: String?) {
        try? exec("INSERT INTO settings(user_id,key,value) VALUES(?,?,?) ON CONFLICT(user_id,key) DO UPDATE SET value=excluded.value", [userID, key, value])
    }
}
