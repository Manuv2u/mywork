import Foundation

/// Deterministic work assistant: every answer is computed from stored tasks, events, goals and journal.
/// It never invents data, and any suggested change is returned as an action that the user must confirm.
struct AssistantAnswer: Identifiable {
    enum Action { case carryForward(Date), schedule(String, DateInterval), setStatus(String, TaskStatus) }
    let id = UUID()
    let question: String
    let title: String
    let lines: [String]
    var actions: [(label: String, action: Action)] = []
}

@MainActor
enum Assistant {
    static let questions = [
        "What should I focus on today?", "What is pending?", "What is overdue?", "Which tasks fit before my next meeting?",
        "What work is blocked?", "What did I complete this week?", "Which goals are behind schedule?",
        "How much focus time do I have tomorrow?", "What should I carry forward?", "What meetings do I have today?",
        "How much time am I spending in meetings?",
    ]

    static func answer(_ q: String, _ s: WorkStore, now: Date = Date()) -> AssistantAnswer {
        let t = q.lowercased()
        let p = s.planner
        func fmt(_ m: Double) -> String { m >= 60 ? String(format: "%.1fh", m / 60) : "\(Int(m))m" }
        func time(_ d: Date) -> String { WorkStore.time(d, s.settings.timeZone) }
        func line(_ task: WorkTask) -> String {
            var parts = ["\(task.title)", task.priority.label]
            if let pr = task.projectID.flatMap({ s.projectsByID[$0]?.name }) { parts.append(pr) }
            if let d = task.due { parts.append("due \(p.dayKey(d))") }
            if let e = task.estimateMin { parts.append("~\(fmt(Double(e)))") }
            return parts.joined(separator: " · ")
        }
        let open = s.openTasks

        if t.contains("overdue") {
            let o = s.overdue.sorted { ($0.due ?? now) < ($1.due ?? now) }
            return AssistantAnswer(question: q, title: o.isEmpty ? "Nothing is overdue." : "\(o.count) overdue task(s)", lines: o.map(line))
        }
        if t.contains("blocked") {
            let b = open.filter { $0.status == .blocked }
            return AssistantAnswer(question: q, title: b.isEmpty ? "No blocked work." : "\(b.count) blocked task(s)",
                                   lines: b.map { line($0) + ($0.notes.isEmpty ? "" : " — \($0.notes.prefix(120))") })
        }
        if t.contains("carry") {
            let c = s.tasksPlanned(on: now).filter(\.status.isOpen)
            var a = AssistantAnswer(question: q, title: c.isEmpty ? "Nothing planned for today is unfinished." : "\(c.count) unfinished task(s) planned today",
                                    lines: c.map { line($0) + " · \($0.status.label)" })
            if !c.isEmpty { a.actions = [("Carry forward \(c.count) task(s) to the next working day", .carryForward(now))] }
            return a
        }
        if t.contains("complete") || t.contains("done") || t.contains("accomplish") {
            let wk = DateInterval(start: p.weekStart(now), end: now)
            let done = s.tasks.filter { $0.completed.map { wk.contains($0) } ?? false }
            let est = done.reduce(0) { $0 + ($1.estimateMin ?? 0) }, act = done.reduce(0) { $0 + ($1.actualMin ?? 0) }
            return AssistantAnswer(question: q, title: "\(done.count) task(s) completed this week",
                                   lines: done.map(line) + (done.isEmpty ? [] : ["Estimated effort \(fmt(Double(est))) · logged actual \(fmt(Double(act)))"]))
        }
        if t.contains("goal") {
            var lines: [String] = []
            for g in s.goals where g.status == .active || g.status == .notStarted {
                let pr = s.progress(goal: g)
                guard let exp = Planner.expected(start: g.start, target: g.target, now: now) else { continue }
                if pr.value + 0.1 < exp {
                    lines.append("\(g.title): \(Int(pr.value * 100))% done vs \(Int(exp * 100))% of time elapsed (target \(g.target.map(p.dayKey) ?? "—"); \(pr.basis))")
                }
            }
            return AssistantAnswer(question: q, title: lines.isEmpty ? "No active goal is behind schedule (goals need start and target dates to be assessed)." : "\(lines.count) goal(s) behind schedule", lines: lines)
        }
        if t.contains("tomorrow") {
            var d = p.cal.date(byAdding: .day, value: 1, to: p.dayStart(now))!
            while !p.isWorkDay(d) { d = p.cal.date(byAdding: .day, value: 1, to: d)! }
            let a = p.availability(day: d, items: s.items(on: d))
            return AssistantAnswer(question: q, title: "\(fmt(a.focusMin)) focus time on \(p.dayKey(d))",
                                   lines: ["Working hours \(fmt(a.workMin)) · meetings \(fmt(a.meetingMin)) · breaks \(fmt(a.breakMin)) · personal \(fmt(a.personalMin))",
                                           "Already planned: \(fmt(a.plannedMin)) · unplanned focus time: \(fmt(a.remainingMin))"] +
                                          a.freeSlots.map { "Free \(time($0.start))–\(time($0.end)) (\(fmt($0.duration / 60)))" })
        }
        if t.contains("next meeting") || t.contains("before my") {
            let upcoming = s.items(in: DateInterval(start: now, end: p.dayEnd(now))).filter { $0.isMeeting && !$0.allDay && $0.start > now }
            guard let next = upcoming.first else { return AssistantAnswer(question: q, title: "No more meetings today.", lines: []) }
            let gap = next.start.timeIntervalSince(now) / 60
            let fit = open.filter { Double($0.estimateMin ?? 60) <= gap && $0.status != .blocked }.sorted { $0.priority.rawValue < $1.priority.rawValue }.prefix(5)
            var a = AssistantAnswer(question: q, title: "\(fmt(gap)) until \"\(next.title)\" at \(time(next.start))",
                                    lines: fit.isEmpty ? ["No open task with an estimate that fits this gap."] : fit.map(line))
            if let f = fit.first { a.actions = [("Plan \"\(f.title)\" now", .schedule(f.id, DateInterval(start: now, duration: Double(f.estimateMin ?? 60) * 60)))] }
            return a
        }
        if t.contains("meeting") && (t.contains("time") || t.contains("spend")) {
            let wk = DateInterval(start: p.weekStart(now), end: p.cal.date(byAdding: .day, value: 7, to: p.weekStart(now))!)
            var m = 0.0, f = 0.0
            var d = wk.start
            while d < wk.end { let a = p.availability(day: d, items: s.items(on: d)); m += a.meetingMin; f += a.focusMin; d = p.cal.date(byAdding: .day, value: 1, to: d)! }
            return AssistantAnswer(question: q, title: "This week: \(fmt(m)) meetings vs \(fmt(f)) focus time",
                                   lines: [m + f > 0 ? "Meetings take \(Int(100 * m / (m + f)))% of your working time." : "No working time configured this week."])
        }
        if t.contains("meeting") {
            let its = s.items(on: now).filter { $0.isMeeting }
            return AssistantAnswer(question: q, title: its.isEmpty ? "No meetings today." : "\(its.count) meeting(s) today",
                                   lines: its.map { "\($0.allDay ? "All day" : "\(time($0.start))–\(time($0.end))") · \($0.title) · \($0.subtitle)" })
        }
        if t.contains("pending") {
            let groups = Dictionary(grouping: open, by: \.status)
            return AssistantAnswer(question: q, title: "\(open.count) open task(s)",
                                   lines: [TaskStatus.inProgress, .planned, .blocked, .backlog].compactMap { st in groups[st].map { "\(st.label): \($0.count)" } } +
                                          open.sorted { $0.priority.rawValue < $1.priority.rawValue }.prefix(8).map(line))
        }
        // default: focus today
        let a = s.availability(now)
        let todayDue = open.filter { $0.due.map { $0 < p.dayEnd(now) } ?? false }
        let planned = s.tasksPlanned(on: now).filter(\.status.isOpen)
        let inProg = open.filter { $0.status == .inProgress }
        var picks: [WorkTask] = []
        for task in (todayDue + inProg + planned + open.sorted { $0.priority.rawValue < $1.priority.rawValue }) where !picks.contains(task) && task.status != .blocked {
            picks.append(task); if picks.count == 5 { break }
        }
        var ans = AssistantAnswer(question: q, title: "Focus today: \(picks.first?.title ?? "no open tasks")",
                                  lines: ["Remaining focus time today: \(fmt(a.remainingMin)) (meetings \(fmt(a.meetingMin)))"] + picks.map(line) +
                                         (s.overdue.isEmpty ? [] : ["⚠︎ \(s.overdue.count) overdue task(s) – review them first."]))
        let sugg = p.suggestions(for: a.freeSlots, tasks: open, today: now)
        ans.actions = sugg.prefix(3).map { ("Schedule \"\($0.0.title)\" at \(time($0.1.start))", .schedule($0.0.id, $0.1)) }
        return ans
    }

    static func apply(_ action: AssistantAnswer.Action, _ s: WorkStore) -> String {
        switch action {
        case .carryForward(let d): return "Carried forward \(s.carryForward(from: d)) task(s)."
        case .schedule(let id, let iv):
            guard var t = s.tasks.first(where: { $0.id == id }) else { return "Task not found." }
            t.plannedStart = iv.start; t.plannedEnd = iv.end; t.plannedDay = s.planner.dayStart(iv.start)
            if t.status == .backlog { t.status = .planned }
            s.save(t); return "Scheduled \"\(t.title)\"."
        case .setStatus(let id, let st): s.setStatus(id, st); return "Updated status."
        }
    }
}
