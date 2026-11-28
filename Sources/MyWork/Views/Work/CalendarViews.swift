import SwiftUI

enum CalMode: String, CaseIterable, Identifiable { case day = "Day", week = "Week", month = "Month", agenda = "Agenda"; var id: String { rawValue } }

/// Sheet routing for any calendar item.
enum EditTarget: Identifiable {
    case task(WorkTask), event(CalEvent), goal(Goal), project(Project)
    var id: String {
        switch self { case .task(let t): "t" + t.id; case .event(let e): "e" + e.id; case .goal(let g): "g" + g.id; case .project(let p): "p" + p.id }
    }
}

struct EditSheet: View {
    let target: EditTarget
    var body: some View {
        switch target {
        case .task(let t): TaskEditor(task: t)
        case .event(let e): EventEditor(event: e)
        case .goal(let g): GoalEditor(goal: g)
        case .project(let p): ProjectEditor(project: p)
        }
    }
}

extension WorkStore {
    func target(for item: CalItem) -> EditTarget? {
        if let id = item.eventID, let e = events.first(where: { $0.id == id }) { return .event(e) }
        if let id = item.taskID, let t = tasks.first(where: { $0.id == id }) { return .task(t) }
        if let id = item.milestoneID, let m = milestones.first(where: { $0.id == id }) {
            if let p = m.projectID.flatMap({ projectsByID[$0] }) { return .project(p) }
            if let g = m.goalID.flatMap({ goalsByID[$0] }) { return .goal(g) }
        }
        return nil
    }
    func newEvent(at start: Date, minutes: Int = 30, kind: EventKind = .meeting) -> CalEvent {
        var e = CalEvent(); e.start = start; e.end = start.addingTimeInterval(Double(minutes) * 60); e.kind = kind; return e
    }
}

struct MyCalendarView: View {
    @EnvironmentObject var work: WorkStore
    @State private var mode: CalMode = .week
    @State private var anchor = Date()
    @State private var edit: EditTarget?
    @State private var filters: Set<CalItem.Kind> = []

    var body: some View {
        let p = work.planner
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { anchor = step(-1) } label: { Image(systemName: "chevron.left") }
                Button("Today") { anchor = Date() }
                Button { anchor = step(1) } label: { Image(systemName: "chevron.right") }
                Text(title).font(.title2.weight(.semibold))
                Spacer()
                Legend(hidden: $filters)
                Picker("", selection: $mode) { ForEach(CalMode.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).frame(width: 280)
                Menu { ForEach(EventKind.allCases) { k in Button(k.label) { edit = .event(work.newEvent(at: p.at(anchor, minutes: max(work.settings.workStartMin, nextSlot())), kind: k)) } }
                       Button("Task / work session") { var t = WorkTask(); t.plannedStart = p.at(anchor, minutes: nextSlot()); t.estimateMin = 60; t.status = .planned; edit = .task(t) } }
                label: { Label("New", systemImage: "plus") }.frame(width: 90)
            }.padding(12)
            Divider()
            switch mode {
            case .day: TimeGrid(days: [p.dayStart(anchor)], hidden: filters, onOpen: open, onCreate: { edit = .event(work.newEvent(at: $0)) })
            case .week: TimeGrid(days: (0..<7).map { p.cal.date(byAdding: .day, value: $0, to: p.weekStart(anchor))! }, hidden: filters, onOpen: open, onCreate: { edit = .event(work.newEvent(at: $0)) })
            case .month: MonthGrid(anchor: anchor, hidden: filters, onOpen: open, onDay: { anchor = $0; mode = .day })
            case .agenda: AgendaList(start: p.dayStart(anchor), days: 14, hidden: filters, onOpen: open)
            }
        }
        .sheet(item: $edit) { EditSheet(target: $0).environmentObject(work) }
        .navigationTitle("My Calendar")
    }

    func nextSlot() -> Int {
        let p = work.planner
        guard p.cal.isDate(anchor, inSameDayAs: Date()) else { return work.settings.workStartMin }
        let m = p.cal.component(.hour, from: Date()) * 60 + p.cal.component(.minute, from: Date())
        return ((m / 30) + 1) * 30
    }
    func open(_ i: CalItem) { edit = work.target(for: i) }
    func step(_ n: Int) -> Date {
        let c = work.planner.cal
        switch mode {
        case .day: return c.date(byAdding: .day, value: n, to: anchor)!
        case .week: return c.date(byAdding: .weekOfYear, value: n, to: anchor)!
        case .month: return c.date(byAdding: .month, value: n, to: anchor)!
        case .agenda: return c.date(byAdding: .day, value: 14 * n, to: anchor)!
        }
    }
    var title: String {
        let f = DateFormatter(); f.timeZone = work.settings.timeZone
        switch mode {
        case .day: f.dateFormat = "EEEE, d MMMM yyyy"
        case .week: f.dateFormat = "'Week of' d MMM yyyy"; return f.string(from: work.planner.weekStart(anchor))
        case .month: f.dateFormat = "MMMM yyyy"
        case .agenda: f.dateFormat = "'From' d MMM yyyy"
        }
        return f.string(from: anchor)
    }
}

struct Legend: View {
    @Binding var hidden: Set<CalItem.Kind>
    let kinds: [(CalItem.Kind, String, Color)] = [(.external, "Team", .indigo), (.meeting, "Meeting", .blue), (.focus, "Focus", .green), (.work, "Work", .teal),
                                                  (.personal, "Personal", .orange), (.deadline, "Deadline", .red), (.milestone, "Milestone", .purple)]
    var body: some View {
        HStack(spacing: 8) {
            ForEach(kinds, id: \.1) { k in
                Button { if hidden.contains(k.0) { hidden.remove(k.0) } else { hidden.insert(k.0) } } label: {
                    HStack(spacing: 3) { Circle().fill(k.2).frame(width: 8, height: 8); Text(k.1).font(.caption) }.opacity(hidden.contains(k.0) ? 0.35 : 1)
                }.buttonStyle(.plain).help("Show/hide \(k.1)")
            }
        }
    }
}

/// Day/week timeline with overlapping-event layout. Double-click empty space to create an event.
struct TimeGrid: View {
    @EnvironmentObject var work: WorkStore
    let days: [Date]
    var hidden: Set<CalItem.Kind> = []
    var hourHeight: CGFloat = 52
    var onOpen: (CalItem) -> Void
    var onCreate: (Date) -> Void

    var body: some View {
        let p = work.planner
        let range = DateInterval(start: days.first!, end: p.dayEnd(days.last!))
        let all = work.items(in: range).filter { !hidden.contains($0.kind) }
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Color.clear.frame(width: 52)
                ForEach(days, id: \.self) { d in
                    let isToday = p.cal.isDate(d, inSameDayAs: Date())
                    VStack(spacing: 2) {
                        Text(d.formatted(.dateTime.weekday(.abbreviated))).font(.caption).foregroundStyle(.secondary)
                        Text("\(p.cal.component(.day, from: d))").font(.title3.weight(isToday ? .bold : .regular))
                            .foregroundStyle(isToday ? Color.white : .primary).frame(width: 30, height: 30).background(isToday ? Color.accentColor : .clear, in: Circle())
                        let ad = all.filter { $0.allDay && $0.start < p.dayEnd(d) && $0.end > d }
                        VStack(spacing: 2) {
                            ForEach(ad.prefix(3)) { i in
                                Text(i.title).font(.caption2).lineLimit(1).padding(.horizontal, 4).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(i.color.opacity(0.25), in: RoundedRectangle(cornerRadius: 3)).onTapGesture { onOpen(i) }
                            }
                            if ad.count > 3 { Text("+\(ad.count - 3) more").font(.caption2).foregroundStyle(.secondary) }
                        }.frame(minHeight: 18)
                    }.frame(maxWidth: .infinity).padding(.vertical, 4)
                }
            }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    HStack(alignment: .top, spacing: 0) {
                        VStack(spacing: 0) {
                            ForEach(0..<24, id: \.self) { h in
                                Text(h == 0 ? "" : String(format: "%02d:00", h)).font(.caption2).foregroundStyle(.secondary)
                                    .frame(width: 52, height: hourHeight, alignment: .topTrailing).padding(.trailing, 4).offset(y: -6).id(h)
                            }
                        }
                        ForEach(days, id: \.self) { d in dayColumn(d, all.filter { !$0.allDay && $0.start < p.dayEnd(d) && $0.end > d }) }
                    }
                }
                .onAppear { proxy.scrollTo(max(0, work.settings.workStartMin / 60 - 1), anchor: .top) }
            }
        }
    }

    func dayColumn(_ day: Date, _ items: [CalItem]) -> some View {
        let p = work.planner
        let laid = layout(items)
        let ws = CGFloat(work.settings.workStartMin) / 60 * hourHeight, we = CGFloat(work.settings.workEndMin) / 60 * hourHeight
        return GeometryReader { g in
            ZStack(alignment: .topLeading) {
                if p.isWorkDay(day) { Rectangle().fill(Color.accentColor.opacity(0.04)).frame(height: we - ws).offset(y: ws) }
                VStack(spacing: 0) { ForEach(0..<24, id: \.self) { _ in VStack(spacing: 0) { Divider(); Spacer() }.frame(height: hourHeight) } }
                Color.clear.contentShape(Rectangle())
                    .gesture(SpatialTapGesture(count: 2).onEnded { v in
                        let mins = Int(v.location.y / hourHeight * 60) / 30 * 30
                        onCreate(p.at(day, minutes: mins))
                    })
                ForEach(laid, id: \.0.id) { item, col, cols in
                    let s = max(item.start, day), e = min(item.end, p.dayEnd(day))
                    let y = CGFloat(s.timeIntervalSince(day) / 3600) * hourHeight
                    let h = max(18, CGFloat(e.timeIntervalSince(s) / 3600) * hourHeight - 2)
                    let w = (g.size.width - 4) / CGFloat(cols)
                    EventBlock(item: item, tz: work.settings.timeZone, compact: h < 34)
                        .frame(width: w - 2, height: h)
                        .offset(x: 2 + CGFloat(col) * w, y: y + 1)
                        .onTapGesture { onOpen(item) }
                }
                if p.cal.isDate(day, inSameDayAs: Date()) {
                    let y = CGFloat(Date().timeIntervalSince(day) / 3600) * hourHeight
                    Rectangle().fill(Color.red).frame(height: 1.5).offset(y: y)
                    Circle().fill(Color.red).frame(width: 8, height: 8).offset(x: -4, y: y - 3.5)
                }
            }
        }
        .frame(height: hourHeight * 24).frame(maxWidth: .infinity)
        .overlay(alignment: .leading) { Divider() }
    }

    /// Greedy column assignment for overlapping items.
    func layout(_ items: [CalItem]) -> [(CalItem, Int, Int)] {
        let sorted = items.sorted { $0.start == $1.start ? $0.end > $1.end : $0.start < $1.start }
        var result: [(CalItem, Int, Int)] = []
        var cluster: [(CalItem, Int)] = []
        var colEnds: [Date] = []
        var clusterEnd = Date.distantPast
        func flush() {
            let n = max(1, colEnds.count)
            result += cluster.map { ($0.0, $0.1, n) }
            cluster = []; colEnds = []
        }
        for it in sorted {
            if it.start >= clusterEnd { flush() }
            if let c = colEnds.firstIndex(where: { $0 <= it.start }) { colEnds[c] = it.end; cluster.append((it, c)) }
            else { colEnds.append(it.end); cluster.append((it, colEnds.count - 1)) }
            clusterEnd = max(clusterEnd, it.end)
        }
        flush()
        return result
    }
}

struct EventBlock: View {
    let item: CalItem
    let tz: TimeZone
    var compact = false
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(item.title).font(.caption.weight(.semibold)).lineLimit(compact ? 1 : 2).strikethrough(item.completed)
            if !compact {
                Text("\(WorkStore.time(item.start, tz)) – \(WorkStore.time(item.end, tz))").font(.caption2).opacity(0.8)
                Text(item.subtitle).font(.caption2).opacity(0.7).lineLimit(1)
            }
        }
        .padding(.horizontal, 5).padding(.vertical, 3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(item.color.opacity(item.completed ? 0.12 : 0.22), in: RoundedRectangle(cornerRadius: 5))
        .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 2).fill(item.color).frame(width: 3) }
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(item.kind == .work ? item.color.opacity(0.6) : .clear, style: StrokeStyle(lineWidth: 1, dash: [3])))
        .help("\(item.label): \(item.title)")
    }
}

struct MonthGrid: View {
    @EnvironmentObject var work: WorkStore
    let anchor: Date
    var hidden: Set<CalItem.Kind> = []
    var onOpen: (CalItem) -> Void
    var onDay: (Date) -> Void
    var body: some View {
        let p = work.planner
        let monthStart = p.cal.date(from: p.cal.dateComponents([.year, .month], from: anchor))!
        let gridStart = p.weekStart(monthStart)
        let days = (0..<42).map { p.cal.date(byAdding: .day, value: $0, to: gridStart)! }
        let all = work.items(in: DateInterval(start: gridStart, end: p.dayEnd(days.last!))).filter { !hidden.contains($0.kind) }
        VStack(spacing: 0) {
            HStack(spacing: 0) { ForEach(0..<7, id: \.self) { i in Text(days[i].formatted(.dateTime.weekday(.abbreviated))).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity) } }.padding(.vertical, 6)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 0) {
                ForEach(days, id: \.self) { d in
                    let its = all.filter { $0.start < p.dayEnd(d) && $0.end > d }
                    let inMonth = p.cal.isDate(d, equalTo: anchor, toGranularity: .month)
                    let isToday = p.cal.isDate(d, inSameDayAs: Date())
                    VStack(alignment: .leading, spacing: 2) {
                        HStack { Text("\(p.cal.component(.day, from: d))").font(.callout.weight(isToday ? .bold : .regular)).foregroundStyle(isToday ? Color.accentColor : inMonth ? .primary : .secondary); Spacer()
                            if its.contains(where: \.isMeeting) { Text("\(its.filter(\.isMeeting).count) mtg").font(.caption2).foregroundStyle(.secondary) } }
                        ForEach(its.prefix(4)) { i in
                            HStack(spacing: 3) { Circle().fill(i.color).frame(width: 6, height: 6); Text(i.allDay ? i.title : "\(WorkStore.time(i.start, work.settings.timeZone)) \(i.title)").font(.caption2).lineLimit(1) }
                                .onTapGesture { onOpen(i) }
                        }
                        if its.count > 4 { Text("+\(its.count - 4) more").font(.caption2).foregroundStyle(.secondary) }
                        Spacer(minLength: 0)
                    }
                    .padding(4).frame(height: 110, alignment: .top).frame(maxWidth: .infinity)
                    .background(inMonth ? Color.clear : Color.gray.opacity(0.06)).border(Color.gray.opacity(0.15), width: 0.5)
                    .contentShape(Rectangle()).onTapGesture(count: 2) { onDay(d) }
                }
            }
        }.padding(.horizontal, 8)
    }
}

struct AgendaList: View {
    @EnvironmentObject var work: WorkStore
    let start: Date
    let days: Int
    var hidden: Set<CalItem.Kind> = []
    var onOpen: (CalItem) -> Void
    var body: some View {
        let p = work.planner
        let all = work.items(in: DateInterval(start: start, end: p.cal.date(byAdding: .day, value: days, to: start)!)).filter { !hidden.contains($0.kind) }
        List {
            ForEach(0..<days, id: \.self) { i in
                let d = p.cal.date(byAdding: .day, value: i, to: start)!
                let its = all.filter { $0.start < p.dayEnd(d) && $0.end > d }
                if !its.isEmpty {
                    Section(d.formatted(.dateTime.weekday(.wide).day().month(.wide))) {
                        ForEach(its) { it in AgendaRow(item: it).onTapGesture { onOpen(it) } }
                    }
                }
            }
            if all.isEmpty { Text("Nothing scheduled in the next \(days) days.").foregroundStyle(.secondary) }
        }
    }
}

struct AgendaRow: View {
    @EnvironmentObject var work: WorkStore
    let item: CalItem
    var body: some View {
        let ev = item.eventID.flatMap { id in work.events.first { $0.id == id } }
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2).fill(item.color).frame(width: 4)
            Text(item.allDay ? "All day" : "\(WorkStore.time(item.start, work.settings.timeZone))\n\(WorkStore.time(item.end, work.settings.timeZone))")
                .font(.caption.monospacedDigit()).frame(width: 70, alignment: .leading).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                HStack { Text(item.title).strikethrough(item.completed); Badge(text: item.label, color: item.color) }
                Text(item.subtitle).font(.caption).foregroundStyle(.secondary)
                if let ev, ev.isExternal {
                    if !ev.organizer.isEmpty { Text("Organizer: \(ev.organizer)").font(.caption).foregroundStyle(.secondary) }
                    if !ev.attendees.isEmpty { Text("Attendees: \(ev.attendees)").font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                }
            }
            Spacer()
            if let ev, let u = URL(string: ev.url), !ev.url.isEmpty { Link("Join", destination: u).buttonStyle(.bordered) }
        }.contentShape(Rectangle())
    }
}
