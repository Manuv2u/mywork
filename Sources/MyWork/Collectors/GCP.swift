import Foundation

/// Read-only GCP collection via gcloud (uses your `gcloud auth login` / ADC session).
enum GCP {
    static func projects() -> [CloudAccount] {
        let def = (try? Shell.string(.gcloud, ["config", "get-value", "project"])) ?? ""
        guard let arr = try? Shell.json(.gcloud, ["projects", "list", "--format=json"], timeout: 60) as? [J] else {
            return def.isEmpty ? [] : [CloudAccount(cloud: .gcp, key: def, name: def, isDefault: true)]
        }
        return arr.filter { ($0.s("lifecycleState") ?? "ACTIVE") == "ACTIVE" }.map {
            let id = $0.s("projectId") ?? ""
            return CloudAccount(cloud: .gcp, key: id, name: $0.s("name") ?? id, isDefault: id == def)
        }
    }

    private static func list(_ project: String, _ args: [String], timeout: TimeInterval = 120) throws -> [J] {
        asJArr(try Shell.json(.gcloud, args + ["--project", project, "--format=json"], timeout: timeout))
    }

    private static func last(_ url: String?) -> String { (url ?? "").components(separatedBy: "/").last ?? "" }
    private static func regionOf(zone: String) -> String { zone.split(separator: "-").dropLast().joined(separator: "-") }

    static func collect(project: CloudAccount) throws -> CloudSnapshot {
        let p = project.key
        let calls: [(String, [String])] = [
            ("instances", ["compute", "instances", "list"]),
            ("disks", ["compute", "disks", "list"]),
            ("addresses", ["compute", "addresses", "list"]),
            ("gke", ["container", "clusters", "list"]),
            ("routers", ["compute", "routers", "list"]),
            ("fwd", ["compute", "forwarding-rules", "list"]),
            ("sql", ["sql", "instances", "list"]),
            ("buckets", ["storage", "buckets", "list"]),
        ]
        let results = parallel(calls.map { c in { (c.0, Result { try list(p, c.1) }) } })
        var r: [String: [J]] = [:]
        var errors: [String] = []
        for (k, res) in results {
            switch res {
            case .success(let v): r[k] = v
            case .failure(let e):
                let msg = e.localizedDescription
                // APIs that are simply not enabled in the project are not errors worth surfacing loudly.
                errors.append(msg.contains("has not been used") || msg.contains("is not enabled") ? "\(k): API not enabled in project" : "\(k): \(msg)")
            }
        }
        if r.isEmpty, let first = errors.first { throw ShellError.failed("gcloud", 1, first) }
        var resources: [CloudResource] = []
        var pricingNote: String? = nil
        if (try? Pricing.gcpSkus()) == nil { pricingNote = "GCP list prices unavailable (Cloud Billing Catalog API not reachable with your gcloud token)." }

        // machine type shapes (vCPU/mem) – cached per zone/type
        func shape(_ type: String, _ zone: String) -> (Double, Double)? {
            let key = "gcp-mt-\(zone)-\(type)"
            if let c = DiskCache.shared.get(key, maxAge: 30 * 86400) as? [Double], c.count == 2 { return (c[0], c[1]) }
            guard let d = try? asJ(Shell.json(.gcloud, ["compute", "machine-types", "describe", "--zone", zone, "--project", p, "--format=json", type], timeout: 30)),
                  let cpu = d.n("guestCpus"), let mem = d.n("memoryMb") else { return nil }
            DiskCache.shared.put(key, [cpu, mem / 1024])
            return (cpu, mem / 1024)
        }

        for i in r["instances"] ?? [] {
            let zone = last(i.s("zone")), type = last(i.s("machineType")), status = i.s("status") ?? ""
            let sched = i.d("scheduling")
            let spot = sched.s("provisioningModel") == "SPOT" || sched.b("preemptible")
            var hourly: Double? = nil
            if status == "RUNNING", let s = shape(type, zone) {
                hourly = Pricing.gcpMachine(type: type, region: regionOf(zone: zone), vcpu: s.0, memGiB: s.1, spot: spot)
            }
            let labels = i.strMap("labels")
            var res = CloudResource(id: i.s("id") ?? i.s("name") ?? "", cloud: .gcp, kind: "Compute Instance", name: i.s("name") ?? "", region: zone, type: type,
                                    state: status, monthly: status == "RUNNING" ? hourly.map { $0 * HoursPerMonth } : 0, tags: labels)
            res.details = [KV("Provisioning", spot ? "Spot" : "Standard"), KV("Created", i.s("creationTimestamp") ?? "—"),
                           KV("Internal IP", i.a("networkInterfaces").first?.s("networkIP") ?? "—"),
                           KV("GKE cluster", labels["goog-k8s-cluster-name"] ?? "—"),
                           KV("Hourly price", hourly.map { Fmt.usd($0, 4) + " (on-demand list, before sustained/committed-use discounts)" } ?? "—")]
            if status == "TERMINATED" && !i.a("disks").isEmpty { res.flags.append("stopped-with-disks") }
            if spot { res.flags.append("spot") }
            resources.append(res)
        }
        for d in r["disks"] ?? [] {
            let zone = last(d.s("zone")), type = last(d.s("type")), size = d.n("sizeGb") ?? 0
            let region = zone.isEmpty ? last(d.s("region")) : regionOf(zone: zone)
            let users = d.strs("users")
            var res = CloudResource(id: d.s("id") ?? d.s("name") ?? "", cloud: .gcp, kind: "Persistent Disk", name: d.s("name") ?? "", region: zone.isEmpty ? region : zone,
                                    type: "\(type) \(Int(size)) GB", state: users.isEmpty ? "unattached" : "in use",
                                    monthly: Pricing.gcpDisk(type: type, region: region).map { $0 * size }, tags: d.strMap("labels"))
            res.details = [KV("Attached to", users.map { last($0) }.joined(separator: ", ").isEmpty ? "—" : users.map { last($0) }.joined(separator: ", ")),
                           KV("Created", d.s("creationTimestamp") ?? "—")]
            if users.isEmpty { res.flags.append("unattached") }
            resources.append(res)
        }
        for a in r["addresses"] ?? [] where a.s("addressType") != "INTERNAL" {
            let region = last(a.s("region"))
            let inUse = a.s("status") == "IN_USE"
            var res = CloudResource(id: a.s("id") ?? a.s("name") ?? "", cloud: .gcp, kind: "External IP", name: a.s("name") ?? "", region: region.isEmpty ? "global" : region,
                                    type: a.s("address") ?? "", state: inUse ? "in use" : "reserved (idle)",
                                    monthly: Pricing.gcpStaticIP(region: region.isEmpty ? "global" : region, inUse: inUse).map { $0 * HoursPerMonth })
            res.details = [KV("Used by", a.strs("users").map { last($0) }.joined(separator: ", "))]
            if !inUse { res.flags.append("idle") }
            resources.append(res)
        }
        for c in r["gke"] ?? [] {
            var res = CloudResource(id: c.s("selfLink") ?? c.s("name") ?? "", cloud: .gcp, kind: "GKE Cluster", name: c.s("name") ?? "", region: c.s("location") ?? "",
                                    type: "Kubernetes \(c.s("currentMasterVersion") ?? "?")", state: c.s("status") ?? "",
                                    monthly: nil, tags: c.strMap("resourceLabels"))
            res.details = [KV("Mode", c.d("autopilot").b("enabled") ? "Autopilot" : "Standard"), KV("Nodes", "\(c.i("currentNodeCount") ?? 0)"),
                           KV("Cluster fee", "$0.10/h per cluster (one zonal/Autopilot cluster per billing account is free-tier eligible) – see billing")]
            for np in c.a("nodePools") {
                let cfg = np.d("config"), as_ = np.d("autoscaling")
                res.details.append(KV("Pool \(np.s("name") ?? "")", "\(cfg.s("machineType") ?? "") \(cfg.b("spot") || cfg.b("preemptible") ? "Spot" : "Standard") initial \(np.i("initialNodeCount") ?? 0)\(as_.b("enabled") ? " autoscale \(as_.i("minNodeCount") ?? 0)-\(as_.i("maxNodeCount") ?? 0)" : "")"))
            }
            resources.append(res)
        }
        for rt in r["routers"] ?? [] {
            for nat in rt.a("nats") {
                resources.append(CloudResource(id: "\(rt.s("name") ?? "")/\(nat.s("name") ?? "")", cloud: .gcp, kind: "Cloud NAT", name: nat.s("name") ?? "",
                                               region: last(rt.s("region")), type: "router \(rt.s("name") ?? "")", state: "active", monthly: nil,
                                               details: [KV("Note", "Billed per VM-hour using the gateway + per GB processed – see billing")]))
            }
        }
        for f in r["fwd"] ?? [] {
            resources.append(CloudResource(id: f.s("id") ?? f.s("name") ?? "", cloud: .gcp, kind: "Forwarding Rule (LB)", name: f.s("name") ?? "",
                                           region: last(f.s("region")).isEmpty ? "global" : last(f.s("region")), type: f.s("loadBalancingScheme") ?? "",
                                           state: f.s("IPAddress") ?? "", monthly: nil))
        }
        for s in r["sql"] ?? [] {
            resources.append(CloudResource(id: s.s("name") ?? "", cloud: .gcp, kind: "Cloud SQL", name: s.s("name") ?? "", region: s.s("region") ?? "",
                                           type: s.d("settings").s("tier") ?? "", state: s.s("state") ?? "", monthly: nil,
                                           details: [KV("Engine", s.s("databaseVersion") ?? ""), KV("Availability", s.d("settings").s("availabilityType") ?? "")]))
        }
        for b in r["buckets"] ?? [] {
            resources.append(CloudResource(id: "gs:" + (b.s("name") ?? ""), cloud: .gcp, kind: "Storage Bucket", name: b.s("name") ?? "",
                                           region: (b.s("location") ?? "").lowercased(), type: b.s("default_storage_class") ?? b.s("storageClass") ?? "", state: "active", monthly: nil))
        }

        var billing = BillingSummary()
        let acct = (try? asJ(Shell.json(.gcloud, ["billing", "projects", "describe", "--format=json", p], timeout: 30)))
        billing.message = "GCP does not expose actual spend through a read API; it requires a Cloud Billing export to BigQuery."
        billing.howToEnable = "Billing → Billing export → BigQuery export (standard usage cost). Billing account: \(acct?.s("billingAccountName") ?? "unknown"), billing enabled: \(acct?.b("billingEnabled") == true ? "yes" : "no")."
        if let pricingNote { errors.append(pricingNote) }
        return CloudSnapshot(cloud: .gcp, account: project, identity: [KV("Project", project.name), KV("Project ID", p),
                                                                     KV("Account", (try? Shell.string(.gcloud, ["config", "get-value", "account"])) ?? "—")],
                             resources: resources, billing: billing, errors: errors, collectedAt: Date())
    }
}
