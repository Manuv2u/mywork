import SwiftUI

@main
struct MyWorkApp: App {
    @StateObject private var store = Store()
    @StateObject private var work = WorkStore()
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    init() {
        if CommandLine.arguments.contains("--selftest") { SelfTest.run(); exit(0) }
        if CommandLine.arguments.contains("--worktest") { exit(WorkSelfTest.run()) }
        if let i = CommandLine.arguments.firstIndex(of: "--render-icon"), i + 1 < CommandLine.arguments.count {
            let path = CommandLine.arguments[i + 1]
            exit(MainActor.assumeIsolated { IconRenderer.render(to: path) })
        }
    }

    var body: some Scene {
        WindowGroup("MyWork") {
            RootView().environmentObject(store).environmentObject(work)
                .frame(minWidth: 1180, minHeight: 740)
                .preferredColorScheme(work.settings.appearance == "dark" ? .dark : work.settings.appearance == "light" ? .light : nil)
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Refresh Infrastructure") { store.refreshAll() }.keyboardShortcut("r", modifiers: [.command, .shift])
                Button("Sync Calendars") { work.syncCalendars() }.keyboardShortcut("r", modifiers: .command)
                Button("Lock MyWork") { work.locked = true }.keyboardShortcut("l", modifiers: [.command, .control])
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// Gate: work data is hidden until the user authenticates (Touch ID / Mac password), if enabled.
struct RootView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var work: WorkStore
    @State private var started = false
    var body: some View {
        Group {
            if work.locked && work.settings.appLock {
                VStack(spacing: 16) {
                    LogoMark(size: 120)
                    LogoWordmark(size: 34)
                    Label("Locked", systemImage: "lock.fill").font(.headline).padding(.top, 8)
                    Text("Your calendar, tasks and notes are private.").foregroundStyle(.secondary)
                    Button("Unlock") { work.unlock() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }.frame(maxWidth: .infinity, maxHeight: .infinity).onAppear { work.unlock() }
            } else {
                ContentView()
            }
        }
        .onAppear {
            guard !started else { return }
            started = true
            store.start()
            work.start()
        }
    }
}

enum Page: String, CaseIterable, Identifiable {
    case dashboard = "Dashboard", myDay = "My Day", calendar = "My Calendar", tasks = "My Tasks", goals = "My Goals", projects = "Projects"
    case team = "Team Calendar", journal = "Work Journal", insights = "Productivity Insights", assistant = "Assistant"
    case overview = "Cost Overview", recs = "Recommendations", nodes = "Nodes", workloads = "Pods & Workloads", nodegroups = "Node Groups", costs = "Cost Allocation"
    case aws = "AWS", azure = "Azure", gcp = "GCP", settings = "Settings"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .dashboard: "square.grid.2x2"; case .myDay: "sun.max"; case .calendar: "calendar"; case .tasks: "checklist"; case .goals: "target"
        case .projects: "folder"; case .team: "person.3"; case .journal: "book.closed"; case .insights: "chart.xyaxis.line"; case .assistant: "sparkles"
        case .overview: "gauge.with.dots.needle.67percent"; case .nodes: "server.rack"; case .workloads: "shippingbox"; case .nodegroups: "square.stack.3d.up"
        case .costs: "dollarsign.circle"; case .aws: "cloud"; case .azure: "cloud.bolt"; case .gcp: "cloud.sun"; case .recs: "lightbulb"; case .settings: "gearshape"
        }
    }
    var isCost: Bool { [.overview, .recs, .nodes, .workloads, .nodegroups, .costs, .aws, .azure, .gcp].contains(self) }
}

struct ContentView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var work: WorkStore
    @State private var page: Page? = .myDay
    @AppStorage("costExpanded") private var costExpanded = false

    var body: some View {
        NavigationSplitView {
            List(selection: $page) {
                Section("Work") {
                    row(.dashboard); row(.myDay, badge: work.tasksPlanned(on: Date()).filter(\.status.isOpen).count)
                    row(.calendar); row(.tasks, badge: work.overdue.count); row(.goals); row(.projects)
                    row(.team); row(.journal); row(.insights); row(.assistant)
                }
                Section("AWS Cost Manager", isExpanded: $costExpanded) {
                    row(.overview); row(.recs, badge: store.allRecs.count); row(.nodes); row(.workloads); row(.nodegroups); row(.costs)
                    row(.aws); row(.azure); row(.gcp)
                }
                Section { row(.settings) }
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .top) { LogoLockup(size: 38).padding(.horizontal, 14).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading) }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
            .safeAreaInset(edge: .bottom) {
                Label("Local only · external data read-only", systemImage: "lock.shield").font(.caption).foregroundStyle(.secondary).padding(10)
            }
        } detail: {
            Group {
                switch page ?? .myDay {
                case .dashboard: DashboardView()
                case .myDay: MyDayView()
                case .calendar: MyCalendarView()
                case .tasks: TasksView()
                case .goals: GoalsView()
                case .projects: ProjectsView()
                case .team: TeamCalendarView()
                case .journal: JournalView()
                case .insights: InsightsView()
                case .assistant: AssistantView()
                case .overview: OverviewView()
                case .nodes: NodesView()
                case .workloads: WorkloadsView()
                case .nodegroups: NodeGroupsView()
                case .costs: CostsView()
                case .aws: CloudView(cloud: .aws)
                case .azure: CloudView(cloud: .azure)
                case .gcp: CloudView(cloud: .gcp)
                case .recs: RecommendationsView()
                case .settings: WorkSettingsView()
                }
            }
            .toolbar {
                if (page ?? .myDay).isCost { MainToolbar() } else { WorkToolbar() }
            }
        }
    }

    func row(_ p: Page, badge: Int = 0) -> some View {
        Label(p.rawValue, systemImage: p.icon).badge(badge).tag(Optional(p))
    }
}

struct WorkToolbar: ToolbarContent {
    @EnvironmentObject var work: WorkStore
    var body: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            HStack(spacing: 10) {
                if work.syncing { ProgressView().controlSize(.small) }
                Text(work.connections.isEmpty ? "No calendar connected" : "Calendars synced \(Fmt.ago(work.connections.compactMap(\.lastSync).max()))")
                    .font(.caption).foregroundStyle(.secondary)
                Button { work.syncCalendars() } label: { Label("Sync", systemImage: "arrow.triangle.2.circlepath") }.disabled(work.syncing)
            }
        }
    }
}

struct MainToolbar: ToolbarContent {
    @EnvironmentObject var store: Store
    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Picker("Context", selection: Binding(get: { store.contextName ?? "" }, set: { store.switchContext($0) })) {
                ForEach(store.contexts) { c in
                    Text("\(c.name)  ·  \(c.cloud.rawValue)").tag(c.name)
                }
            }.frame(minWidth: 260).help("kubectl context")
        }
        ToolbarItem(placement: .primaryAction) {
            HStack(spacing: 10) {
                if store.kubeLoading || !store.cloudLoading.isEmpty { ProgressView().controlSize(.small) }
                Text("Updated \(Fmt.ago(store.kube?.collectedAt))").font(.caption).foregroundStyle(.secondary)
                Button { store.refreshAll() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            }
        }
    }
}
