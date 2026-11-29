import AppKit
import CryptoKit
import Foundation
import LocalAuthentication
import SwiftUI
import UserNotifications

@MainActor
final class WorkStore: ObservableObject {
    let db = WorkDB.shared
    @Published var tasks: [WorkTask] = []
    @Published var goals: [Goal] = []
    @Published var projects: [Project] = []
    @Published var milestones: [Milestone] = []
    @Published var events: [CalEvent] = []
    @Published var journal: [String: JournalEntry] = [:]
    @Published var connections: [CalendarConnection] = []
    @Published var settings = WorkSettings() { didSet { if settings != oldValue { saveSettings(); scheduleReminders() } } }
    @Published var syncing = false
    @Published var syncMessage: String?
    @Published var locked = true
    @Published var lastError: String?
    @Published var today = Date()

    private var syncTimer: Timer?
    private var dayTimer: Timer?
    var planner: Planner { Planner(settings: settings) }
    var projectsByID: [String: Project] { Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) }) }
    var goalsByID: [String: Goal] { Dictionary(uniqueKeysWithValues: goals.map { ($0.id, $0) }) }

    init() {
        loadSettings()
        reload()
        locked = settings.appLock
    }

    func start() {
        syncTimer?.invalidate()
        syncTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { _ in Task { @MainActor in self.syncCalendars() } }
        dayTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in Task { @MainActor in
            if !Calendar.current.isDate(self.today, inSameDayAs: Date()) { self.snapshotDay(self.today) }
            self.today = Date()
        } }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in if self.settings.appLock { self.locked = true } }
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { _ in
            Task { @MainActor in if self.settings.appLock { self.locked = true } }
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        scheduleReminders()
        syncCalendars()
        snapshotDay(Calendar.current.date(byAdding: .day, value: -1, to: Date())!)
    }

    // MARK: Lock (local authentication: Touch ID or the Mac password)
    func unlock() {
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else { locked = false; return }
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "unlock your work data") { ok, _ in
            Task { @MainActor in if ok { self.locked = false } }
        }
    }

    // MARK: Load / settings
    func reload() {
        let u = db.userID
        tasks = db.query("SELECT * FROM tasks WHERE user_id=? ORDER BY created DESC", [u]).map(WorkTask.init(row:))
        let deps = db.query("SELECT task_id, depends_on FROM task_deps WHERE task_id IN (SELECT id FROM tasks WHERE user_id=?)", [u])
        for d in deps { if let i = tasks.firstIndex(where: { $0.id == d.str("task_id") }) { tasks[i].dependsOn.append(d.str("depends_on") ?? "") } }
        goals = db.query("SELECT * FROM goals WHERE user_id=? ORDER BY priority, target", [u]).map(Goal.init(row:))
        projects = db.query("SELECT * FROM projects WHERE user_id=? ORDER BY priority, name", [u]).map(Project.init(row:))
        milestones = db.query("SELECT * FROM milestones WHERE user_id=? ORDER BY due", [u]).map(Milestone.init(row:))
        events = db.query("SELECT * FROM events WHERE user_id=? ORDER BY start", [u]).map(CalEvent.init(row:))
        journal = Dictionary(uniqueKeysWithValues: db.query("SELECT * FROM journal WHERE user_id=?", [u]).map { r in let j = JournalEntry(row: r); return (j.day, j) })
        connections = db.query("SELECT * FROM calendar_connections WHERE user_id=?", [u]).map(CalendarConnection.init(row:))
    }

    private func loadSettings() {
        guard let s = db.setting("work_settings"), let d = s.data(using: .utf8), let j = try? JSONSerialization.jsonObject(with: d) as? J else { return }
        var w = WorkSettings()
        w.timeZoneID = j.s("tz") ?? w.timeZoneID
        w.workStartMin = j.i("ws") ?? w.workStartMin; w.workEndMin = j.i("we") ?? w.workEndMin
        w.breakStartMin = j.i("bs") ?? w.breakStartMin; w.breakEndMin = j.i("be") ?? w.breakEndMin
        if let days = j["days"] as? [Int] { w.workDays = Set(days) }
        w.remindMeetings = j["rm"] as? Bool ?? true; w.meetingLeadMin = j.i("lead") ?? 10; w.remindDeadlines = j["rd"] as? Bool ?? true
        w.remindPlanning = j["rp"] as? Bool ?? true; w.remindReview = j["rr"] as? Bool ?? true; w.remindMilestones = j["rms"] as? Bool ?? true
        w.appLock = j["lock"] as? Bool ?? true; w.appearance = j.s("appearance") ?? "system"
        settings = w
    }

    private func saveSettings() {
        let s = settings
        let j: [String: Any] = ["tz": s.timeZoneID, "ws": s.workStartMin, "we": s.workEndMin, "bs": s.breakStartMin, "be": s.breakEndMin,
                                "days": Array(s.workDays), "rm": s.remindMeetings, "lead": s.meetingLeadMin, "rd": s.remindDeadlines,
                                "rp": s.remindPlanning, "rr": s.remindReview, "rms": s.remindMilestones, "lock": s.appLock, "appearance": s.appearance]
        if let d = try? JSONSerialization.data(withJSONObject: j) { db.setSetting("work_settings", String(data: d, encoding: .utf8)) }
        db.audit("update", "settings", "work_settings")
    }

    // MARK: Validation
    private func clean(_ s: String, max: Int = 500) -> String { String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(max)) }

    private func persist(_ table: String, _ id: String, _ values: [String: Any?], entity: String, title: String, isNew: Bool) {
        do {
            try db.upsert(table, values)
            db.audit(isNew ? "create" : "update", entity, id, title)
        } catch { lastError = "Save failed: \(error.localizedDescription)" }
    }

    // MARK: Tasks
    func save(_ t: WorkTask) {
        var t = t
        t.title = clean(t.title)
        guard !t.title.isEmpty else { lastError = "Task title is required"; return }
        t.description = clean(t.description, max: 20000); t.notes = clean(t.notes, max: 20000)
        if t.status == .completed && t.completed == nil { t.completed = Date() }
        if t.status != .completed { t.completed = nil }
        if let s = t.plannedStart, t.plannedDay == nil { t.plannedDay = planner.dayStart(s) }
        if let s = t.plannedStart, t.plannedEnd == nil { t.plannedEnd = s.addingTimeInterval(Double(t.estimateMin ?? 60) * 60) }
        let isNew = !tasks.contains { $0.id == t.id }
        persist("tasks", t.id, t.values, entity: "task", title: t.title, isNew: isNew)
        try? db.exec("DELETE FROM task_deps WHERE task_id=?", [t.id])
        for d in t.dependsOn where d != t.id { try? db.exec("INSERT OR IGNORE INTO task_deps(task_id, depends_on) VALUES(?,?)", [t.id, d]) }
        if let i = tasks.firstIndex(where: { $0.id == t.id }) { tasks[i] = t } else { tasks.insert(t, at: 0) }
        scheduleReminders()
    }

    func setStatus(_ id: String, _ s: TaskStatus) {
        guard var t = tasks.first(where: { $0.id == id }) else { return }
        t.status = s
        save(t)
    }

    func deleteTask(_ id: String) {
        try? db.delete("tasks", id: id)
        try? db.exec("DELETE FROM task_deps WHERE task_id=? OR depends_on=?", [id, id])
        db.audit("delete", "task", id)
        tasks.removeAll { $0.id == id }
    }

    /// Moves unfinished tasks planned for `day` to the next working day. Status is never changed to completed.
    func carryForward(from day: Date) -> Int {
        var next = planner.cal.date(byAdding: .day, value: 1, to: planner.dayStart(day))!
        while !planner.isWorkDay(next) { next = planner.cal.date(byAdding: .day, value: 1, to: next)! }
        var n = 0
        for t in tasksPlanned(on: day) where t.status.isOpen {
            var c = t
            let offset = next.timeIntervalSince(planner.dayStart(day))
            c.plannedDay = next
            c.plannedStart = t.plannedStart.map { $0.addingTimeInterval(offset) }
            c.plannedEnd = t.plannedEnd.map { $0.addingTimeInterval(offset) }
            save(c); n += 1
        }
        db.audit("carry_forward", "task", "*", "\(n) tasks to \(planner.dayKey(next))")
        return n
    }

    // MARK: Goals / projects / milestones
    func save(_ g: Goal) {
        var g = g; g.title = clean(g.title); guard !g.title.isEmpty else { lastError = "Goal title is required"; return }
        if let m = g.manualProgress { g.manualProgress = min(1, max(0, m)) }
        let isNew = !goals.contains { $0.id == g.id }
        persist("goals", g.id, g.values, entity: "goal", title: g.title, isNew: isNew)
        if let i = goals.firstIndex(where: { $0.id == g.id }) { goals[i] = g } else { goals.append(g) }
    }
    func deleteGoal(_ id: String) {
        try? db.delete("goals", id: id)
        try? db.exec("UPDATE tasks SET goal_id=NULL WHERE goal_id=? AND user_id=?", [id, db.userID])
        try? db.exec("UPDATE projects SET goal_id=NULL WHERE goal_id=? AND user_id=?", [id, db.userID])
        db.audit("delete", "goal", id); reload()
    }
    func save(_ p: Project) {
        var p = p; p.name = clean(p.name, max: 200); guard !p.name.isEmpty else { lastError = "Project name is required"; return }
        let isNew = !projects.contains { $0.id == p.id }
        persist("projects", p.id, p.values, entity: "project", title: p.name, isNew: isNew)
        if let i = projects.firstIndex(where: { $0.id == p.id }) { projects[i] = p } else { projects.append(p) }
    }
    func deleteProject(_ id: String) {
        try? db.delete("projects", id: id)
        try? db.exec("UPDATE tasks SET project_id=NULL WHERE project_id=? AND user_id=?", [id, db.userID])
        db.audit("delete", "project", id); reload()
    }
    func save(_ m: Milestone) {
        var m = m; m.title = clean(m.title); guard !m.title.isEmpty else { return }
        let isNew = !milestones.contains { $0.id == m.id }
        persist("milestones", m.id, m.values, entity: "milestone", title: m.title, isNew: isNew)
        if let i = milestones.firstIndex(where: { $0.id == m.id }) { milestones[i] = m } else { milestones.append(m) }
        scheduleReminders()
    }
    func deleteMilestone(_ id: String) { try? db.delete("milestones", id: id); db.audit("delete", "milestone", id); milestones.removeAll { $0.id == id } }

    func progress(goal g: Goal) -> (value: Double, basis: String) {
        let projIDs = Set(projects.filter { $0.goalID == g.id }.map(\.id))
        let linked = tasks.filter { $0.goalID == g.id || ($0.projectID.map { projIDs.contains($0) } ?? false) }
        return Planner.progress(tasks: linked, milestones: milestones.filter { $0.goalID == g.id }, manual: g.manualProgress)
    }
    func progress(project p: Project) -> (value: Double, basis: String) {
        Planner.progress(tasks: tasks.filter { $0.projectID == p.id }, milestones: milestones.filter { $0.projectID == p.id }, manual: nil)
    }

    // MARK: Events (local only; external events are read-only)
    func save(_ e: CalEvent) {
        guard !e.isExternal else { lastError = "External calendar events are read-only in MyWork"; return }
        var e = e; e.title = clean(e.title); guard !e.title.isEmpty else { lastError = "Event title is required"; return }
        if e.end <= e.start { e.end = e.start.addingTimeInterval(1800) }
        let isNew = !events.contains { $0.id == e.id }
        persist("events", e.id, e.values, entity: "event", title: e.title, isNew: isNew)
        if let i = events.firstIndex(where: { $0.id == e.id }) { events[i] = e } else { events.append(e) }
        scheduleReminders()
    }
    func deleteEvent(_ id: String) {
        guard let e = events.first(where: { $0.id == id }), !e.isExternal else { lastError = "External calendar events are read-only"; return }
        try? db.delete("events", id: id); db.audit("delete", "event", id, e.title)
        events.removeAll { $0.id == id }
        scheduleReminders()
    }
    /// Meeting notes / completion on external events are stored locally only (never written to the provider).
    func annotate(_ e: CalEvent, notes: String, completed: Bool, projectID: String?, goalID: String?) {
        try? db.exec("UPDATE events SET notes=?, completed=?, project_id=?, goal_id=?, updated=? WHERE id=? AND user_id=?",
                     [String(notes.prefix(20000)), completed, projectID, goalID, Date(), e.id, db.userID])
        db.audit("annotate", "event", e.id, e.title)
        if let i = events.firstIndex(where: { $0.id == e.id }) { events[i].notes = notes; events[i].completed = completed; events[i].projectID = projectID; events[i].goalID = goalID }
    }

    // MARK: Journal
    func entry(for day: Date) -> JournalEntry { journal[planner.dayKey(day)] ?? JournalEntry(day: planner.dayKey(day)) }
    func save(_ j: JournalEntry) {
        var j = j
        for kp in [\JournalEntry.accomplishments, \.inProgress, \.blockers, \.decisions, \.notes, \.tomorrow] { j[keyPath: kp] = String(j[keyPath: kp].prefix(50000)) }
        j.updated = Date()
        do {
            try db.exec("""
                INSERT INTO journal(id,user_id,day,accomplishments,in_progress,blockers,decisions,notes,tomorrow,created,updated) VALUES(?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(user_id,day) DO UPDATE SET accomplishments=excluded.accomplishments, in_progress=excluded.in_progress, blockers=excluded.blockers,
                decisions=excluded.decisions, notes=excluded.notes, tomorrow=excluded.tomorrow, updated=excluded.updated
                """, [j.id, db.userID, j.day, j.accomplishments, j.inProgress, j.blockers, j.decisions, j.notes, j.tomorrow, Date(), Date()])
            db.audit("save", "journal", j.day)
            journal[j.day] = j
            if let d = planner.date(fromKey: j.day) { snapshotDay(d) }
        } catch { lastError = "Journal save failed: \(error.localizedDescription)" }
    }

    /// Draft built only from stored data; shown to the user for review – never saved automatically.
    func journalDraft(for day: Date) -> JournalEntry {
        var j = entry(for: day)
        let range = DateInterval(start: planner.dayStart(day), end: planner.dayEnd(day))
        let done = tasks.filter { $0.completed.map { range.contains($0) } ?? false }
        let wip = tasks.filter { $0.status == .inProgress }
        let blocked = tasks.filter { $0.status == .blocked }
        let meetings = items(in: range).filter { $0.isMeeting && !$0.allDay }
        func lines(_ ts: [WorkTask]) -> String { ts.map { "- \($0.title)\($0.projectID.flatMap { projectsByID[$0]?.name }.map { " [\($0)]" } ?? "")" }.joined(separator: "\n") }
        if j.accomplishments.isEmpty {
            j.accomplishments = lines(done)
            if !meetings.isEmpty { j.accomplishments += (j.accomplishments.isEmpty ? "" : "\n") + "Meetings attended (\(meetings.count)): " + meetings.map(\.title).joined(separator: "; ") }
        }
        if j.inProgress.isEmpty { j.inProgress = lines(wip) }
        if j.blockers.isEmpty { j.blockers = lines(blocked) }
        if j.tomorrow.isEmpty {
            let next = planner.cal.date(byAdding: .day, value: 1, to: range.start)!
            j.tomorrow = lines(tasks.filter { t in t.status.isOpen && ((t.plannedDay.map { planner.cal.isDate($0, inSameDayAs: next) } ?? false) || (t.due.map { $0 <= planner.dayEnd(next) } ?? false) || t.status == .inProgress) })
        }
        return j
    }

    // MARK: Queries
    func items(in range: DateInterval) -> [CalItem] {
        planner.items(in: range, events: events, tasks: tasks, milestones: milestones, projects: projectsByID)
    }
    func items(on day: Date) -> [CalItem] { items(in: DateInterval(start: planner.dayStart(day), end: planner.dayEnd(day))) }
    func tasksPlanned(on day: Date) -> [WorkTask] {
        tasks.filter { t in (t.plannedDay.map { planner.cal.isDate($0, inSameDayAs: day) } ?? false) || (t.plannedStart.map { planner.cal.isDate($0, inSameDayAs: day) } ?? false) }
    }
    var overdue: [WorkTask] { tasks.filter { t in t.status.isOpen && (t.due.map { $0 < planner.dayStart(Date()) } ?? false) } }
    var openTasks: [WorkTask] { tasks.filter(\.status.isOpen) }
    func availability(_ day: Date) -> Planner.Availability {
        planner.availability(day: day, items: items(on: day), from: planner.cal.isDate(day, inSameDayAs: Date()) ? Date() : nil)
    }

    // MARK: Productivity snapshots (stored per day)
    func snapshotDay(_ day: Date) {
        let a = planner.availability(day: day, items: items(on: day))
        let range = DateInterval(start: planner.dayStart(day), end: planner.dayEnd(day))
        let done = tasks.filter { $0.completed.map { range.contains($0) } ?? false }
        try? db.exec("""
            INSERT INTO day_summaries(user_id,day,meeting_min,focus_min,planned_min,completed_tasks,completed_est_min,actual_min) VALUES(?,?,?,?,?,?,?,?)
            ON CONFLICT(user_id,day) DO UPDATE SET meeting_min=excluded.meeting_min, focus_min=excluded.focus_min, planned_min=excluded.planned_min,
            completed_tasks=excluded.completed_tasks, completed_est_min=excluded.completed_est_min, actual_min=excluded.actual_min
            """, [db.userID, planner.dayKey(day), a.meetingMin, a.focusMin, a.plannedMin, done.count,
                  Double(done.reduce(0) { $0 + ($1.estimateMin ?? 0) }), Double(done.reduce(0) { $0 + ($1.actualMin ?? 0) })])
    }

    // MARK: Calendar sync
    func provider(for c: CalendarConnection) -> CalendarProvider {
        c.provider == "google" ? GoogleCalendarProvider(account: c.account) : MacCalendarProvider.shared
    }

    func saveConnection(_ c: CalendarConnection) {
        try? db.upsert("calendar_connections", c.values)
        db.audit("update", "calendar_connection", c.id, "\(c.provider) \(c.account)")
        if let i = connections.firstIndex(where: { $0.id == c.id }) { connections[i] = c } else { connections.append(c) }
    }

    /// Ask macOS for read-only calendar access and register every Mac calendar account. Returns a status message (nil = all good).
    func connectMacCalendars() async -> String? {
        let ok = await MacCalendarProvider.shared.requestAccess()
        guard ok else { return "Calendar access denied. Enable it in System Settings → Privacy & Security → Calendars → MyWork, then try again." }
        let cals = (try? MacCalendarProvider.shared.calendars()) ?? []
        if !connections.contains(where: { $0.id == "mac" }) {
            saveConnection(CalendarConnection(id: "mac", provider: "mac", account: "Mac calendars", calendarIDs: []))
        }
        syncCalendars()
        return cals.isEmpty ? "Access granted, but macOS Calendar has no accounts. Add Google / Microsoft 365 in System Settings → Internet Accounts." : nil
    }

    func removeConnection(_ c: CalendarConnection) {
        try? db.exec("DELETE FROM events WHERE user_id=? AND source=? AND calendar_id IN (\(c.calendarIDs.map { _ in "?" }.joined(separator: ",")))",
                     [db.userID, c.provider] + c.calendarIDs)
        try? db.delete("calendar_connections", id: c.id)
        if c.provider == "google" { Keychain.set("google.refresh.\(c.account)", nil) }
        db.audit("delete", "calendar_connection", c.id, c.account)
        reload()
    }

    func syncCalendars() {
        let conns = connections.filter(\.enabled)
        guard !conns.isEmpty, !syncing else { return }
        syncing = true
        syncMessage = "Syncing \(conns.count) calendar connection(s)…"
        let window = DateInterval(start: Date().addingTimeInterval(-30 * 86400), end: Date().addingTimeInterval(90 * 86400))
        let user = db.userID
        Task.detached(priority: .utility) {
            var results: [(CalendarConnection, Result<Int, Error>)] = []
            for c in conns {
                let prov = await MainActor.run { self.provider(for: c) }
                let since = c.provider == "google" ? c.lastSync : nil
                let r = Result { () -> Int in
                    let (evs, incremental) = try prov.events(calendarIDs: c.calendarIDs, window: window, since: since)
                    try WorkDB.shared.transaction {
                        var seen = Set<String>()
                        for e in evs {
                            let id = "\(c.provider):" + String(SHA256Hex.of("\(c.id)|\(e.calendarID)|\(e.externalID)").prefix(32))
                            if e.cancelled {
                                try WorkDB.shared.exec("DELETE FROM events WHERE id=? AND user_id=?", [id, user]); continue
                            }
                            seen.insert(id)
                            // Upsert on the provider's event id; local annotations (notes/completed/links) are preserved.
                            try WorkDB.shared.exec("""
                                INSERT INTO events(id,user_id,kind,title,notes,location,url,start,end_ts,all_day,attendees,source,calendar_id,external_id,
                                    organizer,status,recurring_info,calendar_name,read_only,created,updated)
                                VALUES(?,?,'meeting',?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,1,?,?)
                                ON CONFLICT(id) DO UPDATE SET title=excluded.title, location=excluded.location, url=excluded.url, start=excluded.start,
                                    end_ts=excluded.end_ts, all_day=excluded.all_day, attendees=excluded.attendees, organizer=excluded.organizer,
                                    status=excluded.status, recurring_info=excluded.recurring_info, calendar_name=excluded.calendar_name, updated=excluded.updated,
                                    notes=CASE WHEN events.notes IS NULL OR events.notes='' THEN excluded.notes ELSE events.notes END
                                """, [id, user, e.title, String(e.notes.prefix(20000)), e.location, e.url, e.start, e.end, e.allDay, e.attendees,
                                      c.provider, e.calendarID, e.externalID, e.organizer, e.status, e.recurringInfo, e.calendarName, Date(), Date()])
                        }
                        if !incremental {
                            // Full window sync: remove events that disappeared from the provider within the window.
                            let existing = WorkDB.shared.query("SELECT id FROM events WHERE user_id=? AND source=? AND id LIKE ? AND start>=? AND start<?",
                                                               [user, c.provider, "\(c.provider):%", window.start, window.end])
                            for row in existing {
                                guard let id = row.str("id"), !seen.contains(id) else { continue }
                                let cal = WorkDB.shared.query("SELECT calendar_id FROM events WHERE id=?", [id]).first?.str("calendar_id") ?? ""
                                if c.calendarIDs.isEmpty || c.calendarIDs.contains(cal) { try WorkDB.shared.exec("DELETE FROM events WHERE id=?", [id]) }
                            }
                        }
                    }
                    return evs.count
                }
                results.append((c, r))
            }
            await MainActor.run {
                var msgs: [String] = []
                for (c, r) in results {
                    var c = c
                    switch r {
                    case .success(let n): c.lastSync = Date(); c.lastError = nil; msgs.append("\(c.account): \(n) events")
                    case .failure(let e): c.lastError = e.localizedDescription; msgs.append("\(c.account): failed")
                    }
                    try? self.db.upsert("calendar_connections", c.values)
                    self.db.audit("sync", "calendar_connection", c.id, msgs.last ?? "")
                }
                self.syncing = false
                self.syncMessage = msgs.joined(separator: " · ")
                self.reload()
                self.scheduleReminders()
            }
        }
    }

    // MARK: Reminders (local notifications only)
    func scheduleReminders() {
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        let s = settings, now = Date(), horizon = now.addingTimeInterval(36 * 3600)
        var reqs: [(String, String, String, Date)] = []
        if s.remindMeetings {
            for it in items(in: DateInterval(start: now, end: horizon)) where it.isMeeting && !it.allDay {
                let lead = it.eventID.flatMap { id in events.first { $0.id == id }?.reminderMin } ?? s.meetingLeadMin
                reqs.append(("mtg-\(it.id)", it.title, "Starts at \(Self.time(it.start, s.timeZone))", it.start.addingTimeInterval(Double(-lead) * 60)))
            }
            for e in events where !e.isExternal && e.kind != .meeting {
                if let lead = e.reminderMin, e.start > now, e.start < horizon { reqs.append(("evt-\(e.id)", e.title, "\(e.kind.label) at \(Self.time(e.start, s.timeZone))", e.start.addingTimeInterval(Double(-lead) * 60))) }
            }
        }
        if s.remindDeadlines {
            for t in tasks where t.status.isOpen {
                if let d = t.due, d > now.addingTimeInterval(-86400), d < horizon {
                    reqs.append(("due-\(t.id)", "Due today: \(t.title)", t.priority.label + " priority", planner.at(d, minutes: s.workStartMin + 30)))
                }
            }
        }
        if s.remindMilestones {
            for m in milestones where !m.done { if let d = m.due { reqs.append(("ms-\(m.id)", "Milestone tomorrow: \(m.title)", "", planner.at(d.addingTimeInterval(-86400), minutes: s.workStartMin))) } }
        }
        for offset in 0...1 {
            let day = planner.cal.date(byAdding: .day, value: offset, to: now)!
            guard planner.isWorkDay(day) else { continue }
            if s.remindPlanning { reqs.append(("plan-\(offset)", "Plan your day", "Review meetings and pick today's work in My Day.", planner.at(day, minutes: s.workStartMin))) }
            if s.remindReview { reqs.append(("review-\(offset)", "Daily review", "Mark progress, carry forward unfinished work and write your journal.", planner.at(day, minutes: s.workEndMin - 20))) }
        }
        for (id, title, body, at) in reqs.filter({ $0.3 > now }).sorted(by: { $0.3 < $1.3 }).prefix(50) {
            let c = UNMutableNotificationContent(); c.title = title; c.body = body; c.sound = .default
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: at)
            center.add(UNNotificationRequest(identifier: id, content: c, trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)))
        }
    }

    static func time(_ d: Date, _ tz: TimeZone) -> String {
        let f = DateFormatter(); f.timeZone = tz; f.dateFormat = "h:mm a"; return f.string(from: d)
    }

    // MARK: Cost Manager integration
    func taskDraft(from r: Recommendation) -> WorkTask {
        var t = WorkTask()
        t.title = "\(r.title): \(r.resource)"
        t.description = "Current: \(r.current)\nSuggested: \(r.suggested)\n\n\(r.reason)\n\nEvidence:\n" + r.evidence.map { "- \($0.k): \($0.v)" }.joined(separator: "\n") +
            "\n\nRisk: \(r.risk) · Availability: \(r.availability) · Confidence: \(r.confidence)" +
            (r.monthlySavings.map { "\nEstimated savings: \(Fmt.usd($0))/mo" } ?? "") + (r.refURL.isEmpty ? "" : "\nReference: \(r.refURL)")
        t.priority = r.severity == "high" ? .high : r.severity == "medium" ? .medium : .low
        t.status = .backlog
        t.estimateMin = 60
        t.source = "cost-manager"
        t.sourceRef = r.id
        return t
    }
    func taskExists(forRec id: String) -> WorkTask? { tasks.first { $0.sourceRef == id } }
}

enum SHA256Hex {
    static func of(_ s: String) -> String { SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() }
}
