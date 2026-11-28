import Foundation

typealias J = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func s(_ k: String) -> String? { self[k] as? String }
    func d(_ k: String) -> J { self[k] as? J ?? [:] }
    func a(_ k: String) -> [J] { self[k] as? [J] ?? [] }
    func strs(_ k: String) -> [String] { self[k] as? [String] ?? [] }
    func n(_ k: String) -> Double? {
        if let v = self[k] as? NSNumber { return v.doubleValue }
        if let v = self[k] as? String { return Double(v) }
        return nil
    }
    func i(_ k: String) -> Int? { n(k).map { Int($0) } }
    func b(_ k: String) -> Bool { (self[k] as? Bool) ?? false }
    func strMap(_ k: String) -> [String: String] {
        (self[k] as? [String: Any])?.compactMapValues { $0 as? String } ?? [:]
    }
}

func asJ(_ any: Any) -> J { any as? J ?? [:] }
func asJArr(_ any: Any) -> [J] { any as? [J] ?? [] }

let GiB = 1073741824.0
let MiB = 1048576.0
let HoursPerMonth = 730.0

enum Units {
    private static let bin: [String: Double] = ["Ki": 1024, "Mi": MiB, "Gi": GiB, "Ti": GiB * 1024, "Pi": GiB * 1048576]
    private static let dec: [String: Double] = ["n": 1e-9, "u": 1e-6, "m": 1e-3, "": 1, "k": 1e3, "K": 1e3, "M": 1e6, "G": 1e9, "T": 1e12, "P": 1e15]

    static func quantity(_ q: Any?) -> Double? {
        if let n = q as? NSNumber { return n.doubleValue }
        guard let s = (q as? String)?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        var idx = s.endIndex
        while idx > s.startIndex, let c = s[s.index(before: idx)].unicodeScalars.first, CharacterSet.letters.contains(c) {
            idx = s.index(before: idx)
        }
        let num = String(s[..<idx]), suf = String(s[idx...])
        guard let v = Double(num) else {
            // exponent forms like 129e6
            return Double(s)
        }
        if let m = bin[suf] { return v * m }
        if let m = dec[suf] { return v * m }
        if suf.lowercased().hasPrefix("e"), let d = Double(s) { return d }
        return nil
    }

    static func cpuMilli(_ q: Any?) -> Double? { quantity(q).map { $0 * 1000 } }
    static func bytes(_ q: Any?) -> Double? { quantity(q) }
}

enum Fmt {
    static func usd(_ v: Double?, _ digits: Int? = nil) -> String {
        guard var v, v.isFinite else { return "—" }
        if abs(v) < 0.00005 { v = 0 }
        let d = digits ?? (v == 0 ? 2 : abs(v) >= 100 ? 0 : abs(v) >= 1 ? 2 : abs(v) >= 0.01 ? 3 : 4)
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencyCode = "USD"
        f.minimumFractionDigits = d
        f.maximumFractionDigits = d
        return f.string(from: NSNumber(value: v)) ?? "$\(v)"
    }
    static func cpu(_ m: Double?) -> String {
        guard let m else { return "—" }
        if m >= 1000 { return String(format: "%.2f vCPU", m / 1000) }
        if m < 1 { return String(format: "%.2fm", m) }
        return "\(Int(m.rounded()))m"
    }
    static func mem(_ b: Double?) -> String {
        guard let b else { return "—" }
        if b >= GiB { return String(format: "%.2f GiB", b / GiB) }
        if b >= MiB { return "\(Int((b / MiB).rounded())) MiB" }
        return "\(Int((b / 1024).rounded())) KiB"
    }
    static func bytes(_ b: Double?) -> String {
        guard let b else { return "—" }
        let u = ["B", "KB", "MB", "GB", "TB"]
        var v = b, i = 0
        while v >= 1000 && i < u.count - 1 { v /= 1000; i += 1 }
        return String(format: i == 0 ? "%.0f %@" : "%.1f %@", v, u[i])
    }
    static func pct(_ v: Double?) -> String { v.map { "\(Int($0.rounded()))%" } ?? "—" }
    static func age(_ d: Date?) -> String {
        guard let d else { return "—" }
        let s = Date().timeIntervalSince(d)
        if s < 60 { return "\(Int(s))s" }
        if s < 3600 { return "\(Int(s / 60))m" }
        if s < 86400 { return "\(Int(s / 3600))h" }
        return "\(Int(s / 86400))d"
    }
    static func ago(_ d: Date?) -> String { d == nil ? "never" : "\(age(d)) ago" }
    static func shortGroup(_ s: String?) -> String {
        guard let s else { return "—" }
        return s.replacingOccurrences(of: "-[0-9a-f]{20,}$", with: "", options: .regularExpression)
    }
}

let isoParser: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f
}()
let isoFrac: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
}()
func parseDate(_ s: String?) -> Date? {
    guard let s else { return nil }
    return isoParser.date(from: s) ?? isoFrac.date(from: s)
}

/// Run closures concurrently and collect results in order.
func parallel<T>(_ jobs: [() -> T]) -> [T] {
    var results = [T?](repeating: nil, count: jobs.count)
    let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: jobs.count) { i in
        let r = jobs[i]()
        lock.lock(); results[i] = r; lock.unlock()
    }
    return results.map { $0! }
}

/// Small disk cache (JSON) in ~/Library/Application Support/MyWork for prices and billing.
final class DiskCache {
    static let shared = DiskCache()
    let dir: URL
    private let lock = NSLock()
    private var mem: [String: (Date, Any)] = [:]

    init() {
        dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MyWork", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("cache"), withIntermediateDirectories: true)
    }

    private func file(_ key: String) -> URL {
        let safe = key.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
        return dir.appendingPathComponent("cache/\(safe).json")
    }

    func get(_ key: String, maxAge: TimeInterval?) -> Any? {
        lock.lock(); defer { lock.unlock() }
        if let (t, v) = mem[key], maxAge == nil || Date().timeIntervalSince(t) < maxAge! { return v }
        let f = file(key)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: f.path), let t = attrs[.modificationDate] as? Date else { return nil }
        if let maxAge, Date().timeIntervalSince(t) > maxAge { return nil }
        guard let data = try? Data(contentsOf: f), let v = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) else { return nil }
        mem[key] = (t, v)
        return v
    }

    func age(_ key: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file(key).path))?[.modificationDate] as? Date
    }

    func put(_ key: String, _ value: Any) {
        lock.lock(); defer { lock.unlock() }
        mem[key] = (Date(), value)
        if let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]) {
            try? data.write(to: file(key), options: .atomic)
        }
    }

    /// Cached fetch; on failure returns stale value if any, rethrows otherwise.
    func fetch(_ key: String, maxAge: TimeInterval, _ load: () throws -> Any?) rethrows -> Any? {
        if let v = get(key, maxAge: maxAge) { return v is NSNull ? nil : v }
        do {
            let v = try load()
            put(key, v ?? NSNull())
            return v
        } catch {
            if let stale = get(key, maxAge: nil) { return stale is NSNull ? nil : stale }
            throw error
        }
    }
}
