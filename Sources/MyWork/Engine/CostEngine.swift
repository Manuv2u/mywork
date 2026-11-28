import Foundation

/// Transparent allocation of node cost down to containers (same model across AWS, Azure, GCP).
///  1. Node price: On-Demand list price, or current Spot price for Spot nodes.
///  2. Split into $/vCPU-h and $/GiB-h with the OpenCost CPU:RAM weight (0.031611 : 0.004237).
///  3. Each container is charged max(request, live usage).
///  4. Leftover = system reserved (capacity − allocatable) + idle (unallocated). Totals always reconcile.
enum CostEngine {
    static let cpuWeight = 0.031611
    static let ramWeight = 0.004237

    static func priceNode(_ n: KNode, awsProfile: String?) -> NodePrice {
        guard let type = n.instanceType, let region = n.region else {
            return NodePrice(hourly: nil, source: "—", confidence: "none", method: "No instance type/region labels")
        }
        let spot = n.capacityType == "Spot"
        switch n.cloud {
        case .aws:
            let od = Pricing.awsOnDemand(awsProfile, region: region, type: type)
            if spot, let sp = Pricing.awsSpot(awsProfile, region: region, az: n.zone, type: type) {
                return NodePrice(hourly: sp, onDemand: od, spot: sp, source: "EC2 Spot price history", confidence: "medium", method: "Current Spot market price in \(n.zone ?? region)")
            }
            return NodePrice(hourly: od, onDemand: od, spot: nil, source: "AWS Price List API", confidence: od == nil ? "none" : (spot ? "low" : "high"),
                             method: spot ? "Spot price unavailable – On-Demand used as upper bound" : "On-Demand Linux list price (before RI/Savings Plans)")
        case .azure:
            let od = Pricing.azureVM(region: region, size: type, spot: false)
            if spot, let sp = Pricing.azureVM(region: region, size: type, spot: true) {
                return NodePrice(hourly: sp, onDemand: od, spot: sp, source: "Azure Retail Prices API", confidence: "medium", method: "Azure Spot retail price")
            }
            return NodePrice(hourly: od, onDemand: od, spot: nil, source: "Azure Retail Prices API", confidence: od == nil ? "none" : "high",
                             method: "Pay-as-you-go Linux list price (before reservations/savings plans)")
        case .gcp:
            let vcpu = n.cpuCap / 1000, gib = n.memCap / GiB
            let od = Pricing.gcpMachine(type: type, region: region, vcpu: vcpu, memGiB: gib, spot: false)
            if spot, let sp = Pricing.gcpMachine(type: type, region: region, vcpu: vcpu, memGiB: gib, spot: true) {
                return NodePrice(hourly: sp, onDemand: od, spot: sp, source: "Cloud Billing Catalog", confidence: "medium", method: "Spot core + RAM SKU rates")
            }
            return NodePrice(hourly: od, onDemand: od, spot: nil, source: "Cloud Billing Catalog", confidence: od == nil ? "none" : "medium",
                             method: "On-demand core + RAM SKU rates (before sustained/committed-use discounts)")
        case .other:
            return NodePrice(hourly: nil, source: "—", confidence: "none", method: "Unknown provider")
        }
    }

    static func diskMonthly(_ pvc: KPVC, cloud: Cloud, region: String?, awsProfile: String?) -> Double? {
        guard let size = pvc.size, let region else { return nil }
        let gb = size / GiB
        let sc = (pvc.storageClass ?? "").lowercased()
        switch cloud {
        case .aws:
            let t = sc.contains("gp2") ? "gp2" : sc.contains("io1") ? "io1" : sc.contains("io2") ? "io2" : sc.contains("st1") ? "st1" : "gp3"
            return Pricing.awsEBS(awsProfile, region: region, volumeType: t).map { $0 * gb }
        case .azure:
            let sku = sc.contains("premium") ? "Premium_LRS" : sc.contains("standard") && !sc.contains("ssd") ? "Standard_LRS" : "StandardSSD_LRS"
            return Pricing.azureDisk(region: region, sku: sku, sizeGB: gb)
        case .gcp:
            let t = sc.contains("ssd") || sc.contains("premium") ? "pd-ssd" : sc.contains("standard") && !sc.contains("rwo") ? "pd-standard" : "pd-balanced"
            return Pricing.gcpDisk(type: t, region: region).map { $0 * gb }
        case .other: return nil
        }
    }

    static func allocate(_ s: inout KubeSnapshot, awsProfile: String?) {
        var totals = CostTotals()
        let prices = parallel(s.nodes.map { n in { priceNode(n, awsProfile: awsProfile) } })
        var nodeIndex: [String: Int] = [:]
        for (i, n) in s.nodes.enumerated() { nodeIndex[n.name] = i }
        var podsByNode: [String: [Int]] = [:]
        for (i, p) in s.pods.enumerated() where p.active { if let n = p.node { podsByNode[n, default: []].append(i) } }

        for i in s.nodes.indices {
            s.nodes[i].price = prices[i]
            let n = s.nodes[i]
            guard let H = prices[i].hourly else { totals.unpriced += 1; continue }
            let vcpu = n.cpuCap / 1000, gib = n.memCap / GiB
            let wc = vcpu * cpuWeight, wm = gib * ramWeight
            let share = wc + wm > 0 ? wc / (wc + wm) : 0.5
            let pc = vcpu > 0 ? H * share / vcpu : 0, pm = gib > 0 ? H * (1 - share) / gib : 0
            let reserved = max(0, n.cpuCap - n.cpuAlloc) / 1000 * pc + max(0, n.memCap - n.memAlloc) / GiB * pm
            var alloc = 0.0
            for pi in podsByNode[n.name] ?? [] {
                var podCost = 0.0
                for ci in s.pods[pi].containers.indices {
                    let c = s.pods[pi].containers[ci]
                    let aC = max(c.cpuReq ?? 0, c.cpuUse ?? 0), aM = max(c.memReq ?? 0, c.memUse ?? 0)
                    let h = aC / 1000 * pc + aM / GiB * pm
                    s.pods[pi].containers[ci].hourly = h
                    s.pods[pi].containers[ci].allocCPU = aC
                    s.pods[pi].containers[ci].allocMem = aM
                    podCost += h
                }
                s.pods[pi].hourly = podCost
                alloc += podCost
            }
            let budget = max(0, H - reserved)
            let scale = alloc > budget && alloc > 0 ? budget / alloc : 1
            var ds = 0.0
            for pi in podsByNode[n.name] ?? [] {
                if scale != 1 {
                    s.pods[pi].hourly = (s.pods[pi].hourly ?? 0) * scale
                    for ci in s.pods[pi].containers.indices { s.pods[pi].containers[ci].hourly = (s.pods[pi].containers[ci].hourly ?? 0) * scale }
                }
                if s.pods[pi].isDaemonSet { ds += s.pods[pi].hourly ?? 0 }
            }
            let allocated = alloc * scale
            s.nodes[i].cost = NodeCost(hourly: H, perVCPU: pc, perGiB: pm, workloads: allocated - ds, daemonsets: ds, reserved: reserved,
                                       idle: max(0, H - reserved - allocated))
            totals.compute += H; totals.workloads += allocated - ds; totals.daemonsets += ds; totals.reserved += reserved
            totals.idle += max(0, H - reserved - allocated)
        }

        // Persistent volumes
        let region = s.nodes.first?.region ?? s.context.region
        let cloud = s.nodes.first?.cloud ?? s.context.cloud
        let pvcPrices = parallel(s.pvcs.map { p in { diskMonthly(p, cloud: cloud, region: region, awsProfile: awsProfile) } })
        var mounters: [String: Int] = [:]
        for p in s.pods where p.active { for c in p.pvcs { mounters["\(p.namespace)/\(c)", default: 0] += 1 } }
        var pvcMonthly: [String: Double] = [:]
        for i in s.pvcs.indices {
            s.pvcs[i].monthly = pvcPrices[i]
            if let m = pvcPrices[i] { pvcMonthly[s.pvcs[i].id] = m; totals.pv += m / HoursPerMonth }
        }
        for i in s.pods.indices where s.pods[i].active {
            s.pods[i].storageHourly = s.pods[i].pvcs.reduce(0) { acc, c in
                let k = "\(s.pods[i].namespace)/\(c)"
                return acc + (pvcMonthly[k] ?? 0) / HoursPerMonth / Double(max(1, mounters[k] ?? 1))
            }
        }

        // Control plane
        if s.context.cloud == .aws, let r = s.context.region, let h = Pricing.awsEKS(awsProfile, region: r) { totals.controlPlane = h }
        s.totals = totals

        // Workload / namespace aggregates
        var wl: [String: (Int, Double, Double, Double)] = [:]
        var ns: [String: (Double, Double, Double, Double, Double, Int)] = [:]
        for p in s.pods where p.active {
            let m = p.monthly ?? 0
            var w = wl["\(p.workloadKind)/\(p.namespace)/\(p.workloadName)"] ?? (0, 0, 0, 0)
            w.0 += 1; w.1 += p.cpuUse ?? 0; w.2 += p.memUse ?? 0; w.3 += m
            wl["\(p.workloadKind)/\(p.namespace)/\(p.workloadName)"] = w
            var n = ns[p.namespace] ?? (0, 0, 0, 0, 0, 0)
            n.0 += m; n.1 += p.cpuReq; n.2 += p.memReq; n.3 += p.cpuUse ?? 0; n.4 += p.memUse ?? 0; n.5 += 1
            ns[p.namespace] = n
        }
        let mounted = Set(s.pods.filter(\.active).flatMap { p in p.pvcs.map { "\(p.namespace)/\($0)" } })
        for pvc in s.pvcs where !mounted.contains(pvc.id) { ns[pvc.namespace, default: (0, 0, 0, 0, 0, 0)].0 += pvc.monthly ?? 0 }
        for i in s.workloads.indices {
            if let w = wl[s.workloads[i].id] { s.workloads[i].pods = w.0; s.workloads[i].cpuUse = w.1; s.workloads[i].memUse = w.2; s.workloads[i].monthly = w.3 }
        }
        s.namespaceCost = ns.map { (ns: $0.key, monthly: $0.value.0, cpuReq: $0.value.1, memReq: $0.value.2, cpuUse: $0.value.3, memUse: $0.value.4, pods: $0.value.5) }
            .sorted { $0.monthly > $1.monthly }

        // Node groups
        var groups: [String: NodeGroup] = [:]
        for n in s.nodes {
            let key = n.nodegroup ?? "(unassigned)"
            var g = groups[key] ?? NodeGroup(name: key)
            g.nodes.append(n.name)
            if let t = n.instanceType { g.instanceTypes.insert(t) }
            g.capacityTypes.insert(n.capacityType)
            g.hourly += n.cost?.hourly ?? 0
            g.idleHourly += n.cost?.idle ?? 0
            g.onDemandEquivHourly += n.price?.onDemand ?? 0
            g.cpuAlloc += n.cpuAlloc; g.memAlloc += n.memAlloc; g.cpuReq += n.cpuReq; g.memReq += n.memReq
            if n.cpuUse == nil { g.usageKnown = false }
            g.cpuUse += n.cpuUse ?? 0; g.memUse += n.memUse ?? 0
            g.pods += n.podCount
            for pi in podsByNode[n.name] ?? [] where s.pods[pi].isDaemonSet { g.dsCPU += s.pods[pi].cpuReq; g.dsMem += s.pods[pi].memReq }
            groups[key] = g
        }
        for k in groups.keys {
            var g = groups[k]!
            let c = Double(g.nodes.count)
            let capC = g.cpuAlloc / c * 0.8 - g.dsCPU / c, capM = g.memAlloc / c * 0.8 - g.dsMem / c
            let needC = capC > 0 ? Int(ceil((g.cpuReq - g.dsCPU) / capC)) : g.nodes.count
            let needM = capM > 0 ? Int(ceil((g.memReq - g.dsMem) / capM)) : g.nodes.count
            g.minNodesByRequests = min(g.nodes.count, max(1, needC, needM))
            groups[k] = g
        }
        s.nodegroups = groups.values.sorted { $0.hourly > $1.hourly }
    }
}
