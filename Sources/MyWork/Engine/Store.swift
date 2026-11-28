import Foundation
import SwiftUI

@MainActor
final class Store: ObservableObject {
    // Kubernetes
    @Published var contexts: [KubeContext] = []
    @Published var contextName: String? { didSet { UserDefaults.standard.set(contextName, forKey: "context") } }
    @Published var kube: KubeSnapshot?
    @Published var kubeLoading = false
    @Published var kubeError: String?
    @Published var kubeRecs: [Recommendation] = []

    // Clouds
    @Published var accounts: [Cloud: [CloudAccount]] = [:]
    @Published var selected: [Cloud: String] = [:]
    @Published var awsRegion: String { didSet { UserDefaults.standard.set(awsRegion, forKey: "awsRegion") } }
    @Published var clouds: [Cloud: CloudSnapshot] = [:]
    @Published var cloudLoading: Set<Cloud> = []
    @Published var cloudError: [Cloud: String] = [:]
    @Published var cloudRecs: [Cloud: [Recommendation]] = [:]

    // Settings
    @Published var k8sInterval: Double { didSet { UserDefaults.standard.set(k8sInterval, forKey: "k8sInterval"); schedule() } }
    @Published var cloudInterval: Double { didSet { UserDefaults.standard.set(cloudInterval, forKey: "cloudInterval"); schedule() } }
    @Published var retentionDays: Int { didSet { UserDefaults.standard.set(retentionDays, forKey: "retentionDays") } }
    @Published var minCapacity: [String: Int] { didSet { UserDefaults.standard.set(minCapacity, forKey: "minCapacity"); recomputeKubeRecs() } }
    @Published var groupPurpose: [String: String] { didSet { UserDefaults.standard.set(groupPurpose, forKey: "groupPurpose") } }

    @Published var tools: [(Tool, String?)] = []
    private var k8sTimer: Timer?
    private var cloudTimer: Timer?
    private var lastSample = Date.distantPast

    var allRecs: [Recommendation] {
        (kubeRecs + Cloud.allCases.flatMap { cloudRecs[$0] ?? [] }).sorted { ($0.monthlySavings ?? -1) > ($1.monthlySavings ?? -1) }
    }
    var context: KubeContext? { contexts.first { $0.name == contextName } }

    init() {
        let d = UserDefaults.standard
        contextName = d.string(forKey: "context")
        awsRegion = d.string(forKey: "awsRegion") ?? (ProcessInfo.processInfo.environment["AWS_REGION"] ?? "us-east-1")
        k8sInterval = d.object(forKey: "k8sInterval") as? Double ?? 60
        cloudInterval = d.object(forKey: "cloudInterval") as? Double ?? 900
        retentionDays = d.object(forKey: "retentionDays") as? Int ?? 14
        minCapacity = d.dictionary(forKey: "minCapacity") as? [String: Int] ?? [:]
        groupPurpose = d.dictionary(forKey: "groupPurpose") as? [String: String] ?? [:]
        for c in [Cloud.aws, .azure, .gcp] { if let v = d.string(forKey: "account-\(c.rawValue)") { selected[c] = v } }
    }

    func start() {
        Task.detached(priority: .userInitiated) {
            let t = Tool.allCases.map { ($0, Shell.locate($0)) }
            await MainActor.run { self.tools = t }
        }
        loadContexts()
        loadAccounts()
        schedule()
    }

    func schedule() {
        k8sTimer?.invalidate(); cloudTimer?.invalidate()
        k8sTimer = Timer.scheduledTimer(withTimeInterval: max(15, k8sInterval), repeats: true) { _ in Task { @MainActor in self.refreshKube() } }
        cloudTimer = Timer.scheduledTimer(withTimeInterval: max(120, cloudInterval), repeats: true) { _ in Task { @MainActor in self.refreshClouds() } }
    }

    func selectAccount(_ cloud: Cloud, _ key: String) {
        selected[cloud] = key
        UserDefaults.standard.set(key, forKey: "account-\(cloud.rawValue)")
        refreshCloud(cloud)
    }

    // MARK: Kubernetes
    func loadContexts() {
        Task.detached(priority: .userInitiated) {
            let res = Result { try Kube.contexts() }
            await MainActor.run {
                switch res {
                case .success(let ctxs):
                    self.contexts = ctxs
                    if self.contextName == nil || !ctxs.contains(where: { $0.name == self.contextName }) {
                        self.contextName = ctxs.first(where: \.isCurrent)?.name ?? ctxs.first?.name
                    }
                    self.refreshKube()
                case .failure(let e): self.kubeError = e.localizedDescription
                }
            }
        }
    }

    func switchContext(_ name: String) {
        contextName = name
        kube = nil
        kubeRecs = []
        refreshKube()
    }

    func refreshKube() {
        guard let ctx = context, !kubeLoading else { return }
        kubeLoading = true
        let awsProfile = ctx.awsProfile ?? (selected[.aws] ?? "default")
        let minCap = minCapacity, retention = retentionDays
        let sample = Date().timeIntervalSince(lastSample) >= 300
        if sample { lastSample = Date() }
        Task.detached(priority: .userInitiated) {
            let res = Result { () -> KubeSnapshot in
                var s = try Kube.collect(ctx)
                CostEngine.allocate(&s, awsProfile: awsProfile)
                if sample { History.shared.record(s, retentionDays: retention) }
                return s
            }
            let recs = (try? res.get()).map { Advisor.kubernetes($0, minCapacity: minCap) } ?? []
            await MainActor.run {
                self.kubeLoading = false
                guard ctx.name == self.contextName else { return }
                switch res {
                case .success(let s): self.kube = s; self.kubeError = nil; self.kubeRecs = recs
                case .failure(let e): self.kubeError = e.localizedDescription
                }
            }
        }
    }

    func recomputeKubeRecs() {
        guard let s = kube else { return }
        let minCap = minCapacity
        Task.detached { let r = Advisor.kubernetes(s, minCapacity: minCap); await MainActor.run { self.kubeRecs = r } }
    }

    // MARK: Clouds
    func loadAccounts() {
        for cloud in [Cloud.aws, .azure, .gcp] {
            Task.detached(priority: .utility) {
                let accts: [CloudAccount]
                switch cloud {
                case .aws: accts = AWS.profiles()
                case .azure: accts = Azure.subscriptions()
                case .gcp: accts = GCP.projects()
                case .other: accts = []
                }
                await MainActor.run {
                    self.accounts[cloud] = accts
                    if self.selected[cloud] == nil || !accts.contains(where: { $0.key == self.selected[cloud] }) {
                        var def = accts.first(where: \.isDefault)?.key ?? accts.first?.key
                        if cloud == .aws, let p = self.context?.awsProfile, accts.contains(where: { $0.key == p }) { def = p }
                        self.selected[cloud] = def
                    }
                    if accts.isEmpty { self.cloudError[cloud] = "No \(cloud.rawValue) login found. Sign in with \(cloud == .aws ? "aws configure / aws sso login" : cloud == .azure ? "az login" : "gcloud auth login")." }
                    else { self.refreshCloud(cloud) }
                }
            }
        }
    }

    func refreshClouds() { for c in [Cloud.aws, .azure, .gcp] { refreshCloud(c) } }

    func refreshCloud(_ cloud: Cloud, forceBilling: Bool = false) {
        guard let key = selected[cloud], !cloudLoading.contains(cloud), let acct = accounts[cloud]?.first(where: { $0.key == key }) else { return }
        cloudLoading.insert(cloud)
        let region = awsRegion
        let k8sIDs = Set(kube?.nodes.compactMap(\.instanceID) ?? [])
        Task.detached(priority: .utility) {
            if forceBilling {
                // Billing is cached 12h on disk; force by expiring the cache entry.
                let dir = DiskCache.shared.dir.appendingPathComponent("cache")
                for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where f.contains("billing") {
                    try? FileManager.default.removeItem(at: dir.appendingPathComponent(f))
                }
            }
            let res = Result { () -> CloudSnapshot in
                switch cloud {
                case .aws: return try AWS.collect(profile: acct.key, region: region)
                case .azure: return try Azure.collect(subscription: acct)
                case .gcp: return try GCP.collect(project: acct)
                case .other: throw ShellError.notInstalled("other")
                }
            }
            let recs = (try? res.get()).map { Advisor.cloud($0, k8sNodeIDs: k8sIDs) } ?? []
            await MainActor.run {
                self.cloudLoading.remove(cloud)
                switch res {
                case .success(let s): self.clouds[cloud] = s; self.cloudError[cloud] = nil; self.cloudRecs[cloud] = recs
                case .failure(let e): self.cloudError[cloud] = e.localizedDescription
                }
            }
        }
    }

    func refreshAll() {
        refreshKube()
        refreshClouds()
    }
}
