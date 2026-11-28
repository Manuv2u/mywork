import Foundation
import SQLite3

/// Local usage history (SQLite in ~/Library/Application Support/MyWork). Metrics only – never credentials.
final class History {
    static let shared = History()
    private var db: OpaquePointer?
    private let lock = NSLock()
    private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    struct Stat { let cpuP95: Double; let memMax: Double; let samples: Int; let windowH: Double }

    init() {
        let url = DiskCache.shared.dir.appendingPathComponent("history.sqlite")
        if sqlite3_open(url.path, &db) == SQLITE_OK {
            exec("PRAGMA journal_mode=WAL")
            exec("""
            CREATE TABLE IF NOT EXISTS samples (ts REAL, ctx TEXT, kind TEXT, ns TEXT, pod TEXT, container TEXT, node TEXT, workload TEXT, cpu REAL, mem REAL);
            CREATE INDEX IF NOT EXISTS ix_wl ON samples(ctx, kind, ns, workload, container, ts);
            CREATE INDEX IF NOT EXISTS ix_pod ON samples(ctx, ns, pod, ts);
            CREATE INDEX IF NOT EXISTS ix_node ON samples(ctx, node, ts);
            """)
        }
    }

    private func exec(_ sql: String) { sqlite3_exec(db, sql, nil, nil, nil) }

    func record(_ s: KubeSnapshot, retentionDays: Int) {
        guard s.metricsSource != nil else { return }
        lock.lock(); defer { lock.unlock() }
        let ts = Date().timeIntervalSince1970, ctx = s.context.name
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT INTO samples VALUES (?,?,?,?,?,?,?,?,?,?)", -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        exec("BEGIN")
        func row(_ kind: String, _ ns: String?, _ pod: String?, _ c: String?, _ node: String?, _ wl: String?, _ cpu: Double?, _ mem: Double?) {
            sqlite3_reset(stmt)
            sqlite3_bind_double(stmt, 1, ts)
            for (i, v) in [ctx, kind, ns, pod, c, node, wl].enumerated() {
                if let v { sqlite3_bind_text(stmt, Int32(i + 2), v, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, Int32(i + 2)) }
            }
            sqlite3_bind_double(stmt, 9, cpu ?? 0)
            sqlite3_bind_double(stmt, 10, mem ?? 0)
            sqlite3_step(stmt)
        }
        for n in s.nodes where n.cpuUse != nil { row("node", nil, nil, nil, n.name, n.nodegroup, n.cpuUse, n.memUse) }
        for p in s.pods where p.active {
            for c in p.containers where c.cpuUse != nil { row("container", p.namespace, p.name, c.name, p.node, p.workload, c.cpuUse, c.memUse) }
        }
        exec("COMMIT")
        exec("DELETE FROM samples WHERE ts < \(ts - Double(retentionDays) * 86400)")
    }

    private func query(_ sql: String, _ binds: [String]) -> [(Double, Double, Double)] {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        for (i, b) in binds.enumerated() { sqlite3_bind_text(stmt, Int32(i + 1), b, -1, SQLITE_TRANSIENT) }
        var out: [(Double, Double, Double)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append((sqlite3_column_double(stmt, 0), sqlite3_column_double(stmt, 1), sqlite3_column_double(stmt, 2)))
        }
        return out
    }

    func nodeSeries(ctx: String, node: String) -> [(Date, Double, Double)] {
        query("SELECT ts, cpu, mem FROM samples WHERE ctx=? AND kind='node' AND node=? ORDER BY ts", [ctx, node]).map { (Date(timeIntervalSince1970: $0.0), $0.1, $0.2) }
    }

    func containerSeries(ctx: String, ns: String, pod: String, container: String) -> [(Date, Double, Double)] {
        query("SELECT ts, cpu, mem FROM samples WHERE ctx=? AND kind='container' AND ns=? AND pod=? AND container=? ORDER BY ts", [ctx, ns, pod, container])
            .map { (Date(timeIntervalSince1970: $0.0), $0.1, $0.2) }
    }

    /// p95 CPU and peak memory per workload container.
    func stat(ctx: String, ns: String, workload: String, container: String) -> Stat? {
        let rows = query("SELECT ts, cpu, mem FROM samples WHERE ctx=? AND kind='container' AND ns=? AND workload=? AND container=? ORDER BY ts",
                         [ctx, ns, workload, container])
        guard rows.count >= 2 else { return nil }
        let cpu = rows.map(\.1).sorted()
        return Stat(cpuP95: cpu[min(cpu.count - 1, Int(Double(cpu.count) * 0.95))], memMax: rows.map(\.2).max() ?? 0,
                    samples: rows.count, windowH: (rows.last!.0 - rows.first!.0) / 3600)
    }

    func maxWindowHours(ctx: String) -> Double {
        let r = query("SELECT MIN(ts), MAX(ts), COUNT(*) FROM samples WHERE ctx=? AND kind='node'", [ctx])
        guard let f = r.first, f.2 > 1 else { return 0 }
        return (f.1 - f.0) / 3600
    }
}
