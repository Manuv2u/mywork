import SwiftUI

struct PriorityBadge: View {
    let p: Priority
    var body: some View { Badge(text: p.label, color: p.color) }
}

struct StatusBadge: View {
    let s: TaskStatus
    var body: some View { Badge(text: s.label, color: s.color) }
}

struct ProgressBar: View {
    let value: Double
    var expected: Double? = nil
    var height: CGFloat = 8
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(value >= 1 ? Color.green : Color.accentColor).frame(width: g.size.width * min(1, max(0, value)))
                if let e = expected { Rectangle().fill(Color.orange).frame(width: 2).offset(x: g.size.width * min(1, max(0, e)) - 1).help("Expected by now (time elapsed)") }
            }
        }.frame(height: height)
    }
}

struct Card<Content: View>: View {
    var title: String? = nil
    var trailing: AnyView? = nil
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if title != nil || trailing != nil {
                HStack { if let title { Text(title).font(.headline) }; Spacer(); trailing }
            }
            content
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .topLeading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }
}

func fmtMin(_ m: Double) -> String {
    if m <= 0 { return "0m" }
    let h = Int(m) / 60, mm = Int(m) % 60
    return h > 0 ? (mm > 0 ? "\(h)h \(mm)m" : "\(h)h") : "\(mm)m"
}

struct TaskRow: View {
    @EnvironmentObject var work: WorkStore
    let task: WorkTask
    var showProject = true
    var onOpen: (WorkTask) -> Void
    var body: some View {
        let overdue = task.status.isOpen && (task.due.map { $0 < work.planner.dayStart(Date()) } ?? false)
        HStack(spacing: 10) {
            Button { work.setStatus(task.id, task.status == .completed ? .planned : .completed) } label: {
                Image(systemName: task.status == .completed ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(task.status == .completed ? .green : .secondary)
            }.buttonStyle(.plain).help(task.status == .completed ? "Reopen" : "Mark completed")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(task.title).strikethrough(task.status == .completed).lineLimit(1)
                    if task.source == "cost-manager" { Image(systemName: "dollarsign.circle").foregroundStyle(.green).help("Created from Cost Manager") }
                }
                HStack(spacing: 6) {
                    PriorityBadge(p: task.priority)
                    if task.status != .completed { StatusBadge(s: task.status) }
                    if showProject, let p = task.projectID.flatMap({ work.projectsByID[$0] }) { Text(p.name).font(.caption).foregroundStyle(.secondary) }
                    if let d = task.due { Text("due \(d.formatted(.dateTime.month(.abbreviated).day()))").font(.caption).foregroundStyle(overdue ? .red : .secondary) }
                    if let s = task.plannedStart { Text("⏱ \(WorkStore.time(s, work.settings.timeZone))").font(.caption).foregroundStyle(.teal) }
                    if let e = task.estimateMin { Text("~\(fmtMin(Double(e)))").font(.caption).foregroundStyle(.secondary) }
                }
            }
            Spacer()
            if overdue { Badge(text: "OVERDUE", color: .red) }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { onOpen(task) }
        .contextMenu {
            ForEach(TaskStatus.allCases) { s in Button(s.label) { work.setStatus(task.id, s) } }
            Divider()
            Button("Plan for today") { var t = task; t.plannedDay = work.planner.dayStart(Date()); if t.status == .backlog { t.status = .planned }; work.save(t) }
            Button("Delete", role: .destructive) { work.deleteTask(task.id) }
        }
    }
}

// MARK: - Editors

struct TaskEditor: View {
    @EnvironmentObject var work: WorkStore
    @Environment(\.dismiss) var dismiss
    @State var task: WorkTask
    @State private var hasDue = false
    @State private var hasPlan = false
    @State private var confirmDelete = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Title", text: $task.title)
                    TextField("Description", text: $task.description, axis: .vertical).lineLimit(3...10)
                }
                Section("Classification") {
                    Picker("Status", selection: $task.status) { ForEach(TaskStatus.allCases) { Text($0.label).tag($0) } }
                    Picker("Priority", selection: $task.priority) { ForEach(Priority.allCases) { Text($0.label).tag($0) } }
                    Picker("Project", selection: $task.projectID) { Text("None").tag(String?.none); ForEach(work.projects) { Text($0.name).tag(String?.some($0.id)) } }
                    Picker("Goal", selection: $task.goalID) { Text("None").tag(String?.none); ForEach(work.goals) { Text($0.title).tag(String?.some($0.id)) } }
                    TextField("Assignee", text: $task.assignee)
                }
                Section("Schedule & effort") {
                    Toggle("Due date", isOn: $hasDue)
                    if hasDue { DatePicker("Due", selection: Binding(get: { task.due ?? Date() }, set: { task.due = work.planner.dayStart($0) }), displayedComponents: .date) }
                    Toggle("Planned work session", isOn: $hasPlan)
                    if hasPlan {
                        DatePicker("Start", selection: Binding(get: { task.plannedStart ?? Date() }, set: { task.plannedStart = $0; task.plannedDay = work.planner.dayStart($0); task.plannedEnd = $0.addingTimeInterval(Double(task.estimateMin ?? 60) * 60) }))
                    }
                    Stepper("Estimate: \(fmtMin(Double(task.estimateMin ?? 0)))", value: Binding(get: { task.estimateMin ?? 0 }, set: {
                        task.estimateMin = $0 == 0 ? nil : $0
                        if let s = task.plannedStart { task.plannedEnd = s.addingTimeInterval(Double($0 == 0 ? 60 : $0) * 60) }
                    }), in: 0...2400, step: 15)
                    Stepper("Actual: \(fmtMin(Double(task.actualMin ?? 0)))", value: Binding(get: { task.actualMin ?? 0 }, set: { task.actualMin = $0 == 0 ? nil : $0 }), in: 0...6000, step: 15)
                }
                Section("Dependencies") {
                    let others = work.tasks.filter { $0.id != task.id && $0.status.isOpen }
                    if others.isEmpty { Text("No other open tasks").foregroundStyle(.secondary) }
                    ForEach(others.prefix(40)) { o in
                        Toggle(o.title, isOn: Binding(get: { task.dependsOn.contains(o.id) }, set: { on in
                            if on { task.dependsOn.append(o.id) } else { task.dependsOn.removeAll { $0 == o.id } }
                        }))
                    }
                }
                Section("Notes") { TextField("Notes", text: $task.notes, axis: .vertical).lineLimit(3...12) }
                if task.source == "cost-manager" { Section("Source") { Label("Created from an AWS Cost Manager recommendation", systemImage: "dollarsign.circle") } }
            }.formStyle(.grouped)
            HStack {
                if work.tasks.contains(where: { $0.id == task.id }) {
                    Button("Delete", role: .destructive) { confirmDelete = true }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    if !hasDue { task.due = nil }
                    if !hasPlan { task.plannedStart = nil; task.plannedEnd = nil }
                    if task.status == .backlog && (hasPlan || task.plannedDay != nil) { task.status = .planned }
                    work.save(task); dismiss()
                }.keyboardShortcut(.defaultAction).disabled(task.title.trimmingCharacters(in: .whitespaces).isEmpty)
            }.padding(12)
        }
        .frame(width: 560, height: 680)
        .onAppear { hasDue = task.due != nil; hasPlan = task.plannedStart != nil }
        .confirmationDialog("Delete this task?", isPresented: $confirmDelete) { Button("Delete", role: .destructive) { work.deleteTask(task.id); dismiss() } }
    }
}

struct EventEditor: View {
    @EnvironmentObject var work: WorkStore
    @Environment(\.dismiss) var dismiss
    @State var event: CalEvent
    @State private var confirmDelete = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if event.isExternal {
                    Section("From \(event.calendarName) (read-only)") {
                        KVList(items: [KV("Title", event.title), KV("When", "\(event.start.formatted(date: .abbreviated, time: .shortened)) – \(event.end.formatted(date: .omitted, time: .shortened))"),
                                       KV("Organizer", event.organizer.isEmpty ? "—" : event.organizer), KV("Attendees", event.attendees.isEmpty ? "—" : event.attendees),
                                       KV("Status", event.status), KV("Recurrence", event.recurringInfo.isEmpty ? "—" : event.recurringInfo),
                                       KV("Location", event.location.isEmpty ? "—" : event.location)])
                        if let u = URL(string: event.url), !event.url.isEmpty { Link("Join meeting", destination: u) }
                    }
                    Section("My notes & links (stored only in MyWork)") {
                        TextField("Meeting notes", text: $event.notes, axis: .vertical).lineLimit(4...14)
                        Picker("Project", selection: $event.projectID) { Text("None").tag(String?.none); ForEach(work.projects) { Text($0.name).tag(String?.some($0.id)) } }
                        Picker("Goal", selection: $event.goalID) { Text("None").tag(String?.none); ForEach(work.goals) { Text($0.title).tag(String?.some($0.id)) } }
                        Toggle("Completed", isOn: $event.completed)
                    }
                } else {
                    Section {
                        TextField("Title", text: $event.title)
                        Picker("Type", selection: $event.kind) { ForEach(EventKind.allCases) { Text($0.label).tag($0) } }
                        Toggle("All day", isOn: $event.allDay)
                        DatePicker("Starts", selection: Binding(get: { event.start }, set: { let d = event.end.timeIntervalSince(event.start); event.start = $0; event.end = $0.addingTimeInterval(max(900, d)) }),
                                   displayedComponents: event.allDay ? .date : [.date, .hourAndMinute])
                        DatePicker("Ends", selection: $event.end, in: event.start..., displayedComponents: event.allDay ? .date : [.date, .hourAndMinute])
                        Picker("Repeat", selection: $event.recurrence) { ForEach(Recurrence.allCases) { Text($0.label).tag($0) } }
                        if event.recurrence != .none {
                            DatePicker("Repeat until", selection: Binding(get: { event.recurrenceUntil ?? event.start.addingTimeInterval(90 * 86400) }, set: { event.recurrenceUntil = $0 }), displayedComponents: .date)
                        }
                        Picker("Reminder", selection: $event.reminderMin) {
                            Text("None").tag(Int?.none); ForEach([0, 5, 10, 15, 30, 60], id: \.self) { Text($0 == 0 ? "At start" : "\($0) min before").tag(Int?.some($0)) }
                        }
                        Picker("Priority", selection: $event.priority) { ForEach(Priority.allCases) { Text($0.label).tag($0) } }
                    }
                    Section("Details") {
                        TextField("Attendees (comma separated)", text: $event.attendees)
                        TextField("Location", text: $event.location)
                        TextField("Meeting link", text: $event.url)
                        TextField("Notes / meeting notes", text: $event.notes, axis: .vertical).lineLimit(3...12)
                    }
                    Section("Links") {
                        Picker("Project", selection: $event.projectID) { Text("None").tag(String?.none); ForEach(work.projects) { Text($0.name).tag(String?.some($0.id)) } }
                        Picker("Goal", selection: $event.goalID) { Text("None").tag(String?.none); ForEach(work.goals) { Text($0.title).tag(String?.some($0.id)) } }
                        Picker("Task", selection: $event.taskID) { Text("None").tag(String?.none); ForEach(work.openTasks) { Text($0.title).tag(String?.some($0.id)) } }
                        Toggle("Completed", isOn: $event.completed)
                    }
                }
            }.formStyle(.grouped)
            HStack {
                if !event.isExternal && work.events.contains(where: { $0.id == event.id }) { Button("Delete", role: .destructive) { confirmDelete = true } }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    if event.isExternal { work.annotate(event, notes: event.notes, completed: event.completed, projectID: event.projectID, goalID: event.goalID) }
                    else { if event.allDay { event.start = work.planner.dayStart(event.start); event.end = max(work.planner.dayEnd(event.end), work.planner.dayEnd(event.start)) }; work.save(event) }
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(event.title.trimmingCharacters(in: .whitespaces).isEmpty)
            }.padding(12)
        }
        .frame(width: 560, height: 640)
        .confirmationDialog("Delete this event?", isPresented: $confirmDelete) { Button("Delete", role: .destructive) { work.deleteEvent(event.id); dismiss() } }
    }
}

struct GoalEditor: View {
    @EnvironmentObject var work: WorkStore
    @Environment(\.dismiss) var dismiss
    @State var goal: Goal
    @State private var useManual = false
    @State private var newMilestone = ""
    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Goal", text: $goal.title)
                    TextField("Description", text: $goal.description, axis: .vertical).lineLimit(2...8)
                    TextField("Category (e.g. Cost, Platform, Learning)", text: $goal.category)
                    Picker("Horizon", selection: $goal.horizon) { ForEach(GoalHorizon.allCases) { Text($0.label).tag($0) } }
                    Picker("Priority", selection: $goal.priority) { ForEach(Priority.allCases) { Text($0.label).tag($0) } }
                    Picker("Status", selection: $goal.status) { ForEach(WorkStatus.allCases) { Text($0.label).tag($0) } }
                    DatePicker("Start", selection: Binding(get: { goal.start ?? Date() }, set: { goal.start = $0 }), displayedComponents: .date)
                    DatePicker("Target", selection: Binding(get: { goal.target ?? Date().addingTimeInterval(30 * 86400) }, set: { goal.target = $0 }), displayedComponents: .date)
                }
                Section("Progress") {
                    let pr = work.progress(goal: goal)
                    Text("Calculated: \(Int(pr.value * 100))% – \(pr.basis)").foregroundStyle(.secondary)
                    Toggle("Set progress manually (used only when nothing is linked)", isOn: $useManual)
                    if useManual { Slider(value: Binding(get: { goal.manualProgress ?? 0 }, set: { goal.manualProgress = $0 }), in: 0...1, step: 0.05) { Text("\(Int((goal.manualProgress ?? 0) * 100))%") } }
                }
                Section("Milestones") {
                    ForEach(work.milestones.filter { $0.goalID == goal.id }) { m in
                        HStack {
                            Toggle(m.title, isOn: Binding(get: { m.done }, set: { var x = m; x.done = $0; work.save(x) }))
                            Spacer(); Text(m.due.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "").foregroundStyle(.secondary)
                            Button(role: .destructive) { work.deleteMilestone(m.id) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                        }
                    }
                    HStack { TextField("New milestone", text: $newMilestone); Button("Add") { var m = Milestone(); m.title = newMilestone; m.goalID = goal.id; m.due = goal.target; work.save(m); newMilestone = "" }.disabled(newMilestone.isEmpty) }
                }
            }.formStyle(.grouped)
            HStack {
                if work.goals.contains(where: { $0.id == goal.id }) { Button("Delete", role: .destructive) { work.deleteGoal(goal.id); dismiss() } }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { if !useManual { goal.manualProgress = nil }; work.save(goal); dismiss() }.keyboardShortcut(.defaultAction).disabled(goal.title.isEmpty)
            }.padding(12)
        }.frame(width: 540, height: 640).onAppear { useManual = goal.manualProgress != nil }
    }
}

struct ProjectEditor: View {
    @EnvironmentObject var work: WorkStore
    @Environment(\.dismiss) var dismiss
    @State var project: Project
    @State private var newMilestone = ""
    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Project name", text: $project.name)
                    TextField("Description", text: $project.description, axis: .vertical).lineLimit(2...8)
                    Picker("Status", selection: $project.status) { ForEach(WorkStatus.allCases) { Text($0.label).tag($0) } }
                    Picker("Priority", selection: $project.priority) { ForEach(Priority.allCases) { Text($0.label).tag($0) } }
                    TextField("Owner", text: $project.owner)
                    Picker("Goal", selection: $project.goalID) { Text("None").tag(String?.none); ForEach(work.goals) { Text($0.title).tag(String?.some($0.id)) } }
                    DatePicker("Start", selection: Binding(get: { project.start ?? Date() }, set: { project.start = $0 }), displayedComponents: .date)
                    DatePicker("Target completion", selection: Binding(get: { project.target ?? Date().addingTimeInterval(60 * 86400) }, set: { project.target = $0 }), displayedComponents: .date)
                }
                Section("Milestones") {
                    ForEach(work.milestones.filter { $0.projectID == project.id }) { m in
                        HStack {
                            Toggle(m.title, isOn: Binding(get: { m.done }, set: { var x = m; x.done = $0; work.save(x) }))
                            Spacer()
                            DatePicker("", selection: Binding(get: { m.due ?? Date() }, set: { var x = m; x.due = $0; work.save(x) }), displayedComponents: .date).labelsHidden().frame(width: 120)
                            Button(role: .destructive) { work.deleteMilestone(m.id) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                        }
                    }
                    HStack { TextField("New milestone", text: $newMilestone); Button("Add") { var m = Milestone(); m.title = newMilestone; m.projectID = project.id; m.due = project.target; work.save(m); newMilestone = "" }.disabled(newMilestone.isEmpty) }
                }
                Section("Notes") { TextField("Notes", text: $project.notes, axis: .vertical).lineLimit(3...12) }
            }.formStyle(.grouped)
            HStack {
                if work.projects.contains(where: { $0.id == project.id }) { Button("Delete", role: .destructive) { work.deleteProject(project.id); dismiss() } }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { work.save(project); dismiss() }.keyboardShortcut(.defaultAction).disabled(project.name.isEmpty)
            }.padding(12)
        }.frame(width: 540, height: 620)
    }
}

/// One-line quick add: "Work on AWS EC2 cost optimization for 2 hours at 3pm #ec2 !high due fri".
struct QuickAddBar: View {
    @EnvironmentObject var work: WorkStore
    var day: Date = Date()
    @State private var text = ""
    @State private var flash: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: "plus.circle.fill").foregroundStyle(.tint)
                TextField("Quick add: \"Work on AWS EC2 cost optimization for 2 hours at 3pm #project !high due fri\"", text: $text)
                    .textFieldStyle(.plain).onSubmit(add)
                Button("Add", action: add).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(10).background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
            if let flash { Text(flash).font(.caption).foregroundStyle(.secondary) }
        }
    }
    func add() {
        let q = work.planner.parseQuickAdd(text, now: day)
        var t = WorkTask()
        t.title = q.title
        t.estimateMin = q.durationMin
        t.priority = q.priority ?? .medium
        t.due = q.due
        t.plannedDay = q.day ?? work.planner.dayStart(day)
        t.status = .planned
        if let s = q.start { t.plannedStart = s; t.plannedEnd = s.addingTimeInterval(Double(q.durationMin ?? 60) * 60) }
        if let hint = q.projectHint?.lowercased() {
            t.projectID = work.projects.first { $0.name.lowercased().replacingOccurrences(of: " ", with: "").contains(hint.replacingOccurrences(of: "-", with: "")) }?.id
        }
        work.save(t)
        flash = "Added \"\(t.title)\"" + (q.durationMin.map { " · \(fmtMin(Double($0)))" } ?? "") + (t.plannedStart.map { " at \(WorkStore.time($0, work.settings.timeZone))" } ?? " for \(work.planner.dayKey(t.plannedDay!))") +
            (q.projectHint != nil && t.projectID == nil ? " · no project matched #\(q.projectHint!)" : "")
        text = ""
    }
}
