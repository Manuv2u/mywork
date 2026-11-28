import Foundation

/// Read-only Azure collection via the az CLI (uses your `az login` session).
enum Azure {
    static func subscriptions() -> [CloudAccount] {
        guard let arr = try? Shell.json(.az, ["account", "list", "-o", "json"], timeout: 40) as? [J] else { return [] }
        return arr.filter { ($0.s("state") ?? "Enabled") == "Enabled" }.map {
            CloudAccount(cloud: .azure, key: $0.s("id") ?? "", name: $0.s("name") ?? "", isDefault: $0.b("isDefault"))
        }
    }

    private static func list(_ sub: String, _ args: [String], timeout: TimeInterval = 120) throws -> [J] {
        asJArr(try Shell.json(.az, args + ["--subscription", sub, "-o", "json"], timeout: timeout))
    }

    private static func rg(_ id: String) -> String {
        let p = id.components(separatedBy: "/")
        if let i = p.firstIndex(where: { $0.lowercased() == "resourcegroups" }), i + 1 < p.count { return p[i + 1] }
        return "—"
    }

    static func collect(subscription sub: CloudAccount) throws -> CloudSnapshot {
        let calls: [(String, [String])] = [
            ("vms", ["vm", "list", "--show-details"]),
            ("aks", ["aks", "list"]),
            ("pips", ["network", "public-ip", "list"]),
            ("nat", ["network", "nat", "gateway", "list"]),
            ("lbs", ["network", "lb", "list"]),
            ("storage", ["storage", "account", "list"]),
        ]
        let results = parallel(calls.map { c in { (c.0, Result { try list(sub.key, c.1) }) } })
        var r: [String: [J]] = [:]
        var errors: [String] = []
        for (k, res) in results {
            switch res {
            case .success(let v): r[k] = v
            case .failure(let e): errors.append("\(k): \(e.localizedDescription)")
            }
        }
        // `az disk list` requires -g on newer CLIs; read all disks with a read-only ARM GET instead.
        do {
            let url = "https://management.azure.com/subscriptions/\(sub.key)/providers/Microsoft.Compute/disks?api-version=2023-04-02"
            r["disks"] = asJ(try Shell.json(.az, ["rest", "--method", "get", "--url", url, "-o", "json"], timeout: 90)).a("value").map { d in
                var flat = d.d("properties")
                flat["id"] = d["id"]; flat["name"] = d["name"]; flat["location"] = d["location"]; flat["sku"] = d["sku"]; flat["managedBy"] = d["managedBy"]
                flat["tags"] = d["tags"]; flat["diskSizeGb"] = flat["diskSizeGB"]
                return flat
            }
        } catch { errors.append("disks: \(error.localizedDescription)") }
        if r.isEmpty, let first = errors.first { throw ShellError.failed("az", 1, first) }
        var resources: [CloudResource] = []

        for vm in r["vms"] ?? [] {
            let size = vm.d("hardwareProfile").s("vmSize") ?? "", loc = vm.s("location") ?? ""
            let power = vm.s("powerState") ?? "unknown"
            let spot = vm.s("priority") == "Spot"
            let running = power.contains("running")
            let hourly = running ? Pricing.azureVM(region: loc, size: size, spot: spot) : nil
            var res = CloudResource(id: vm.s("id") ?? "", cloud: .azure, kind: "Virtual Machine", name: vm.s("name") ?? "", region: loc, type: size,
                                    state: power.replacingOccurrences(of: "VM ", with: ""), monthly: running ? hourly.map { $0 * HoursPerMonth } : 0,
                                    tags: vm.strMap("tags"))
            res.details = [KV("Resource group", vm.s("resourceGroup") ?? rg(vm.s("id") ?? "")), KV("Priority", spot ? "Spot" : "Regular"),
                           KV("OS", vm.d("storageProfile").d("osDisk").s("osType") ?? "—"), KV("Private IPs", vm.s("privateIps") ?? "—"),
                           KV("Public IPs", vm.s("publicIps") ?? "—"), KV("Hourly price", Fmt.usd(hourly, 4) + " (Linux PAYG list price)")]
            if power.contains("deallocated") || power.contains("stopped") { res.flags.append("stopped-with-disks") }
            if spot { res.flags.append("spot") }
            resources.append(res)
        }
        for c in r["aks"] ?? [] {
            var res = CloudResource(id: c.s("id") ?? "", cloud: .azure, kind: "AKS Cluster", name: c.s("name") ?? "", region: c.s("location") ?? "",
                                    type: "Kubernetes \(c.s("kubernetesVersion") ?? "?")", state: c.d("powerState").s("code") ?? (c.s("provisioningState") ?? ""),
                                    monthly: (c.d("sku").s("tier") ?? "Free") == "Free" ? 0 : nil, tags: c.strMap("tags"))
            res.details = [KV("Resource group", c.s("resourceGroup") ?? "—"), KV("Tier", c.d("sku").s("tier") ?? "—"),
                           KV("Node resource group", c.s("nodeResourceGroup") ?? "—")]
            for p in c.a("agentPoolProfiles") {
                res.details.append(KV("Pool \(p.s("name") ?? "")", "\(p.s("vmSize") ?? "") × \(p.i("count") ?? 0) (min \(p.i("minCount") ?? 0), max \(p.i("maxCount") ?? 0)) \(p.s("scaleSetPriority") ?? "Regular") \(p.s("mode") ?? "")"))
            }
            resources.append(res)
        }
        for d in r["disks"] ?? [] {
            let sku = d.d("sku").s("name") ?? "", size = d.n("diskSizeGb") ?? 0, loc = d.s("location") ?? "", state = d.s("diskState") ?? ""
            var res = CloudResource(id: d.s("id") ?? "", cloud: .azure, kind: "Managed Disk", name: d.s("name") ?? "", region: loc,
                                    type: "\(sku) \(Int(size)) GiB", state: state, monthly: Pricing.azureDisk(region: loc, sku: sku, sizeGB: size), tags: d.strMap("tags"))
            res.details = [KV("Resource group", rg(d.s("id") ?? "")), KV("Attached to", (d.s("managedBy") ?? "—").components(separatedBy: "/").last ?? "—"),
                           KV("Created", d.s("timeCreated") ?? "—")]
            if state == "Unattached" { res.flags.append("unattached") }
            resources.append(res)
        }
        for p in r["pips"] ?? [] {
            let loc = p.s("location") ?? ""
            let attached = !p.d("ipConfiguration").isEmpty || !p.d("natGateway").isEmpty
            var res = CloudResource(id: p.s("id") ?? "", cloud: .azure, kind: "Public IP", name: p.s("name") ?? "", region: loc,
                                    type: "\(p.d("sku").s("name") ?? "") \(p.s("publicIPAllocationMethod") ?? "")", state: attached ? "associated" : "idle",
                                    monthly: Pricing.azurePublicIP(region: loc).map { $0 * HoursPerMonth })
            res.details = [KV("Address", p.s("ipAddress") ?? "—"), KV("Resource group", rg(p.s("id") ?? ""))]
            if !attached { res.flags.append("idle") }
            resources.append(res)
        }
        for n in r["nat"] ?? [] {
            let loc = n.s("location") ?? ""
            resources.append(CloudResource(id: n.s("id") ?? "", cloud: .azure, kind: "NAT Gateway", name: n.s("name") ?? "", region: loc, type: "NAT",
                                           state: n.s("provisioningState") ?? "", monthly: Pricing.azureNAT(region: loc).map { $0 * HoursPerMonth },
                                           details: [KV("Resource group", rg(n.s("id") ?? "")), KV("Note", "Fixed hourly cost only; data processed billed per GB")]))
        }
        for lb in r["lbs"] ?? [] {
            resources.append(CloudResource(id: lb.s("id") ?? "", cloud: .azure, kind: "Load Balancer", name: lb.s("name") ?? "", region: lb.s("location") ?? "",
                                           type: lb.d("sku").s("name") ?? "", state: lb.s("provisioningState") ?? "", monthly: nil,
                                           details: [KV("Resource group", rg(lb.s("id") ?? "")), KV("Rules", "\(lb.a("loadBalancingRules").count)")]))
        }
        for s in r["storage"] ?? [] {
            resources.append(CloudResource(id: s.s("id") ?? "", cloud: .azure, kind: "Storage Account", name: s.s("name") ?? "", region: s.s("location") ?? "",
                                           type: "\(s.s("kind") ?? "") \(s.d("sku").s("name") ?? "")", state: s.s("statusOfPrimary") ?? "", monthly: nil,
                                           details: [KV("Resource group", rg(s.s("id") ?? "")), KV("Access tier", s.s("accessTier") ?? "—"), KV("Cost", "See billing")]))
        }

        return CloudSnapshot(cloud: .azure, account: sub, identity: [KV("Subscription", sub.name), KV("Subscription ID", sub.key)],
                             resources: resources, billing: billing(sub.key), errors: errors, collectedAt: Date())
    }

    /// Actual cost via Cost Management Query API (read-only POST, allowed by policy).
    static func billing(_ sub: String) -> BillingSummary {
        let key = "az-billing-\(sub)"
        if let cached = DiskCache.shared.get(key, maxAge: 12 * 3600) as? J { return decode(cached, DiskCache.shared.age(key)) }
        let url = "https://management.azure.com/subscriptions/\(sub)/providers/Microsoft.CostManagement/query?api-version=2023-03-01"
        func query(_ body: J) throws -> J {
            let b = String(data: try JSONSerialization.data(withJSONObject: body), encoding: .utf8)!
            return asJ(try Shell.json(.az, ["rest", "--method", "post", "--url", url, "--body", b, "-o", "json"], timeout: 90))
        }
        var raw: J
        do {
            let mtd = try query(["type": "ActualCost", "timeframe": "MonthToDate", "dataset": ["granularity": "None",
                                 "aggregation": ["totalCost": ["name": "Cost", "function": "Sum"]], "grouping": [["type": "Dimension", "name": "ServiceName"]]]])
            let cols = mtd.d("properties").a("columns").compactMap { $0.s("name") }
            let rows = mtd.d("properties")["rows"] as? [[Any]] ?? []
            let ci = cols.firstIndex(of: "Cost") ?? 0, si = cols.firstIndex(of: "ServiceName") ?? 1
            var svc: [String: Double] = [:]
            for row in rows where row.count > max(ci, si) { svc[row[si] as? String ?? "?", default: 0] += (row[ci] as? NSNumber)?.doubleValue ?? 0 }
            let prev = try? query(["type": "ActualCost", "timeframe": "TheLastMonth", "dataset": ["granularity": "None",
                                   "aggregation": ["totalCost": ["name": "Cost", "function": "Sum"]]]])
            let prevCost = ((prev?.d("properties")["rows"] as? [[Any]])?.first?.first as? NSNumber)?.doubleValue
            let cal = Calendar.current
            let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
            let daily = try? query(["type": "ActualCost", "timeframe": "Custom",
                                    "timePeriod": ["from": df.string(from: cal.date(byAdding: .day, value: -30, to: Date())!) + "T00:00:00Z",
                                                   "to": df.string(from: Date()) + "T23:59:59Z"],
                                    "dataset": ["granularity": "Daily", "aggregation": ["totalCost": ["name": "Cost", "function": "Sum"]]]])
            let dcols = daily?.d("properties").a("columns").compactMap { $0.s("name") } ?? []
            let dci = dcols.firstIndex(of: "Cost") ?? 0, ddi = dcols.firstIndex(of: "UsageDate") ?? 1
            let days: [[Any]] = (daily?.d("properties")["rows"] as? [[Any]] ?? []).compactMap { row in
                guard row.count > max(dci, ddi) else { return nil }
                return [String(describing: row[ddi]), (row[dci] as? NSNumber)?.doubleValue ?? 0]
            }
            raw = ["ok": true, "services": svc, "mtd": svc.values.reduce(0, +), "prev": prevCost as Any, "daily": days]
        } catch {
            raw = ["ok": false, "error": error.localizedDescription]
        }
        DiskCache.shared.put(key, raw)
        return decode(raw, Date())
    }

    private static func decode(_ r: J, _ at: Date?) -> BillingSummary {
        var b = BillingSummary(fetchedAt: at)
        guard r.b("ok") else {
            b.message = r.s("error")
            b.howToEnable = "Requires the Cost Management Reader (or Reader) role on the subscription. Pay-as-you-go/EA/MCA subscriptions are supported; some sponsorship/CSP offers are not."
            return b
        }
        b.available = true
        b.monthToDate = r.n("mtd"); b.previousMonth = r.n("prev")
        b.byService = (r["services"] as? [String: Any] ?? [:]).compactMap { k, v in (v as? NSNumber).map { (k, $0.doubleValue) } }.sorted { $0.1 > $1.1 }
        let df = DateFormatter(); df.dateFormat = "yyyyMMdd"
        b.daily = (r["daily"] as? [[Any]] ?? []).compactMap { a in
            guard a.count == 2, let s = a[0] as? String, let d = df.date(from: String(s.prefix(8))) else { return nil }
            return (d, (a[1] as? NSNumber)?.doubleValue ?? 0)
        }.sorted { $0.0 < $1.0 }
        return b
    }
}
