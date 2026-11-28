import AppKit
import CryptoKit
import EventKit
import Foundation
import Network

// MARK: - Keychain (tokens and OAuth client secrets never touch files or UserDefaults)

enum Keychain {
    static let service = "local.mywork"
    static func set(_ key: String, _ value: String?) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
        SecItemDelete(q as CFDictionary)
        guard let value else { return }
        var add = q
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
    static func get(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}

/// One external calendar event as delivered by a provider (read-only).
struct ExternalEvent {
    var calendarID: String
    var calendarName: String
    var externalID: String
    var title: String
    var start: Date
    var end: Date
    var allDay: Bool
    var organizer: String
    var attendees: String
    var url: String
    var location: String
    var notes: String
    var status: String
    var recurringInfo: String
    var cancelled: Bool
}

struct ExternalCalendar: Identifiable, Hashable { let id: String; let name: String; let account: String; let primary: Bool }

/// Providers are read-only by contract: they only list calendars and events.
protocol CalendarProvider {
    var providerID: String { get }
    func calendars() throws -> [ExternalCalendar]
    /// `since` enables incremental sync where the provider supports it (returns changed + cancelled events only).
    func events(calendarIDs: [String], window: DateInterval, since: Date?) throws -> (events: [ExternalEvent], incremental: Bool)
}

// MARK: - macOS Calendar (EventKit): every account configured on this Mac (Google, Exchange/M365, iCloud)

final class MacCalendarProvider: CalendarProvider {
    static let shared = MacCalendarProvider()
    let store = EKEventStore()
    let providerID = "mac"

    var authorized: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    func requestAccess() async -> Bool {
        (try? await store.requestFullAccessToEvents()) ?? false
    }

    func calendars() throws -> [ExternalCalendar] {
        guard authorized else { throw ShellError.notAllowed("Calendar access not granted (System Settings → Privacy & Security → Calendars → MyWork)") }
        return store.calendars(for: .event).map { ExternalCalendar(id: $0.calendarIdentifier, name: $0.title, account: $0.source.title, primary: false) }
            .sorted { ($0.account, $0.name) < ($1.account, $1.name) }
    }

    func events(calendarIDs: [String], window: DateInterval, since: Date?) throws -> (events: [ExternalEvent], incremental: Bool) {
        guard authorized else { throw ShellError.notAllowed("Calendar access not granted") }
        let cals = store.calendars(for: .event).filter { calendarIDs.isEmpty || calendarIDs.contains($0.calendarIdentifier) }
        guard !cals.isEmpty else { return ([], false) }
        let pred = store.predicateForEvents(withStart: window.start, end: window.end, calendars: cals)
        let out = store.events(matching: pred).map { e -> ExternalEvent in
            let att = (e.attendees ?? []).map { p -> String in
                let n = p.name ?? p.url.absoluteString.replacingOccurrences(of: "mailto:", with: "")
                return p.participantStatus == .declined ? "\(n) (declined)" : n
            }
            let link = e.url?.absoluteString ?? Self.meetingLink(in: (e.notes ?? "") + " " + (e.location ?? ""))
            return ExternalEvent(calendarID: e.calendar.calendarIdentifier, calendarName: "\(e.calendar.source.title) · \(e.calendar.title)",
                                 externalID: "\(e.calendarItemIdentifier)|\(Int(e.startDate.timeIntervalSince1970))", title: e.title ?? "(no title)",
                                 start: e.startDate, end: e.endDate, allDay: e.isAllDay, organizer: e.organizer?.name ?? "", attendees: att.joined(separator: ", "),
                                 url: link, location: e.location ?? "", notes: e.notes ?? "",
                                 status: e.status == .canceled ? "cancelled" : e.status == .tentative ? "tentative" : "confirmed",
                                 recurringInfo: e.hasRecurrenceRules ? (e.recurrenceRules?.first?.description ?? "recurring") : "",
                                 cancelled: e.status == .canceled)
        }
        return (out, false)
    }

    static func meetingLink(in text: String) -> String {
        let pattern = "https://[\\w.-]*(meet\\.google\\.com|zoom\\.us|teams\\.microsoft\\.com|teams\\.live\\.com|webex\\.com)/[^\\s<>\"]+"
        guard let re = try? NSRegularExpression(pattern: pattern), let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range, in: text) else { return "" }
        return String(text[r])
    }
}

// MARK: - Google Calendar API (OAuth 2.0 for installed apps, PKCE, read-only scope)

final class GoogleCalendarProvider: CalendarProvider {
    let providerID = "google"
    let account: String
    static let scope = "https://www.googleapis.com/auth/calendar.readonly openid email"
    private var accessToken: String?
    private var accessExpiry = Date.distantPast

    init(account: String) { self.account = account }

    static var clientID: String? { Keychain.get("google.client_id") }
    static var clientSecret: String? { Keychain.get("google.client_secret") }

    private static func b64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func postForm(_ url: String, _ form: [String: String]) throws -> J {
        var req = URLRequest(url: URL(string: url)!, timeoutInterval: 30)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var comps = URLComponents(); comps.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
        req.httpBody = comps.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let sem = DispatchSemaphore(value: 0)
        var result: Result<Data, Error> = .failure(ShellError.timeout("oauth"))
        URLSession.shared.dataTask(with: req) { d, resp, e in
            if let e { result = .failure(e) }
            else if let h = resp as? HTTPURLResponse, h.statusCode >= 300 {
                let body = (try? JSONSerialization.jsonObject(with: d ?? Data()) as? J)?.s("error_description") ?? "HTTP \(h.statusCode)"
                result = .failure(ShellError.failed("Google OAuth", Int32(h.statusCode), body))
            } else { result = .success(d ?? Data()) }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 35)
        return (try JSONSerialization.jsonObject(with: try result.get()) as? J) ?? [:]
    }

    /// Interactive sign-in. Opens the browser; a loopback listener on 127.0.0.1 exists only until the redirect arrives (max 5 minutes).
    static func signIn() throws -> String {
        guard let cid = clientID, !cid.isEmpty else { throw ShellError.notAllowed("Set your Google OAuth client ID in Settings → Calendar connections first") }
        let verifier = b64url(Data((0..<48).map { _ in UInt8.random(in: 0...255) }))
        let challenge = b64url(Data(SHA256.hash(data: Data(verifier.utf8))))
        let state = UUID().uuidString
        let listener = try NWListener(using: .tcp, on: .any)
        listener.parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        var code: String?
        var oauthError: String?
        let done = DispatchSemaphore(value: 0)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { conn in
            conn.start(queue: .global())
            conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in
                let req = String(data: data ?? Data(), encoding: .utf8) ?? ""
                let path = req.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                let comps = URLComponents(string: "http://127.0.0.1\(path)")
                let item = { (n: String) in comps?.queryItems?.first { $0.name == n }?.value }
                var ok = false
                if item("state") == state, let c = item("code") { code = c; ok = true } else if let e = item("error") { oauthError = e }
                let html = ok ? "MyWork connected to Google Calendar (read-only). You can close this tab." : "MyWork sign-in failed. You can close this tab."
                let resp = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nConnection: close\r\n\r\n<html><body style='font-family:-apple-system;padding:40px'><h3>\(html)</h3></body></html>"
                conn.send(content: resp.data(using: .utf8), completion: .contentProcessed { _ in conn.cancel(); if ok || oauthError != nil { done.signal() } })
            }
        }
        listener.start(queue: .global())
        defer { listener.cancel() }
        guard ready.wait(timeout: .now() + 5) == .success, let port = listener.port?.rawValue else { throw ShellError.timeout("loopback listener") }
        let redirect = "http://127.0.0.1:\(port)"
        var auth = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        auth.queryItems = [URLQueryItem(name: "client_id", value: cid), URLQueryItem(name: "redirect_uri", value: redirect),
                           URLQueryItem(name: "response_type", value: "code"), URLQueryItem(name: "scope", value: scope),
                           URLQueryItem(name: "code_challenge", value: challenge), URLQueryItem(name: "code_challenge_method", value: "S256"),
                           URLQueryItem(name: "access_type", value: "offline"), URLQueryItem(name: "prompt", value: "consent"),
                           URLQueryItem(name: "state", value: state)]
        DispatchQueue.main.async { NSWorkspace.shared.open(auth.url!) }
        guard done.wait(timeout: .now() + 300) == .success else { throw ShellError.timeout("Google sign-in (5 minutes)") }
        if let oauthError { throw ShellError.failed("Google sign-in", 1, oauthError) }
        guard let code else { throw ShellError.failed("Google sign-in", 1, "no authorization code") }
        var form = ["code": code, "client_id": cid, "redirect_uri": redirect, "grant_type": "authorization_code", "code_verifier": verifier]
        if let sec = clientSecret, !sec.isEmpty { form["client_secret"] = sec }
        let tok = try postForm("https://oauth2.googleapis.com/token", form)
        guard let refresh = tok.s("refresh_token") else { throw ShellError.failed("Google token exchange", 1, "no refresh token returned") }
        var email = "google-account"
        if let idt = tok.s("id_token"), idt.split(separator: ".").count >= 2 {
            var p = String(idt.split(separator: ".")[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while p.count % 4 != 0 { p += "=" }
            if let d = Data(base64Encoded: p), let j = try? JSONSerialization.jsonObject(with: d) as? J, let e = j.s("email") { email = e }
        }
        Keychain.set("google.refresh.\(email)", refresh)
        return email
    }

    private func token() throws -> String {
        if let t = accessToken, Date() < accessExpiry { return t }
        guard let cid = Self.clientID, let refresh = Keychain.get("google.refresh.\(account)") else {
            throw ShellError.notAllowed("Google account \(account) is not signed in")
        }
        var form = ["client_id": cid, "refresh_token": refresh, "grant_type": "refresh_token"]
        if let sec = Self.clientSecret, !sec.isEmpty { form["client_secret"] = sec }
        let r = try Self.postForm("https://oauth2.googleapis.com/token", form)
        guard let t = r.s("access_token") else { throw ShellError.failed("Google token refresh", 1, "no access token") }
        accessToken = t
        accessExpiry = Date().addingTimeInterval((r.n("expires_in") ?? 3600) - 120)
        return t
    }

    private func get(_ path: String, _ query: [URLQueryItem]) throws -> J {
        var c = URLComponents(string: "https://www.googleapis.com/calendar/v3\(path)")!
        c.queryItems = query
        return try HTTP.getJSON(c.url!, bearer: try token(), timeout: 40)
    }

    func calendars() throws -> [ExternalCalendar] {
        try get("/users/me/calendarList", [URLQueryItem(name: "minAccessRole", value: "reader"), URLQueryItem(name: "maxResults", value: "250")])
            .a("items").map { ExternalCalendar(id: $0.s("id") ?? "", name: $0.s("summaryOverride") ?? $0.s("summary") ?? "", account: account, primary: $0.b("primary")) }
    }

    func events(calendarIDs: [String], window: DateInterval, since: Date?) throws -> (events: [ExternalEvent], incremental: Bool) {
        let ids = calendarIDs.isEmpty ? ["primary"] : calendarIDs
        var out: [ExternalEvent] = []
        for cid in ids {
            var page: String? = nil
            repeat {
                var q = [URLQueryItem(name: "singleEvents", value: "true"), URLQueryItem(name: "showDeleted", value: "true"),
                         URLQueryItem(name: "maxResults", value: "2500"), URLQueryItem(name: "timeMin", value: isoParser.string(from: window.start)),
                         URLQueryItem(name: "timeMax", value: isoParser.string(from: window.end))]
                if let since { q.append(URLQueryItem(name: "updatedMin", value: isoParser.string(from: since.addingTimeInterval(-300)))) }
                if let page { q.append(URLQueryItem(name: "pageToken", value: page)) }
                let r = try get("/calendars/\(cid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? cid)/events", q)
                let calName = r.s("summary") ?? cid
                for e in r.a("items") {
                    let s = e.d("start"), en = e.d("end")
                    let allDay = s.s("date") != nil
                    let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"; df.timeZone = TimeZone(identifier: s.s("timeZone") ?? "UTC")
                    let start = parseDate(s.s("dateTime")) ?? s.s("date").flatMap { df.date(from: $0) } ?? Date()
                    let end = parseDate(en.s("dateTime")) ?? en.s("date").flatMap { df.date(from: $0) } ?? start
                    let link = e.s("hangoutLink") ?? e.d("conferenceData").a("entryPoints").first { $0.s("entryPointType") == "video" }?.s("uri")
                        ?? MacCalendarProvider.meetingLink(in: (e.s("description") ?? "") + " " + (e.s("location") ?? ""))
                    out.append(ExternalEvent(calendarID: cid, calendarName: "Google · \(calName)", externalID: e.s("id") ?? UUID().uuidString,
                                             title: e.s("summary") ?? "(no title)", start: start, end: end, allDay: allDay,
                                             organizer: e.d("organizer").s("displayName") ?? e.d("organizer").s("email") ?? "",
                                             attendees: e.a("attendees").map { a in "\(a.s("displayName") ?? a.s("email") ?? "")\(a.s("responseStatus") == "declined" ? " (declined)" : "")" }.joined(separator: ", "),
                                             url: link, location: e.s("location") ?? "", notes: e.s("description") ?? "",
                                             status: e.s("status") ?? "confirmed", recurringInfo: e.s("recurringEventId").map { "instance of \($0)" } ?? "",
                                             cancelled: e.s("status") == "cancelled"))
                }
                page = r.s("nextPageToken")
            } while page != nil
        }
        return (out, since != nil)
    }
}
