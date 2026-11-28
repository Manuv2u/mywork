import Foundation

/// The CLI tools MyWork reads through. Each uses the machine's existing login/credentials.
enum Tool: String, CaseIterable {
    case kubectl, aws, az, gcloud
}

enum ShellError: LocalizedError {
    case notAllowed(String)
    case notInstalled(String)
    case failed(String, Int32, String)
    case timeout(String)
    case badJSON(String)

    var errorDescription: String? {
        switch self {
        case .notAllowed(let c): return "Blocked by read-only policy: \(c)"
        case .notInstalled(let t): return "\(t) is not installed or not on PATH"
        case .failed(let c, let code, let err): return "\(c) failed (exit \(code)): \(Redact.text(err))"
        case .timeout(let c): return "\(c) timed out"
        case .badJSON(let c): return "\(c) returned invalid JSON"
        }
    }
}

/// Hard read-only guard. Every command MyWork runs passes through here.
/// Only list/get/describe/show style verbs on an explicit allowlist are permitted;
/// anything that could mutate infrastructure or reveal secrets is rejected.
enum ReadOnlyPolicy {
    static let secretWords = ["secret", "keys", "key-", "credential", "connection-string", "password", "token", "sas"]

    static func leadingWords(_ args: [String]) -> [String] {
        var out: [String] = []
        for a in args { if a.hasPrefix("-") { break }; out.append(a) }
        return out
    }

    static func check(_ tool: Tool, _ args: [String]) throws {
        let w = leadingWords(args)
        let desc = "\(tool.rawValue) \(w.joined(separator: " "))"
        func deny() throws { throw ShellError.notAllowed(desc) }
        switch tool {
        case .kubectl:
            guard let v = w.first else { return try deny() }
            if v == "get" || v == "version" { return }
            if v == "config", let s = w.dropFirst().first, ["view", "get-contexts", "current-context"].contains(s) {
                // `kubectl config view` redacts credentials unless --raw is given; never allow --raw there.
                if args.contains("--raw") || args.contains("--flatten") { return try deny() }
                return
            }
            try deny()
        case .aws:
            guard w.count >= 2 else { return try deny() }
            let allowed: [String: (String) -> Bool] = [
                "sts": { $0 == "get-caller-identity" },
                "configure": { $0 == "list-profiles" },
                "iam": { $0 == "list-account-aliases" },
                "ec2": { $0.hasPrefix("describe-") },
                "eks": { $0.hasPrefix("describe-") || $0.hasPrefix("list-") },
                "autoscaling": { $0.hasPrefix("describe-") },
                "elbv2": { $0 == "describe-load-balancers" },
                "s3api": { $0 == "list-buckets" || $0 == "get-bucket-location" },
                "rds": { $0 == "describe-db-instances" },
                "cloudwatch": { $0 == "get-metric-data" },
                "pricing": { $0 == "get-products" },
                "ce": { $0.hasPrefix("get-cost") || $0.hasPrefix("get-savings-plans") || $0 == "get-reservation-coverage" },
                "cost-optimization-hub": { $0.hasPrefix("list-") },
            ]
            guard let ok = allowed[w[0]], ok(w[1]) else { return try deny() }
        case .az:
            guard let last = w.last else { return try deny() }
            if w == ["rest"] {
                // Only GET, or POST to the read-only Cost Management query endpoint.
                guard let mi = args.firstIndex(of: "--method"), mi + 1 < args.count,
                      let ui = args.firstIndex(of: "--url"), ui + 1 < args.count else { return try deny() }
                let method = args[mi + 1].lowercased(), url = args[ui + 1]
                guard url.hasPrefix("https://management.azure.com/") else { return try deny() }
                if method == "get" { return }
                if method == "post" && url.contains("/providers/Microsoft.CostManagement/query") { return }
                return try deny()
            }
            guard ["list", "show"].contains(last) else { return try deny() }
            if w.contains(where: { word in secretWords.contains { word.lowercased().contains($0) } }) { return try deny() }
            let groups = ["account", "vm", "aks", "disk", "network", "storage", "sql", "postgres", "mysql", "resource", "group"]
            guard let g = w.first, groups.contains(g) else { return try deny() }
        case .gcloud:
            if w == ["auth", "print-access-token"] || w == ["config", "list"] || (w.count >= 2 && w[0] == "config" && w[1] == "get-value") { return }
            guard let last = w.last, ["list", "describe"].contains(last) else { return try deny() }
            if w.contains(where: { word in secretWords.contains { word.lowercased().contains($0) } }) { return try deny() }
            if w.contains("get-credentials") { return try deny() }
        }
    }
}

enum Redact {
    private static let patterns: [(NSRegularExpression, String)] = [
        (try! NSRegularExpression(pattern: "(AKIA|ASIA)[A-Z0-9]{16}"), "[REDACTED]"),
        (try! NSRegularExpression(pattern: "k8s-aws-v1\\.[A-Za-z0-9_\\-]+"), "[REDACTED]"),
        (try! NSRegularExpression(pattern: "(?i)bearer\\s+[A-Za-z0-9\\-._~+/]+=*"), "Bearer [REDACTED]"),
        (try! NSRegularExpression(pattern: "ya29\\.[A-Za-z0-9_\\-]+"), "[REDACTED]"),
        (try! NSRegularExpression(pattern: "eyJ[A-Za-z0-9_\\-]{10,}\\.[A-Za-z0-9_\\-]{10,}\\.[A-Za-z0-9_\\-]{10,}"), "[REDACTED]"),
        (try! NSRegularExpression(pattern: "(?i)(secret|password|token)(\\s*[=:]\\s*)\\S+"), "$1$2[REDACTED]"),
        (try! NSRegularExpression(pattern: "[A-Za-z0-9+/]{100,}={0,2}"), "[REDACTED]"),
    ]

    static func text(_ s: String) -> String {
        var out = s.trimmingCharacters(in: .whitespacesAndNewlines)
        for (re, rep) in patterns {
            out = re.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: rep)
        }
        return String(out.prefix(500))
    }
}

/// Runs CLI tools with the user's environment (PATH from the login shell, so auth plugins like
/// kubelogin, gke-gcloud-auth-plugin and aws are found even when launched from Finder).
enum Shell {
    static let environment: [String: String] = {
        var env = ProcessInfo.processInfo.environment
        var paths = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/homebrew/share/google-cloud-sdk/bin",
                     "/usr/local/share/google-cloud-sdk/bin", NSHomeDirectory() + "/google-cloud-sdk/bin",
                     NSHomeDirectory() + "/.local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        if let login = loginShellPath() { paths = login.split(separator: ":").map(String.init) + paths }
        var seen = Set<String>()
        env["PATH"] = paths.filter { seen.insert($0).inserted }.joined(separator: ":")
        env["AWS_PAGER"] = ""
        env["AWS_CLI_AUTO_PROMPT"] = "off"
        env["CLOUDSDK_CORE_DISABLE_PROMPTS"] = "1"
        env["AZURE_CORE_ONLY_SHOW_ERRORS"] = "1"
        env["AZURE_CORE_NO_COLOR"] = "1"
        return env
    }()

    private static func loginShellPath() -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-l", "-c", "printf %s \"$PATH\""]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(5)
        while p.isRunning && Date() < deadline { usleep(20_000) }
        if p.isRunning { p.terminate(); return nil }
        let s = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return s.isEmpty ? nil : s
    }

    static func locate(_ tool: Tool) -> String? {
        for dir in (environment["PATH"] ?? "").split(separator: ":") {
            let p = "\(dir)/\(tool.rawValue)"
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    @discardableResult
    static func run(_ tool: Tool, _ args: [String], timeout: TimeInterval = 90) throws -> Data {
        try ReadOnlyPolicy.check(tool, args)
        guard let exe = locate(tool) else { throw ShellError.notInstalled(tool.rawValue) }
        let desc = "\(tool.rawValue) \(ReadOnlyPolicy.leadingWords(args).joined(separator: " "))"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.environment = environment
        p.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        var outData = Data(), errData = Data()
        let g = DispatchGroup()
        g.enter(); DispatchQueue.global().async { outData = out.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        g.enter(); DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        try p.run()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { p.waitUntilExit(); done.signal() }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            throw ShellError.timeout(desc)
        }
        g.wait()
        guard p.terminationStatus == 0 else {
            throw ShellError.failed(desc, p.terminationStatus, String(data: errData, encoding: .utf8) ?? "")
        }
        return outData
    }

    static func json(_ tool: Tool, _ args: [String], timeout: TimeInterval = 90) throws -> Any {
        let data = try run(tool, args, timeout: timeout)
        if data.isEmpty { return [String: Any]() }
        guard let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            throw ShellError.badJSON("\(tool.rawValue) \(ReadOnlyPolicy.leadingWords(args).joined(separator: " "))")
        }
        return obj
    }

    static func string(_ tool: Tool, _ args: [String], timeout: TimeInterval = 30) throws -> String {
        String(data: try run(tool, args, timeout: timeout), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

/// Read-only HTTPS GET/POST for public price APIs and the GCP billing catalog.
enum HTTP {
    static func getJSON(_ url: URL, bearer: String? = nil, timeout: TimeInterval = 30) throws -> J {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "GET"
        if let b = bearer { req.setValue("Bearer \(b)", forHTTPHeaderField: "Authorization") }
        let sem = DispatchSemaphore(value: 0)
        var result: Result<Data, Error> = .failure(ShellError.timeout(url.host ?? "http"))
        URLSession.shared.dataTask(with: req) { data, resp, err in
            if let err { result = .failure(err) }
            else if let http = resp as? HTTPURLResponse, http.statusCode >= 300 {
                result = .failure(ShellError.failed("GET \(url.host ?? "")", Int32(http.statusCode), String(data: data ?? Data(), encoding: .utf8) ?? ""))
            } else { result = .success(data ?? Data()) }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + timeout + 5)
        let data = try result.get()
        guard let obj = try JSONSerialization.jsonObject(with: data) as? J else { throw ShellError.badJSON(url.host ?? "http") }
        return obj
    }
}
