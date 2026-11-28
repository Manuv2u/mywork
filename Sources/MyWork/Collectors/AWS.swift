import Foundation

/// Read-only AWS collection via the aws CLI (uses ~/.aws profiles, SSO, env).
enum AWS {
    static func profiles() -> [CloudAccount] {
        let out = (try? Shell.string(.aws, ["configure", "list-profiles"])) ?? ""
        let env = ProcessInfo.processInfo.environment["AWS_PROFILE"]
        return out.split(separator: "\n").map { String($0) }.map { CloudAccount(cloud: .aws, key: $0, name: $0, isDefault: $0 == (env ?? "default")) }
    }

    static func cli(_ profile: String, _ region: String, _ args: [String], timeout: TimeInterval = 90) throws -> J {
        asJ(try Shell.json(.aws, args + ["--profile", profile, "--region", region, "--output", "json"], timeout: timeout))
    }

    static func collect(profile: String, region: String) throws -> CloudSnapshot {
        let ident = try cli(profile, region, ["sts", "get-caller-identity"], timeout: 30)
        let account = ident.s("Account") ?? "?"
        var errors: [String] = []
        let alias = (try? cli(profile, region, ["iam", "list-account-aliases"]))?.strs("AccountAliases").first
        let calls: [(String, [String])] = [
            ("instances", ["ec2", "describe-instances"]),
            ("volumes", ["ec2", "describe-volumes"]),
            ("addresses", ["ec2", "describe-addresses"]),
            ("nat", ["ec2", "describe-nat-gateways"]),
            ("eks", ["eks", "list-clusters"]),
            ("elb", ["elbv2", "describe-load-balancers"]),
            ("s3", ["s3api", "list-buckets"]),
            ("rds", ["rds", "describe-db-instances"]),
        ]
        let results = parallel(calls.map { c in { (c.0, Result { try cli(profile, region, c.1) }) } })
        var r: [String: J] = [:]
        for (k, res) in results {
            switch res {
            case .success(let v): r[k] = v
            case .failure(let e): errors.append("\(k): \(e.localizedDescription)")
            }
        }
        var resources: [CloudResource] = []

        // EC2
        let insts = (r["instances"] ?? [:]).a("Reservations").flatMap { $0.a("Instances") }
        let types = Array(Set(insts.compactMap { $0.s("InstanceType") }))
        var typeInfo: [String: (Double, Double)] = [:]
        if !types.isEmpty, let ti = try? cli(profile, region, ["ec2", "describe-instance-types", "--instance-types"] + types) {
            for t in ti.a("InstanceTypes") { typeInfo[t.s("InstanceType") ?? ""] = (t.d("VCpuInfo").n("DefaultVCpus") ?? 0, (t.d("MemoryInfo").n("SizeInMiB") ?? 0) / 1024) }
        }
        let cpu = cloudwatchCPU(profile, region, insts.filter { $0.d("State").s("Name") == "running" }.compactMap { $0.s("InstanceId") })
        for i in insts {
            let tags = Dictionary(i.a("Tags").map { ($0.s("Key") ?? "", $0.s("Value") ?? "") }, uniquingKeysWith: { a, _ in a })
            let id = i.s("InstanceId") ?? "", type = i.s("InstanceType") ?? "", az = i.d("Placement").s("AvailabilityZone")
            let state = i.d("State").s("Name") ?? ""
            let spot = i.s("InstanceLifecycle") == "spot"
            var hourly: Double? = nil
            if state == "running" { hourly = spot ? (Pricing.awsSpot(profile, region: region, az: az, type: type) ?? Pricing.awsOnDemand(profile, region: region, type: type)) : Pricing.awsOnDemand(profile, region: region, type: type) }
            var res = CloudResource(id: id, cloud: .aws, kind: "EC2 Instance", name: tags["Name"] ?? id, region: az ?? region, type: type,
                                    state: state, monthly: state == "running" ? hourly.map { $0 * HoursPerMonth } : 0, tags: tags)
            let ti = typeInfo[type]
            res.details = [KV("Instance ID", id), KV("Purchase", spot ? "Spot" : "On-Demand"), KV("vCPU / Memory", ti.map { "\(Int($0.0)) / \(Int($0.1)) GiB" } ?? "—"),
                           KV("Launched", i.s("LaunchTime") ?? "—"), KV("Private IP", i.s("PrivateIpAddress") ?? "—"),
                           KV("VPC / Subnet", "\(i.s("VpcId") ?? "—") / \(i.s("SubnetId") ?? "—")"),
                           KV("EKS cluster", tags["eks:cluster-name"] ?? "—"), KV("Node group", tags["eks:nodegroup-name"] ?? "—"),
                           KV("ASG", tags["aws:autoscaling:groupName"] ?? "—"), KV("Hourly price", Fmt.usd(hourly, 4))]
            if let c = cpu[id] { res.details.append(KV("CPU avg / max (14d, CloudWatch)", String(format: "%.1f%% / %.0f%% over %dh", c.avg, c.max, c.hours))) }
            if spot { res.flags.append("spot") }
            if state == "stopped" && !i.a("BlockDeviceMappings").isEmpty { res.flags.append("stopped-with-disks") }
            if let c = cpu[id], c.hours >= 72, c.avg < 10, c.max < 50, tags["eks:cluster-name"] == nil, tags["aws:autoscaling:groupName"] == nil { res.flags.append("underutilized") }
            resources.append(res)
        }
        // EBS
        for v in (r["volumes"] ?? [:]).a("Volumes") {
            let type = v.s("VolumeType") ?? "", size = v.n("Size") ?? 0, state = v.s("State") ?? ""
            let tags = Dictionary(v.a("Tags").map { ($0.s("Key") ?? "", $0.s("Value") ?? "") }, uniquingKeysWith: { a, _ in a })
            var res = CloudResource(id: v.s("VolumeId") ?? "", cloud: .aws, kind: "EBS Volume", name: tags["Name"] ?? tags["kubernetes.io/created-for/pvc/name"] ?? (v.s("VolumeId") ?? ""),
                                    region: v.s("AvailabilityZone") ?? region, type: "\(type) \(Int(size)) GiB", state: state,
                                    monthly: Pricing.awsEBS(profile, region: region, volumeType: type).map { $0 * size }, tags: tags)
            res.details = [KV("Attached to", v.a("Attachments").first?.s("InstanceId") ?? "—"), KV("Created", v.s("CreateTime") ?? "—"),
                           KV("IOPS / throughput", "\(v.i("Iops") ?? 0) / \(v.i("Throughput") ?? 0)"), KV("Encrypted", v.b("Encrypted") ? "yes" : "no")]
            if state == "available" { res.flags.append("unattached") }
            if type == "gp2" { res.flags.append("gp2") }
            resources.append(res)
        }
        // EIPs
        let ipPrice = Pricing.awsIPv4(profile, region: region)
        for a in (r["addresses"] ?? [:]).a("Addresses") {
            var res = CloudResource(id: a.s("AllocationId") ?? a.s("PublicIp") ?? "", cloud: .aws, kind: "Elastic IP", name: a.s("PublicIp") ?? "",
                                    region: region, type: "public IPv4", state: a.s("AssociationId") == nil ? "idle" : "associated",
                                    monthly: ipPrice.map { $0 * HoursPerMonth })
            res.details = [KV("Instance", a.s("InstanceId") ?? "—"), KV("ENI", a.s("NetworkInterfaceId") ?? "—")]
            if a.s("AssociationId") == nil { res.flags.append("idle") }
            resources.append(res)
        }
        // NAT
        let natPrice = Pricing.awsNAT(profile, region: region)
        for n in (r["nat"] ?? [:]).a("NatGateways") {
            let tags = Dictionary(n.a("Tags").map { ($0.s("Key") ?? "", $0.s("Value") ?? "") }, uniquingKeysWith: { a, _ in a })
            let st = n.s("State") ?? ""
            var res = CloudResource(id: n.s("NatGatewayId") ?? "", cloud: .aws, kind: "NAT Gateway", name: tags["Name"] ?? (n.s("NatGatewayId") ?? ""),
                                    region: region, type: n.s("ConnectivityType") ?? "", state: st,
                                    monthly: st == "available" ? natPrice.map { $0 * HoursPerMonth } : 0)
            res.details = [KV("VPC", n.s("VpcId") ?? "—"), KV("Note", "Fixed hourly cost only; data processing billed per GB")]
            resources.append(res)
        }
        // EKS
        let eksPrice = Pricing.awsEKS(profile, region: region)
        for name in (r["eks"] ?? [:]).strs("clusters") {
            let c = (try? cli(profile, region, ["eks", "describe-cluster", "--name", name]))?.d("cluster") ?? [:]
            let ngs = (try? cli(profile, region, ["eks", "list-nodegroups", "--cluster-name", name]))?.strs("nodegroups") ?? []
            var res = CloudResource(id: c.s("arn") ?? name, cloud: .aws, kind: "EKS Cluster", name: name, region: region,
                                    type: "Kubernetes \(c.s("version") ?? "?")", state: c.s("status") ?? "", monthly: eksPrice.map { $0 * HoursPerMonth })
            res.details = [KV("Control plane", "\(Fmt.usd(eksPrice, 2))/h (list price)")]
            for ng in ngs {
                let d = (try? cli(profile, region, ["eks", "describe-nodegroup", "--cluster-name", name, "--nodegroup-name", ng]))?.d("nodegroup") ?? [:]
                let sc = d.d("scalingConfig")
                res.details.append(KV("Node group \(ng)", "\(d.s("capacityType") ?? "") \(d.strs("instanceTypes").joined(separator: ",")) desired \(sc.i("desiredSize") ?? 0) (min \(sc.i("minSize") ?? 0), max \(sc.i("maxSize") ?? 0))"))
            }
            resources.append(res)
        }
        // ELB
        for lb in (r["elb"] ?? [:]).a("LoadBalancers") {
            let type = lb.s("Type") ?? ""
            resources.append(CloudResource(id: lb.s("LoadBalancerArn") ?? "", cloud: .aws, kind: "Load Balancer", name: lb.s("LoadBalancerName") ?? "",
                                           region: region, type: type, state: lb.d("State").s("Code") ?? "",
                                           monthly: Pricing.awsLB(profile, region: region, type: type).map { $0 * HoursPerMonth },
                                           details: [KV("Scheme", lb.s("Scheme") ?? ""), KV("DNS", lb.s("DNSName") ?? ""), KV("Note", "Fixed hourly cost only; LCU usage extra")]))
        }
        // S3 & RDS (cost from billing)
        for b in (r["s3"] ?? [:]).a("Buckets") {
            resources.append(CloudResource(id: "s3:" + (b.s("Name") ?? ""), cloud: .aws, kind: "S3 Bucket", name: b.s("Name") ?? "", region: "global",
                                           type: "bucket", state: "active", monthly: nil, details: [KV("Created", b.s("CreationDate") ?? "—"), KV("Cost", "See billing (per-bucket cost needs Storage Lens/CUR)")]))
        }
        for d in (r["rds"] ?? [:]).a("DBInstances") {
            resources.append(CloudResource(id: d.s("DBInstanceArn") ?? "", cloud: .aws, kind: "RDS Instance", name: d.s("DBInstanceIdentifier") ?? "",
                                           region: d.s("AvailabilityZone") ?? region, type: d.s("DBInstanceClass") ?? "", state: d.s("DBInstanceStatus") ?? "",
                                           monthly: nil, details: [KV("Engine", "\(d.s("Engine") ?? "") \(d.s("EngineVersion") ?? "")"), KV("Multi-AZ", d.b("MultiAZ") ? "yes" : "no"),
                                                                   KV("Storage", "\(d.i("AllocatedStorage") ?? 0) GiB \(d.s("StorageType") ?? "")")]))
        }

        let acct = CloudAccount(cloud: .aws, key: profile, name: profile, isDefault: false)
        return CloudSnapshot(cloud: .aws, account: acct,
                             identity: [KV("Account", account), KV("Alias", alias ?? "—"), KV("Principal", (ident.s("Arn") ?? "").components(separatedBy: ":").last ?? ""),
                                        KV("Profile", profile), KV("Region", region)],
                             resources: resources, billing: billing(profile: profile, account: account), errors: errors, collectedAt: Date())
    }

    struct CPUStat { let avg: Double; let max: Double; let hours: Int }

    static func cloudwatchCPU(_ profile: String, _ region: String, _ ids: [String]) -> [String: CPUStat] {
        guard !ids.isEmpty else { return [:] }
        let end = Date(), start = end.addingTimeInterval(-14 * 86400)
        var out: [String: CPUStat] = [:]
        for chunk in stride(from: 0, to: ids.count, by: 200).map({ Array(ids[$0..<min($0 + 200, ids.count)]) }) {
            var q: [J] = []
            for (n, id) in chunk.enumerated() {
                for (stat, pfx) in [("Average", "a"), ("Maximum", "m")] {
                    q.append(["Id": "\(pfx)\(n)", "MetricStat": ["Metric": ["Namespace": "AWS/EC2", "MetricName": "CPUUtilization",
                              "Dimensions": [["Name": "InstanceId", "Value": id]]], "Period": 3600, "Stat": stat], "ReturnData": true])
                }
            }
            guard let data = try? JSONSerialization.data(withJSONObject: q), let qs = String(data: data, encoding: .utf8),
                  let r = try? cli(profile, region, ["cloudwatch", "get-metric-data", "--metric-data-queries", qs,
                                                      "--start-time", isoParser.string(from: start), "--end-time", isoParser.string(from: end)], timeout: 60) else { continue }
            var avg: [Int: [Double]] = [:], mx: [Int: [Double]] = [:]
            for m in r.a("MetricDataResults") {
                guard let id = m.s("Id"), let n = Int(id.dropFirst()) else { continue }
                let vals = (m["Values"] as? [NSNumber] ?? []).map(\.doubleValue)
                if id.hasPrefix("a") { avg[n] = vals } else { mx[n] = vals }
            }
            for (n, id) in chunk.enumerated() {
                guard let a = avg[n], !a.isEmpty else { continue }
                out[id] = CPUStat(avg: a.reduce(0, +) / Double(a.count), max: mx[n]?.max() ?? a.max() ?? 0, hours: a.count)
            }
        }
        return out
    }

    static func billing(profile: String, account: String) -> BillingSummary {
        let key = "aws-billing-\(account)"
        if let cached = DiskCache.shared.get(key, maxAge: 12 * 3600) as? J { return decodeBilling(cached, DiskCache.shared.age(key)) }
        var raw: J = [:]
        let cal = Calendar(identifier: .gregorian)
        let today = Date()
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"; df.timeZone = TimeZone(identifier: "UTC")
        let monthStart = cal.date(from: cal.dateComponents([.year, .month], from: today))!
        let prevStart = cal.date(byAdding: .month, value: -1, to: monthStart)!
        let start30 = cal.date(byAdding: .day, value: -30, to: today)!
        do {
            let daily = try cli(profile, "us-east-1", ["ce", "get-cost-and-usage", "--time-period", "Start=\(df.string(from: start30)),End=\(df.string(from: today))",
                                                       "--granularity", "DAILY", "--metrics", "UnblendedCost", "--group-by", "Type=DIMENSION,Key=SERVICE"])
            var days: [[Any]] = [], svc: [String: Double] = [:]
            for r in daily.a("ResultsByTime") {
                var tot = 0.0
                for g in r.a("Groups") {
                    let v = g.d("Metrics").d("UnblendedCost").n("Amount") ?? 0
                    tot += v; svc[(g["Keys"] as? [String])?.first ?? "?", default: 0] += v
                }
                days.append([r.d("TimePeriod").s("Start") ?? "", tot])
            }
            let endM = cal.isDate(today, inSameDayAs: monthStart) ? cal.date(byAdding: .day, value: 1, to: today)! : today
            let monthly = try cli(profile, "us-east-1", ["ce", "get-cost-and-usage", "--time-period", "Start=\(df.string(from: prevStart)),End=\(df.string(from: endM))",
                                                         "--granularity", "MONTHLY", "--metrics", "UnblendedCost"])
            let months = monthly.a("ResultsByTime").map { $0.d("Total").d("UnblendedCost").n("Amount") ?? 0 }
            raw = ["ok": true, "daily": days, "services": svc, "prev": months.first ?? 0, "mtd": months.count > 1 ? months[1] : (months.first ?? 0)]
            let nextMonth = cal.date(byAdding: .month, value: 1, to: monthStart)!
            if let f = try? cli(profile, "us-east-1", ["ce", "get-cost-forecast", "--time-period", "Start=\(df.string(from: today)),End=\(df.string(from: nextMonth))",
                                                       "--metric", "UNBLENDED_COST", "--granularity", "MONTHLY"]) {
                raw["forecast"] = f.d("Total").n("Amount")
            }
        } catch {
            raw = ["ok": false, "error": error.localizedDescription]
        }
        DiskCache.shared.put(key, raw)
        return decodeBilling(raw, Date())
    }

    private static func decodeBilling(_ r: J, _ at: Date?) -> BillingSummary {
        var b = BillingSummary(fetchedAt: at)
        guard r.b("ok") else {
            b.message = r.s("error")
            b.howToEnable = "Enable Cost Explorer (Billing console → Cost Explorer) and grant ce:GetCostAndUsage / ce:GetCostForecast. In an AWS Organization, member accounts may need the payer account to share cost data."
            return b
        }
        b.available = true
        b.monthToDate = r.n("mtd"); b.previousMonth = r.n("prev"); b.forecast = r.n("forecast")
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
        b.daily = (r["daily"] as? [[Any]] ?? []).compactMap { a in
            guard a.count == 2, let s = a[0] as? String, let d = df.date(from: s) else { return nil }
            return (d, (a[1] as? NSNumber)?.doubleValue ?? 0)
        }
        b.byService = (r["services"] as? [String: Any] ?? [:]).compactMap { k, v in (v as? NSNumber).map { (k, $0.doubleValue) } }.sorted { $0.1 > $1.1 }
        if abs(b.monthToDate ?? 0) < 1 { b.message = "Cost Explorer reports ~$0. This account may be an Organization member (billing visible from the payer account) or covered by credits." }
        return b
    }
}
