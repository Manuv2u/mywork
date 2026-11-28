import Foundation

/// Read-only Kubernetes collection via `kubectl` (uses ~/.kube/config and its auth plugins).
enum Kube {
    static func contexts() throws -> [KubeContext] {
        // `config view` (without --raw) redacts all credential material.
        let cfg = asJ(try Shell.json(.kubectl, ["config", "view", "-o", "json"], timeout: 20))
        let current = cfg.s("current-context")
        var users: [String: J] = [:]
        for u in cfg.a("users") { if let n = u.s("name") { users[n] = u.d("user") } }
        var servers: [String: String] = [:]
        for c in cfg.a("clusters") { if let n = c.s("name") { servers[n] = c.d("cluster").s("server") ?? "" } }
        return cfg.a("contexts").compactMap { c in
            guard let name = c.s("name") else { return nil }
            let ctx = c.d("context")
            let cluster = ctx.s("cluster") ?? ""
            let user = users[ctx.s("user") ?? ""] ?? [:]
            let exec = user.d("exec")
            let cmd = exec.s("command").map { ($0 as NSString).lastPathComponent }
            let args = exec.strs("args")
            var env: [String: String] = [:]
            for e in exec.a("env") { if let k = e.s("name") { env[k] = e.s("value") } }
            func arg(_ flag: String) -> String? {
                guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
                return args[i + 1]
            }
            let server = servers[cluster] ?? ""
            var cloud: Cloud = .other
            var region: String? = nil
            var clusterName = cluster
            if cluster.hasPrefix("arn:aws") || cmd == "aws" || cmd == "aws-iam-authenticator" || server.contains(".eks.amazonaws.com") {
                cloud = .aws
                let parts = cluster.split(separator: ":")
                if parts.count >= 6 { region = String(parts[3]); clusterName = String(cluster.split(separator: "/").last ?? "") }
                region = arg("--region") ?? region
                clusterName = arg("--cluster-name") ?? clusterName
            } else if cluster.hasPrefix("gke_") || cmd == "gke-gcloud-auth-plugin" {
                cloud = .gcp
                let p = cluster.split(separator: "_")
                if p.count >= 4 { region = String(p[2]); clusterName = p[3...].joined(separator: "_") }
            } else if server.contains(".azmk8s.io") || cmd == "kubelogin" {
                cloud = .azure
            }
            return KubeContext(name: name, cluster: cluster, cloud: cloud, authPlugin: cmd, awsProfile: env["AWS_PROFILE"] ?? arg("--profile"),
                               region: region, clusterName: clusterName, isCurrent: name == current)
        }
    }

    private static func get(_ ctx: String, _ what: String, allNS: Bool = true, timeout: TimeInterval = 60) throws -> [J] {
        var args = ["get", what, "-o", "json", "--context", ctx, "--request-timeout=40s"]
        if allNS { args.append("-A") }
        return asJ(try Shell.json(.kubectl, args, timeout: timeout)).a("items")
    }

    private static func raw(_ ctx: String, _ path: String) throws -> J {
        asJ(try Shell.json(.kubectl, ["get", "--raw", path, "--context", ctx, "--request-timeout=20s"], timeout: 30))
    }

    static func nodeGroup(_ l: [String: String]) -> String? {
        for k in ["eks.amazonaws.com/nodegroup", "karpenter.sh/nodepool", "cloud.google.com/gke-nodepool",
                  "kubernetes.azure.com/agentpool", "agentpool", "alpha.eksctl.io/nodegroup-name", "nodepool"] {
            if let v = l[k], !v.isEmpty { return v }
        }
        return nil
    }

    static func capacityType(_ l: [String: String]) -> String {
        if let v = (l["eks.amazonaws.com/capacityType"] ?? l["karpenter.sh/capacity-type"])?.lowercased() {
            return v.contains("spot") ? "Spot" : "On-Demand"
        }
        if l["kubernetes.azure.com/scalesetpriority"]?.lowercased() == "spot" { return "Spot" }
        if l["cloud.google.com/gke-spot"] == "true" || l["cloud.google.com/gke-preemptible"] == "true" { return "Spot" }
        if l["kubernetes.azure.com/agentpool"] != nil || l["cloud.google.com/gke-nodepool"] != nil { return "On-Demand" }
        return "Unknown"
    }

    static func collect(_ ctx: KubeContext) throws -> KubeSnapshot {
        let c = ctx.name
        var errors: [String] = []
        let jobs: [() -> Result<[J], Error>] = [
            { Result { try get(c, "nodes", allNS: false) } },
            { Result { try get(c, "pods", timeout: 90) } },
            { Result { try get(c, "deployments,statefulsets,daemonsets,replicasets") } },
            { Result { try get(c, "jobs,cronjobs") } },
            { Result { try get(c, "persistentvolumeclaims") } },
            { Result { try get(c, "persistentvolumes", allNS: false) } },
            { Result { try get(c, "namespaces", allNS: false) } },
        ]
        let res = parallel(jobs)
        func val(_ i: Int, _ label: String) -> [J] {
            switch res[i] {
            case .success(let v): return v
            case .failure(let e): errors.append("\(label): \(e.localizedDescription)"); return []
            }
        }
        let nodesRaw = val(0, "nodes")
        if nodesRaw.isEmpty, case .failure(let e) = res[0] { throw e }
        let podsRaw = val(1, "pods"), appsRaw = val(2, "workloads"), batchRaw = val(3, "jobs"),
            pvcRaw = val(4, "pvcs"), pvRaw = val(5, "pvs"), nsRaw = val(6, "namespaces")
        let version = (try? asJ(Shell.json(.kubectl, ["version", "-o", "json", "--context", c, "--request-timeout=15s"], timeout: 20)))?.d("serverVersion").s("gitVersion")

        // ---- live metrics: metrics.k8s.io, else kubelet Summary API via node proxy
        var nodeUse: [String: (Double?, Double?)] = [:]
        var ctrUse: [String: [String: (Double?, Double?)]] = [:]   // "ns/pod" -> container -> (cpu m, mem b)
        var source: String? = nil
        var warning: String? = nil
        if let nm = try? raw(c, "/apis/metrics.k8s.io/v1beta1/nodes"), let pm = try? raw(c, "/apis/metrics.k8s.io/v1beta1/pods") {
            for i in nm.a("items") { nodeUse[i.d("metadata").s("name") ?? ""] = (Units.cpuMilli(i.d("usage")["cpu"]), Units.bytes(i.d("usage")["memory"])) }
            for i in pm.a("items") {
                let key = "\(i.d("metadata").s("namespace") ?? "")/\(i.d("metadata").s("name") ?? "")"
                var m: [String: (Double?, Double?)] = [:]
                for ct in i.a("containers") { m[ct.s("name") ?? ""] = (Units.cpuMilli(ct.d("usage")["cpu"]), Units.bytes(ct.d("usage")["memory"])) }
                ctrUse[key] = m
            }
            source = "metrics.k8s.io (metrics-server)"
        } else {
            let names = nodesRaw.compactMap { $0.d("metadata").s("name") }
            let summaries = parallel(names.map { n in { (n, try? raw(c, "/api/v1/nodes/\(n)/proxy/stats/summary")) } })
            for (n, s) in summaries {
                guard let s else { continue }
                let nd = s.d("node")
                nodeUse[n] = (nd.d("cpu").n("usageNanoCores").map { $0 / 1e6 }, nd.d("memory").n("workingSetBytes"))
                for p in s.a("pods") {
                    let ref = p.d("podRef")
                    var m: [String: (Double?, Double?)] = [:]
                    for ct in p.a("containers") { m[ct.s("name") ?? ""] = (ct.d("cpu").n("usageNanoCores").map { $0 / 1e6 }, ct.d("memory").n("workingSetBytes")) }
                    ctrUse["\(ref.s("namespace") ?? "")/\(ref.s("name") ?? "")"] = m
                }
            }
            if !nodeUse.isEmpty {
                source = "kubelet Summary API (node proxy)"
                warning = "metrics-server is not installed; live usage comes from the kubelet Summary API."
            } else {
                warning = "No live metrics: metrics-server is not installed and the kubelet Summary API (nodes/proxy) is not accessible. Usage is shown as unavailable."
            }
        }

        // ---- owner resolution
        var rsOwner: [String: (String, String)] = [:], jobOwner: [String: (String, String)] = [:]
        for i in appsRaw where i.s("kind") == "ReplicaSet" {
            let m = i.d("metadata")
            if let o = m.a("ownerReferences").first { rsOwner["\(m.s("namespace") ?? "")/\(m.s("name") ?? "")"] = (o.s("kind") ?? "", o.s("name") ?? "") }
        }
        for i in batchRaw where i.s("kind") == "Job" {
            let m = i.d("metadata")
            if let o = m.a("ownerReferences").first { jobOwner["\(m.s("namespace") ?? "")/\(m.s("name") ?? "")"] = (o.s("kind") ?? "", o.s("name") ?? "") }
        }

        // ---- pods
        var pods: [KPod] = []
        for p in podsRaw {
            let m = p.d("metadata"), spec = p.d("spec"), st = p.d("status")
            let ns = m.s("namespace") ?? "", name = m.s("name") ?? ""
            var wk = "Pod", wn = name
            if let o = m.a("ownerReferences").first {
                wk = o.s("kind") ?? "Pod"; wn = o.s("name") ?? name
                if wk == "ReplicaSet", let parent = rsOwner["\(ns)/\(wn)"] { (wk, wn) = parent }
                if wk == "Job", let parent = jobOwner["\(ns)/\(wn)"] { (wk, wn) = parent }
            }
            if m.strMap("labels")["workflows.argoproj.io/workflow"] != nil && wk == "Pod" { wk = "Workflow"; wn = m.strMap("labels")["workflows.argoproj.io/workflow"] ?? wn }
            var statuses: [String: J] = [:]
            for cs in st.a("containerStatuses") { statuses[cs.s("name") ?? ""] = cs }
            let use = ctrUse["\(ns)/\(name)"] ?? [:]
            var status = st.s("reason") ?? st.s("phase") ?? "Unknown"
            if m["deletionTimestamp"] != nil { status = "Terminating" }
            let containers: [KContainer] = spec.a("containers").map { ct in
                let cn = ct.s("name") ?? ""
                let req = ct.d("resources").d("requests"), lim = ct.d("resources").d("limits")
                let cs = statuses[cn] ?? [:]
                var state = "unknown"
                let s = cs.d("state")
                if !s.d("running").isEmpty { state = "running" }
                else if !s.d("waiting").isEmpty { state = s.d("waiting").s("reason") ?? "waiting"; if status == "Running" || status == "Pending" { status = state } }
                else if !s.d("terminated").isEmpty { state = s.d("terminated").s("reason") ?? "terminated" }
                let lt = cs.d("lastState").d("terminated")
                let last = lt.isEmpty ? nil : "\(lt.s("reason") ?? "?") (exit \(lt.i("exitCode") ?? 0)) at \(lt.s("finishedAt") ?? "?")"
                return KContainer(name: cn, image: ct.s("image") ?? "", cpuReq: Units.cpuMilli(req["cpu"]), cpuLim: Units.cpuMilli(lim["cpu"]),
                                  memReq: Units.bytes(req["memory"]), memLim: Units.bytes(lim["memory"]),
                                  cpuUse: use[cn]?.0, memUse: use[cn]?.1, restarts: cs.i("restartCount") ?? 0, ready: cs.b("ready"),
                                  state: state, lastTermination: last)
            }
            let initCPU = spec.a("initContainers").map { Units.cpuMilli($0.d("resources").d("requests")["cpu"]) ?? 0 }.max() ?? 0
            let initMem = spec.a("initContainers").map { Units.bytes($0.d("resources").d("requests")["memory"]) ?? 0 }.max() ?? 0
            let phase = st.s("phase") ?? "Unknown"
            pods.append(KPod(namespace: ns, name: name, node: spec.s("nodeName"), phase: phase, status: status, workloadKind: wk, workloadName: wn,
                             qos: st.s("qosClass") ?? "", created: parseDate(m.s("creationTimestamp")), containers: containers,
                             cpuReq: max(containers.reduce(0) { $0 + ($1.cpuReq ?? 0) }, initCPU),
                             memReq: max(containers.reduce(0) { $0 + ($1.memReq ?? 0) }, initMem),
                             isDaemonSet: wk == "DaemonSet", active: phase != "Succeeded" && phase != "Failed",
                             pvcs: spec.a("volumes").compactMap { $0.d("persistentVolumeClaim").s("claimName") },
                             labels: m.strMap("labels")))
        }

        // ---- nodes
        var byNode: [String: [KPod]] = [:]
        for p in pods where p.active { if let n = p.node { byNode[n, default: []].append(p) } }
        var nodes: [KNode] = []
        for n in nodesRaw {
            let m = n.d("metadata"), spec = n.d("spec"), st = n.d("status")
            let name = m.s("name") ?? ""
            let l = m.strMap("labels")
            let pid = spec.s("providerID") ?? ""
            let cloud: Cloud = pid.hasPrefix("aws://") ? .aws : pid.hasPrefix("azure://") ? .azure : pid.hasPrefix("gce://") ? .gcp : ctx.cloud
            let instanceID: String? = pid.isEmpty ? nil : String(pid.split(separator: "/").last ?? "")
            let conds = st.a("conditions").map { KV($0.s("type") ?? "", $0.s("status") ?? "") }
            let zone = l["topology.kubernetes.io/zone"] ?? l["failure-domain.beta.kubernetes.io/zone"]
            var region = l["topology.kubernetes.io/region"] ?? l["failure-domain.beta.kubernetes.io/region"]
            if region == nil, let z = zone { region = cloud == .aws ? String(z.dropLast()) : z.split(separator: "-").dropLast().joined(separator: "-") }
            var node = KNode(name: name, cloud: cloud, instanceType: l["node.kubernetes.io/instance-type"] ?? l["beta.kubernetes.io/instance-type"],
                             zone: zone, region: region ?? ctx.region, nodegroup: nodeGroup(l), capacityType: capacityType(l),
                             providerID: pid, instanceID: instanceID, arch: l["kubernetes.io/arch"],
                             ready: conds.contains { $0.k == "Ready" && $0.v == "True" }, unschedulable: spec.b("unschedulable"),
                             conditions: conds, labels: l,
                             taints: spec.a("taints").map { "\($0.s("key") ?? "")=\($0.s("value") ?? ""):\($0.s("effect") ?? "")" },
                             cpuCap: Units.cpuMilli(st.d("capacity")["cpu"]) ?? 0, cpuAlloc: Units.cpuMilli(st.d("allocatable")["cpu"]) ?? 0,
                             memCap: Units.bytes(st.d("capacity")["memory"]) ?? 0, memAlloc: Units.bytes(st.d("allocatable")["memory"]) ?? 0,
                             podsCap: Int(Units.quantity(st.d("allocatable")["pods"]) ?? 0), created: parseDate(m.s("creationTimestamp")),
                             kubelet: st.d("nodeInfo").s("kubeletVersion"))
            let pl = byNode[name] ?? []
            node.podCount = pl.count
            node.cpuReq = pl.reduce(0) { $0 + $1.cpuReq }
            node.memReq = pl.reduce(0) { $0 + $1.memReq }
            node.cpuLim = pl.flatMap(\.containers).reduce(0) { $0 + ($1.cpuLim ?? 0) }
            node.memLim = pl.flatMap(\.containers).reduce(0) { $0 + ($1.memLim ?? 0) }
            node.cpuUse = nodeUse[name]?.0
            node.memUse = nodeUse[name]?.1
            nodes.append(node)
        }

        // ---- workloads
        func containersOf(_ tmpl: J) -> [(name: String, cpuReq: Double?, memReq: Double?, cpuLim: Double?, memLim: Double?)] {
            tmpl.d("spec").a("containers").map {
                let r = $0.d("resources").d("requests"), l = $0.d("resources").d("limits")
                return ($0.s("name") ?? "", Units.cpuMilli(r["cpu"]), Units.bytes(r["memory"]), Units.cpuMilli(l["cpu"]), Units.bytes(l["memory"]))
            }
        }
        var workloads: [KWorkload] = []
        for i in appsRaw + batchRaw {
            let kind = i.s("kind") ?? "", m = i.d("metadata"), spec = i.d("spec"), st = i.d("status")
            var desired: Int? = spec.i("replicas"), ready = st.i("readyReplicas") ?? 0, info = ""
            var tmpl = spec.d("template")
            switch kind {
            case "DaemonSet": desired = st.i("desiredNumberScheduled"); ready = st.i("numberReady") ?? 0
            case "Job": desired = spec.i("completions"); ready = st.i("succeeded") ?? 0; info = "active \(st.i("active") ?? 0) · failed \(st.i("failed") ?? 0)"
            case "CronJob": desired = nil; ready = st.a("active").count; tmpl = spec.d("jobTemplate").d("spec").d("template")
                info = "\(spec.s("schedule") ?? "")\(spec.b("suspend") ? " (suspended)" : "") · last \(st.s("lastScheduleTime") ?? "never")"
            case "ReplicaSet":
                if let o = m.a("ownerReferences").first { info = "owner \(o.s("kind") ?? "")/\(o.s("name") ?? "")" }
            default: break
            }
            workloads.append(KWorkload(kind: kind, namespace: m.s("namespace") ?? "", name: m.s("name") ?? "", desired: desired, ready: ready,
                                       info: info, containers: containersOf(tmpl)))
        }

        // ---- PVCs
        var pvHandle: [String: String] = [:]
        for pv in pvRaw {
            let s = pv.d("spec")
            if let h = s.d("csi").s("volumeHandle") ?? s.d("awsElasticBlockStore").s("volumeID") ?? s.d("gcePersistentDisk").s("pdName") ?? s.d("azureDisk").s("diskURI") {
                pvHandle[pv.d("metadata").s("name") ?? ""] = h
            }
        }
        let pvcs: [KPVC] = pvcRaw.map {
            let m = $0.d("metadata"), s = $0.d("spec"), st = $0.d("status")
            return KPVC(namespace: m.s("namespace") ?? "", name: m.s("name") ?? "", volumeHandle: pvHandle[s.s("volumeName") ?? ""],
                        size: Units.bytes(st.d("capacity")["storage"]) ?? Units.bytes(s.d("resources").d("requests")["storage"]),
                        storageClass: s.s("storageClassName"), phase: st.s("phase") ?? "")
        }

        return KubeSnapshot(context: ctx, version: version, nodes: nodes, pods: pods, workloads: workloads,
                            namespaces: nsRaw.compactMap { $0.d("metadata").s("name") }.sorted(), pvcs: pvcs,
                            metricsSource: source, metricsWarning: warning, errors: errors, collectedAt: Date())
    }

    static func events(context: String, namespace: String, pod: String) -> [KV] {
        guard let items = try? asJ(Shell.json(.kubectl, ["get", "events", "-n", namespace, "--field-selector", "involvedObject.name=\(pod)",
                                                         "-o", "json", "--context", context, "--request-timeout=15s"], timeout: 20)).a("items") else { return [] }
        return items.sorted { ($0.s("lastTimestamp") ?? "") > ($1.s("lastTimestamp") ?? "") }.prefix(30).map {
            KV("\($0.s("type") ?? "") \($0.s("reason") ?? "") ×\($0.i("count") ?? 1) · \($0.s("lastTimestamp") ?? "")", $0.s("message") ?? "")
        }
    }
}
