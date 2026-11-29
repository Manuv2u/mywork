import Charts
import SwiftUI

extension WorkStore {
    func fmt(_ d: Date, _ pattern: String) -> String {
        let f = DateFormatter(); f.timeZone = settings.timeZone; f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = pattern
        return f.string(from: d)
    }
}

struct MyDayView: View {
    @EnvironmentObject var work: WorkStore
    @State private var day = Date()
    @State private var edit: EditTarget?
    @State private var info: String?
    @State private var confirmCarry = false
    @State private var connectStatus: String?
    @State private var connecting = false

    var connectBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "calendar.badge.plus").font(.title2).foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 4) {
                Text("Bring in your meetings").font(.callout.weight(.semibold))
                Text(connectStatus ?? "Connect the calendars configured on this Mac (Google, Microsoft 365, iCloud). Read-only — MyWork never changes them.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button {
                connecting = true
                Task { connectStatus = await work.connectMacCalendars(); connecting = false }
            } label: { connecting ? AnyView(ProgressView().controlSize(.small)) : AnyView(Text("Connect Mac calendars")) }
                .buttonStyle(.borderedProminent).disabled(connecting)
        }
        .padding(12).background(Color.blue.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
    }

    var body: some View {
        let p = work.planner
        let items = work.items(on: day)
        let isToday = p.cal.isDate(day, inSameDayAs: Date())
        let a = p.availability(day: day, items: items, from: isToday ? Date() : nil)
        let full = p.availability(day: day, items: items)
        let planned = work.tasksPlanned(on: day)
        let dueToday = work.tasks.filter { t in t.status.isOpen && (t.due.map { p.cal.isDate($0, inSameDayAs: day) } ?? false) && !planned.contains(t) }
        let doneToday = work.tasks.filter { $0.completed.map { p.cal.isDate($0, inSameDayAs: day) } ?? false }
        HSplitView {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header(isToday)
                    QuickAddBar(day: day)
                    if work.connections.isEmpty { connectBanner }
                    if let e = work.lastError { Notice(title: "Not saved", text: e).onTapGesture { work.lastError = nil } }
                    timeCards(full, a, isToday)
                    if full.isWorkDay && full.focusMin < 60 {
                        Notice(title: "Your calendar is nearly full", text: "Only \(fmtMin(full.focusMin)) of focus time today (\(fmtMin(full.meetingMin)) in meetings). Protect time for the most important task or decline optional meetings.")
                    } else if full.isWorkDay && full.plannedMin > full.focusMin {
                        Notice(title: "Over-planned", text: "Planned work (\(fmtMin(full.plannedMin))) exceeds available focus time (\(fmtMin(full.focusMin))). Move something to another day.")
                    }
                    if !full.isWorkDay { Notice(title: "Not a working day", text: "Enjoy the time off. Working days and hours can be changed in Settings.", color: .blue) }
                    suggestions(a, isToday)
                    Card(title: "Today's work plan (\(planned.count))", trailing: AnyView(HStack {
                        Button { var t = WorkTask(); t.plannedDay = p.dayStart(day); t.status = .planned; edit = .task(t) } label: { Label("Add work item", systemImage: "plus") }
                        if planned.contains(where: \.status.isOpen) { Button("Carry forward unfinished") { confirmCarry = true } }
                    })) {
                        if planned.isEmpty { Text("Nothing planned yet. Use quick add above or pick from suggestions.").foregroundStyle(.secondary) }
                        ForEach(planned.sorted { ($0.plannedStart ?? .distantFuture, $0.priority.rawValue) < ($1.plannedStart ?? .distantFuture, $1.priority.rawValue) }) { t in
                            TaskRow(task: t) { edit = .task($0) }
                        }
                    }
                    if !dueToday.isEmpty || !work.overdue.isEmpty {
                        Card(title: "Deadlines") {
                            ForEach(work.overdue + dueToday) { t in TaskRow(task: t) { edit = .task($0) } }
                        }
                    }
                    if !doneToday.isEmpty {
                        Card(title: "Completed today (\(doneToday.count))") { ForEach(doneToday) { t in TaskRow(task: t) { edit = .task($0) } } }
                    }
                    if let info { Text(info).font(.caption).foregroundStyle(.secondary) }
                }.padding(18)
            }.frame(minWidth: 520)
            VStack(alignment: .leading, spacing: 0) {
                HStack { Text("Schedule").font(.headline); Spacer(); Text("\(items.filter(\.isMeeting).count) meetings").font(.caption).foregroundStyle(.secondary) }.padding(10)
                TimeGrid(days: [p.dayStart(day)], hourHeight: 46, onOpen: { edit = work.target(for: $0) }, onCreate: { edit = .event(work.newEvent(at: $0)) })
            }.frame(minWidth: 320, idealWidth: 380)
        }
        .sheet(item: $edit) { EditSheet(target: $0).environmentObject(work) }
        .confirmationDialog("Move unfinished work planned for this day to the next working day? Statuses are not changed.", isPresented: $confirmCarry) {
            Button("Carry forward") { info = "Carried forward \(work.carryForward(from: day)) task(s)." }
        }
        .navigationTitle("My Day")
    }

    func header(_ isToday: Bool) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(isToday ? greeting : work.fmt(day, "EEEE")).font(.largeTitle.weight(.semibold))
                Text(work.fmt(day, "EEEE, d MMMM yyyy") + " · " + work.settings.timeZoneID).foregroundStyle(.secondary)
            }
            Spacer()
            Button { day = work.planner.cal.date(byAdding: .day, value: -1, to: day)! } label: { Image(systemName: "chevron.left") }
            Button("Today") { day = Date() }
            Button { day = work.planner.cal.date(byAdding: .day, value: 1, to: day)! } label: { Image(systemName: "chevron.right") }
        }
    }

    var greeting: String {
        let h = work.planner.cal.component(.hour, from: Date())
        let name = NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
        return (h < 12 ? "Good morning" : h < 17 ? "Good afternoon" : "Good evening") + (name.isEmpty ? "" : ", \(name)")
    }

    func timeCards(_ full: Planner.Availability, _ now: Planner.Availability, _ isToday: Bool) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 5), spacing: 10) {
            Kpi(title: "Working hours", value: fmtMin(full.workMin), sub: "\(WorkStore.time(work.planner.at(day, minutes: work.settings.workStartMin), work.settings.timeZone)) – \(WorkStore.time(work.planner.at(day, minutes: work.settings.workEndMin), work.settings.timeZone)) · break \(fmtMin(full.breakMin))")
            Kpi(title: "Meetings", value: fmtMin(full.meetingMin), sub: "\(Int(full.meetingRatio * 100))% of working time", tint: full.meetingRatio > 0.5 ? .orange : .primary)
            Kpi(title: "Focus time", value: fmtMin(full.focusMin), sub: "working time outside meetings, personal & breaks", tint: .green)
            Kpi(title: "Planned work", value: fmtMin(full.plannedMin), sub: "scheduled work sessions")
            Kpi(title: isToday ? "Remaining available" : "Unplanned focus", value: fmtMin(isToday ? now.remainingMin : full.remainingMin),
                sub: isToday ? "from now until end of day" : "focus time not yet planned", tint: .teal)
        }
    }

    @ViewBuilder
    func suggestions(_ a: Planner.Availability, _ isToday: Bool) -> some View {
        let s = work.planner.suggestions(for: a.freeSlots, tasks: work.openTasks, today: day)
        if !a.freeSlots.isEmpty {
            Card(title: "Free time & suggestions") {
                HStack { ForEach(a.freeSlots.prefix(6), id: \.start) { slot in
                    Text("\(WorkStore.time(slot.start, work.settings.timeZone))–\(WorkStore.time(slot.end, work.settings.timeZone)) · \(fmtMin(slot.duration / 60))")
                        .font(.caption).padding(.horizontal, 8).padding(.vertical, 4).background(Color.green.opacity(0.12), in: Capsule())
                } }
                if s.isEmpty { Text("No open task fits the free slots (tasks without an estimate count as 1h).").font(.caption).foregroundStyle(.secondary) }
                ForEach(s, id: \.0.id) { t, slot in
                    HStack {
                        PriorityBadge(p: t.priority)
                        Text(t.title).lineLimit(1)
                        Text("~\(fmtMin(Double(t.estimateMin ?? 60)))").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Schedule \(WorkStore.time(slot.start, work.settings.timeZone))") { info = Assistant.apply(.schedule(t.id, slot), work) }.buttonStyle(.bordered)
                    }
                }
            }
        }
    }
}

struct DashboardView: View {
    @EnvironmentObject var work: WorkStore
    @EnvironmentObject var cost: Store
    @State private var edit: EditTarget?
    var body: some View {
        let p = work.planner, now = Date()
        let today = work.items(on: now)
        let a = work.availability(now)
        let full = p.availability(day: now, items: today)
        let meetings = today.filter { $0.isMeeting && !$0.allDay }
        let done = work.tasks.filter { $0.completed.map { p.cal.isDate($0, inSameDayAs: now) } ?? false }
        let week = weekly(p, now)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack { Text("Dashboard").font(.largeTitle.weight(.semibold)); Spacer(); Text(work.fmt(now, "EEEE, d MMMM")).foregroundStyle(.secondary) }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 6), spacing: 10) {
                    Kpi(title: "Meetings today", value: "\(meetings.count)", sub: fmtMin(full.meetingMin))
                    Kpi(title: "Planned work", value: "\(work.tasksPlanned(on: now).count)", sub: fmtMin(full.plannedMin))
                    Kpi(title: "Completed today", value: "\(done.count)", tint: .green)
                    Kpi(title: "Pending", value: "\(work.openTasks.count)", sub: "\(work.openTasks.filter { $0.status == .blocked }.count) blocked")
                    Kpi(title: "Overdue", value: "\(work.overdue.count)", tint: work.overdue.isEmpty ? .primary : .red)
                    Kpi(title: "Focus time left", value: fmtMin(a.remainingMin), sub: "of \(fmtMin(full.focusMin)) today", tint: .teal)
                }
                HStack(alignment: .top, spacing: 12) {
                    Card(title: "Today's meetings") {
                        if meetings.isEmpty { Text("No meetings today.").foregroundStyle(.secondary) }
                        ForEach(meetings) { m in AgendaRow(item: m).onTapGesture { edit = work.target(for: m) } }
                    }
                    Card(title: "Up next") {
                        let open = (work.overdue + work.tasksPlanned(on: now).filter(\.status.isOpen) + work.openTasks.filter { $0.status == .inProgress })
                        let uniq = open.reduce(into: [WorkTask]()) { if !$0.contains($1) { $0.append($1) } }
                        if uniq.isEmpty { Text("Nothing planned. Open My Day to plan.").foregroundStyle(.secondary) }
                        ForEach(uniq.prefix(8)) { t in TaskRow(task: t) { edit = .task($0) } }
                    }
                }
                HStack(alignment: .top, spacing: 12) {
                    Card(title: "This week: meetings vs focus") {
                        Chart(week, id: \.0) { d in
                            BarMark(x: .value("Day", d.0), y: .value("Hours", d.1 / 60)).foregroundStyle(by: .value("Type", "Meetings"))
                            BarMark(x: .value("Day", d.0), y: .value("Hours", d.2 / 60)).foregroundStyle(by: .value("Type", "Focus"))
                        }.chartForegroundStyleScale(["Meetings": Color.indigo, "Focus": Color.green]).frame(height: 180)
                        let m = week.reduce(0) { $0 + $1.1 }, f = week.reduce(0) { $0 + $1.2 }
                        Text("\(fmtMin(m)) meetings · \(fmtMin(f)) focus · \(week.reduce(0) { $0 + $1.3 }) tasks completed").font(.caption).foregroundStyle(.secondary)
                    }
                    Card(title: "Active goals") {
                        let active = work.goals.filter { $0.status == .active }
                        if active.isEmpty { Text("No active goals yet.").foregroundStyle(.secondary) }
                        ForEach(active.prefix(6)) { g in
                            let pr = work.progress(goal: g)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack { Text(g.title).lineLimit(1); Spacer(); Text("\(Int(pr.value * 100))%").monospacedDigit() }
                                ProgressBar(value: pr.value, expected: Planner.expected(start: g.start, target: g.target))
                            }.onTapGesture { edit = .goal(g) }
                        }
                    }
                    Card(title: "Projects") {
                        let act = work.projects.filter { $0.status == .active }
                        if act.isEmpty { Text("No active projects.").foregroundStyle(.secondary) }
                        ForEach(act.prefix(6)) { pj in
                            let pr = work.progress(project: pj)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack { Text(pj.name).lineLimit(1); Spacer(); Text("\(work.tasks.filter { $0.projectID == pj.id && $0.status.isOpen }.count) open").font(.caption).foregroundStyle(.secondary) }
                                ProgressBar(value: pr.value, expected: Planner.expected(start: pj.start, target: pj.target))
                            }.onTapGesture { edit = .project(pj) }
                        }
                    }
                }
                Card(title: "Infrastructure cost (AWS Cost Manager)") {
                    HStack(spacing: 10) {
                        Kpi(title: "Cluster estimate", value: Fmt.usd(cost.kube?.totals.monthly), sub: cost.kube?.context.name ?? "loading…", prov: .estimate)
                        Kpi(title: "Potential savings", value: Fmt.usd(cost.allRecs.compactMap(\.monthlySavings).reduce(0, +)) + "/mo", sub: "\(cost.allRecs.count) recommendations", prov: .estimate, tint: .green)
                        Kpi(title: "Cost tasks open", value: "\(work.tasks.filter { $0.source == "cost-manager" && $0.status.isOpen }.count)",
                            sub: "\(work.tasks.filter { $0.source == "cost-manager" && $0.status == .completed }.count) completed")
                    }
                }
            }.padding(18)
        }
        .sheet(item: $edit) { EditSheet(target: $0).environmentObject(work) }
        .navigationTitle("Dashboard")
    }

    func weekly(_ p: Planner, _ now: Date) -> [(String, Double, Double, Int)] {
        (0..<7).map { i in
            let d = p.cal.date(byAdding: .day, value: i, to: p.weekStart(now))!
            let a = p.availability(day: d, items: work.items(on: d))
            let done = work.tasks.filter { $0.completed.map { p.cal.isDate($0, inSameDayAs: d) } ?? false }.count
            return (work.fmt(d, "EEE"), a.meetingMin, a.focusMin, done)
        }
    }
}
