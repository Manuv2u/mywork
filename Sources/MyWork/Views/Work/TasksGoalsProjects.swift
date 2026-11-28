import SwiftUI
import UniformTypeIdentifiers

struct TasksView: View {
    @EnvironmentObject var work: WorkStore
    @State private var mode = "List"
    @State private var search = ""
    @State private var priority: Int = 0
    @State private var project = ""
    @State private var due = "Any"
    @State private var showDone = false
    @State private var edit: EditTarget?

    var filtered: [WorkTask] {
        let p = work.planner, now = Date()
        return work.tasks.filter { t in
            (search.isEmpty || "\(t.title) \(t.description) \(t.notes)".localizedCaseInsensitiveContains(search)) &&
            (priority == 0 || t.priority.rawValue == priority) &&
            (project.isEmpty || t.projectID == project || (project == "none" && t.projectID == nil)) &&
            (showDone || mode == "Kanban" || t.status.isOpen) &&
            {
                switch due {
                case "Overdue": return t.status.isOpen && (t.due.map { $0 < p.dayStart(now) } ?? false)
                case "Today": return t.due.map { p.cal.isDate($0, inSameDayAs: now) } ?? false
                case "This week": return t.due.map { $0 < p.cal.date(byAdding: .day, value: 7, to: p.weekStart(now))! && $0 >= p.weekStart(now) } ?? false
                case "No due date": return t.due == nil
                default: return true
                }
            }()
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("", selection: $mode) { ForEach(["List", "Kanban", "Calendar"], id: \.self) { Text($0) } }.pickerStyle(.segmented).frame(width: 240)
                TextField("Search tasks", text: $search).textFieldStyle(.roundedBorder).frame(width: 220)
                Picker("Priority", selection: $priority) { Text("Any priority").tag(0); ForEach(Priority.allCases) { Text($0.label).tag($0.rawValue) } }.frame(width: 150)
                Picker("Project", selection: $project) { Text("All projects").tag(""); Text("No project").tag("none"); ForEach(work.projects) { Text($0.name).tag($0.id) } }.frame(width: 190)
                Picker("Due", selection: $due) { ForEach(["Any", "Overdue", "Today", "This week", "No due date"], id: \.self) { Text($0) } }.frame(width: 140)
                if mode == "List" { Toggle("Show completed", isOn: $showDone) }
                Spacer()
                Button { edit = .task(WorkTask()) } label: { Label("New task", systemImage: "plus") }.keyboardShortcut("n", modifiers: .command)
            }.padding(12)
            Divider()
            switch mode {
            case "Kanban": KanbanBoard(tasks: filtered, onOpen: { edit = .task($0) })
            case "Calendar": TaskCalendar(tasks: filtered, onOpen: { edit = .task($0) })
            default:
                List {
                    if !work.overdue.isEmpty && due == "Any" {
                        Section("Overdue (\(work.overdue.count))") { ForEach(work.overdue.filter { filtered.contains($0) }) { TaskRow(task: $0) { edit = .task($0) } } }
                    }
                    ForEach(TaskStatus.allCases) { st in
                        let ts = filtered.filter { $0.status == st && !work.overdue.contains($0) }
                            .sorted { ($0.priority.rawValue, $0.due ?? .distantFuture) < ($1.priority.rawValue, $1.due ?? .distantFuture) }
                        if !ts.isEmpty { Section("\(st.label) (\(ts.count))") { ForEach(ts) { TaskRow(task: $0) { edit = .task($0) } } } }
                    }
                    if filtered.isEmpty { Text("No tasks match. Press ⌘N to create one.").foregroundStyle(.secondary) }
                }
            }
        }
        .sheet(item: $edit) { EditSheet(target: $0).environmentObject(work) }
        .navigationTitle("My Tasks")
    }
}

struct KanbanBoard: View {
    @EnvironmentObject var work: WorkStore
    let tasks: [WorkTask]
    var onOpen: (WorkTask) -> Void
    @State private var target: TaskStatus?
    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 10) {
                ForEach(TaskStatus.allCases) { st in
                    let col = tasks.filter { $0.status == st }.sorted { $0.priority.rawValue < $1.priority.rawValue }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack { Circle().fill(st.color).frame(width: 8); Text(st.label).font(.headline); Spacer(); Text("\(col.count)").foregroundStyle(.secondary) }
                        ScrollView {
                            VStack(spacing: 6) {
                                ForEach(st == .completed || st == .cancelled ? Array(col.prefix(30)) : col) { t in
                                    KanbanCard(task: t).onTapGesture { onOpen(t) }.draggable(t.id)
                                }
                            }.frame(maxWidth: .infinity)
                        }
                    }
                    .padding(10).frame(width: 270).frame(maxHeight: .infinity, alignment: .top)
                    .background(target == st ? Color.accentColor.opacity(0.12) : Color.gray.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                    .dropDestination(for: String.self) { ids, _ in
                        for id in ids { work.setStatus(id, st) }
                        return true
                    } isTargeted: { target = $0 ? st : (target == st ? nil : target) }
                }
            }.padding(12)
        }
    }
}

struct KanbanCard: View {
    @EnvironmentObject var work: WorkStore
    let task: WorkTask
    var body: some View {
        let overdue = task.status.isOpen && (task.due.map { $0 < work.planner.dayStart(Date()) } ?? false)
        VStack(alignment: .leading, spacing: 5) {
            Text(task.title).font(.callout.weight(.medium)).lineLimit(3)
            HStack(spacing: 4) {
                PriorityBadge(p: task.priority)
                if task.source == "cost-manager" { Badge(text: "COST", color: .green) }
                if overdue { Badge(text: "OVERDUE", color: .red) }
            }
            HStack {
                if let p = task.projectID.flatMap({ work.projectsByID[$0] }) { Text(p.name).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                if let d = task.due { Text(work.fmt(d, "d MMM")).font(.caption).foregroundStyle(overdue ? .red : .secondary) }
            }
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.gray.opacity(0.2)))
    }
}

struct TaskCalendar: View {
    @EnvironmentObject var work: WorkStore
    let tasks: [WorkTask]
    var onOpen: (WorkTask) -> Void
    @State private var anchor = Date()
    var body: some View {
        let p = work.planner
        let start = p.weekStart(p.cal.date(from: p.cal.dateComponents([.year, .month], from: anchor))!)
        let days = (0..<42).map { p.cal.date(byAdding: .day, value: $0, to: start)! }
        VStack {
            HStack {
                Button { anchor = p.cal.date(byAdding: .month, value: -1, to: anchor)! } label: { Image(systemName: "chevron.left") }
                Text(work.fmt(anchor, "MMMM yyyy")).font(.title3.weight(.semibold))
                Button { anchor = p.cal.date(byAdding: .month, value: 1, to: anchor)! } label: { Image(systemName: "chevron.right") }
                Spacer(); Text("Tasks by due date (red) and planned day (teal) – drop a task on a day to plan it").font(.caption).foregroundStyle(.secondary)
            }.padding(.horizontal, 12)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 0) {
                ForEach(days, id: \.self) { d in
                    let dueT = tasks.filter { $0.due.map { p.cal.isDate($0, inSameDayAs: d) } ?? false }
                    let plan = tasks.filter { t in (t.plannedDay.map { p.cal.isDate($0, inSameDayAs: d) } ?? false) && !dueT.contains(t) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(work.fmt(d, "d")).font(.caption.weight(p.cal.isDate(d, inSameDayAs: Date()) ? .bold : .regular))
                            .foregroundStyle(p.cal.isDate(d, equalTo: anchor, toGranularity: .month) ? .primary : .secondary)
                        ForEach(dueT.prefix(3)) { t in Text(t.title).font(.caption2).lineLimit(1).foregroundStyle(.red).strikethrough(t.status == .completed).onTapGesture { onOpen(t) } }
                        ForEach(plan.prefix(3)) { t in Text(t.title).font(.caption2).lineLimit(1).foregroundStyle(.teal).strikethrough(t.status == .completed).onTapGesture { onOpen(t) }.draggable(t.id) }
                        Spacer(minLength: 0)
                    }
                    .padding(4).frame(height: 96, alignment: .top).frame(maxWidth: .infinity).border(Color.gray.opacity(0.15), width: 0.5)
                    .dropDestination(for: String.self) { ids, _ in
                        for id in ids { if var t = work.tasks.first(where: { $0.id == id }) { t.plannedDay = d; t.plannedStart = nil; t.plannedEnd = nil; if t.status == .backlog { t.status = .planned }; work.save(t) } }
                        return true
                    }
                }
            }.padding(.horizontal, 12)
        }
    }
}

// MARK: - Goals

struct GoalsView: View {
    @EnvironmentObject var work: WorkStore
    @State private var edit: EditTarget?
    @State private var horizon = "All"
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("My Goals").font(.largeTitle.weight(.semibold))
                    Spacer()
                    Picker("", selection: $horizon) { Text("All").tag("All"); ForEach(GoalHorizon.allCases) { Text($0.label).tag($0.rawValue) } }.pickerStyle(.segmented).frame(width: 460)
                    Button { edit = .goal(Goal()) } label: { Label("New goal", systemImage: "plus") }
                }
                Text("Progress is calculated from linked tasks (effort-weighted), then milestones; manual progress is used only when nothing is linked. The orange marker shows where you'd be if work were evenly paced.")
                    .font(.caption).foregroundStyle(.secondary)
                if work.goals.isEmpty {
                    EmptyState(title: "No goals yet", text: "Examples: Reduce AWS infrastructure costs, Complete platform migration, Improve Kubernetes observability.").frame(height: 200)
                }
                ForEach(work.goals.filter { horizon == "All" || $0.horizon.rawValue == horizon }) { g in goalCard(g) }
            }.padding(18)
        }
        .sheet(item: $edit) { EditSheet(target: $0).environmentObject(work) }
        .navigationTitle("My Goals")
    }

    func goalCard(_ g: Goal) -> some View {
        let pr = work.progress(goal: g)
        let exp = Planner.expected(start: g.start, target: g.target)
        let behind = exp.map { pr.value + 0.1 < $0 } ?? false
        let projs = work.projects.filter { $0.goalID == g.id }
        let ts = work.tasks.filter { $0.goalID == g.id }
        let ms = work.milestones.filter { $0.goalID == g.id }
        return Card {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack { Text(g.title).font(.title3.weight(.semibold)); Badge(text: g.horizon.label, color: .teal); PriorityBadge(p: g.priority); Badge(text: g.status.label, color: g.status.color)
                        if behind { Badge(text: "BEHIND", color: .orange) } }
                    if !g.description.isEmpty { Text(g.description).foregroundStyle(.secondary) }
                    Text([g.category, g.start.map { "from \(work.fmt($0, "d MMM"))" }, g.target.map { "target \(work.fmt($0, "d MMM yyyy"))" }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing) { Text("\(Int(pr.value * 100))%").font(.title.weight(.semibold).monospacedDigit()); Text(pr.basis).font(.caption2).foregroundStyle(.secondary) }
            }
            ProgressBar(value: pr.value, expected: exp, height: 10)
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Projects (\(projs.count))").font(.caption.weight(.semibold))
                    ForEach(projs) { pj in Text("• \(pj.name) – \(Int(work.progress(project: pj).value * 100))%").font(.caption) }
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Tasks (\(ts.filter { $0.status == .completed }.count)/\(ts.count) done)").font(.caption.weight(.semibold))
                    ForEach(ts.filter(\.status.isOpen).prefix(5)) { t in Text("• \(t.title)").font(.caption).lineLimit(1) }
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Milestones (\(ms.filter(\.done).count)/\(ms.count))").font(.caption.weight(.semibold))
                    ForEach(ms) { m in Text("\(m.done ? "✓" : "○") \(m.title)\(m.due.map { " · \(work.fmt($0, "d MMM"))" } ?? "")").font(.caption) }
                }
                Spacer()
                VStack(spacing: 6) {
                    Button("Edit") { edit = .goal(g) }
                    Button("Add task") { var t = WorkTask(); t.goalID = g.id; edit = .task(t) }
                }
            }
        }
    }
}

// MARK: - Projects

struct ProjectsView: View {
    @EnvironmentObject var work: WorkStore
    @State private var edit: EditTarget?
    @State private var selected: String?
    var body: some View {
        HSplitView {
            List(selection: $selected) {
                ForEach(WorkStatus.allCases) { st in
                    let ps = work.projects.filter { $0.status == st }
                    if !ps.isEmpty {
                        Section(st.label) {
                            ForEach(ps) { p in
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack { Text(p.name).font(.callout.weight(.medium)); Spacer(); PriorityBadge(p: p.priority) }
                                    ProgressBar(value: work.progress(project: p).value, height: 5)
                                }.tag(p.id).padding(.vertical, 3)
                            }
                        }
                    }
                }
                if work.projects.isEmpty { Text("No projects yet.").foregroundStyle(.secondary) }
            }
            .frame(minWidth: 260, idealWidth: 300)
            .safeAreaInset(edge: .bottom) { Button { edit = .project(Project()) } label: { Label("New project", systemImage: "plus") }.padding(8) }
            if let p = work.projects.first(where: { $0.id == selected }) { detail(p) }
            else { EmptyState(title: "Select a project", text: "Examples: AWS Account Migration, EC2 Cost Optimization, Kubernetes Platform Improvements.") }
        }
        .sheet(item: $edit) { EditSheet(target: $0).environmentObject(work) }
        .navigationTitle("Projects")
        .onAppear { selected = selected ?? work.projects.first?.id }
    }

    func detail(_ p: Project) -> some View {
        let pr = work.progress(project: p)
        let ts = work.tasks.filter { $0.projectID == p.id }
        let evs = work.events.filter { $0.projectID == p.id }.sorted { $0.start > $1.start }
        let ms = work.milestones.filter { $0.projectID == p.id }
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading) {
                        Text(p.name).font(.largeTitle.weight(.semibold))
                        Text([p.owner, p.goalID.flatMap { work.goalsByID[$0]?.title }.map { "Goal: \($0)" }, p.target.map { "Target \(work.fmt($0, "d MMM yyyy"))" }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Edit") { edit = .project(p) }
                    Button { var t = WorkTask(); t.projectID = p.id; t.goalID = p.goalID; edit = .task(t) } label: { Label("Add task", systemImage: "plus") }
                }
                if !p.description.isEmpty { Text(p.description) }
                HStack { Text("\(Int(pr.value * 100))%").font(.title2.weight(.semibold)); Text(pr.basis).foregroundStyle(.secondary) }
                ProgressBar(value: pr.value, expected: Planner.expected(start: p.start, target: p.target), height: 10)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4)) {
                    Kpi(title: "Open tasks", value: "\(ts.filter(\.status.isOpen).count)")
                    Kpi(title: "Completed", value: "\(ts.filter { $0.status == .completed }.count)", tint: .green)
                    Kpi(title: "Remaining effort", value: fmtMin(Double(ts.filter(\.status.isOpen).reduce(0) { $0 + ($1.estimateMin ?? 0) })))
                    Kpi(title: "Logged effort", value: fmtMin(Double(ts.reduce(0) { $0 + ($1.actualMin ?? 0) })))
                }
                Card(title: "Tasks") {
                    if ts.isEmpty { Text("No tasks yet.").foregroundStyle(.secondary) }
                    ForEach(ts.sorted { ($0.status.isOpen ? 0 : 1, $0.priority.rawValue) < ($1.status.isOpen ? 0 : 1, $1.priority.rawValue) }) { t in TaskRow(task: t, showProject: false) { edit = .task($0) } }
                }
                Card(title: "Milestones") {
                    if ms.isEmpty { Text("Add milestones from Edit.").foregroundStyle(.secondary) }
                    ForEach(ms) { m in HStack { Image(systemName: m.done ? "checkmark.diamond.fill" : "diamond").foregroundStyle(m.done ? .green : .purple); Text(m.title); Spacer(); Text(m.due.map { work.fmt($0, "d MMM yyyy") } ?? "") .foregroundStyle(.secondary) } }
                }
                Card(title: "Activity (linked calendar events)") {
                    if evs.isEmpty { Text("Link meetings or focus sessions to this project from the calendar.").foregroundStyle(.secondary) }
                    ForEach(evs.prefix(15)) { e in HStack { Text(work.fmt(e.start, "d MMM HH:mm")).font(.caption.monospacedDigit()).foregroundStyle(.secondary); Text(e.title); Spacer(); Badge(text: e.isExternal ? "team" : e.kind.label) }.onTapGesture { edit = .event(e) } }
                }
                if !p.notes.isEmpty { Card(title: "Notes") { Text(p.notes).textSelection(.enabled) } }
            }.padding(18)
        }
    }
}
