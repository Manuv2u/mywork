import Foundation

/// `MyWork --selftest`: runs every collector headless and prints a summary (no UI). Read-only.
enum SelfTest {
    static func run() {
        func line(_ s: String) { FileHandle.standardOutput.write((s + "\n").data(using: .utf8)!) }
        // Policy self-check: mutating commands must be rejected.
        let blocked: [(Tool, [String])] = [(.kubectl, ["delete", "pod", "x"]), (.kubectl, ["scale", "deploy", "x"]), (.kubectl, ["config", "view", "--raw"]),
                                           (.aws, ["ec2", "terminate-instances"]), (.aws, ["secretsmanager", "get-secret-value"]), (.aws, ["eks", "update-nodegroup-config"]),
                                           (.az, ["vm", "delete"]), (.az, ["storage", "account", "keys", "list"]), (.az, ["aks", "get-credentials"]),
                                           (.az, ["rest", "--method", "put", "--url", "https://management.azure.com/x"]),
                                           (.gcloud, ["compute", "instances", "delete"]), (.gcloud, ["container", "clusters", "get-credentials"])]
        let leaks = blocked.filter { (try? ReadOnlyPolicy.check($0.0, $0.1)) != nil }
        line("policy: \(blocked.count - leaks.count)/\(blocked.count) mutating commands blocked" + (leaks.isEmpty ? "" : " LEAK: \(leaks)"))
        for t in Tool.allCases { line("tool \(t.rawValue): \(Shell.locate(t) ?? "missing")") }
        do {
            let ctxs = try Kube.contexts()
            line("kube contexts: \(ctxs.count) (" + Dictionary(grouping: ctxs, by: \.cloud).map { "\($0.key.rawValue) \($0.value.count)" }.joined(separator: ", ") + ")")
            let wanted = CommandLine.arguments.drop { $0 != "--context" }.dropFirst().first
            if let ctx = ctxs.first(where: { $0.name == wanted }) ?? ctxs.first(where: \.isCurrent) {
                var s = try Kube.collect(ctx)
                CostEngine.allocate(&s, awsProfile: ctx.awsProfile ?? "default")
                line("[\(ctx.name)] nodes \(s.nodes.count) pods \(s.pods.count) workloads \(s.workloads.count) metrics=\(s.metricsSource ?? "none") cluster $\(Int(s.totals.monthly))/mo idle $\(Int(s.totals.idle * HoursPerMonth))/mo unpriced \(s.totals.unpriced)")
                for n in s.nodes.prefix(3) { line("  node \(n.name) \(n.instanceType ?? "?") \(n.capacityType) cpu \(Fmt.pct(n.cpuUtil)) \(Fmt.usd(n.price?.hourly, 4))/h (\(n.price?.method ?? ""))") }
                line("  recs: \(Advisor.kubernetes(s, minCapacity: [:]).count); errors: \(s.errors)")
            }
        } catch { line("kube error: \(error.localizedDescription)") }
        let only = CommandLine.arguments.drop { $0 != "--clouds" }.dropFirst().first?.split(separator: ",").map(String.init)
        for cloud in [Cloud.aws, .azure, .gcp] where only == nil || only!.contains(cloud.rawValue.lowercased()) {
            let t0 = Date()
            let accts = cloud == .aws ? AWS.profiles() : cloud == .azure ? Azure.subscriptions() : GCP.projects()
            guard let a = accts.first(where: \.isDefault) ?? accts.first else { line("\(cloud.rawValue): no accounts"); continue }
            do {
                let s: CloudSnapshot = switch cloud {
                case .aws: try AWS.collect(profile: CommandLine.arguments.drop { $0 != "--aws-profile" }.dropFirst().first ?? a.key, region: "us-east-1")
                case .azure: try Azure.collect(subscription: a)
                default: try GCP.collect(project: a)
                }
                let kinds = Dictionary(grouping: s.resources, by: \.kind).map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: ", ")
                line("\(cloud.rawValue) [\(s.account.name)] \(accts.count) accounts · \(s.resources.count) resources (\(kinds)) · est $\(Int(s.estimatedMonthly))/mo · billing \(s.billing.available ? "MTD \(Fmt.usd(s.billing.monthToDate))" : "n/a: \(s.billing.message?.prefix(90) ?? "")") · recs \(Advisor.cloud(s, k8sNodeIDs: []).count) · \(Int(Date().timeIntervalSince(t0)))s")
                for r in s.resources.filter({ ["Compute Instance", "Virtual Machine", "Managed Disk", "Persistent Disk"].contains($0.kind) }).prefix(4) { line("  \(r.kind) \(r.name) \(r.type) \(r.state) \(Fmt.usd(r.monthly))/mo \(r.flags)") }
                for e in s.errors.prefix(3) { line("  ! \(e.prefix(160))") }
            } catch { line("\(cloud.rawValue) error: \(error.localizedDescription.prefix(200))") }
        }
    }
}
