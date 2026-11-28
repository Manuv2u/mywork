import Charts
import SwiftUI

struct CloudView: View {
    @EnvironmentObject var store: Store
    let cloud: Cloud
    @State private var kind = "All"
    @State private var search = ""
    @State private var selection: CloudResource.ID?
    @State private var order = [KeyPathComparator(\CloudResource.sCost, order: .reverse)]
    @State private var showBilling = false

    let regions = ["us-east-1", "us-east-2", "us-west-1", "us-west-2", "ca-central-1", "eu-west-1", "eu-west-2", "eu-central-1", "eu-north-1",
                   "ap-south-1", "ap-southeast-1", "ap-southeast-2", "ap-northeast-1", "sa-east-1"]

    var body: some View {
        VStack(spacing: 0) {
            header.padding(12)
            Divider()
            if let snap = store.clouds[cloud] {
                content(snap)
            } else if let e = store.cloudError[cloud] {
                EmptyState(title: "\(cloud.rawValue) unavailable", text: e)
            } else {
                EmptyState(title: "Reading \(cloud.rawValue)…", text: "Using your local \(cloud == .aws ? "aws" : cloud == .azure ? "az" : "gcloud") login.", loading: true)
            }
        }
        .navigationTitle(cloud.rawValue)
    }

    var header: some View {
        HStack(spacing: 12) {
            Label(cloud.rawValue, systemImage: cloud.symbol).font(.title2.weight(.semibold))
            Picker(cloud == .aws ? "Profile" : cloud == .azure ? "Subscription" : "Project",
                   selection: Binding(get: { store.selected[cloud] ?? "" }, set: { store.selectAccount(cloud, $0) })) {
                ForEach(store.accounts[cloud] ?? []) { a in Text(a.name == a.key ? a.name : "\(a.name) (\(a.key.prefix(12)))").tag(a.key) }
            }.frame(maxWidth: 360)
            if cloud == .aws {
                Picker("Region", selection: Binding(get: { store.awsRegion }, set: { store.awsRegion = $0; store.refreshCloud(.aws) })) {
                    ForEach(regions, id: \.self) { Text($0).tag($0) }
                }.frame(width: 200)
            }
            Spacer()
            if store.cloudLoading.contains(cloud) { ProgressView().controlSize(.small) }
            if let s = store.clouds[cloud] { Text("Updated \(Fmt.ago(s.collectedAt))").font(.caption).foregroundStyle(.secondary) }
            Button { store.refreshCloud(cloud) } label: { Label("Refresh", systemImage: "arrow.clockwise") }
        }
    }

    func content(_ snap: CloudSnapshot) -> some View {
        let kinds = ["All"] + Array(Set(snap.resources.map(\.kind))).sorted()
        let rows = snap.resources.filter { (kind == "All" || $0.kind == kind) && (search.isEmpty || "\($0.name) \($0.id) \($0.type) \($0.region)".localizedCaseInsensitiveContains(search)) }
            .sorted(using: order)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Kpi(title: "Account", value: snap.identity.first?.v ?? "—", sub: snap.identity.dropFirst().map { "\($0.k): \($0.v)" }.joined(separator: " · "))
                Kpi(title: "Estimated monthly (priced resources)", value: Fmt.usd(snap.estimatedMonthly), sub: "\(snap.resources.filter { $0.monthly != nil }.count) of \(snap.resources.count) resources priced", prov: .estimate)
                Kpi(title: "Month to date", value: snap.billing.available ? Fmt.usd(snap.billing.monthToDate) : "—",
                    sub: snap.billing.available ? "previous month \(Fmt.usd(snap.billing.previousMonth))" : "billing not available", prov: .actual)
                Kpi(title: "Forecast (rest of month)", value: snap.billing.forecast.map { Fmt.usd($0) } ?? "—", prov: .projection)
                Button { showBilling.toggle() } label: { Label("Billing", systemImage: "chart.bar") }.padding(.top, 20)
            }.padding(.horizontal, 12)
            if let m = snap.billing.message { Notice(title: snap.billing.available ? "Billing note" : "Billing unavailable", text: m + (snap.billing.howToEnable.map { "\n\nHow to enable: " + $0 } ?? ""), color: snap.billing.available ? .blue : .orange).padding(.horizontal, 12) }
            ForEach(snap.errors.prefix(4), id: \.self) { Notice(title: "Partial data", text: $0).padding(.horizontal, 12) }
            HStack {
                Picker("Type", selection: $kind) { ForEach(kinds, id: \.self) { k in Text(k == "All" ? "All (\(snap.resources.count))" : "\(k) (\(snap.resources.filter { $0.kind == k }.count))").tag(k) } }.frame(width: 300)
                Spacer()
            }.padding(.horizontal, 12)
            Table(rows, selection: $selection, sortOrder: $order) {
                TableColumn("Name", value: \.name) { r in VStack(alignment: .leading) { Text(r.name).lineLimit(1); Text(r.id.components(separatedBy: "/").last ?? r.id).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1) } }.width(min: 200, ideal: 300)
                TableColumn("Kind", value: \.kind) { r in Text(r.kind) }.width(130)
                TableColumn("Type", value: \.type) { r in Text(r.type).lineLimit(1) }.width(min: 100, ideal: 160)
                TableColumn("Region", value: \.region) { r in Text(r.region) }.width(110)
                TableColumn("State", value: \.state) { r in
                    HStack(spacing: 3) { Text(r.state).font(.caption); ForEach(r.flags.filter { $0 != "gp2" }, id: \.self) { Badge(text: $0, color: $0 == "spot" ? .purple : .orange) } }
                }.width(min: 120, ideal: 180)
                TableColumn("$/month", value: \.sCost) { r in Text(r.monthly.map { Fmt.usd($0) } ?? "—").monospacedDigit() }.width(80)
            }
            .searchable(text: $search)
        }
        .padding(.top, 10)
        .inspector(isPresented: Binding(get: { selection != nil }, set: { if !$0 { selection = nil } })) {
            if let r = snap.resources.first(where: { $0.id == selection }) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(r.name).font(.title3.weight(.semibold)).textSelection(.enabled)
                        Text(r.id).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        KVList(items: [KV("Kind", r.kind), KV("Type", r.type), KV("Region", r.region), KV("State", r.state),
                                       KV("Monthly (\(r.provenance.rawValue.lowercased()))", r.monthly.map { Fmt.usd($0) } ?? "not priced")] + r.details)
                        if !r.tags.isEmpty { Section2(title: "Tags / labels") { FlowKVs(items: r.tags.sorted { $0.key < $1.key }.map { KV($0.key, $0.value) }) } }
                        let recs = (store.cloudRecs[cloud] ?? []).filter { $0.resource.hasSuffix(r.name) }
                        if !recs.isEmpty { Section2(title: "Recommendations") { ForEach(recs) { RecCard(r: $0) } } }
                    }.padding(16)
                }.inspectorColumnWidth(min: 380, ideal: 460, max: 700)
            }
        }
        .sheet(isPresented: $showBilling) { BillingSheet(cloud: cloud, billing: snap.billing).environmentObject(store) }
    }
}

struct BillingSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    let cloud: Cloud
    let billing: BillingSummary
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(cloud.rawValue) billing").font(.title2.weight(.semibold)); Prov(p: .actual)
                Spacer()
                Text("Fetched \(Fmt.ago(billing.fetchedAt)) · cached 12h").font(.caption).foregroundStyle(.secondary)
                Button("Refresh billing") { store.refreshCloud(cloud, forceBilling: true); dismiss() }
                    .help(cloud == .aws ? "Cost Explorer charges $0.01 per request (~4 per refresh)" : "Re-query billing")
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if !billing.available {
                Notice(title: "Billing unavailable", text: (billing.message ?? "") + (billing.howToEnable.map { "\n\nHow to enable: " + $0 } ?? ""))
            } else {
                if !billing.daily.isEmpty {
                    Text("Daily spend (last 30 days)").font(.headline)
                    Chart(billing.daily, id: \.0) { d in BarMark(x: .value("Day", d.0, unit: .day), y: .value("USD", d.1)).foregroundStyle(.purple.gradient) }.frame(height: 200)
                }
                Text("By service").font(.headline)
                ScrollView {
                    ForEach(billing.byService.filter { $0.1 >= 0.005 }, id: \.0) { s in
                        HStack { Text(s.0); Spacer(); Text(Fmt.usd(s.1)).monospacedDigit() }.font(.callout).padding(.vertical, 2)
                    }
                }
            }
        }.padding(20).frame(width: 760, height: 560)
    }
}

struct RecommendationsView: View {
    @EnvironmentObject var store: Store
    @State private var category = "All"
    @State private var severity = "All"
    @State private var kind = "All"
    @State private var search = ""
    var body: some View {
        let all = store.allRecs
        let items = all.filter { (category == "All" || $0.category == category) && (severity == "All" || $0.severity == severity) &&
            (kind == "All" || $0.kind == kind) && (search.isEmpty || "\($0.title) \($0.resource)".localizedCaseInsensitiveContains(search)) }
        let savings = all.filter { $0.kind == "cost" }.compactMap(\.monthlySavings).reduce(0, +)
        let hours = store.kube.map { History.shared.maxWindowHours(ctx: $0.context.name) } ?? 0
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4)) {
                    Kpi(title: "Recommendations", value: "\(all.count)", sub: Dictionary(grouping: all, by: \.category).map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: " · "))
                    Kpi(title: "Potential savings", value: Fmt.usd(savings) + "/mo", sub: "overlapping items are not additive", prov: .estimate, tint: .green)
                    Kpi(title: "High / medium", value: "\(all.filter { $0.severity == "high" }.count) / \(all.filter { $0.severity == "medium" }.count)")
                    Kpi(title: "Usage history", value: String(format: "%.1fh", hours), sub: "confidence: <6h low · 6–72h medium · ≥72h high", prov: .history)
                }
                HStack {
                    Picker("Category", selection: $category) { ForEach(["All", "Kubernetes", "AWS", "Azure", "GCP"], id: \.self) { Text($0) } }.frame(width: 200)
                    Picker("Severity", selection: $severity) { ForEach(["All", "high", "medium", "low", "info"], id: \.self) { Text($0) } }.frame(width: 180)
                    Picker("Kind", selection: $kind) { ForEach(["All", "cost", "reliability"], id: \.self) { Text($0) } }.frame(width: 180)
                    TextField("Search", text: $search).textFieldStyle(.roundedBorder).frame(width: 220)
                    Spacer()
                    Text("\(items.count) shown").foregroundStyle(.secondary)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 480), spacing: 12)], spacing: 12) { ForEach(items) { RecCard(r: $0) } }
                Text("MyWork only recommends – nothing is ever changed automatically.").font(.caption).foregroundStyle(.secondary)
            }.padding(20)
        }.navigationTitle("Recommendations")
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        Form {
            Section("Refresh") {
                Picker("Kubernetes refresh", selection: $store.k8sInterval) { ForEach([30.0, 60, 120, 300], id: \.self) { Text("\(Int($0))s").tag($0) } }
                Picker("Cloud inventory refresh", selection: $store.cloudInterval) { ForEach([300.0, 900, 1800, 3600], id: \.self) { Text("\(Int($0 / 60)) min").tag($0) } }
                Stepper("History retention: \(store.retentionDays) days", value: $store.retentionDays, in: 1...60)
                Text("Billing data is cached for 12 hours (AWS Cost Explorer charges $0.01 per request).").font(.caption).foregroundStyle(.secondary)
            }
            Section("Local tools (your machine's access)") {
                ForEach(store.tools, id: \.0.rawValue) { t in
                    LabeledContent(t.0.rawValue) { Text(t.1 ?? "not found").foregroundStyle(t.1 == nil ? .orange : .secondary).font(.caption.monospaced()) }
                }
            }
            Section("Security") {
                Label("Read-only: every command passes a strict allowlist (get / list / describe / show). Mutating or secret-reading commands are blocked in code.", systemImage: "lock.shield")
                Label("Local only: no server, no network port. Data goes only to your cloud providers' APIs.", systemImage: "desktopcomputer")
                Label("No credentials stored. Uses ~/.kube, ~/.aws, az and gcloud logins at call time.", systemImage: "key.slash")
                LabeledContent("Data folder") { Text(DiskCache.shared.dir.path).font(.caption.monospaced()).textSelection(.enabled) }
            }
        }.formStyle(.grouped).navigationTitle("Settings")
    }
}
