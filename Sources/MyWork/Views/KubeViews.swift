import Charts
import SwiftUI

// MARK: - Overview

struct OverviewView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let s = store.kube { cluster(s) }
                else if let e = store.kubeError { Notice(title: "Kubernetes unavailable", text: e) }
                else { EmptyState(title: "Collecting cluster data…", loading: true).frame(height: 160) }
                clouds
                Text("Top recommendations").font(.title3.weight(.semibold))
                if store.allRecs.isEmpty { Text("No recommendations yet.").foregroundStyle(.secondary) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 460), spacing: 12)], spacing: 12) {
                    ForEach(Array(store.allRecs.prefix(6))) { RecCard(r: $0) }
                }
            }.padding(20)
        }
    }

    func cluster(_ s: KubeSnapshot) -> some View {
        let n = s.nodes, p = s.pods
        let cpuA = n.reduce(0) { $0 + $1.cpuAlloc }, memA = n.reduce(0) { $0 + $1.memAlloc }
        let known = !n.isEmpty && n.allSatisfy { $0.cpuUse != nil }
        let cpuU = known ? n.reduce(0) { $0 + ($1.cpuUse ?? 0) } : nil, memU = known ? n.reduce(0) { $0 + ($1.memUse ?? 0) } : nil
        let cpuR = n.reduce(0) { $0 + $1.cpuReq }, memR = n.reduce(0) { $0 + $1.memReq }
        let t = s.totals
        let breakdown: [(String, Double)] = [("Workloads", t.workloads), ("DaemonSets", t.daemonsets), ("System reserved", t.reserved), ("Idle capacity", t.idle),
                                             ("Persistent volumes", t.pv), ("Control plane", t.controlPlane)].filter { $0.1 > 0 }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(s.context.clusterName).font(.title2.weight(.semibold))
                Badge(text: s.context.cloud.rawValue, color: .teal)
                Text("\(s.context.name) · \(s.version ?? "") · \(s.context.region ?? "")").foregroundStyle(.secondary)
            }
            if let w = s.metricsWarning { Notice(title: "Metrics source", text: w, color: s.metricsSource == nil ? .orange : .blue) }
            ForEach(s.errors, id: \.self) { Notice(title: "Partial data", text: $0) }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 6), spacing: 10) {
                Kpi(title: "Nodes", value: "\(n.count)", sub: "\(n.filter(\.ready).count) ready · \(n.filter { !$0.ready }.count) not ready")
                Kpi(title: "Pods running", value: "\(p.filter { $0.phase == "Running" }.count)", sub: "\(p.filter { $0.phase == "Pending" }.count) pending · \(p.filter { $0.phase == "Failed" }.count) failed")
                Kpi(title: "Namespaces", value: "\(s.namespaces.count)", sub: "\(p.reduce(0) { $0 + $1.restarts }) restarts")
                Kpi(title: "CPU used", value: Fmt.pct(cpuU.map { 100 * $0 / max(cpuA, 1) }), sub: "\(Fmt.cpu(cpuU)) of \(Fmt.cpu(cpuA)) · req \(Fmt.pct(100 * cpuR / max(cpuA, 1)))", prov: .live)
                Kpi(title: "Memory used", value: Fmt.pct(memU.map { 100 * $0 / max(memA, 1) }), sub: "\(Fmt.mem(memU)) of \(Fmt.mem(memA)) · req \(Fmt.pct(100 * memR / max(memA, 1)))", prov: .live)
                Kpi(title: "Cluster / month", value: Fmt.usd(t.monthly), sub: "\(Fmt.usd(t.hourly, 3))/h · \(Fmt.usd(t.hourly * 24))/day", prov: .estimate)
            }
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading) {
                    HStack { Text("Cluster cost breakdown").font(.headline); Prov(p: .estimate) }
                    Chart(breakdown, id: \.0) { item in
                        SectorMark(angle: .value("Cost", item.1 * HoursPerMonth), innerRadius: .ratio(0.6), angularInset: 1.5)
                            .foregroundStyle(by: .value("Part", item.0))
                    }.frame(height: 200)
                    ForEach(breakdown, id: \.0) { b in HStack { Text(b.0).foregroundStyle(.secondary); Spacer(); Text(Fmt.usd(b.1 * HoursPerMonth) + "/mo").monospacedDigit() }.font(.caption) }
                }.padding(12).background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading) {
                    HStack { Text("Top namespaces").font(.headline); Prov(p: .estimate) }
                    Chart(Array(s.namespaceCost.prefix(8)), id: \.ns) { r in
                        BarMark(x: .value("$/mo", r.monthly), y: .value("Namespace", r.ns)).foregroundStyle(.green.gradient)
                    }.frame(height: 240)
                }.padding(12).background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 8) {
                    Text("Node groups").font(.headline)
                    ForEach(s.nodegroups) { g in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack { Text(Fmt.shortGroup(g.name)).font(.callout.weight(.medium)); ForEach(g.capacityTypes.sorted(), id: \.self) { CapBadge(t: $0) }; Spacer(); Text(Fmt.usd(g.monthly) + "/mo").monospacedDigit() }
                            Text("\(g.nodes.count) × \(g.instanceTypes.sorted().joined(separator: ", "))").font(.caption).foregroundStyle(.secondary)
                            UtilBar(value: g.cpuUtil, secondary: g.cpuReqPct, width: 180)
                        }
                        Divider()
                    }
                    Kpi(title: "Idle capacity cost", value: Fmt.usd(t.idle * HoursPerMonth) + "/mo", sub: "\(Fmt.pct(t.compute > 0 ? 100 * t.idle / t.compute : nil)) of node spend unallocated", prov: .estimate, tint: .orange)
                }.padding(12).frame(maxWidth: 360).background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    var clouds: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
            ForEach([Cloud.aws, .azure, .gcp]) { c in
                let snap = store.clouds[c]
                VStack(alignment: .leading, spacing: 6) {
                    HStack { Label(c.rawValue, systemImage: c.symbol).font(.headline); Spacer(); if store.cloudLoading.contains(c) { ProgressView().controlSize(.small) } }
                    if let snap {
                        Text(snap.account.name).font(.caption).foregroundStyle(.secondary)
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading) { Text(Fmt.usd(snap.estimatedMonthly)).font(.title2.weight(.semibold)); HStack { Text("est. / month").font(.caption2); Prov(p: .estimate) } }
                            Spacer()
                            VStack(alignment: .trailing) {
                                Text(snap.billing.available ? Fmt.usd(snap.billing.monthToDate) : "—").font(.title2.weight(.semibold))
                                HStack { Text("month to date").font(.caption2); Prov(p: .actual) }
                            }
                        }
                        Text("\(snap.resources.count) resources · \(store.cloudRecs[c]?.count ?? 0) recommendations").font(.caption).foregroundStyle(.secondary)
                    } else if let e = store.cloudError[c] {
                        Text(e).font(.caption).foregroundStyle(.orange).lineLimit(3)
                    } else { Text("Loading…").font(.caption).foregroundStyle(.secondary) }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}

// MARK: - Nodes

struct NodesView: View {
    @EnvironmentObject var store: Store
    @State private var selection: KNode.ID?
    @State private var order = [KeyPathComparator(\KNode.sCost, order: .reverse)]
    @State private var search = ""

    var body: some View {
        Group {
            if let s = store.kube {
                let rows = s.nodes.filter { search.isEmpty || "\($0.name) \($0.instanceType ?? "") \($0.nodegroup ?? "")".localizedCaseInsensitiveContains(search) }.sorted(using: order)
                Table(rows, selection: $selection, sortOrder: $order) {
                    TableColumn("Node", value: \.name) { n in
                        VStack(alignment: .leading) { Text(n.name).font(.callout.monospaced()); Text("\(n.instanceID ?? "—") · \(Fmt.age(n.created))").font(.caption2).foregroundStyle(.secondary) }
                    }.width(min: 200, ideal: 260)
                    TableColumn("Status") { n in HStack(spacing: 3) { Badge(text: n.ready ? "Ready" : "NotReady", color: n.ready ? .green : .red); if !n.taints.isEmpty { Badge(text: "\(n.taints.count) taint") } } }.width(110)
                    TableColumn("Type") { n in VStack(alignment: .leading) { Text(n.instanceType ?? "—"); Text(n.zone ?? "").font(.caption2).foregroundStyle(.secondary) } }.width(120)
                    TableColumn("Group") { n in Text(Fmt.shortGroup(n.nodegroup)) }.width(110)
                    TableColumn("Capacity") { n in CapBadge(t: n.capacityType) }.width(80)
                    TableColumn("CPU used (req)", value: \.sCPU) { n in VStack(alignment: .leading, spacing: 2) { UtilBar(value: n.cpuUtil, secondary: n.cpuReqPct); Text("\(Fmt.cpu(n.cpuUse)) · req \(Fmt.cpu(n.cpuReq)) / \(Fmt.cpu(n.cpuAlloc))").font(.caption2).foregroundStyle(.secondary) } }.width(170)
                    TableColumn("Memory used (req)", value: \.sMem) { n in VStack(alignment: .leading, spacing: 2) { UtilBar(value: n.memUtil, secondary: n.memReqPct); Text("\(Fmt.mem(n.memUse)) · req \(Fmt.mem(n.memReq))").font(.caption2).foregroundStyle(.secondary) } }.width(170)
                    TableColumn("Pods") { n in Text("\(n.podCount)/\(n.podsCap)").monospacedDigit() }.width(60)
                    TableColumn("$/month", value: \.sCost) { n in VStack(alignment: .trailing) { Text(Fmt.usd(n.cost?.monthly)).monospacedDigit(); Text("idle \(Fmt.usd(n.cost.map { $0.idle * HoursPerMonth }))").font(.caption2).foregroundStyle(.orange) } }.width(90)
                }
                .searchable(text: $search)
                .inspector(isPresented: Binding(get: { selection != nil }, set: { if !$0 { selection = nil } })) {
                    if let n = s.nodes.first(where: { $0.id == selection }) { NodeDetail(node: n, snap: s).inspectorColumnWidth(min: 420, ideal: 520, max: 800) }
                }
            } else { EmptyState(title: store.kubeError == nil ? "Loading nodes…" : "Kubernetes unavailable", text: store.kubeError ?? "", loading: store.kubeError == nil) }
        }.navigationTitle("Nodes")
    }
}

struct NodeDetail: View {
    let node: KNode
    let snap: KubeSnapshot
    var body: some View {
        let n = node
        let hist = History.shared.nodeSeries(ctx: snap.context.name, node: n.name)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(n.name).font(.title3.weight(.semibold)).textSelection(.enabled)
                    HStack { Text("\(n.instanceType ?? "—") · \(n.zone ?? "—")").foregroundStyle(.secondary); CapBadge(t: n.capacityType); Badge(text: n.cloud.rawValue, color: .teal) }
                }
                Section2(title: "Resources", prov: .live) {
                    KVList(items: [KV("CPU used / requested", "\(Fmt.cpu(n.cpuUse)) / \(Fmt.cpu(n.cpuReq)) (\(Fmt.pct(n.cpuReqPct)))"),
                                   KV("CPU allocatable / capacity", "\(Fmt.cpu(n.cpuAlloc)) / \(Fmt.cpu(n.cpuCap))"),
                                   KV("Memory used / requested", "\(Fmt.mem(n.memUse)) / \(Fmt.mem(n.memReq)) (\(Fmt.pct(n.memReqPct)))"),
                                   KV("Memory allocatable / capacity", "\(Fmt.mem(n.memAlloc)) / \(Fmt.mem(n.memCap))"),
                                   KV("Limits (CPU / mem)", "\(Fmt.cpu(n.cpuLim)) / \(Fmt.mem(n.memLim))"),
                                   KV("Pods", "\(n.podCount) / \(n.podsCap)"), KV("Node group", n.nodegroup ?? "—"),
                                   KV("Instance", n.instanceID ?? "—"), KV("Kubelet", n.kubelet ?? "—"), KV("Arch", n.arch ?? "—")])
                }
                Section2(title: "Price & allocation", prov: .estimate) {
                    KVList(items: [KV("Hourly", Fmt.usd(n.price?.hourly, 4)), KV("Monthly", Fmt.usd(n.cost?.monthly)),
                                   KV("On-Demand list", Fmt.usd(n.price?.onDemand, 4)), KV("Spot", Fmt.usd(n.price?.spot, 4)),
                                   KV("$/vCPU-hour · $/GiB-hour", "\(Fmt.usd(n.cost?.perVCPU, 4)) · \(Fmt.usd(n.cost?.perGiB, 4))"),
                                   KV("Method", n.price?.method ?? "—"), KV("Source", n.price?.source ?? "—"), KV("Confidence", n.price?.confidence ?? "—")])
                    if let c = n.cost {
                        let parts = [("Workloads", c.workloads, Color.green), ("DaemonSets", c.daemonsets, .blue), ("System reserved", c.reserved, .purple), ("Idle", c.idle, .gray)]
                        GeometryReader { g in
                            HStack(spacing: 0) { ForEach(parts, id: \.0) { p in Rectangle().fill(p.2).frame(width: g.size.width * p.1 / max(c.hourly, 0.0001)) } }
                        }.frame(height: 10).clipShape(Capsule())
                        ForEach(parts, id: \.0) { p in HStack { Circle().fill(p.2).frame(width: 8); Text(p.0).foregroundStyle(.secondary); Spacer(); Text("\(Fmt.usd(p.1 * HoursPerMonth))/mo · \(Fmt.pct(100 * p.1 / c.hourly))") }.font(.caption) }
                    }
                }
                Section2(title: "History", prov: .history) {
                    if hist.count < 2 { Text("History builds while MyWork runs (one sample every 5 minutes).").font(.caption).foregroundStyle(.secondary) }
                    else {
                        Chart(hist, id: \.0) { h in LineMark(x: .value("Time", h.0), y: .value("CPU m", h.1)).foregroundStyle(.green) }.frame(height: 120)
                        Chart(hist, id: \.0) { h in LineMark(x: .value("Time", h.0), y: .value("Mem GiB", h.2 / GiB)).foregroundStyle(.blue) }.frame(height: 120)
                    }
                }
                Section2(title: "Pods on this node") {
                    ForEach(snap.pods.filter { $0.node == n.name && $0.active }.sorted { ($0.monthly ?? 0) > ($1.monthly ?? 0) }) { p in
                        HStack { Text("\(p.namespace)/\(p.name)").font(.caption.monospaced()).lineLimit(1); Spacer()
                            Text("\(Fmt.cpu(p.cpuUse)) · \(Fmt.mem(p.memUse)) · \(Fmt.usd(p.monthly))").font(.caption).foregroundStyle(.secondary) }
                    }
                }
                Section2(title: "Conditions, taints, labels") {
                    FlowKVs(items: n.conditions + n.taints.map { KV("taint", $0) } + n.labels.sorted { $0.key < $1.key }.map { KV($0.key, $0.value) })
                }
            }.padding(16)
        }
    }
}

// MARK: - Workloads & pods

struct WorkloadsView: View {
    @EnvironmentObject var store: Store
    @State private var tab = "Pods"
    @State private var ns = ""
    @State private var search = ""
    @State private var podSel: KPod.ID?
    @State private var podOrder = [KeyPathComparator(\KPod.sCost, order: .reverse)]
    @State private var wlOrder = [KeyPathComparator(\KWorkload.sCost, order: .reverse)]
    let tabs = ["Pods", "Deployment", "StatefulSet", "DaemonSet", "Job", "CronJob", "ReplicaSet", "Namespaces"]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $tab) { ForEach(tabs, id: \.self) { Text($0 == "Pods" || $0 == "Namespaces" ? $0 : $0 + "s").tag($0) } }.pickerStyle(.segmented).frame(maxWidth: 760)
                Spacer()
                Picker("Namespace", selection: $ns) { Text("All namespaces").tag(""); ForEach(store.kube?.namespaces ?? [], id: \.self) { Text($0).tag($0) } }.frame(width: 240)
            }.padding(10)
            if let s = store.kube {
                switch tab {
                case "Pods": pods(s)
                case "Namespaces": namespaces(s)
                default: workloads(s)
                }
            } else { EmptyState(title: "Loading…", text: store.kubeError ?? "", loading: store.kubeError == nil) }
        }
        .searchable(text: $search)
        .navigationTitle("Pods & Workloads")
    }

    func pods(_ s: KubeSnapshot) -> some View {
        let rows = s.pods.filter { (ns.isEmpty || $0.namespace == ns) && (search.isEmpty || "\($0.namespace) \($0.name) \($0.workloadName) \($0.node ?? "")".localizedCaseInsensitiveContains(search)) }.sorted(using: podOrder)
        return Table(rows, selection: $podSel, sortOrder: $podOrder) {
            TableColumn("Pod", value: \.name) { p in VStack(alignment: .leading) { Text(p.name).font(.callout.monospaced()).lineLimit(1); Text("\(p.namespace) · \(p.workload)").font(.caption2).foregroundStyle(.secondary).lineLimit(1) } }.width(min: 220, ideal: 320)
            TableColumn("Status", value: \.status) { p in Badge(text: p.status, color: p.status == "Running" || p.status == "Succeeded" || p.status == "Completed" ? .green : p.phase == "Pending" ? .orange : .red) }.width(110)
            TableColumn("Node") { p in Text(p.node ?? "—").font(.caption).lineLimit(1) }.width(150)
            TableColumn("CPU used / req / lim", value: \.sCPU) { p in VStack(alignment: .leading, spacing: 2) { UtilBar(value: p.cpuUse.flatMap { p.cpuReq > 0 ? 100 * $0 / p.cpuReq : nil }); Text("\(Fmt.cpu(p.cpuUse)) / \(Fmt.cpu(p.cpuReq)) / \(Fmt.cpu(p.cpuLim))").font(.caption2).foregroundStyle(.secondary) } }.width(170)
            TableColumn("Mem used / req / lim", value: \.sMem) { p in VStack(alignment: .leading, spacing: 2) { UtilBar(value: p.memUse.flatMap { p.memReq > 0 ? 100 * $0 / p.memReq : nil }); Text("\(Fmt.mem(p.memUse)) / \(Fmt.mem(p.memReq)) / \(Fmt.mem(p.memLim))").font(.caption2).foregroundStyle(.secondary) } }.width(190)
            TableColumn("Restarts") { p in Text("\(p.restarts)").foregroundStyle(p.restarts >= 5 ? .red : .primary) }.width(60)
            TableColumn("QoS") { p in Text(p.qos).font(.caption) }.width(80)
            TableColumn("Age", value: \.sAge) { p in Text(Fmt.age(p.created)) }.width(50)
            TableColumn("$/month", value: \.sCost) { p in Text(Fmt.usd(p.monthly)).monospacedDigit() }.width(80)
        }
        .inspector(isPresented: Binding(get: { podSel != nil }, set: { if !$0 { podSel = nil } })) {
            if let p = s.pods.first(where: { $0.id == podSel }) { PodDetail(pod: p, snap: s).inspectorColumnWidth(min: 460, ideal: 560, max: 900) }
        }
    }

    func workloads(_ s: KubeSnapshot) -> some View {
        let rows = s.workloads.filter { $0.kind == tab && (ns.isEmpty || $0.namespace == ns) && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)) }.sorted(using: wlOrder)
        return Table(rows, sortOrder: $wlOrder) {
            TableColumn("Name", value: \.name) { w in VStack(alignment: .leading) { Text(w.name).font(.callout.monospaced()); Text(w.namespace).font(.caption2).foregroundStyle(.secondary) } }.width(min: 220, ideal: 320)
            TableColumn("Ready / desired") { w in Text("\(w.ready) / \(w.desired.map(String.init) ?? "—")").foregroundStyle(w.desired != nil && w.ready < (w.desired ?? 0) ? .orange : .primary) }.width(100)
            TableColumn("Info") { w in Text(w.info).font(.caption).foregroundStyle(.secondary) }.width(min: 120, ideal: 220)
            TableColumn("Requests / pod") { w in Text("\(Fmt.cpu(w.containers.reduce(0) { $0 + ($1.cpuReq ?? 0) })) · \(Fmt.mem(w.containers.reduce(0) { $0 + ($1.memReq ?? 0) }))").font(.caption) }.width(150)
            TableColumn("Live usage") { w in Text(w.pods > 0 ? "\(Fmt.cpu(w.cpuUse)) · \(Fmt.mem(w.memUse))" : "—").font(.caption) }.width(140)
            TableColumn("$/month", value: \.sCost) { w in Text(Fmt.usd(w.monthly)).monospacedDigit() }.width(80)
        }
    }

    func namespaces(_ s: KubeSnapshot) -> some View {
        List(s.namespaceCost.filter { search.isEmpty || $0.ns.localizedCaseInsensitiveContains(search) }, id: \.ns) { r in
            HStack {
                Text(r.ns).font(.callout.monospaced()).frame(width: 220, alignment: .leading)
                Text("\(r.pods) pods").frame(width: 80, alignment: .leading).foregroundStyle(.secondary)
                Text("req \(Fmt.cpu(r.cpuReq)) · \(Fmt.mem(r.memReq))").frame(width: 200, alignment: .leading)
                Text("used \(Fmt.cpu(r.cpuUse)) · \(Fmt.mem(r.memUse))").frame(width: 200, alignment: .leading)
                Spacer()
                Text(Fmt.usd(r.monthly) + "/mo").monospacedDigit()
            }.font(.callout)
        }
    }
}

struct PodDetail: View {
    let pod: KPod
    let snap: KubeSnapshot
    @State private var events: [KV] = []
    var body: some View {
        let p = pod
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(p.name).font(.title3.weight(.semibold)).textSelection(.enabled)
                    HStack { Text(p.namespace).foregroundStyle(.secondary); Badge(text: p.status, color: p.phase == "Running" ? .green : .orange); Text("QoS \(p.qos)").font(.caption) }
                }
                KVList(items: [KV("Workload", p.workload), KV("Node", p.node ?? "—"), KV("Age", Fmt.age(p.created)), KV("Restarts", "\(p.restarts)"),
                               KV("Cost / hour", Fmt.usd(p.hourly.map { $0 + p.storageHourly }, 4)), KV("Cost / month (estimate)", Fmt.usd(p.monthly)),
                               KV("PVCs", p.pvcs.isEmpty ? "—" : p.pvcs.joined(separator: ", "))])
                ForEach(p.containers) { c in container(c) }
                Section2(title: "Events") {
                    if events.isEmpty { Text("No recent events (kept ~1h by Kubernetes).").font(.caption).foregroundStyle(.secondary) }
                    FlowKVs(items: events)
                }
            }.padding(16)
        }
        .task(id: p.id) {
            let ctx = snap.context.name, ns = p.namespace, name = p.name
            events = await Task.detached { Kube.events(context: ctx, namespace: ns, pod: name) }.value
        }
    }

    func container(_ c: KContainer) -> some View {
        let stat = History.shared.stat(ctx: snap.context.name, ns: pod.namespace, workload: pod.workload, container: c.name)
        let series = History.shared.containerSeries(ctx: snap.context.name, ns: pod.namespace, pod: pod.name, container: c.name)
        let cpuRef = (stat.map { $0.samples >= 6 } ?? false) ? stat!.cpuP95 : c.cpuUse
        let memRef = (stat.map { $0.samples >= 6 } ?? false) ? stat!.memMax : c.memUse
        let sugCPU = cpuRef.map { max(10, ($0 * 1.3 / 5).rounded(.up) * 5) }
        let sugMem = memRef.map { max(32 * MiB, ($0 * 1.3 / (16 * MiB)).rounded(.up) * 16 * MiB) }
        let sugLim = memRef.map { max(sugMem ?? 0, ($0 * 1.5 / (16 * MiB)).rounded(.up) * 16 * MiB) }
        return Section2(title: "Container \(c.name)", prov: .live) {
            Text(c.image).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow { Text(""); Text("Request").bold(); Text("Limit").bold(); Text("Live").bold(); Text("Use/Req").bold(); Text("Suggested").bold().foregroundStyle(.green) }.font(.caption)
                GridRow { Text("CPU"); Text(Fmt.cpu(c.cpuReq)); Text(Fmt.cpu(c.cpuLim)); Text(Fmt.cpu(c.cpuUse)); UtilBar(value: c.cpuReq.flatMap { r in c.cpuUse.map { 100 * $0 / r } }, width: 50); Text(Fmt.cpu(sugCPU)).foregroundStyle(.green) }.font(.callout)
                GridRow { Text("Memory"); Text(Fmt.mem(c.memReq)); Text(Fmt.mem(c.memLim)); Text(Fmt.mem(c.memUse)); UtilBar(value: c.memReq.flatMap { r in c.memUse.map { 100 * $0 / r } }, width: 50); Text("\(Fmt.mem(sugMem)) (lim \(Fmt.mem(sugLim)))").foregroundStyle(.green) }.font(.callout)
            }
            Text(stat.map { String(format: "Suggestion basis: p95 CPU / peak memory over %.1fh (%d samples) · confidence %@", $0.windowH, $0.samples, Advisor.conf($0.windowH)) }
                 ?? "Suggestion basis: single live sample (low confidence). CPU limit intentionally not suggested; memory limit = peak × 1.5.")
                .font(.caption).foregroundStyle(.secondary)
            KVList(items: [KV("State", c.state), KV("Restarts", "\(c.restarts)"), KV("Last termination", c.lastTermination ?? "—"),
                           KV("Allocated cost / month", Fmt.usd(c.hourly.map { $0 * HoursPerMonth }))])
            if series.count >= 2 {
                HStack { Text("History").font(.caption.weight(.semibold)); Prov(p: .history) }
                Chart(series, id: \.0) { h in
                    LineMark(x: .value("Time", h.0), y: .value("CPU m", h.1)).foregroundStyle(.green)
                    if let r = c.cpuReq { RuleMark(y: .value("request", r)).foregroundStyle(.orange).lineStyle(StrokeStyle(dash: [4])) }
                }.frame(height: 100)
                Chart(series, id: \.0) { h in
                    LineMark(x: .value("Time", h.0), y: .value("Mem MiB", h.2 / MiB)).foregroundStyle(.blue)
                    if let r = c.memReq { RuleMark(y: .value("request", r / MiB)).foregroundStyle(.orange).lineStyle(StrokeStyle(dash: [4])) }
                }.frame(height: 100)
            }
        }
    }
}

// MARK: - Node groups

struct NodeGroupsView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let s = store.kube {
                    Text("Discovered from node labels (EKS, AKS, GKE, Karpenter). Set each group's purpose and minimum capacity – recommendations respect your minimum.").foregroundStyle(.secondary)
                    ForEach(s.nodegroups) { g in group(g, s) }
                } else { EmptyState(title: "Loading…", loading: true) }
            }.padding(20)
        }.navigationTitle("Node Groups")
    }

    func group(_ g: NodeGroup, _ s: KubeSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(Fmt.shortGroup(g.name)).font(.title3.weight(.semibold))
                ForEach(g.capacityTypes.sorted(), id: \.self) { CapBadge(t: $0) }
                if let p = store.groupPurpose[g.name], !p.isEmpty { Badge(text: p, color: .teal) }
                Spacer()
                Text(Fmt.usd(g.monthly) + "/mo").font(.title3.monospacedDigit()); Prov(p: .estimate)
            }
            HStack(alignment: .top, spacing: 24) {
                KVList(items: [KV("Nodes", "\(g.nodes.count) × \(g.instanceTypes.sorted().joined(separator: ", "))"), KV("Pods", "\(g.pods)"),
                               KV("Min nodes to fit requests (80%)", g.minNodesByRequests.map(String.init) ?? "—"),
                               KV("Idle capacity", Fmt.usd(g.idleHourly * HoursPerMonth) + "/mo"),
                               KV("Spot savings vs On-Demand", g.capacityTypes.contains("Spot") ? Fmt.usd(g.spotSavingsMonthly) + "/mo" : "—")]).frame(maxWidth: 420)
                VStack(alignment: .leading, spacing: 6) {
                    Text("CPU used (requested)").font(.caption).foregroundStyle(.secondary); UtilBar(value: g.cpuUtil, secondary: g.cpuReqPct, width: 220)
                    Text("Memory used (requested)").font(.caption).foregroundStyle(.secondary); UtilBar(value: g.memUtil, secondary: g.memReqPct, width: 220)
                }
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Purpose (e.g. Workflow Spot, System, RAG, Fallback)", text: Binding(get: { store.groupPurpose[g.name] ?? "" }, set: { store.groupPurpose[g.name] = $0 }))
                    Stepper("Minimum capacity: \(store.minCapacity[g.name] ?? 0)", value: Binding(get: { store.minCapacity[g.name] ?? 0 }, set: { store.minCapacity[g.name] = $0 }), in: 0...100)
                }.frame(maxWidth: 340)
            }
            if g.capacityTypes.contains("Spot") {
                Notice(title: "Spot interruptions", text: "Spot capacity can be reclaimed with ~2 minutes notice. Diversify across 3–5 similar instance sizes and zones" +
                       (g.instanceTypes.count <= 1 ? " – this group uses a single type." : "."), color: .blue)
            }
            ForEach(store.kubeRecs.filter { $0.resource == "NodeGroup \(Fmt.shortGroup(g.name))" }) { RecCard(r: $0) }
        }.padding(14).background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Costs

struct CostsView: View {
    @EnvironmentObject var store: Store
    @State private var tab = "Namespaces"
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Notice(title: "How costs are calculated", text: "Node price = On-Demand list price (Spot nodes: current Spot price) from AWS Price List, Azure Retail Prices or GCP Billing Catalog. It is split into $/vCPU-h and $/GiB-h (OpenCost CPU:RAM weight). Each container is charged max(request, live usage). The rest of each node is system-reserved or idle. PVC disks are priced by size and storage class. All values are estimates – not invoice lines; reservations/savings plans/committed-use discounts are not applied.", color: .blue)
                if let s = store.kube {
                    let t = s.totals
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4)) {
                        Kpi(title: "Node compute", value: Fmt.usd(t.compute * HoursPerMonth), sub: "per month", prov: .estimate)
                        Kpi(title: "Idle / unallocated", value: Fmt.usd(t.idle * HoursPerMonth), sub: "per month", prov: .estimate, tint: .orange)
                        Kpi(title: "Persistent volumes", value: Fmt.usd(t.pv * HoursPerMonth), sub: "per month", prov: .estimate)
                        Kpi(title: "Cluster total", value: Fmt.usd(t.monthly), sub: t.unpriced > 0 ? "\(t.unpriced) node(s) unpriced" : "incl. control plane", prov: .estimate)
                    }
                    Picker("", selection: $tab) { ForEach(["Namespaces", "Workloads", "Containers", "Volumes"], id: \.self) { Text($0) } }.pickerStyle(.segmented).frame(maxWidth: 480)
                    VStack(alignment: .leading, spacing: 4) {
                        switch tab {
                        case "Namespaces": ForEach(s.namespaceCost, id: \.ns) { line($0.ns, "\($0.pods) pods · req \(Fmt.cpu($0.cpuReq)) / \(Fmt.mem($0.memReq))", $0.monthly) }
                        case "Workloads": ForEach(s.workloads.filter { $0.monthly != nil }.sorted { $0.sCost > $1.sCost }) { line("\($0.kind) \($0.namespace)/\($0.name)", "\($0.pods) pods", $0.monthly ?? 0) }
                        case "Containers":
                            let rows = s.pods.filter(\.active).flatMap { p in p.containers.map { (p, $0) } }.sorted { ($0.1.hourly ?? 0) > ($1.1.hourly ?? 0) }.prefix(300)
                            ForEach(Array(rows), id: \.1.id.hashValue) { r in line("\(r.0.namespace)/\(r.0.name) · \(r.1.name)", "alloc \(Fmt.cpu(r.1.allocCPU)) · \(Fmt.mem(r.1.allocMem))", (r.1.hourly ?? 0) * HoursPerMonth) }
                        default: ForEach(s.pvcs.sorted { ($0.monthly ?? 0) > ($1.monthly ?? 0) }) { line("\($0.namespace)/\($0.name)", "\(Fmt.mem($0.size)) · \($0.storageClass ?? "") · \($0.volumeHandle ?? "")", $0.monthly ?? 0) }
                        }
                    }
                } else { EmptyState(title: "Loading…", loading: true) }
            }.padding(20)
        }.navigationTitle("Cost Allocation")
    }

    func line(_ name: String, _ sub: String, _ monthly: Double) -> some View {
        HStack {
            VStack(alignment: .leading) { Text(name).font(.callout.monospaced()).lineLimit(1); Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            Spacer()
            Text("\(Fmt.usd(monthly / HoursPerMonth, 4))/h").font(.caption).foregroundStyle(.secondary).frame(width: 90, alignment: .trailing)
            Text("\(Fmt.usd(monthly / 30.4))/day").font(.caption).foregroundStyle(.secondary).frame(width: 90, alignment: .trailing)
            Text("\(Fmt.usd(monthly))/mo").monospacedDigit().frame(width: 100, alignment: .trailing)
        }.padding(.vertical, 4).overlay(alignment: .bottom) { Divider() }
    }
}
