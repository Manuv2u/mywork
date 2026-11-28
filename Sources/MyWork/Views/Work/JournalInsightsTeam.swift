import Charts
import SwiftUI

// MARK: - Work journal

struct JournalView: View {
    @EnvironmentObject var work: WorkStore
    @State private var day = Date()
    @State private var entry = JournalEntry(day: "")
    @State private var dirty = false
    @State private var draftNote: String?

    var body: some View {
        HSplitView {
            List(selection: Binding(get: { work.planner.dayKey(day) }, set: { k in if let k, let d = work.planner.date(fromKey: k) { load(d) } })) {
                Section("Today") { Text(work.fmt(Date(), "EEE d MMM")).tag(work.planner.dayKey(Date())) }
                Section("Entries") {
                    ForEach(work.journal.keys.sorted(by: >), id: \.self) { k in
                        VStack(alignment: .leading) {
                            Text(work.planner.date(fromKey: k).map { work.fmt($0, "EEE d MMM yyyy") } ?? k)
                            Text(work.journal[k]?.accomplishments.split(separator: "\n").first.map(String.init) ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }.tag(k)
                    }
                }
            }.frame(minWidth: 220, idealWidth: 240)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        VStack(alignment: .leading) {
                            Text("Work Journal").font(.largeTitle.weight(.semibold))
                            Text(work.fmt(day, "EEEE, d MMMM yyyy")).foregroundStyle(.secondary)
                        }
                        Spacer()
                        DatePicker("", selection: Binding(get: { day }, set: { load($0) }), displayedComponents: .date).labelsHidden()
                        Button { entry = work.journalDraft(for: day); dirty = true; draftNote = "Draft filled from your completed tasks, in-progress/blocked tasks, meetings and tomorrow's plan. Review and edit, then Save." } label: { Label("Draft from today's data", systemImage: "wand.and.stars") }
                            .help("Fills empty sections only from stored tasks and calendar – nothing is saved until you click Save")
                        Button("Save") { work.save(entry); dirty = false; draftNote = "Saved." }.keyboardShortcut("s", modifiers: .command).buttonStyle(.borderedProminent).disabled(!dirty)
                    }
                    if let draftNote { Notice(title: dirty ? "Review before saving" : "Journal", text: draftNote, color: .blue) }
                    summary
                    section("Today's accomplishments", "What I completed", \.accomplishments)
                    section("Work in progress", "Started but not finished", \.inProgress)
                    section("Blockers", "What is preventing progress", \.blockers)
                    section("Decisions", "Important technical or project decisions", \.decisions)
                    section("Notes", "General work notes", \.notes)
                    section("Tomorrow's plan", "What I intend to work on next", \.tomorrow)
                }.padding(18)
            }
        }
        .onAppear { load(day) }
        .navigationTitle("Work Journal")
    }

    var summary: some View {
        let p = work.planner
        let range = DateInterval(start: p.dayStart(day), end: p.dayEnd(day))
        let done = work.tasks.filter { $0.completed.map { range.contains($0) } ?? false }
        let its = work.items(in: range)
        let a = p.availability(day: day, items: its)
        return Card(title: "Day summary (from your data)") {
            HStack(spacing: 10) {
                Kpi(title: "Tasks completed", value: "\(done.count)", sub: done.prefix(2).map(\.title).joined(separator: ", "))
                Kpi(title: "Meetings", value: "\(its.filter { $0.isMeeting && !$0.allDay }.count)", sub: fmtMin(a.meetingMin))
                Kpi(title: "Focus time", value: fmtMin(a.focusMin))
                Kpi(title: "Effort logged", value: fmtMin(Double(done.reduce(0) { $0 + ($1.actualMin ?? 0) })), sub: "estimated \(fmtMin(Double(done.reduce(0) { $0 + ($1.estimateMin ?? 0) })))")
            }
        }
    }

    func section(_ title: String, _ hint: String, _ kp: WritableKeyPath<JournalEntry, String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            TextEditor(text: Binding(get: { entry[keyPath: kp] }, set: { entry[keyPath: kp] = $0; dirty = true }))
                .font(.body).frame(minHeight: 70).scrollContentBackground(.hidden).padding(6)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .topLeading) { if entry[keyPath: kp].isEmpty { Text(hint).foregroundStyle(.tertiary).padding(11).allowsHitTesting(false) } }
        }
    }

    func load(_ d: Date) {
        if dirty { work.save(entry) }
        day = d; entry = work.entry(for: d); dirty = false; draftNote = nil
    }
}

// MARK: - Productivity insights

struct InsightsView: View {
    @EnvironmentObject var work: WorkStore
    @State private var weeks = 4
    var body: some View {
        let p = work.planner, now = Date()
        let days = (0..<(weeks * 7)).reversed().map { p.cal.date(byAdding: .day, value: -$0, to: p.dayStart(now))! }
        let stats = days.map { d -> (Date, Double, Double, Int, Double, Double) in
            let a = p.availability(day: d, items: work.items(on: d))
            let done = work.tasks.filter { $0.completed.map { p.cal.isDate($0, inSameDayAs: d) } ?? false }
            return (d, a.meetingMin, a.focusMin, done.count, Double(done.reduce(0) { $0 + ($1.estimateMin ?? 0) }), Double(done.reduce(0) { $0 + ($1.actualMin ?? 0) }))
        }
        let wk = Dictionary(grouping: stats, by: { p.weekStart($0.0) }).map { (k, v) in (k, v.reduce(0) { $0 + $1.1 }, v.reduce(0) { $0 + $1.2 }, v.reduce(0) { $0 + $1.3 }, v.reduce(0) { $0 + $1.4 }) }.sorted { $0.0 < $1.0 }
        let meetingsByHour = meetingHours(p, days)
        let late = lateWork(p, days)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack { Text("Productivity Insights").font(.largeTitle.weight(.semibold)); Spacer()
                    Picker("", selection: $weeks) { Text("2 weeks").tag(2); Text("4 weeks").tag(4); Text("8 weeks").tag(8) }.pickerStyle(.segmented).frame(width: 260) }
                Text("These views describe how your time is spent and how work progresses. They intentionally don't rank you by task count – finishing one important task can matter more than ten small ones.")
                    .font(.callout).foregroundStyle(.secondary)
                let m = stats.reduce(0) { $0 + $1.1 }, f = stats.reduce(0) { $0 + $1.2 }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4)) {
                    Kpi(title: "Meetings vs focus", value: m + f > 0 ? "\(Int(100 * m / (m + f)))% meetings" : "—", sub: "\(fmtMin(m)) meetings · \(fmtMin(f)) focus")
                    Kpi(title: "Tasks completed", value: "\(stats.reduce(0) { $0 + $1.3 })", sub: "effort \(fmtMin(stats.reduce(0) { $0 + $1.4 })) estimated")
                    Kpi(title: "Planned vs actual", value: stats.reduce(0) { $0 + $1.5 } > 0 ? String(format: "%.0f%%", 100 * stats.reduce(0) { $0 + $1.5 } / max(1, stats.reduce(0) { $0 + $1.4 })) : "—", sub: "actual effort as % of estimate (where logged)")
                    Kpi(title: "Late-hours work", value: "\(late) session(s)", sub: "meetings/planned work outside working hours", tint: late > 3 ? .orange : .primary)
                }
                HStack(alignment: .top, spacing: 12) {
                    Card(title: "Daily task completion") {
                        Chart(stats, id: \.0) { s in BarMark(x: .value("Day", s.0, unit: .day), y: .value("Completed", s.3)).foregroundStyle(.green.gradient) }.frame(height: 180)
                    }
                    Card(title: "Weekly trend (hours)") {
                        Chart {
                            ForEach(wk, id: \.0) { w in
                                LineMark(x: .value("Week", w.0, unit: .weekOfYear), y: .value("h", w.2 / 60)).foregroundStyle(by: .value("Type", "Focus"))
                                LineMark(x: .value("Week", w.0, unit: .weekOfYear), y: .value("h", w.1 / 60)).foregroundStyle(by: .value("Type", "Meetings"))
                                LineMark(x: .value("Week", w.0, unit: .weekOfYear), y: .value("h", w.4 / 60)).foregroundStyle(by: .value("Type", "Completed effort"))
                            }
                        }.chartForegroundStyleScale(["Focus": Color.green, "Meetings": Color.indigo, "Completed effort": Color.orange]).frame(height: 180)
                    }
                }
                HStack(alignment: .top, spacing: 12) {
                    Card(title: "When meetings happen (hour of day)") {
                        Chart(meetingsByHour, id: \.0) { h in BarMark(x: .value("Hour", h.0), y: .value("Hours", h.1 / 60)).foregroundStyle(.indigo.gradient) }.frame(height: 170)
                    }
                    Card(title: "Planned vs actual effort by project") {
                        let rows = projectEffort()
                        if rows.isEmpty { Text("Log actual effort on completed tasks to compare with estimates.").foregroundStyle(.secondary) }
                        else {
                            Chart(rows, id: \.0) { r in
                                BarMark(x: .value("Project", r.0), y: .value("h", r.1 / 60)).foregroundStyle(by: .value("Type", "Estimated")).position(by: .value("Type", "Estimated"))
                                BarMark(x: .value("Project", r.0), y: .value("h", r.2 / 60)).foregroundStyle(by: .value("Type", "Actual")).position(by: .value("Type", "Actual"))
                            }.frame(height: 170)
                        }
                    }
                }
                Card(title: "Goal progress") {
                    if work.goals.isEmpty { Text("No goals yet.").foregroundStyle(.secondary) }
                    ForEach(work.goals) { g in
                        let pr = work.progress(goal: g)
                        HStack { Text(g.title).frame(width: 260, alignment: .leading).lineLimit(1); ProgressBar(value: pr.value, expected: Planner.expected(start: g.start, target: g.target)); Text("\(Int(pr.value * 100))%").monospacedDigit().frame(width: 44) }
                    }
                }
            }.padding(18)
        }.navigationTitle("Productivity Insights")
    }

    func meetingHours(_ p: Planner, _ days: [Date]) -> [(Int, Double)] {
        var by = [Int: Double]()
        for d in days { for i in work.items(on: d) where i.isMeeting && !i.allDay { by[p.cal.component(.hour, from: i.start), default: 0] += i.minutes } }
        return (7...21).map { ($0, by[$0] ?? 0) }
    }
    func lateWork(_ p: Planner, _ days: [Date]) -> Int {
        days.reduce(0) { acc, d in
            let end = p.at(d, minutes: work.settings.workEndMin), start = p.at(d, minutes: work.settings.workStartMin)
            return acc + work.items(on: d).filter { !$0.allDay && ($0.isMeeting || $0.kind == .work) && ($0.end > end.addingTimeInterval(1800) || $0.start < start.addingTimeInterval(-1800)) }.count
        }
    }
    func projectEffort() -> [(String, Double, Double)] {
        work.projects.compactMap { pj in
            let ts = work.tasks.filter { $0.projectID == pj.id && $0.status == .completed && $0.actualMin != nil }
            guard !ts.isEmpty else { return nil }
            return (pj.name, Double(ts.reduce(0) { $0 + ($1.estimateMin ?? 0) }), Double(ts.reduce(0) { $0 + ($1.actualMin ?? 0) }))
        }
    }
}

// MARK: - Team calendar & connections

struct TeamCalendarView: View {
    @EnvironmentObject var work: WorkStore
    @State private var day = Date()
    @State private var week = false
    @State private var edit: EditTarget?
    @State private var macCalendars: [ExternalCalendar] = []
    @State private var googleCalendars: [String: [ExternalCalendar]] = [:]
    @State private var status: String?
    @State private var clientID = Keychain.get("google.client_id") ?? ""
    @State private var clientSecret = ""
    @State private var showGoogleSetup = false

    var body: some View {
        let p = work.planner
        let range = week ? DateInterval(start: p.weekStart(day), end: p.cal.date(byAdding: .day, value: 7, to: p.weekStart(day))!) : DateInterval(start: p.dayStart(day), end: p.dayEnd(day))
        let meetings = work.items(in: range).filter { $0.kind == .external }
        HSplitView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Team Calendar").font(.title2.weight(.semibold))
                    Spacer()
                    Picker("", selection: $week) { Text("Day").tag(false); Text("Week").tag(true) }.pickerStyle(.segmented).frame(width: 140)
                    Button { day = p.cal.date(byAdding: .day, value: week ? -7 : -1, to: day)! } label: { Image(systemName: "chevron.left") }
                    Button("Today") { day = Date() }
                    Button { day = p.cal.date(byAdding: .day, value: week ? 7 : 1, to: day)! } label: { Image(systemName: "chevron.right") }
                    Button { work.syncCalendars() } label: { Label("Sync now", systemImage: "arrow.triangle.2.circlepath") }.disabled(work.syncing)
                }.padding(12)
                Text("\(meetings.count) meeting(s) · \(week ? "week of " + work.fmt(range.start, "d MMM") : work.fmt(day, "EEEE d MMM")) · read-only from your connected calendars").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12)
                if meetings.isEmpty && work.connections.isEmpty {
                    EmptyState(title: "No calendar connected", text: "Connect your Mac calendars (includes Google Workspace / Microsoft 365 accounts added to macOS Calendar) or Google Calendar directly using the panel on the right.")
                } else {
                    List(meetings) { m in AgendaRow(item: m).onTapGesture { edit = work.target(for: m) } }
                }
            }.frame(minWidth: 520)
            ScrollView { connectionsPanel.padding(14) }.frame(minWidth: 340, idealWidth: 380)
        }
        .sheet(item: $edit) { EditSheet(target: $0).environmentObject(work) }
        .navigationTitle("Team Calendar")
        .task { if MacCalendarProvider.shared.authorized { macCalendars = (try? MacCalendarProvider.shared.calendars()) ?? [] } }
    }

    var connectionsPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Calendar connections").font(.headline)
            Text("External calendars are read-only: MyWork never creates, edits or deletes events in them. Tokens are kept in the macOS Keychain.").font(.caption).foregroundStyle(.secondary)
            if work.syncing { HStack { ProgressView().controlSize(.small); Text("Syncing…") } }
            if let m = work.syncMessage { Text(m).font(.caption).foregroundStyle(.secondary) }
            if let status { Text(status).font(.caption).foregroundStyle(.orange) }
            ForEach(work.connections) { c in
                VStack(alignment: .leading, spacing: 4) {
                    HStack { Image(systemName: c.provider == "google" ? "g.circle" : "applelogo"); Text(c.account).font(.callout.weight(.medium)); Spacer()
                        Toggle("", isOn: Binding(get: { c.enabled }, set: { var x = c; x.enabled = $0; work.saveConnection(x) })).labelsHidden() }
                    Text("\(c.calendarIDs.isEmpty ? "all calendars" : "\(c.calendarIDs.count) calendar(s)") · last sync \(Fmt.ago(c.lastSync))").font(.caption).foregroundStyle(.secondary)
                    if let e = c.lastError { Text(e).font(.caption).foregroundStyle(.red) }
                    if c.provider == "mac" { calendarPicker(c, macCalendars) }
                    if c.provider == "google" { calendarPicker(c, googleCalendars[c.account] ?? []).task { googleCalendars[c.account] = await Task.detached { (try? GoogleCalendarProvider(account: c.account).calendars()) ?? [] }.value } }
                    Button("Disconnect", role: .destructive) { work.removeConnection(c) }.font(.caption)
                }.padding(10).background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
            }
            Divider()
            if !work.connections.contains(where: { $0.provider == "mac" }) {
                Button { Task { await connectMac() } } label: { Label("Connect Mac calendars (Google, Microsoft 365, iCloud via macOS)", systemImage: "calendar.badge.plus") }
            }
            Button { showGoogleSetup.toggle() } label: { Label("Connect Google Calendar (OAuth)", systemImage: "g.circle") }
            if showGoogleSetup {
                VStack(alignment: .leading, spacing: 6) {
                    Text("One-time setup: in Google Cloud Console create an OAuth client of type **Desktop app** and enable the Google Calendar API. Paste its client ID (and secret). Only the read-only scope calendar.readonly is requested.").font(.caption)
                    TextField("Client ID", text: $clientID).textFieldStyle(.roundedBorder)
                    SecureField("Client secret (stored in Keychain)", text: $clientSecret).textFieldStyle(.roundedBorder)
                    Button("Sign in with Google") {
                        Keychain.set("google.client_id", clientID.trimmingCharacters(in: .whitespaces))
                        if !clientSecret.isEmpty { Keychain.set("google.client_secret", clientSecret) }
                        status = "Complete sign-in in your browser…"
                        Task.detached {
                            let r = Result { try GoogleCalendarProvider.signIn() }
                            await MainActor.run {
                                switch r {
                                case .success(let email):
                                    work.saveConnection(CalendarConnection(id: "google-\(email)", provider: "google", account: email, calendarIDs: ["primary"]))
                                    status = "Connected \(email)."; showGoogleSetup = false; work.syncCalendars()
                                case .failure(let e): status = e.localizedDescription
                                }
                            }
                        }
                    }.disabled(clientID.isEmpty)
                }.padding(10).background(Color.blue.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            }
            Text("Microsoft 365: add your work account in System Settings → Internet Accounts (or Calendar.app) and it appears under Mac calendars. A direct Microsoft Graph connector is planned.").font(.caption).foregroundStyle(.secondary)
        }
    }

    func calendarPicker(_ c: CalendarConnection, _ cals: [ExternalCalendar]) -> some View {
        DisclosureGroup("Calendars") {
            ForEach(cals) { cal in
                Toggle("\(cal.name) · \(cal.account)", isOn: Binding(get: { c.calendarIDs.isEmpty || c.calendarIDs.contains(cal.id) || (cal.primary && c.calendarIDs.contains("primary")) }, set: { on in
                    var x = c
                    if x.calendarIDs.isEmpty { x.calendarIDs = cals.map(\.id) }
                    x.calendarIDs.removeAll { $0 == cal.id || (cal.primary && $0 == "primary") }
                    if on { x.calendarIDs.append(cal.id) }
                    work.saveConnection(x)
                })).font(.caption)
            }
            if cals.isEmpty { Text("No calendars visible.").font(.caption).foregroundStyle(.secondary) }
        }.font(.caption)
    }

    func connectMac() async {
        let ok = await MacCalendarProvider.shared.requestAccess()
        guard ok else { status = "Calendar access denied. Enable it in System Settings → Privacy & Security → Calendars → MyWork."; return }
        macCalendars = (try? MacCalendarProvider.shared.calendars()) ?? []
        work.saveConnection(CalendarConnection(id: "mac", provider: "mac", account: "Mac calendars", calendarIDs: []))
        status = macCalendars.isEmpty ? "Access granted, but macOS Calendar has no accounts. Add Google / Microsoft 365 in System Settings → Internet Accounts." : nil
        work.syncCalendars()
    }
}

// MARK: - Assistant

struct AssistantView: View {
    @EnvironmentObject var work: WorkStore
    @State private var answers: [AssistantAnswer] = []
    @State private var text = ""
    @State private var pending: (String, AssistantAnswer.Action)?
    @State private var note: String?
    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Work Assistant").font(.largeTitle.weight(.semibold))
                        Text("Answers come only from your stored tasks, calendar, goals, projects and journal. Suggested actions are applied only after you confirm.").foregroundStyle(.secondary)
                        FlowButtons(items: Assistant.questions) { ask($0) }
                        ForEach(answers) { a in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(a.question).font(.caption).foregroundStyle(.secondary)
                                Text(a.title).font(.headline)
                                ForEach(Array(a.lines.enumerated()), id: \.offset) { Text("• " + $0.element).font(.callout).textSelection(.enabled) }
                                HStack { ForEach(Array(a.actions.enumerated()), id: \.offset) { _, act in Button(act.label) { pending = (act.label, act.action) }.buttonStyle(.bordered) } }
                            }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.background.secondary, in: RoundedRectangle(cornerRadius: 10)).id(a.id)
                        }
                        if let note { Text(note).font(.caption).foregroundStyle(.green) }
                    }.padding(18)
                }.onChange(of: answers.count) { if let l = answers.last { withAnimation { proxy.scrollTo(l.id, anchor: .bottom) } } }
            }
            HStack {
                TextField("Ask: what should I focus on today? what's overdue? focus time tomorrow?", text: $text).textFieldStyle(.roundedBorder).onSubmit { ask(text); text = "" }
                Button("Ask") { ask(text); text = "" }.disabled(text.isEmpty)
            }.padding(12)
        }
        .confirmationDialog(pending?.0 ?? "", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            Button("Confirm") { if let p = pending { note = Assistant.apply(p.1, work) }; pending = nil }
        } message: { Text("MyWork will apply this change to your local tasks.") }
        .onAppear { if answers.isEmpty { ask("What should I focus on today?") } }
        .navigationTitle("Assistant")
    }
    func ask(_ q: String) { guard !q.trimmingCharacters(in: .whitespaces).isEmpty else { return }; answers.append(Assistant.answer(q, work)) }
}

struct FlowButtons: View {
    let items: [String]
    let action: (String) -> Void
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 8)], alignment: .leading, spacing: 8) {
            ForEach(items, id: \.self) { q in Button(q) { action(q) }.buttonStyle(.bordered).frame(maxWidth: .infinity, alignment: .leading) }
        }
    }
}

// MARK: - Work settings

struct WorkSettingsView: View {
    @EnvironmentObject var work: WorkStore
    @EnvironmentObject var cost: Store
    var body: some View {
        Form {
            Section("Time") {
                Picker("Timezone", selection: $work.settings.timeZoneID) { ForEach(TimeZone.knownTimeZoneIdentifiers.sorted(), id: \.self) { Text($0).tag($0) } }
                timePicker("Work starts", \.workStartMin)
                timePicker("Work ends", \.workEndMin)
                timePicker("Break starts", \.breakStartMin)
                timePicker("Break ends", \.breakEndMin)
                HStack {
                    Text("Working days")
                    ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { d in
                        Toggle(["", "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][d], isOn: Binding(get: { work.settings.workDays.contains(d) }, set: { if $0 { work.settings.workDays.insert(d) } else { work.settings.workDays.remove(d) } }))
                            .toggleStyle(.button)
                    }
                }
            }
            Section("Reminders (local notifications)") {
                Toggle("Upcoming meetings", isOn: $work.settings.remindMeetings)
                Stepper("Meeting reminder: \(work.settings.meetingLeadMin) min before", value: $work.settings.meetingLeadMin, in: 0...60, step: 5)
                Toggle("Task deadlines", isOn: $work.settings.remindDeadlines)
                Toggle("Daily planning (at work start)", isOn: $work.settings.remindPlanning)
                Toggle("Daily review (20 min before work ends)", isOn: $work.settings.remindReview)
                Toggle("Goal & project milestones", isOn: $work.settings.remindMilestones)
            }
            Section("Privacy & security") {
                Toggle("Require Touch ID / password to open MyWork", isOn: $work.settings.appLock)
                Picker("Appearance", selection: $work.settings.appearance) { Text("System").tag("system"); Text("Light").tag("light"); Text("Dark").tag("dark") }
                LabeledContent("Local data", value: DiskCache.shared.dir.path)
                Text("Work data is stored only on this Mac (SQLite, file mode 600). Calendar tokens are in the Keychain. Every create/update/delete/sync is written to an audit log.").font(.caption).foregroundStyle(.secondary)
            }
            Section("AWS Cost Manager refresh") {
                Picker("Kubernetes refresh", selection: $cost.k8sInterval) { ForEach([30.0, 60, 120, 300], id: \.self) { Text("\(Int($0))s").tag($0) } }
                Picker("Cloud inventory refresh", selection: $cost.cloudInterval) { ForEach([300.0, 900, 1800, 3600], id: \.self) { Text("\(Int($0 / 60)) min").tag($0) } }
                Stepper("Usage history retention: \(cost.retentionDays) days", value: $cost.retentionDays, in: 1...60)
                ForEach(cost.tools, id: \.0.rawValue) { t in LabeledContent(t.0.rawValue) { Text(t.1 ?? "not found").font(.caption.monospaced()).foregroundStyle(t.1 == nil ? .orange : .secondary) } }
            }
        }.formStyle(.grouped).navigationTitle("Settings")
    }
    func timePicker(_ label: String, _ kp: WritableKeyPath<WorkSettings, Int>) -> some View {
        DatePicker(label, selection: Binding(get: {
            Calendar.current.date(bySettingHour: work.settings[keyPath: kp] / 60, minute: work.settings[keyPath: kp] % 60, second: 0, of: Date()) ?? Date()
        }, set: { d in
            let c = Calendar.current.dateComponents([.hour, .minute], from: d)
            work.settings[keyPath: kp] = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        }), displayedComponents: .hourAndMinute)
    }
}
