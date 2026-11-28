import Foundation

enum Cloud: String, CaseIterable, Identifiable, Codable {
    case aws = "AWS", azure = "Azure", gcp = "GCP", other = "Other"
    var id: String { rawValue }
    var symbol: String {
        switch self { case .aws: "cloud.fill"; case .azure: "cloud.bolt.fill"; case .gcp: "cloud.sun.fill"; case .other: "server.rack" }
    }
}

/// Where a number came from. Shown next to every value.
enum Provenance: String {
    case live = "LIVE", history = "HISTORY", estimate = "ESTIMATE", actual = "BILLED", projection = "FORECAST", list = "LIST PRICE"
}

struct KV: Hashable, Identifiable {
    let k: String
    let v: String
    var id: String { k + "=" + v }
    init(_ k: String, _ v: String) { self.k = k; self.v = v }
}

// MARK: - Kubernetes

struct KubeContext: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let cluster: String
    let cloud: Cloud
    let authPlugin: String?
    let awsProfile: String?
    let region: String?
    let clusterName: String
    let isCurrent: Bool
}

struct KContainer: Identifiable {
    var id: String { name }
    let name: String
    let image: String
    let cpuReq: Double?, cpuLim: Double?, memReq: Double?, memLim: Double?
    var cpuUse: Double?, memUse: Double?
    let restarts: Int
    let ready: Bool
    let state: String
    let lastTermination: String?
    var hourly: Double? = nil
    var allocCPU: Double = 0, allocMem: Double = 0
}

struct KPod: Identifiable {
    var id: String { namespace + "/" + name }
    let namespace: String, name: String
    let node: String?
    let phase: String, status: String
    let workloadKind: String, workloadName: String
    let qos: String
    let created: Date?
    var containers: [KContainer]
    let cpuReq: Double, memReq: Double
    let isDaemonSet: Bool
    let active: Bool
    let pvcs: [String]
    let labels: [String: String]
    var restarts: Int { containers.reduce(0) { $0 + $1.restarts } }
    var cpuUse: Double? { containers.contains { $0.cpuUse != nil } ? containers.reduce(0) { $0 + ($1.cpuUse ?? 0) } : nil }
    var memUse: Double? { containers.contains { $0.memUse != nil } ? containers.reduce(0) { $0 + ($1.memUse ?? 0) } : nil }
    var cpuLim: Double? { containers.allSatisfy { $0.cpuLim != nil } ? containers.reduce(0) { $0 + ($1.cpuLim ?? 0) } : nil }
    var memLim: Double? { containers.allSatisfy { $0.memLim != nil } ? containers.reduce(0) { $0 + ($1.memLim ?? 0) } : nil }
    var hourly: Double? = nil
    var storageHourly: Double = 0
    var monthly: Double? { hourly.map { ($0 + storageHourly) * HoursPerMonth } }
    var workload: String { "\(workloadKind)/\(workloadName)" }
    // sort keys
    var sCPU: Double { cpuUse ?? -1 }
    var sMem: Double { memUse ?? -1 }
    var sCost: Double { monthly ?? -1 }
    var sAge: Double { created.map { -$0.timeIntervalSince1970 } ?? 0 }
}

struct NodePrice {
    var hourly: Double?
    var onDemand: Double?
    var spot: Double?
    var source: String
    var confidence: String
    var method: String
}

struct NodeCost {
    let hourly: Double, perVCPU: Double, perGiB: Double
    let workloads: Double, daemonsets: Double, reserved: Double, idle: Double
    var monthly: Double { hourly * HoursPerMonth }
}

struct KNode: Identifiable {
    var id: String { name }
    let name: String
    let cloud: Cloud
    let instanceType: String?
    let zone: String?, region: String?
    let nodegroup: String?
    let capacityType: String
    let providerID: String
    let instanceID: String?
    let arch: String?
    let ready: Bool
    let unschedulable: Bool
    let conditions: [KV]
    let labels: [String: String]
    let taints: [String]
    let cpuCap: Double, cpuAlloc: Double, memCap: Double, memAlloc: Double
    let podsCap: Int
    var podCount = 0
    var cpuReq = 0.0, memReq = 0.0, cpuLim = 0.0, memLim = 0.0
    var cpuUse: Double? = nil, memUse: Double? = nil
    let created: Date?
    let kubelet: String?
    var price: NodePrice? = nil
    var cost: NodeCost? = nil
    var cpuUtil: Double? { cpuUse.map { cpuAlloc > 0 ? 100 * $0 / cpuAlloc : 0 } }
    var memUtil: Double? { memUse.map { memAlloc > 0 ? 100 * $0 / memAlloc : 0 } }
    var cpuReqPct: Double { cpuAlloc > 0 ? 100 * cpuReq / cpuAlloc : 0 }
    var memReqPct: Double { memAlloc > 0 ? 100 * memReq / memAlloc : 0 }
    var sCost: Double { cost?.monthly ?? -1 }
    var sCPU: Double { cpuUtil ?? -1 }
    var sMem: Double { memUtil ?? -1 }
}

struct KWorkload: Identifiable {
    var id: String { "\(kind)/\(namespace)/\(name)" }
    let kind: String, namespace: String, name: String
    let desired: Int?, ready: Int
    let info: String
    let containers: [(name: String, cpuReq: Double?, memReq: Double?, cpuLim: Double?, memLim: Double?)]
    var pods = 0
    var cpuUse = 0.0, memUse = 0.0
    var monthly: Double? = nil
    var sCost: Double { monthly ?? -1 }
}

struct KPVC: Identifiable {
    var id: String { namespace + "/" + name }
    let namespace: String, name: String
    let volumeHandle: String?
    let size: Double?
    let storageClass: String?
    let phase: String
    var monthly: Double? = nil
}

struct NodeGroup: Identifiable {
    var id: String { name }
    let name: String
    var nodes: [String] = []
    var instanceTypes = Set<String>()
    var capacityTypes = Set<String>()
    var hourly = 0.0, idleHourly = 0.0, onDemandEquivHourly = 0.0
    var cpuAlloc = 0.0, memAlloc = 0.0, cpuReq = 0.0, memReq = 0.0, cpuUse = 0.0, memUse = 0.0
    var dsCPU = 0.0, dsMem = 0.0
    var usageKnown = true
    var pods = 0
    var minNodesByRequests: Int? = nil
    var cloudConfig: String? = nil   // desired/min/max from the cloud API when known
    var monthly: Double { hourly * HoursPerMonth }
    var cpuReqPct: Double { cpuAlloc > 0 ? 100 * cpuReq / cpuAlloc : 0 }
    var memReqPct: Double { memAlloc > 0 ? 100 * memReq / memAlloc : 0 }
    var cpuUtil: Double? { usageKnown && cpuAlloc > 0 ? 100 * cpuUse / cpuAlloc : nil }
    var memUtil: Double? { usageKnown && memAlloc > 0 ? 100 * memUse / memAlloc : nil }
    var spotSavingsMonthly: Double { capacityTypes.contains("Spot") ? max(0, onDemandEquivHourly - hourly) * HoursPerMonth : 0 }
}

struct CostTotals {
    var compute = 0.0, nodeDisks = 0.0, workloads = 0.0, daemonsets = 0.0, reserved = 0.0, idle = 0.0, pv = 0.0, controlPlane = 0.0
    var unpriced = 0
    var hourly: Double { compute + nodeDisks + pv + controlPlane }
    var monthly: Double { hourly * HoursPerMonth }
}

struct KubeSnapshot {
    let context: KubeContext
    let version: String?
    var nodes: [KNode]
    var pods: [KPod]
    var workloads: [KWorkload]
    let namespaces: [String]
    var pvcs: [KPVC]
    let metricsSource: String?
    let metricsWarning: String?
    let errors: [String]
    let collectedAt: Date
    var totals = CostTotals()
    var nodegroups: [NodeGroup] = []
    var namespaceCost: [(ns: String, monthly: Double, cpuReq: Double, memReq: Double, cpuUse: Double, memUse: Double, pods: Int)] = []
}

// MARK: - Cloud

struct CloudResource: Identifiable {
    let id: String
    let cloud: Cloud
    let kind: String
    let name: String
    let region: String
    let type: String
    let state: String
    var monthly: Double?
    var provenance: Provenance = .estimate
    var details: [KV] = []
    var tags: [String: String] = [:]
    var flags: [String] = []      // e.g. "unattached", "idle"
    var sCost: Double { monthly ?? -1 }
}

struct CloudAccount: Hashable, Identifiable {
    var id: String { cloud.rawValue + ":" + key }
    let cloud: Cloud
    let key: String        // AWS profile / Azure subscription id / GCP project id
    let name: String
    let isDefault: Bool
}

struct BillingSummary {
    var available = false
    var message: String? = nil
    var howToEnable: String? = nil
    var monthToDate: Double? = nil
    var previousMonth: Double? = nil
    var forecast: Double? = nil
    var byService: [(String, Double)] = []
    var daily: [(Date, Double)] = []
    var fetchedAt: Date? = nil
}

struct CloudSnapshot {
    let cloud: Cloud
    let account: CloudAccount
    let identity: [KV]
    var resources: [CloudResource]
    var billing: BillingSummary
    var errors: [String]
    let collectedAt: Date
    var estimatedMonthly: Double { resources.compactMap(\.monthly).reduce(0, +) }
}

// MARK: - Recommendations

struct Recommendation: Identifiable {
    let id: String
    let cloud: Cloud?
    let category: String      // Kubernetes / AWS / Azure / GCP
    let kind: String          // cost / reliability
    let title: String
    let resource: String
    let current: String
    let suggested: String
    let reason: String
    let evidence: [KV]
    let monthlySavings: Double?
    let risk: String
    let availability: String
    let confidence: String
    let refTitle: String
    let refURL: String
    var severity: String {
        if kind == "reliability" { return risk == "high" ? "high" : "medium" }
        guard let s = monthlySavings else { return "info" }
        return s >= 100 ? "high" : s >= 20 ? "medium" : "low"
    }
}
