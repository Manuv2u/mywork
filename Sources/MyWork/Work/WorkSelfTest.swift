import Foundation

/// `MyWork --worktest`: verifies planner, quick-add, availability, recurrence, progress and DB isolation on a temporary database.
enum WorkSelfTest {
    static func run() -> Int32 {
        var fails = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print((ok ? "✓ " : "✗ ") + name + (detail.isEmpty ? "" : " — \(detail)")); if !ok { fails += 1 }
        }
        var s = WorkSettings(); s.timeZoneID = "Asia/Kolkata"
        let p = Planner(settings: s)
        let monday = p.date(fromKey: "2026-11-30")!   // a Monday

        // Quick add
        let q = p.parseQuickAdd("Work on AWS EC2 cost optimization for 2 hours at 3pm #ec2 !high due fri", now: monday)
        check("quick-add title", q.title == "Work on AWS EC2 cost optimization", q.title)
        check("quick-add duration", q.durationMin == 120, "\(q.durationMin ?? -1)")
        check("quick-add start 15:00 IST", q.start.map { p.fmtTest($0) } == "2026-11-30 15:00", q.start.map { p.fmtTest($0) } ?? "nil")
        check("quick-add priority/project/due", q.priority == .high && q.projectHint == "ec2" && q.due.map(p.dayKey) == "2026-12-04", "\(q.due.map(p.dayKey) ?? "nil")")
        let q2 = p.parseQuickAdd("Review PR 30m tomorrow", now: monday)
        check("quick-add minutes + tomorrow", q2.durationMin == 30 && q2.day.map(p.dayKey) == "2026-12-01" && q2.title == "Review PR", "\(q2)")

        // Availability: 9:30–18:30 (540m), break 60m, meetings 10:00–11:00 and 10:30–11:30 (overlap → 90m), planned 14:00–16:00
        func ev(_ h1: Int, _ m1: Int, _ h2: Int, _ m2: Int, _ ext: Bool = true) -> CalEvent {
            var e = CalEvent(); e.title = "m"; e.start = p.at(monday, minutes: h1 * 60 + m1); e.end = p.at(monday, minutes: h2 * 60 + m2); e.source = ext ? "google" : "local"; return e
        }
        var t = WorkTask(); t.title = "deep work"; t.plannedStart = p.at(monday, minutes: 14 * 60); t.plannedEnd = p.at(monday, minutes: 16 * 60)
        let items = p.items(in: DateInterval(start: monday, end: p.dayEnd(monday)), events: [ev(10, 0, 11, 0), ev(10, 30, 11, 30)], tasks: [t], milestones: [], projects: [:])
        let a = p.availability(day: monday, items: items)
        check("work minutes", a.workMin == 540, "\(a.workMin)")
        check("overlapping meetings merged", a.meetingMin == 90, "\(a.meetingMin)")
        check("focus = work − meetings − break", a.focusMin == 390, "\(a.focusMin)")
        check("remaining = focus − planned", a.remainingMin == 270, "\(a.remainingMin)")
        check("free slots exclude busy", a.freeSlots.allSatisfy { s in !items.filter(\.isMeeting).contains { $0.start < s.end && $0.end > s.start } }, "\(a.freeSlots.count) slots")
        let sat = p.cal.date(byAdding: .day, value: 5, to: monday)!
        check("weekend not a work day", !p.availability(day: sat, items: []).isWorkDay)

        // Recurrence
        var r = CalEvent(); r.start = p.at(monday, minutes: 600); r.end = r.start.addingTimeInterval(1800); r.recurrence = .weekdays
        let occ = p.occurrences(of: r, in: DateInterval(start: monday, end: p.cal.date(byAdding: .day, value: 14, to: monday)!))
        check("weekday recurrence = 10 in 2 weeks", occ.count == 10, "\(occ.count)")

        // Progress is never inflated
        var t1 = WorkTask(); t1.estimateMin = 60; t1.status = .completed
        var t2 = WorkTask(); t2.estimateMin = 180; t2.status = .inProgress
        var t3 = WorkTask(); t3.status = .cancelled
        let pr = Planner.progress(tasks: [t1, t2, t3], milestones: [], manual: 0.9)
        check("effort-weighted progress (cancelled excluded, manual ignored)", abs(pr.value - 0.25) < 0.001, "\(pr.value)")

        // DB: upsert, unique external ids, user isolation
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mywork-test-\(UUID().uuidString).sqlite")
        let db = WorkDB(path: tmp)
        var task = WorkTask(); task.title = "db test"
        try? db.upsert("tasks", task.values); task.title = "db test 2"; try? db.upsert("tasks", task.values)
        check("task upsert (no duplicate)", db.query("SELECT title FROM tasks").map { $0.str("title") ?? "" } == ["db test 2"])
        var e = CalEvent(); e.title = "x"; e.source = "google"; e.calendarID = "primary"; e.externalID = "abc"
        try? db.upsert("events", e.values)
        var e2 = e; e2.id = newID()
        let dup = (try? db.upsert("events", e2.values)) == nil
        check("external event id is unique per source/calendar", dup && db.query("SELECT COUNT(*) AS n FROM events").first?.int("n") == 1)
        try? db.exec("INSERT INTO tasks(id,user_id,title) VALUES('other','someone-else','hidden')")
        check("user isolation in queries", db.query("SELECT * FROM tasks WHERE user_id=?", [db.userID]).count == 1)
        check("audit log", { db.audit("create", "task", task.id); return db.query("SELECT COUNT(*) AS n FROM audit_log").first?.int("n") == 1 }())
        try? FileManager.default.removeItem(at: tmp)
        print(fails == 0 ? "ALL PASSED" : "\(fails) FAILED")
        return fails == 0 ? 0 : 1
    }
}

extension Planner {
    func fmtTest(_ d: Date) -> String { let f = DateFormatter(); f.timeZone = settings.timeZone; f.dateFormat = "yyyy-MM-dd HH:mm"; return f.string(from: d) }
}
