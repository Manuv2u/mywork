import Foundation

/// Pure planning logic (no UI, no I/O) so it is easy to reason about and test.
struct Planner {
    let settings: WorkSettings
    var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = settings.timeZone
        c.firstWeekday = 2
        return c
    }

    func dayStart(_ d: Date) -> Date { cal.startOfDay(for: d) }
    func dayEnd(_ d: Date) -> Date { cal.date(byAdding: .day, value: 1, to: dayStart(d))! }
    func dayKey(_ d: Date) -> String {
        let f = DateFormatter(); f.calendar = cal; f.timeZone = settings.timeZone; f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }
    func date(fromKey k: String) -> Date? {
        let f = DateFormatter(); f.calendar = cal; f.timeZone = settings.timeZone; f.dateFormat = "yyyy-MM-dd"
        return f.date(from: k)
    }
    func at(_ day: Date, minutes: Int) -> Date { cal.date(byAdding: .minute, value: minutes, to: dayStart(day))! }
    func weekStart(_ d: Date) -> Date { cal.dateInterval(of: .weekOfYear, for: d)?.start ?? dayStart(d) }
    func isWorkDay(_ d: Date) -> Bool { settings.workDays.contains(cal.component(.weekday, from: d)) }

    // MARK: Occurrences
    func occurrences(of e: CalEvent, in range: DateInterval) -> [(Date, Date)] {
        let dur = e.end.timeIntervalSince(e.start)
        guard e.recurrence != .none else {
            return e.start < range.end && e.end > range.start ? [(e.start, e.end)] : []
        }
        var out: [(Date, Date)] = []
        var cur = e.start
        let until = min(e.recurrenceUntil ?? .distantFuture, range.end)
        var guardCount = 0
        while cur < until && guardCount < 2000 {
            guardCount += 1
            let wd = cal.component(.weekday, from: cur)
            if cur.addingTimeInterval(dur) > range.start && (e.recurrence != .weekdays || (2...6).contains(wd)) {
                out.append((cur, cur.addingTimeInterval(dur)))
            }
            switch e.recurrence {
            case .daily, .weekdays: cur = cal.date(byAdding: .day, value: 1, to: cur)!
            case .weekly: cur = cal.date(byAdding: .weekOfYear, value: 1, to: cur)!
            case .monthly: cur = cal.date(byAdding: .month, value: 1, to: cur)!
            case .none: cur = .distantFuture
            }
        }
        return out
    }

    func items(in range: DateInterval, events: [CalEvent], tasks: [WorkTask], milestones: [Milestone], projects: [String: Project]) -> [CalItem] {
        var out: [CalItem] = []
        for e in events where e.status != "cancelled" {
            for (s, en) in occurrences(of: e, in: range) {
                let kind: CalItem.Kind = e.isExternal ? .external : e.kind == .meeting ? .meeting : e.kind == .focus ? .focus
                    : e.kind == .personal ? .personal : e.kind == .milestone ? .milestone : .reminder
                let sub = e.isExternal ? (e.calendarName.isEmpty ? e.source : e.calendarName) : (e.projectID.flatMap { projects[$0]?.name } ?? e.kind.label)
                out.append(CalItem(id: "\(e.id)@\(Int(s.timeIntervalSince1970))", kind: kind, title: e.title, start: s, end: en, allDay: e.allDay,
                                   eventID: e.id, taskID: e.taskID, milestoneID: nil, completed: e.completed, subtitle: sub))
            }
        }
        for t in tasks where t.status != .cancelled {
            if let s = t.plannedStart, let en = t.plannedEnd, s < range.end, en > range.start {
                out.append(CalItem(id: "work-\(t.id)", kind: .work, title: t.title, start: s, end: en, allDay: false, eventID: nil, taskID: t.id,
                                   milestoneID: nil, completed: t.status == .completed, subtitle: t.projectID.flatMap { projects[$0]?.name } ?? "Planned work"))
            }
            if let d = t.due, d >= range.start, d < range.end, t.status.isOpen {
                out.append(CalItem(id: "due-\(t.id)", kind: .deadline, title: "Due: \(t.title)", start: dayStart(d), end: dayEnd(d), allDay: true,
                                   eventID: nil, taskID: t.id, milestoneID: nil, completed: false, subtitle: t.priority.label))
            }
        }
        for m in milestones {
            if let d = m.due, d >= range.start, d < range.end {
                out.append(CalItem(id: "ms-\(m.id)", kind: .milestone, title: "◆ \(m.title)", start: dayStart(d), end: dayEnd(d), allDay: true,
                                   eventID: nil, taskID: nil, milestoneID: m.id, completed: m.done, subtitle: "Milestone"))
            }
        }
        return out.sorted { $0.start < $1.start }
    }

    // MARK: Availability
    struct Availability {
        var workMin = 0.0, meetingMin = 0.0, personalMin = 0.0, breakMin = 0.0, plannedMin = 0.0, busyMin = 0.0
        var focusMin: Double { max(0, workMin - busyMin) }                                        // working time not in meetings/personal/breaks
        var remainingMin: Double { max(0, focusMin - plannedMin) }                                // focus time not yet planned
        var freeSlots: [DateInterval] = []
        var isWorkDay = true
        var meetingRatio: Double { workMin > 0 ? meetingMin / workMin : 0 }
    }

    private func merge(_ ivs: [DateInterval]) -> [DateInterval] {
        let s = ivs.sorted { $0.start < $1.start }
        var out: [DateInterval] = []
        for iv in s {
            if let last = out.last, iv.start <= last.end { out[out.count - 1] = DateInterval(start: last.start, end: max(last.end, iv.end)) }
            else { out.append(iv) }
        }
        return out
    }

    private func clip(_ iv: DateInterval, to w: DateInterval) -> DateInterval? {
        let s = max(iv.start, w.start), e = min(iv.end, w.end)
        return e > s ? DateInterval(start: s, end: e) : nil
    }

    private func minutes(_ ivs: [DateInterval]) -> Double { ivs.reduce(0) { $0 + $1.duration / 60 } }

    /// Working window minus meetings/personal/breaks = focus time; focus minus planned work = remaining.
    func availability(day: Date, items: [CalItem], from now: Date? = nil) -> Availability {
        var a = Availability()
        a.isWorkDay = isWorkDay(day)
        guard a.isWorkDay else { return a }
        var window = DateInterval(start: at(day, minutes: settings.workStartMin), end: at(day, minutes: settings.workEndMin))
        a.workMin = window.duration / 60
        let brk = clip(DateInterval(start: at(day, minutes: settings.breakStartMin), end: at(day, minutes: max(settings.breakStartMin, settings.breakEndMin))), to: window)
        let meetings = merge(items.filter { $0.isMeeting && !$0.allDay }.compactMap { clip(DateInterval(start: $0.start, end: $0.end), to: window) })
        let personal = merge(items.filter { $0.kind == .personal && !$0.allDay }.compactMap { clip(DateInterval(start: $0.start, end: $0.end), to: window) })
        let busy = merge(meetings + personal + (brk.map { [$0] } ?? []))
        a.meetingMin = minutes(meetings)
        a.breakMin = brk.map { $0.duration / 60 } ?? 0
        a.personalMin = minutes(personal)
        a.busyMin = minutes(busy)
        let planned = merge(items.filter { ($0.kind == .work || $0.kind == .focus) && !$0.completed }.compactMap { clip(DateInterval(start: $0.start, end: $0.end), to: window) })
        // planned work that overlaps meetings does not add extra time
        a.plannedMin = minutes(planned) - minutes(planned.flatMap { p in busy.compactMap { clip($0, to: p) } })
        // free slots (from now if today)
        if let now, now > window.start { window = DateInterval(start: min(now, window.end), end: window.end) }
        var cursor = window.start
        for b in merge(busy + planned) where b.end > window.start {
            if b.start > cursor { a.freeSlots.append(DateInterval(start: cursor, end: min(b.start, window.end))) }
            cursor = max(cursor, b.end)
            if cursor >= window.end { break }
        }
        if cursor < window.end { a.freeSlots.append(DateInterval(start: cursor, end: window.end)) }
        a.freeSlots = a.freeSlots.filter { $0.duration >= 15 * 60 }
        return a
    }

    // MARK: Suggestions
    func suggestions(for slots: [DateInterval], tasks: [WorkTask], today: Date) -> [(WorkTask, DateInterval)] {
        let candidates = tasks.filter { [.backlog, .planned, .inProgress].contains($0.status) && $0.plannedStart == nil }
            .sorted { a, b in
                let ad = a.due ?? .distantFuture, bd = b.due ?? .distantFuture
                if a.priority != b.priority { return a.priority.rawValue < b.priority.rawValue }
                return ad < bd
            }
        var used = Set<String>()
        var out: [(WorkTask, DateInterval)] = []
        for slot in slots.sorted(by: { $0.duration > $1.duration }) {
            if let t = candidates.first(where: { !used.contains($0.id) && Double($0.estimateMin ?? 60) * 60 <= slot.duration }) {
                used.insert(t.id)
                out.append((t, DateInterval(start: slot.start, duration: Double(t.estimateMin ?? 60) * 60)))
            }
        }
        return out
    }

    // MARK: Quick add
    struct QuickAdd {
        var title: String
        var durationMin: Int?
        var start: Date?
        var day: Date?
        var due: Date?
        var priority: Priority?
        var projectHint: String?
    }

    /// Parses e.g. "Work on AWS EC2 cost optimization for 2 hours at 3pm tomorrow #EC2 !high due fri".
    func parseQuickAdd(_ text: String, now: Date = Date()) -> QuickAdd {
        var s = " " + text.trimmingCharacters(in: .whitespacesAndNewlines) + " "
        var q = QuickAdd(title: "")
        func take(_ pattern: String) -> [String]? {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
            let groups = (0..<m.numberOfRanges).map { i -> String in
                guard let r = Range(m.range(at: i), in: s) else { return "" }
                return String(s[r])
            }
            s.replaceSubrange(Range(m.range, in: s)!, with: " ")
            return groups
        }
        func weekday(_ w: String) -> Date? {
            let names = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
            guard let i = names.firstIndex(where: { w.lowercased().hasPrefix($0) }) else { return nil }
            var d = cal.date(byAdding: .day, value: 1, to: dayStart(now))!
            while cal.component(.weekday, from: d) != i + 1 { d = cal.date(byAdding: .day, value: 1, to: d)! }
            return d
        }
        if let g = take("#([\\w-]+)") { q.projectHint = g[1] }
        if let g = take("!(urgent|high|medium|low|p1|p2|p3|p4)\\b") {
            q.priority = ["urgent": .urgent, "p1": .urgent, "high": .high, "p2": .high, "medium": .medium, "p3": .medium, "low": .low, "p4": .low][g[1].lowercased()]
        }
        if let g = take("\\bdue\\s+(today|tomorrow|mon\\w*|tue\\w*|wed\\w*|thu\\w*|fri\\w*|sat\\w*|sun\\w*|\\d{4}-\\d{2}-\\d{2})\\b") {
            let v = g[1].lowercased()
            q.due = v == "today" ? dayStart(now) : v == "tomorrow" ? cal.date(byAdding: .day, value: 1, to: dayStart(now)) : (date(fromKey: v) ?? weekday(v))
        }
        if let g = take("\\bfor\\s+(\\d+(?:\\.\\d+)?)\\s*(hours?|hrs?|h|minutes?|mins?|m)\\b") {
            let n = Double(g[1]) ?? 0
            q.durationMin = Int(g[2].lowercased().hasPrefix("h") ? n * 60 : n)
        } else if let g = take("\\b(\\d+(?:\\.\\d+)?)\\s*(hours?|hrs?|h|minutes?|mins?|m)\\b") {
            let n = Double(g[1]) ?? 0
            q.durationMin = Int(g[2].lowercased().hasPrefix("h") ? n * 60 : n)
        }
        if let g = take("\\b(today|tomorrow|on\\s+(?:mon|tue|wed|thu|fri|sat|sun)\\w*)\\b") {
            let v = g[1].lowercased()
            q.day = v == "today" ? dayStart(now) : v == "tomorrow" ? cal.date(byAdding: .day, value: 1, to: dayStart(now)) : weekday(String(v.dropFirst(3)))
        }
        if let g = take("\\bat\\s+(\\d{1,2})(?::(\\d{2}))?\\s*(am|pm)?\\b") {
            var h = Int(g[1]) ?? 9
            let m = Int(g[2]) ?? 0
            let ap = g[3].lowercased()
            if ap == "pm" && h < 12 { h += 12 }
            if ap == "am" && h == 12 { h = 0 }
            if ap.isEmpty && h < 8 { h += 12 }   // "at 3" during work hours means 15:00
            q.start = at(q.day ?? now, minutes: h * 60 + m)
        }
        q.title = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        if q.title.isEmpty { q.title = text }
        return q
    }

    // MARK: Progress
    /// Progress from linked work: tasks weighted by estimate (default 60m); falls back to milestones, then manual value.
    static func progress(tasks: [WorkTask], milestones: [Milestone], manual: Double?) -> (value: Double, basis: String) {
        let live = tasks.filter { $0.status != .cancelled }
        if !live.isEmpty {
            let w = live.reduce(0.0) { $0 + Double($1.estimateMin ?? 60) }
            let done = live.filter { $0.status == .completed }.reduce(0.0) { $0 + Double($1.estimateMin ?? 60) }
            return (w > 0 ? done / w : 0, "\(live.filter { $0.status == .completed }.count)/\(live.count) linked tasks (effort-weighted)")
        }
        if !milestones.isEmpty {
            return (Double(milestones.filter(\.done).count) / Double(milestones.count), "\(milestones.filter(\.done).count)/\(milestones.count) milestones")
        }
        if let m = manual { return (m, "manually set") }
        return (0, "no linked work yet")
    }

    /// Expected progress if the work were evenly paced between start and target.
    static func expected(start: Date?, target: Date?, now: Date = Date()) -> Double? {
        guard let s = start, let t = target, t > s else { return nil }
        return min(1, max(0, now.timeIntervalSince(s) / t.timeIntervalSince(s)))
    }
}
