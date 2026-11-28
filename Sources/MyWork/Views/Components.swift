import SwiftUI

struct Badge: View {
    let text: String
    var color: Color = .secondary
    var body: some View {
        Text(text).font(.system(size: 10, weight: .semibold)).padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 4)).foregroundStyle(color)
    }
}

struct Prov: View {
    let p: Provenance
    var body: some View {
        let c: Color = switch p { case .live: .green; case .history: .blue; case .estimate: .orange; case .actual: .purple; case .projection, .list: .gray }
        Badge(text: p.rawValue, color: c).help(help)
    }
    var help: String {
        switch p {
        case .live: "Live metric (current sample)"
        case .history: "Samples stored by MyWork over time"
        case .estimate: "Estimated from public list/market prices and the allocation model – not an invoice amount"
        case .actual: "Billed amount reported by the cloud provider"
        case .projection: "Provider forecast"
        case .list: "Public list price"
        }
    }
}

struct SeverityBadge: View {
    let s: String
    var body: some View { Badge(text: s.uppercased(), color: s == "high" ? .red : s == "medium" ? .orange : s == "low" ? .blue : .gray) }
}

struct CapBadge: View {
    let t: String
    var body: some View { Badge(text: t, color: t == "Spot" ? .purple : t == "On-Demand" ? .blue : .gray) }
}

struct Kpi: View {
    let title: String
    let value: String
    var sub: String? = nil
    var prov: Provenance? = nil
    var tint: Color = .primary
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack { Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1); Spacer(); if let prov { Prov(p: prov) } }
            Text(value).font(.system(size: 24, weight: .semibold, design: .rounded)).foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.6)
            if let sub { Text(sub).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }
}

struct UtilBar: View {
    let value: Double?
    var secondary: Double? = nil
    var width: CGFloat = 80
    var body: some View {
        HStack(spacing: 6) {
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                if let s = secondary { Capsule().fill(Color.blue.opacity(0.35)).frame(width: width * min(1, max(0, s / 100))) }
                if let v = value { Capsule().fill(v > 85 ? Color.red : v > 65 ? .orange : .green).frame(width: width * min(1, max(0, v / 100))) }
            }.frame(width: width, height: 6)
            Text(Fmt.pct(value)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 36, alignment: .trailing)
        }
    }
}

struct KVList: View {
    let items: [KV]
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            ForEach(items) { kv in
                GridRow {
                    Text(kv.k).foregroundStyle(.secondary)
                    Text(kv.v).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.font(.callout)
                Divider().gridCellUnsizedAxes(.horizontal)
            }
        }
    }
}

struct Section2<Content: View>: View {
    let title: String
    var prov: Provenance? = nil
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary); if let prov { Prov(p: prov) } }
            content
        }
    }
}

struct Notice: View {
    let title: String
    let text: String
    var color: Color = .orange
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: color == .blue ? "info.circle" : "exclamationmark.triangle").foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(text).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(10).background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(color.opacity(0.25)))
    }
}

struct EmptyState: View {
    let title: String
    var text: String = ""
    var loading = false
    var body: some View {
        VStack(spacing: 8) {
            if loading { ProgressView() }
            Text(title).font(.headline)
            if !text.isEmpty { Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center).textSelection(.enabled) }
        }.frame(maxWidth: 520).padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct RecCard: View {
    @EnvironmentObject var work: WorkStore
    let r: Recommendation
    @State private var draft: WorkTask?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        SeverityBadge(s: r.severity)
                        Badge(text: r.category, color: .teal)
                        if r.kind == "reliability" { Badge(text: "RELIABILITY", color: .purple) }
                        Badge(text: "\(r.confidence) confidence", color: r.confidence == "high" ? .green : r.confidence == "medium" ? .orange : .gray)
                    }
                    Text(r.title).font(.headline)
                    Text(r.resource).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                if let s = r.monthlySavings {
                    VStack(alignment: .trailing) { Text(Fmt.usd(s) + "/mo").font(.title3.weight(.semibold)).foregroundStyle(.green); Prov(p: .estimate) }
                }
            }
            HStack(alignment: .top, spacing: 8) {
                box("CURRENT", r.current, .secondary)
                box("SUGGESTED", r.suggested, .green)
            }
            Text(r.reason).font(.callout)
            FlowKVs(items: r.evidence)
            HStack {
                Text("Risk: \(r.risk) · Availability: \(r.availability)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let u = URL(string: r.refURL), !r.refURL.isEmpty { Link(r.refTitle, destination: u).font(.caption) }
            }
            HStack {
                if let t = work.taskExists(forRec: r.id) {
                    Label("Tracked as task · \(t.status.label)", systemImage: "checkmark.circle").font(.caption).foregroundStyle(.green)
                    Button("Open task") { draft = t }.font(.caption)
                } else {
                    Button { draft = work.taskDraft(from: r) } label: { Label("Create task", systemImage: "plus.circle") }
                        .help("Create a task (link it to a project/goal and schedule it in your calendar)")
                }
                Spacer()
            }
        }
        .padding(12).background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
        .sheet(item: $draft) { TaskEditor(task: $0).environmentObject(work) }
    }
    func box(_ t: String, _ v: String, _ c: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) { Text(t).font(.caption2.weight(.semibold)).foregroundStyle(c); Text(v).font(.callout).textSelection(.enabled) }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading).background(c.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
    }
}

struct FlowKVs: View {
    let items: [KV]
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(items) { e in
                (Text(e.k + ": ").foregroundStyle(.secondary) + Text(e.v)).font(.caption).textSelection(.enabled)
            }
        }
    }
}
