import Foundation

/// Evidence-based recommendations. Recommend-only – MyWork never changes anything.
enum Advisor {
    static let refs: [String: (String, String)] = [
        "requests": ("Kubernetes: Resource management for pods and containers", "https://kubernetes.io/docs/concepts/configuration/manage-resources-containers/"),
        "debug": ("Kubernetes: Debug running pods", "https://kubernetes.io/docs/tasks/debug/debug-application/debug-running-pod/"),
        "eks": ("EKS best practices: Cost optimization", "https://docs.aws.amazon.com/eks/latest/best-practices/cost-opt.html"),
        "aks": ("AKS: Cost optimization best practices", "https://learn.microsoft.com/azure/aks/best-practices-cost"),
        "gke": ("GKE: Best practices for running cost-optimized apps", "https://cloud.google.com/architecture/best-practices-for-running-cost-effective-kubernetes-applications-on-gke"),
        "gp3": ("Amazon EBS gp3 volumes", "https://docs.aws.amazon.com/ebs/latest/userguide/general-purpose.html"),
        "unused": ("Well-Architected: Decommission unused resources", "https://docs.aws.amazon.com/wellarchitected/latest/cost-optimization-pillar/cost_decomissioning_resources_implement_process.html"),
        "azdisk": ("Azure: Find and delete unattached managed disks", "https://learn.microsoft.com/azure/virtual-machines/disks-find-unattached-portal"),
        "gcpidle": ("GCP: Idle resource recommender", "https://cloud.google.com/recommender/docs/recommenders"),
        "ip": ("Public IPv4 address pricing", "https://aws.amazon.com/vpc/pricing/"),
        "rightsize": ("Right-size compute", "https://docs.aws.amazon.com/cost-management/latest/userguide/ce-rightsizing.html"),
        "density": ("EKS: Increase pod density (prefix delegation)", "https://docs.aws.amazon.com/eks/latest/userguide/cni-increase-ip-addresses.html"),
        "spot": ("Run interruption-tolerant workloads on Spot", "https://docs.aws.amazon.com/eks/latest/best-practices/cost-opt-compute.html"),
    ]

    private static func rec(_ cloud: Cloud?, _ category: String, _ kind: String, _ title: String, _ resource: String, current: String, suggested: String,
                            reason: String, evidence: [KV], savings: Double?, risk: String, availability: String, confidence: String, ref: String) -> Recommendation {
        let r = refs[ref] ?? ("", "")
        return Recommendation(id: "\(category)|\(title)|\(resource)", cloud: cloud, category: category, kind: kind, title: title, resource: resource,
                              current: current, suggested: suggested, reason: reason, evidence: evidence, monthlySavings: savings.map { ($0 * 100).rounded() / 100 },
                              risk: risk, availability: availability, confidence: confidence, refTitle: r.0, refURL: r.1)
    }

    static func conf(_ windowH: Double?) -> String { guard let w = windowH else { return "low" }; return w >= 72 ? "high" : w >= 6 ? "medium" : "low" }

    static func kubernetes(_ s: KubeSnapshot, minCapacity: [String: Int]) -> [Recommendation] {
        var out: [Recommendation] = []
        let ctx = s.context.name
        let platformRef = s.context.cloud == .azure ? "aks" : s.context.cloud == .gcp ? "gke" : "eks"
        let nodes = Dictionary(uniqueKeysWithValues: s.nodes.map { ($0.name, $0) })
        var groups: [String: [(KPod, KContainer)]] = [:]
        for p in s.pods where p.active && p.phase == "Running" {
            for c in p.containers { groups["\(p.namespace)|\(p.workloadKind)|\(p.workloadName)|\(c.name)", default: []].append((p, c)) }
        }
        var missingReq: [String: [String]] = [:], missingLim: [String: [String]] = [:]
        for (key, members) in groups {
            let parts = key.components(separatedBy: "|")
            let (ns, wk, wn, cn) = (parts[0], parts[1], parts[2], parts[3])
            let c0 = members[0].1, replicas = members.count
            let res = "\(wk) \(ns)/\(wn) · \(cn)"
            if c0.cpuReq == nil || c0.memReq == nil { missingReq["\(wk) \(ns)/\(wn)", default: []].append(cn) }
            if c0.memLim == nil { missingLim["\(wk) \(ns)/\(wn)", default: []].append(cn) }
            if ["Job", "CronJob", "Pod", "Workflow"].contains(wk) { continue }
            let h = History.shared.stat(ctx: ctx, ns: ns, workload: "\(wk)/\(wn)", container: cn)
            let liveCPU = members.compactMap(\.1.cpuUse), liveMem = members.compactMap(\.1.memUse)
            let cpuRef: Double, memRef: Double, window: Double?, basis: String
            if let h, h.samples >= 6 {
                (cpuRef, memRef, window, basis) = (h.cpuP95, h.memMax, h.windowH, String(format: "p95 CPU / peak memory over %.1fh (%d samples)", h.windowH, h.samples))
            } else if let c = liveCPU.max() {
                (cpuRef, memRef, window, basis) = (c, liveMem.max() ?? 0, nil, "single live sample (low confidence until history builds)")
            } else { continue }
            let pc = members.compactMap { nodes[$0.0.node ?? ""]?.cost?.perVCPU }.max()
            let pm = members.compactMap { nodes[$0.0.node ?? ""]?.cost?.perGiB }.max()
            let cf = conf(window)
            let ev = [KV("Replicas", "\(replicas)"), KV("Basis", basis)]
            if let rq = c0.cpuReq, rq >= 50, cpuRef < 0.5 * rq {
                let sug = max(10, (cpuRef * 1.3 / 5).rounded(.up) * 5)
                let sav = pc.map { (rq - sug) / 1000 * $0 * HoursPerMonth * Double(replicas) }
                if sug < rq && (sav ?? 1) >= 1 {
                    out.append(rec(nil, "Kubernetes", "cost", "CPU request well above usage", res, current: "\(Fmt.cpu(rq)) × \(replicas)",
                                   suggested: "\(Fmt.cpu(sug)) (observed × 1.3)", reason: "Observed CPU \(Fmt.cpu(cpuRef)) is \(Int(100 * cpuRef / rq))% of the request; unused reservations keep extra nodes running.",
                                   evidence: ev + [KV("Request", Fmt.cpu(rq)), KV("Observed", Fmt.cpu(cpuRef))], savings: sav, risk: cf == "low" ? "medium" : "low",
                                   availability: "None expected with headroom; may add contention during spikes.", confidence: cf, ref: "requests"))
                }
            }
            if let rq = c0.memReq, rq >= 64 * MiB, memRef > 0, memRef < 0.5 * rq {
                let sug = max(32 * MiB, (memRef * 1.3 / (16 * MiB)).rounded(.up) * 16 * MiB)
                let sav = pm.map { (rq - sug) / GiB * $0 * HoursPerMonth * Double(replicas) }
                if sug < rq && (sav ?? 1) >= 1 {
                    out.append(rec(nil, "Kubernetes", "cost", "Memory request over-provisioned", res, current: "\(Fmt.mem(rq)) × \(replicas)",
                                   suggested: "\(Fmt.mem(sug)) (peak × 1.3)", reason: "Peak memory \(Fmt.mem(memRef)) is \(Int(100 * memRef / rq))% of the request.",
                                   evidence: ev + [KV("Request", Fmt.mem(rq)), KV("Peak", Fmt.mem(memRef)), KV("Limit", Fmt.mem(c0.memLim))], savings: sav,
                                   risk: cf == "high" ? "low" : "medium", availability: "Too-low requests raise eviction risk under memory pressure.", confidence: cf, ref: "requests"))
                }
            }
            if let rq = c0.memReq, memRef > 1.1 * rq {
                out.append(rec(nil, "Kubernetes", "reliability", "Memory usage exceeds request", res, current: Fmt.mem(rq), suggested: "≈ \(Fmt.mem(memRef * 1.2))",
                               reason: "Pods above their memory request are evicted first under node pressure.", evidence: ev + [KV("Observed", Fmt.mem(memRef))],
                               savings: nil, risk: "medium", availability: "Improves stability.", confidence: cf, ref: "requests"))
            }
        }
        for (w, cs) in missingReq {
            out.append(rec(nil, "Kubernetes", "reliability", "Containers without resource requests", w, current: cs.joined(separator: ", "),
                           suggested: "Set CPU and memory requests from observed usage (see pod detail)", reason: "Without requests scheduling is inaccurate and pods are first to be throttled/evicted.",
                           evidence: [KV("Containers", cs.joined(separator: ", "))], savings: nil, risk: "medium", availability: "Reduces noisy-neighbour risk.", confidence: "high", ref: "requests"))
        }
        for (w, cs) in missingLim {
            out.append(rec(nil, "Kubernetes", "reliability", "Containers without memory limits", w, current: cs.joined(separator: ", "),
                           suggested: "Set a memory limit (≈ peak × 1.3); CPU limits are optional", reason: "One container can exhaust node memory and evict neighbours.",
                           evidence: [KV("Containers", cs.joined(separator: ", "))], savings: nil, risk: "low", availability: "Better isolation.", confidence: "high", ref: "requests"))
        }
        var restarting: [String: [KPod]] = [:]
        for p in s.pods where p.active && p.restarts >= 5 { restarting["\(p.workloadKind) \(p.namespace)/\(p.workloadName)", default: []].append(p) }
        for (w, ps) in restarting {
            let reasons = Set(ps.flatMap(\.containers).compactMap(\.lastTermination).map { $0.components(separatedBy: " ").first ?? "" })
            let oom = reasons.contains("OOMKilled")
            out.append(rec(nil, "Kubernetes", "reliability", "Pods repeatedly restarting" + (oom ? " (OOMKilled)" : ""), w,
                           current: "\(ps.reduce(0) { $0 + $1.restarts }) restarts in \(ps.count) pod(s)",
                           suggested: oom ? "Raise the memory limit after confirming peak usage" : "Check logs, events and liveness probes",
                           reason: "Restart loops waste capacity and reduce availability.", evidence: [KV("Last reasons", reasons.sorted().joined(separator: ", ")),
                           KV("Pods", ps.prefix(5).map { "\($0.name) (\($0.restarts))" }.joined(separator: ", "))],
                           savings: nil, risk: oom ? "high" : "medium", availability: "Fixing restarts improves availability.", confidence: "high", ref: "debug"))
        }
        for g in s.nodegroups where g.nodes.count >= 2 {
            let floor = max(minCapacity[g.name] ?? 1, 1)
            let target = max(g.minNodesByRequests ?? g.nodes.count, floor)
            if target < g.nodes.count && g.hourly > 0 {
                out.append(rec(s.context.cloud, "Kubernetes", "cost", "Node group can be consolidated", "NodeGroup \(Fmt.shortGroup(g.name))",
                               current: "\(g.nodes.count) × \(g.instanceTypes.sorted().joined(separator: ", ")) (\(g.capacityTypes.sorted().joined(separator: ", ")))",
                               suggested: "\(target) node(s) – requests fit at ≤80% allocatable", reason: "Pod requests plus DaemonSet overhead fit on fewer nodes. Rightsize requests first for larger gains.",
                               evidence: [KV("CPU requested", Fmt.pct(g.cpuReqPct)), KV("Memory requested", Fmt.pct(g.memReqPct)), KV("CPU used", Fmt.pct(g.cpuUtil)),
                                          KV("Memory used", Fmt.pct(g.memUtil)), KV("Your minimum", minCapacity[g.name].map(String.init) ?? "not set")],
                               savings: Double(g.nodes.count - target) * g.hourly / Double(g.nodes.count) * HoursPerMonth, risk: "medium",
                               availability: "Less headroom for spikes, rollouts and zone failures; check PodDisruptionBudgets.", confidence: g.cpuUtil == nil ? "low" : "medium", ref: platformRef))
            }
            if g.capacityTypes == ["On-Demand"] {
                let batch = g.nodes.flatMap { n in s.pods.filter { $0.node == n && $0.active && ["Job", "CronJob", "Workflow"].contains($0.workloadKind) } }
                let alloc = batch.reduce(0) { $0 + ($1.hourly ?? 0) }
                if !batch.isEmpty && alloc > 0 {
                    out.append(rec(s.context.cloud, "Kubernetes", "cost", "Batch pods on On-Demand capacity", "NodeGroup \(Fmt.shortGroup(g.name))",
                                   current: "\(batch.count) Job/Workflow pod(s) on On-Demand nodes", suggested: "Schedule retryable batch work on a Spot pool (with On-Demand fallback)",
                                   reason: "Jobs and workflow steps are retryable and typically 60–90% cheaper on Spot.",
                                   evidence: [KV("Pods", batch.prefix(5).map(\.name).joined(separator: ", ")), KV("Allocated cost", Fmt.usd(alloc * HoursPerMonth) + "/mo")],
                                   savings: nil, risk: "medium", availability: "Spot interruptions – workloads must tolerate retries.", confidence: "low", ref: "spot"))
                }
            }
        }
        for n in s.nodes where n.podsCap > 0 && Double(n.podCount) / Double(n.podsCap) >= 0.9 {
            out.append(rec(n.cloud, "Kubernetes", "reliability", "Node near its pod/IP capacity", "Node \(n.name)", current: "\(n.podCount)/\(n.podsCap) pods",
                           suggested: "Increase max pods (e.g. prefix delegation) or use larger nodes", reason: "New pods stay Pending when max pods is reached.",
                           evidence: [KV("CPU requested", Fmt.pct(n.cpuReqPct))], savings: nil, risk: "medium", availability: "Prevents scheduling failures.", confidence: "high", ref: "density"))
        }
        return out
    }

    static func cloud(_ c: CloudSnapshot, k8sNodeIDs: Set<String>) -> [Recommendation] {
        var out: [Recommendation] = []
        let cat = c.cloud.rawValue
        let unusedRef = c.cloud == .azure ? "azdisk" : c.cloud == .gcp ? "gcpidle" : "unused"
        for r in c.resources {
            let res = "\(r.kind) \(r.name)"
            if r.flags.contains("unattached") {
                out.append(rec(c.cloud, cat, "cost", "Unattached disk", res, current: "\(r.type) – not attached", suggested: "Snapshot if needed, then delete",
                               reason: "Unattached disks are billed for provisioned capacity.", evidence: [KV("Region", r.region)] + r.details.prefix(2),
                               savings: r.monthly, risk: "low", availability: "None if truly unused (check no PV references it).", confidence: "high", ref: unusedRef))
            }
            if r.flags.contains("idle") {
                out.append(rec(c.cloud, cat, "cost", "Idle public IP address", res, current: "Reserved, not associated", suggested: "Release if not needed",
                               reason: "Idle public IPs are billed hourly.", evidence: [KV("Address", r.type)], savings: r.monthly, risk: "low",
                               availability: "Released addresses cannot be recovered.", confidence: "high", ref: "ip"))
            }
            if r.flags.contains("gp2"), let m = r.monthly {
                out.append(rec(c.cloud, cat, "cost", "Migrate gp2 volume to gp3", res, current: r.type, suggested: r.type.replacingOccurrences(of: "gp2", with: "gp3"),
                               reason: "gp3 is ~20% cheaper per GB with 3000 IOPS baseline; migration is online.", evidence: [KV("Current monthly", Fmt.usd(m))],
                               savings: m * 0.2, risk: "low", availability: "Online ModifyVolume.", confidence: "high", ref: "gp3"))
            }
            if r.flags.contains("stopped-with-disks") {
                out.append(rec(c.cloud, cat, "cost", "Stopped VM still paying for disks", res, current: "\(r.type) \(r.state)", suggested: "Delete (after snapshot/image) if no longer needed",
                               reason: "Disks of stopped/deallocated VMs keep billing.", evidence: [KV("Region", r.region)], savings: nil, risk: "low",
                               availability: "None if decommissioned.", confidence: "medium", ref: unusedRef))
            }
            if r.flags.contains("underutilized") {
                out.append(rec(c.cloud, cat, "cost", "Underutilized instance", res, current: r.type, suggested: "Smaller size in the same family",
                               reason: "Low CloudWatch CPU over 14 days.", evidence: r.details.filter { $0.k.contains("CPU") }, savings: r.monthly.map { $0 / 2 },
                               risk: "medium", availability: "Requires stop/start to resize.", confidence: "low", ref: "rightsize"))
            }
        }
        return out
    }
}
