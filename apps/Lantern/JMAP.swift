// The JMAP engine: everything Lantern says to a mail server goes through here (RFC 8620 core, RFC 8621 mail).
// Fastmail runs JMAP on every account, and Mail App will too, so one engine covers both.

import Foundation

enum JMAPError: LocalizedError {
    case badServer
    case signIn
    /// Signed in with Fastmail (OAuth) and Fastmail refused it: no token or password to check, so say what to do instead.
    case fastmailSignIn
    case http(Int)
    case refused(Int, String)
    case method(String, String?)
    case missing(String)
    case notFound
    case needServer

    var errorDescription: String? {
        switch self {
        case .badServer: return "That doesn't look like a JMAP server address."
        case .signIn: return "The server didn't accept that sign in. Check the token or app password and try again."
        case .fastmailSignIn: return "Fastmail didn't accept this sign in. Remove the account in Settings, then add it again with Sign in with Fastmail."
        case .http(let code): return String(localized: "The server answered with an error (\(code)). Try again in a moment.")
        case .refused(let code, let why): return String(localized: "The server answered with an error (\(code): \(why)).")
        case .method(let type, let detail):
            if let plain = JMAPError.plain(type) { return plain }
            return "The server couldn't do that (\(type)\(detail.map { ": \($0)" } ?? ""))."
        case .missing(let what): return String(localized: "The server left out \(what).")
        case .notFound: return "Couldn't find a JMAP server for that email address. Enter the server's address instead."
        case .needServer: return "Enter your email address or the server's address."
        }
    }
}

extension JMAPError {
    /// The error type a server gave for one method call or one record (RFC 8620 3.6.2 and 5.3, RFC 8621), if any.
    var methodType: String? {
        if case .method(let type, _) = self { return type }
        return nil
    }

    /// Plain words for every error type RFC 8620 and RFC 8621 define that a person could meet. Types that only
    /// mean the app asked wrongly (invalidArguments, invalidResultReference, unknownMethod) keep the server's
    /// own detail, which is what we need to see in a bug report.
    static func plain(_ type: String) -> String? {
        switch type {
        // RFC 8620 method level errors
        case "serverUnavailable": return String(localized: "Your mail server is busy for a moment. Try again shortly.")
        case "serverFail", "serverPartialFail": return String(localized: "Your mail server ran into a problem. Try again in a moment.")
        case "accountNotFound": return String(localized: "Your mail server no longer has this account. Remove it in Settings and add it again.")
        case "accountNotSupportedByMethod": return String(localized: "This account doesn't offer that on your mail server.")
        case "accountReadOnly": return String(localized: "This account is read only, so it can't be changed from here.")
        case "forbidden": return String(localized: "Your mail server didn't allow that for this account.")
        case "requestTooLarge": return String(localized: "That's too much for your mail server in one go. Try fewer emails at a time.")
        case "cannotCalculateChanges": return String(localized: "Your mail server lost track of recent changes, so we're fetching everything again.")
        case "anchorNotFound": return String(localized: "That email has moved, so the list started again from the top.")
        case "unsupportedSort": return String(localized: "Your mail server can't sort that way.")
        case "unsupportedFilter": return String(localized: "Your mail server can't search for that.")
        case "tooManyChanges": return String(localized: "There were too many changes to fetch at once, so we're fetching everything again.")
        case "fromAccountNotFound", "fromAccountNotSupportedByMethod": return String(localized: "Your mail server can't copy from that account.")
        case "rateLimit": return String(localized: "Your mail server asked us to slow down. Try again in a minute.")
        // RFC 8620 record level (SetError) errors
        case "stateMismatch": return String(localized: "Something changed on your mail server at the same time. Try again.")
        case "notFound": return String(localized: "That's no longer on your mail server. It may have been moved or deleted elsewhere.")
        case "invalidPatch", "invalidProperties": return String(localized: "Your mail server didn't accept those details.")
        case "willDestroy": return String(localized: "That's being deleted, so it can't be changed.")
        case "singleton": return String(localized: "There can only be one of these, so it can't be added or removed.")
        case "alreadyExists": return String(localized: "That's already there.")
        case "tooLarge": return String(localized: "That's too big for your mail server.")
        case "overQuota": return String(localized: "Your mailbox is full. Delete some mail, or empty the Bin, and try again.")
        // RFC 8621 mail errors
        case "mailboxHasChild": return String(localized: "Move or delete the folders inside this folder first.")
        case "mailboxHasEmail": return String(localized: "This folder still has emails in it. Move or delete them first.")
        case "blobNotFound": return String(localized: "An attachment is no longer on your mail server. Attach it again.")
        case "tooManyKeywords": return String(localized: "That email has too many labels and flags for your mail server.")
        case "tooManyMailboxes": return String(localized: "That email is in too many folders for your mail server.")
        case "invalidEmail": return String(localized: "Your mail server says that isn't a valid email.")
        case "tooManyRecipients": return String(localized: "Too many people for one email on your mail server. Split it into smaller groups.")
        case "noRecipients": return String(localized: "Add at least one person to send to.")
        case "invalidRecipients": return String(localized: "One of the addresses isn't valid. Check the To, Cc and Bcc lines.")
        case "forbiddenMailFrom", "forbiddenFrom": return String(localized: "Your mail server doesn't let you send from that address.")
        case "forbiddenToSend": return String(localized: "Your mail server isn't letting this account send right now.")
        case "cannotUnsend": return String(localized: "It's too late to stop that email: it has already gone.")
        default: return nil
        }
    }
}

/// Where an account lives and how to reach it.
struct ServerKind: Identifiable, Hashable {
    let id: String
    let name: String
    let sessionURL: String
    let tokenHelp: String
    /// Signs in with an email address and app password rather than an API token.
    var usesPassword = false
    /// Self hosted, so the server's address is asked for (or found from the email address).
    var asksServer = false
    /// A help page on making the app password, shown as a link under the help text.
    var passwordHelp: URL? = nil

    /// Fastmail stays the main choice; the other JMAP providers sit underneath it, smaller (Paul, 19 Nov).
    static let otherProviders = true

    static let fastmail = ServerKind(
        id: "fastmail", name: "Fastmail",
        sessionURL: "https://api.fastmail.com/jmap/session",
        tokenHelp: "In Fastmail, open Settings, then Privacy & Security, then Manage API tokens. Make a new token with Email access, Email submission so you can send, and Masked Email and Contacts if you use them.")
    static let mailApp = ServerKind(
        id: "mailapp", name: "Mail App",
        sessionURL: "",
        tokenHelp: "In Mail App, open Admin, then API & webhooks, and make a new key with Read, Organise, Send and Delete for your mailboxes. Use your email address, the key as the password and your Mail App address as the server.",
        usesPassword: true, asksServer: true)
    static let stalwart = ServerKind(
        id: "stalwart", name: "Stalwart",
        sessionURL: "",
        tokenHelp: "In Stalwart's web interface, open your account's security settings and make an app password for JMAP Connect. The server is the address you open Stalwart's web interface on.",
        usesPassword: true, asksServer: true)
    static let thundermail = ServerKind(
        id: "thundermail", name: "Thundermail",
        sessionURL: "https://mail.thundermail.com/.well-known/jmap",
        tokenHelp: "In your Thundermail dashboard, open Email Settings and press Create app password. Use your Thundermail address and that app password.",
        usesPassword: true,
        passwordHelp: URL(string: "https://support.tb.pro/hc/en-us/articles/46805020320275-Create-an-App-Password"))
    static let mailbux = ServerKind(
        id: "mailbux", name: "Mailbux",
        sessionURL: "https://my.mailbux.com/jmap/session",
        tokenHelp: "Use your Mailbux email address and password, or an app password if you've made one.",
        usesPassword: true)
    /// Kagi Mail runs Stalwart, but its sign in page refuses outside apps ("Client metadata documents are disabled"),
    /// so it's email address and app password only (Paul, 11 Dec 2026).
    static let kagi = ServerKind(
        id: "kagi", name: "Kagi Mail",
        sessionURL: "https://mail.kagimail.com/jmap/session",
        tokenHelp: "Use your Kagi Mail address and an app password from your Kagi Mail account settings.",
        usesPassword: true)
    static let cyrus = ServerKind(
        id: "cyrus", name: "Cyrus",
        sessionURL: "",
        tokenHelp: "Use the email address and password (or app password) from whoever runs your Cyrus server, and its address.",
        usesPassword: true, asksServer: true)
    static let other = ServerKind(
        id: "other", name: "Another JMAP server",
        sessionURL: "",
        tokenHelp: "Use your email address and an app password. Leave the server empty to find it from your email address, or enter the address your provider gives for JMAP. If your provider gives you an API token instead, leave the email address empty.",
        usesPassword: true, asksServer: true)

    /// Stalwart based servers have their own sign in page (ServerOAuth): Thundermail, Mailbux, Stalwart itself, and
    /// "another JMAP server" such as Faivelo. Mail App and Cyrus don't, so they keep the app password only.
    /// Thundermail left this list in 1.9 (Paul, 2 Jan 2027): its plain server page isn't the auth.tb.pro page people
    /// know, and Nidhal got stuck on it. It asks for an app password until Thunderbird registers JMAP Connect.
    /// Accounts already signed in that way keep working.
    var offersBrowserSignIn: Bool { ["mailbux", "stalwart", "other"].contains(id) }

    /// Servers whose sign in page turns JMAP Connect away, so "another JMAP server" mustn't offer it for them either.
    static let noBrowserSignIn = ["kagimail.com", "thundermail.com", "tb.pro"]
    static func refusesBrowserSignIn(_ text: String) -> Bool {
        var host = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let at = host.lastIndex(of: "@") { host = String(host[host.index(after: at)...]) }
        if let u = URL(string: host.contains("://") ? host : "https://" + host), let h = u.host { host = h }
        return noBrowserSignIn.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// The smaller choices under Fastmail. Mail App left the list in 1.8 (Paul, 20 Dec 2026): it is wound down, and
    /// existing Mail App accounts keep working (typing a Mail App address under Another JMAP server still finds it).
    static let providers: [ServerKind] = [stalwart, thundermail, mailbux, kagi, cyrus, other]
    static let all: [ServerKind] = [fastmail] + providers
    static func named(_ id: String) -> ServerKind? { all.first { $0.id == id } }
}

/// Follows a redirect from /.well-known/jmap with the sign in still attached, but only over https and only to the
/// same server or another server under the same domain (mail.example.com to jmap.example.com), never elsewhere.
final class KeepSignIn: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let base: String
    private let header: String

    init(from url: URL, header: String) {
        let labels = (url.host ?? "").lowercased().split(separator: ".")
        // Two labels (example.com), or three for country domains such as example.co.uk.
        let short = labels.count >= 3 && labels.last?.count == 2 && (labels.dropLast().last?.count ?? 0) <= 3
        base = labels.suffix(short ? 3 : 2).joined(separator: ".")
        self.header = header
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        var next = request
        let host = (request.url?.host ?? "").lowercased()
        if request.url?.scheme == "https", !base.isEmpty, host == base || host.hasSuffix("." + base) {
            next.setValue(header, forHTTPHeaderField: "Authorization")
        } else {
            next.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        completionHandler(next)
    }
}

struct JMAPSession: Decodable {
    var apiUrl: String
    var downloadUrl: String
    var uploadUrl: String
    var eventSourceUrl: String?
    let username: String
    let primaryAccounts: [String: String]
    let state: String
}

final class JMAPClient: @unchecked Sendable {
    static let core = "urn:ietf:params:jmap:core"
    static let mail = "urn:ietf:params:jmap:mail"
    static let submission = "urn:ietf:params:jmap:submission"

    let sessionURL: URL
    private let token: String
    private(set) var session: JMAPSession?
    /// Where the session really lives once any /.well-known/jmap redirect is followed; saved so later starts skip it.
    private(set) var finalSessionURL: URL?
    /// What the server says it can do (the session's capabilities), and what the mail account can do.
    private(set) var capabilities: [String: Any] = [:]
    private(set) var accountCapabilities: [String: Any] = [:]
    /// Every account the sign in can reach (the session's "accounts"), for copying between them (Email/copy).
    private(set) var rawAccounts: [String: Any]?
    /// The last state seen for each type (Email, Mailbox, Thread, Identity, EmailSubmission) and each list's query
    /// state, so a push asks only what changed (RFC 8620 /changes and /queryChanges).
    let states = SyncStates()
    private let http: URLSession
    /// False for a client that only makes Masked Email addresses (a Masked Email only API token has no mail account).
    private let needsMail: Bool

    init(sessionURL: URL, token: String, needsMail: Bool = true) {
        self.sessionURL = sessionURL
        self.token = token
        self.needsMail = needsMail
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.httpAdditionalHeaders = ["Accept": "application/json"]
        // Sample mail is answered inside the app and never goes near the network.
        if sessionURL.host == Demo.host { config.protocolClasses = [DemoProtocol.self] }
        http = URLSession(configuration: config)
    }

    var accountId: String? { session?.primaryAccounts[Self.mail] }

    /// Signed in with Fastmail (OAuth) rather than an API token or app password.
    var usesOAuth: Bool { FastmailOAuth.isOAuth(token) }
    /// Signed in with Fastmail in particular (another server's own sign in says so differently when refused).
    var usesFastmailOAuth: Bool { FastmailOAuth.isFastmail(token) }

    private func request(_ url: URL, method: String = "GET", body: Data? = nil, contentType: String = "application/json",
                         fresh: Bool = false) async throws -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = method
        // A Fastmail sign in gets a new access token first when its current one is about to run out.
        r.setValue(try await FastmailOAuth.header(token, force: fresh), forHTTPHeaderField: "Authorization")
        if let body {
            r.httpBody = body
            r.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        return r
    }

    @discardableResult
    func connect() async throws -> JMAPSession {
        // /.well-known/jmap usually redirects to the real session address; keep signing in across that hop.
        var first = try await request(sessionURL)
        var (data, response) = try await http.data(for: first, delegate: KeepSignIn(from: sessionURL, header: first.value(forHTTPHeaderField: "Authorization") ?? ""))
        var code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 && usesOAuth {
            // The access token ended early (or was revoked): get a new one and try once more.
            first = try await request(sessionURL, fresh: true)
            (data, response) = try await http.data(for: first, delegate: KeepSignIn(from: sessionURL, header: first.value(forHTTPHeaderField: "Authorization") ?? ""))
            code = (response as? HTTPURLResponse)?.statusCode ?? 0
        }
        if code == 401 || code == 403 { throw usesFastmailOAuth ? JMAPError.fastmailSignIn : JMAPError.signIn }
        guard code == 200 else { throw Self.failure(code, data) }
        guard var s = try? JSONDecoder().decode(JMAPSession.self, from: data) else { throw JMAPError.badServer }
        // Stalwart gives addresses relative to the session (apiUrl "/jmap/"); Fastmail gives full ones.
        let base = response.url ?? sessionURL
        finalSessionURL = base
        s.apiUrl = JMAPAuth.resolve(s.apiUrl, against: base)
        s.downloadUrl = JMAPAuth.resolve(s.downloadUrl, against: base)
        s.uploadUrl = JMAPAuth.resolve(s.uploadUrl, against: base)
        s.eventSourceUrl = s.eventSourceUrl.map { JMAPAuth.resolve($0, against: base) }
        guard let mailAccount = s.primaryAccounts[Self.mail] ?? (needsMail ? nil : s.primaryAccounts.values.first) else {
            throw JMAPError.missing("a mail account")
        }
        if let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            capabilities = raw["capabilities"] as? [String: Any] ?? [:]
            accountCapabilities = ((raw["accounts"] as? [String: Any])?[mailAccount] as? [String: Any])?["accountCapabilities"] as? [String: Any] ?? [:]
            rawAccounts = raw["accounts"] as? [String: Any]
        }
        session = s
        sessionFetched = Date()
        return s
    }

    /// At most four requests to this server at once: Stalwart's default limit (Faivelo uses it), and plenty for the
    /// app. A server that allows more is simply asked a little less at a time.
    private let gate = RequestGate(limit: 4)

    /// The type of a JMAP request level problem (RFC 8620 3.6.1), such as urn:ietf:params:jmap:error:limit.
    static func problemType(_ data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["type"] as? String
    }

    /// An error that says why, when the server explains (RFC 7807 problem details), or just the code when it doesn't.
    static func failure(_ code: Int, _ data: Data) -> JMAPError {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .http(code) }
        let type = (root["type"] as? String).flatMap { $0 == "about:blank" ? nil : $0.split(separator: ":").last.map(String.init) }
        let why = [type, root["limit"] as? String, root["detail"] as? String ?? root["title"] as? String]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        return why.isEmpty ? .http(code) : .refused(code, why)
    }

    /// The most method calls the server takes in one request (RFC 8620 maxCallsInRequest). Fastmail allows 64,
    /// Stalwart 16 by default. The app rarely sends more than three, but long runs are split to fit.
    var maxCallsInRequest: Int {
        max(1, ((capabilities[Self.core] as? [String: Any])?["maxCallsInRequest"] as? NSNumber)?.intValue ?? 16)
    }

    /// The most records one /set may create, change or delete together (RFC 8620 maxObjectsInSet).
    var maxObjectsInSet: Int {
        max(1, ((capabilities[Self.core] as? [String: Any])?["maxObjectsInSet"] as? NSNumber)?.intValue ?? 500)
    }

    /// The largest file the server takes in one upload, in bytes (RFC 8620 maxSizeUpload), when it says.
    var maxSizeUpload: Int? {
        ((capabilities[Self.core] as? [String: Any])?["maxSizeUpload"] as? NSNumber)?.intValue
    }

    /// Set when an answer carries a sessionState different from the session we hold (RFC 8620 3.4): the server's
    /// addresses, limits or accounts changed, so the session is fetched again before the next request.
    private let sessionLock = NSLock()
    private var _sessionStale = false
    private var sessionFetched = Date.distantPast
    private var sessionStale: Bool {
        get { sessionLock.lock(); defer { sessionLock.unlock() }; return _sessionStale }
        set { sessionLock.lock(); _sessionStale = newValue; sessionLock.unlock() }
    }

    /// One round trip with any number of method calls. Returns each call's arguments by its call id.
    /// More calls than the server takes in one request go in several, one after another; each part keeps its own
    /// back references, so a caller that chains calls keeps them within maxCallsInRequest (every caller does).
    func call(_ calls: [[Any]], using: [String] = [JMAPClient.core, JMAPClient.mail]) async throws -> [String: [String: Any]] {
        if session == nil || sessionStale {
            sessionStale = false
            try await connect()
        }
        let most = maxCallsInRequest
        if calls.count > most {
            var out: [String: [String: Any]] = [:]
            for start in stride(from: 0, to: calls.count, by: most) {
                let part = try await call(Array(calls[start..<min(start + most, calls.count)]), using: using)
                out.merge(part) { _, new in new }
            }
            return out
        }
        guard let s = session, let url = URL(string: s.apiUrl) else { throw JMAPError.badServer }
        let body = try JSONSerialization.data(withJSONObject: ["using": using, "methodCalls": calls], options: [.withoutEscapingSlashes])
        // Servers cap how many requests may run at once (Faivelo and Stalwart's default: 4). Keep within it, and if
        // the server still says we're over a limit (400 "limit", or 429), wait a moment and try again.
        // A Fastmail sign in token that has just run out gets one retry with a fresh token.
        var data = Data()
        var attempt = 0
        var refreshed = false
        while true {
            await gate.enter()
            let answer: (Data, URLResponse)
            do { answer = try await http.data(for: request(url, method: "POST", body: body, fresh: refreshed)) }
            catch { await gate.leave(); throw error }
            await gate.leave()
            data = answer.0
            let code = (answer.1 as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 && usesOAuth && !refreshed { refreshed = true; continue }
            if code == 401 || code == 403 { throw usesFastmailOAuth ? JMAPError.fastmailSignIn : JMAPError.signIn }
            if code == 200 { break }
            attempt += 1
            if attempt < 4, code == 429 || (code == 400 && Self.problemType(data)?.hasSuffix("limit") == true) {
                try await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000)
                continue
            }
            throw Self.failure(code, data)
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let responses = root["methodResponses"] as? [[Any]] else { throw JMAPError.missing("an answer") }
        // At most once every five minutes, in case a server hands out a fresh sessionState with every answer.
        if let state = root["sessionState"] as? String, let held = session?.state, state != held,
           Date().timeIntervalSince(sessionFetched) > 300 { sessionStale = true }
        var out: [String: [String: Any]] = [:]
        for r in responses where r.count == 3 {
            guard let name = r[0] as? String, let args = r[1] as? [String: Any], let id = r[2] as? String else { continue }
            if name == "error" {
                let method = calls.first { ($0.count == 3 ? $0[2] as? String : nil) == id }?.first as? String ?? id
                let detail = [method, args["description"] as? String, (args["properties"] as? [String])?.joined(separator: ", ")]
                    .compactMap { $0 }.joined(separator: ", ")
                throw JMAPError.method(args["type"] as? String ?? "error", detail)
            }
            out[id] = args
        }
        return out
    }

    /// The most records the server hands back from one /get (RFC 8620 maxObjectsInGet). Stalwart's default is 500.
    var maxObjectsInGet: Int {
        max(1, ((capabilities[Self.core] as? [String: Any])?["maxObjectsInGet"] as? NSNumber)?.intValue ?? 500)
    }

    /// Every record of a type (such as ContactCard). One plain /get first, which is all Fastmail needs; if the
    /// server says that's too many at once (Stalwart stops at 500: John's 500 contacts, 19 Dec 2026), fetch them in
    /// pages it will take, each page a /query for the next ids plus a /get of those ids in the same request.
    func getAll(_ type: String, accountId acc: String, properties: [String]? = nil, using: [String]) async throws -> [[String: Any]] {
        var get: [String: Any] = ["accountId": acc]
        if let properties { get["properties"] = properties }
        do {
            let r = try await call([["\(type)/get", get, "g"]], using: using)
            return (r["g"]?["list"] as? [[String: Any]]) ?? []
        } catch JMAPError.method(let kind, _) where kind == "requestTooLarge" {
            // Too many for one go: carry on below, a page at a time.
        }
        let page = maxObjectsInGet
        var out: [[String: Any]] = []
        var seen = Set<String>()
        var position = 0
        for _ in 0..<1000 {
            var pageGet = get
            pageGet["#ids"] = ["resultOf": "q", "name": "\(type)/query", "path": "/ids"]
            let r = try await call([
                ["\(type)/query", ["accountId": acc, "position": position, "limit": page, "calculateTotal": true], "q"],
                ["\(type)/get", pageGet, "g"],
            ], using: using)
            let ids = (r["q"]?["ids"] as? [String]) ?? []
            for item in (r["g"]?["list"] as? [[String: Any]]) ?? [] {
                if let id = item["id"] as? String, !seen.insert(id).inserted { continue }
                out.append(item)
            }
            position += ids.count
            let total = (r["q"]?["total"] as? NSNumber)?.intValue
            if ids.isEmpty || position >= (total ?? Int.max) || (total == nil && ids.count < page) { break }
        }
        return out
    }

    static func decode<T: Decodable>(_ type: T.Type, from value: Any?) throws -> T {
        guard let value else { throw JMAPError.missing("data") }
        let data = try JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes])
        return try JSONDecoder().decode(T.self, from: data)
    }

    // MARK: Mail

    func mailboxes() async throws -> [Mailbox] {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        let r = try await call([["Mailbox/get", ["accountId": acc], "m"]])
        return try Self.decode([Mailbox].self, from: r["m"]?["list"])
    }

    /// Makes a new folder, inside another one if `parentId` is set.
    func createMailbox(name: String, parentId: String?) async throws {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        let box: [String: Any] = ["name": name, "parentId": parentId.map { $0 as Any } ?? NSNull()]
        let r = try await call([["Mailbox/set", ["accountId": acc, "create": ["new": box]], "m"]])
        if let failed = r["m"]?["notCreated"] as? [String: Any], let first = failed.values.first as? [String: Any] {
            throw JMAPError.method(first["type"] as? String ?? "notCreated", first["description"] as? String)
        }
    }

    func renameMailbox(id: String, name: String) async throws {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        let r = try await call([["Mailbox/set", ["accountId": acc, "update": [id: ["name": name]]], "m"]])
        if let failed = r["m"]?["notUpdated"] as? [String: Any], let first = failed.values.first as? [String: Any] {
            throw JMAPError.method(first["type"] as? String ?? "notUpdated", first["description"] as? String)
        }
    }

    /// One email by its id, with what the lists need.
    func email(_ id: String) async throws -> Email? {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        let r = try await call([["Email/get", ["accountId": acc, "ids": [id], "properties": Email.listProperties], "g"]])
        return try Self.decode([Email].self, from: r["g"]?["list"]).first
    }

    func identities() async throws -> [Identity] {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        let r = try await call([["Identity/get", ["accountId": acc], "i"]], using: [Self.core, Self.mail, Self.submission])
        let list = try Self.decode([Identity].self, from: r["i"]?["list"])
        // Some servers (Cyrus, as some hosts set it up) leave the address empty; the sign in name is the address then.
        guard let me = session?.username, me.contains("@") else { return list }
        return list.map { i in
            guard i.email.isEmpty else { return i }
            return Identity(id: i.id, name: i.name, email: me, textSignature: i.textSignature, replyTo: i.replyTo)
        }
    }

    /// The newest emails matching a filter, with what the lists need (no bodies). `position` pages further down.
    func emails(filter: [String: Any], limit: Int = 100, position: Int = 0, collapseThreads: Bool = Conversations.grouped) async throws -> [Email] {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        var query: [String: Any] = ["accountId": acc, "filter": filter,
                                    "sort": [["property": "receivedAt", "isAscending": false]],
                                    "limit": limit, "position": position, "collapseThreads": collapseThreads]
        if filter.isEmpty { query.removeValue(forKey: "filter") }
        let r = try await call([
            ["Email/query", query, "q"],
            ["Email/get", ["accountId": acc, "#ids": ["resultOf": "q", "name": "Email/query", "path": "/ids"],
                           "properties": Email.listProperties], "g"]
        ])
        return try Self.decode([Email].self, from: r["g"]?["list"])
    }

    // MARK: Keeping a copy on the device

    /// The server's current state string for emails, to ask later what changed since.
    func emailState() async throws -> String {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        let r = try await call([["Email/get", ["accountId": acc, "ids": [String](), "properties": ["id"]], "g"]])
        guard let state = r["g"]?["state"] as? String else { throw JMAPError.missing("a state") }
        return state
    }

    /// One page of every email in the account, newest first, after the email `anchor` (the last of the page before).
    func allEmails(after anchor: String?, limit: Int) async throws -> [Email] {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        var query: [String: Any] = ["accountId": acc, "sort": [["property": "receivedAt", "isAscending": false]],
                                    "limit": limit, "collapseThreads": false]
        if let anchor { query["anchor"] = anchor; query["anchorOffset"] = 1 } else { query["position"] = 0 }
        let r = try await call([
            ["Email/query", query, "q"],
            ["Email/get", ["accountId": acc, "#ids": ["resultOf": "q", "name": "Email/query", "path": "/ids"],
                           "properties": Email.listProperties], "g"]
        ])
        return try Self.decode([Email].self, from: r["g"]?["list"])
    }

    /// What changed since a state: emails added or changed, and ids removed. Throws `JMAPError.method` with
    /// "cannotCalculateChanges" when the server has forgotten that state and everything must be fetched again.
    func emailChanges(since state: String) async throws -> (changed: [String], removed: [String], state: String, more: Bool) {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        let r = try await call([["Email/changes", ["accountId": acc, "sinceState": state, "maxChanges": 500], "c"]])
        guard let c = r["c"], let newState = c["newState"] as? String else { throw JMAPError.missing("changes") }
        let changed = ((c["created"] as? [String]) ?? []) + ((c["updated"] as? [String]) ?? [])
        return (changed, (c["destroyed"] as? [String]) ?? [], newState, (c["hasMoreChanges"] as? Bool) ?? false)
    }

    /// Emails by id, with what the lists need. Ids the server no longer has are left out.
    func emails(ids: [String]) async throws -> [Email] {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        guard !ids.isEmpty else { return [] }
        // No more per request than the server hands back from one /get (maxObjectsInGet).
        var out: [Email] = []
        for start in stride(from: 0, to: ids.count, by: maxObjectsInGet) {
            let part = Array(ids[start..<min(start + maxObjectsInGet, ids.count)])
            let r = try await call([["Email/get", ["accountId": acc, "ids": part, "properties": Email.listProperties], "g"]])
            out += try Self.decode([Email].self, from: r["g"]?["list"])
        }
        return out
    }

    /// The readable text of several emails at once, for reading and searching offline. Pictures sent inside an
    /// email aren't fetched here; opening the email fills them in.
    func contents(of ids: [String]) async throws -> [String: SavedPage] {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        guard !ids.isEmpty else { return [:] }
        if ids.count > maxObjectsInGet {
            var all: [String: SavedPage] = [:]
            for start in stride(from: 0, to: ids.count, by: maxObjectsInGet) {
                all.merge(try await contents(of: Array(ids[start..<min(start + maxObjectsInGet, ids.count)]))) { a, _ in a }
            }
            return all
        }
        let r = try await call([["Email/get", ["accountId": acc, "ids": ids,
                                               "properties": ["id", "htmlBody", "textBody", "bodyValues", "attachments"],
                                               "bodyProperties": ["partId", "blobId", "type", "cid", "name", "size"],
                                               "fetchHTMLBodyValues": true, "fetchTextBodyValues": true,
                                               "maxBodyValueBytes": 1_000_000], "p"]])
        var out: [String: SavedPage] = [:]
        for item in (r["p"]?["list"] as? [[String: Any]]) ?? [] {
            guard let id = item["id"] as? String else { continue }
            let values = (item["bodyValues"] as? [String: [String: Any]]) ?? [:]
            let htmlParts = (item["htmlBody"] as? [[String: Any]]) ?? []
            let textParts = (item["textBody"] as? [[String: Any]]) ?? []
            var html = ""
            for part in htmlParts.isEmpty ? textParts : htmlParts {
                guard let pid = part["partId"] as? String, let value = values[pid]?["value"] as? String else { continue }
                if (part["type"] as? String)?.lowercased() == "text/html" { html += value }
                else { html += "<div class=\"lantern-text\" dir=\"auto\">" + Self.escape(value) + "</div>" }
            }
            let text = textParts.compactMap { $0["partId"] as? String }.compactMap { values[$0]?["value"] as? String }
                .joined(separator: "\n\n").replacingOccurrences(of: "\r\n", with: "\n")
            let files: [Attachment] = ((item["attachments"] as? [[String: Any]]) ?? []).compactMap { f in
                guard let blobId = f["blobId"] as? String else { return nil }
                // Pictures shown inside the email aren't listed as files to open.
                if f["cid"] is String, let t = f["type"] as? String, t.lowercased().hasPrefix("image/"),
                   html.range(of: "cid:", options: .caseInsensitive) != nil { return nil }
                return Attachment(blobId: blobId, name: (f["name"] as? String) ?? "Attachment",
                                  type: (f["type"] as? String) ?? "application/octet-stream", size: (f["size"] as? Int) ?? 0)
            }
            out[id] = SavedPage(html: html, text: text.isEmpty ? Self.plain(html) : text, attachments: files, complete: false)
        }
        return out
    }

    /// Rough plain text from HTML, for the search index when an email has no plain text part.
    static func plain(_ html: String) -> String {
        var s = html.replacingOccurrences(of: "<(style|script)[^>]*>[\\s\\S]*?</\\1>", with: " ", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        for (a, b) in [("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'")] {
            s = s.replacingOccurrences(of: a, with: b)
        }
        return s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }

    /// Every email in a conversation, oldest first.
    func thread(_ threadId: String) async throws -> [Email] {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        let r = try await call([
            ["Thread/get", ["accountId": acc, "ids": [threadId]], "t"],
            ["Email/get", ["accountId": acc, "#ids": ["resultOf": "t", "name": "Thread/get", "path": "/list/*/emailIds"],
                           "properties": Email.listProperties], "g"]
        ])
        let list = try Self.decode([Email].self, from: r["g"]?["list"])
        return list.sorted { $0.date < $1.date }
    }

    /// Every email in each of these conversations, for the list to show who's in it and how many emails it holds.
    func threads(_ threadIds: [String]) async throws -> [String: [Email]] {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        guard !threadIds.isEmpty else { return [:] }
        let r = try await call([
            ["Thread/get", ["accountId": acc, "ids": threadIds], "t"],
            ["Email/get", ["accountId": acc, "#ids": ["resultOf": "t", "name": "Thread/get", "path": "/list/*/emailIds"],
                           "properties": ["id", "threadId", "from", "mailboxIds", "keywords", "receivedAt"]], "g"]
        ])
        var out: [String: [Email]] = [:]
        // Only the fields asked for come back; the rest of Email is optional, so they read as empty.
        for e in try Self.decode([Email].self, from: r["g"]?["list"]) { out[e.threadId, default: []].append(e) }
        return out
    }

    /// The plain text of one email, for quoting in replies and forwards.
    func body(of id: String) async throws -> String {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        let r = try await call([["Email/get", ["accountId": acc, "ids": [id],
                                               "properties": ["textBody", "bodyValues"],
                                               "fetchTextBodyValues": true, "maxBodyValueBytes": 256_000], "b"]])
        guard let list = r["b"]?["list"] as? [[String: Any]], let first = list.first else { return "" }
        let parts = (first["textBody"] as? [[String: Any]]) ?? []
        let values = (first["bodyValues"] as? [String: [String: Any]]) ?? [:]
        let text = parts.compactMap { $0["partId"] as? String }.compactMap { values[$0]?["value"] as? String }.joined(separator: "\n\n")
        return text.replacingOccurrences(of: "\r\n", with: "\n")
    }

    /// The email as a reader sees it: its HTML (or its plain text turned into HTML), with pictures sent inside the
    /// email (cid: links) swapped for data: addresses so they show without any further fetching.
    func page(of id: String) async throws -> (html: String, attachments: [Attachment]) {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        let r = try await call([["Email/get", ["accountId": acc, "ids": [id],
                                               "properties": ["htmlBody", "textBody", "bodyValues", "attachments"],
                                               "bodyProperties": ["partId", "blobId", "type", "cid", "name", "size"],
                                               "fetchHTMLBodyValues": true, "maxBodyValueBytes": 2_000_000], "p"]])
        guard let first = (r["p"]?["list"] as? [[String: Any]])?.first else { return ("", []) }
        let values = (first["bodyValues"] as? [String: [String: Any]]) ?? [:]
        let parts = (first["htmlBody"] as? [[String: Any]]) ?? (first["textBody"] as? [[String: Any]]) ?? []
        var html = ""
        for part in parts {
            guard let pid = part["partId"] as? String, let value = values[pid]?["value"] as? String else { continue }
            if (part["type"] as? String)?.lowercased() == "text/html" { html += value }
            else { html += "<div class=\"lantern-text\" dir=\"auto\">" + Self.escape(value) + "</div>" }
        }
        // Pictures inside the email, linked by cid:, become data: addresses.
        let files = (first["attachments"] as? [[String: Any]]) ?? []
        var used = Set<String>()
        for part in files + parts {
            guard var cid = part["cid"] as? String, let blobId = part["blobId"] as? String,
                  let type = part["type"] as? String, type.lowercased().hasPrefix("image/"),
                  (part["size"] as? Int ?? 0) < 5_000_000 else { continue }
            cid = cid.trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
            // Senders write cid: links in any case, and some percent-encode them.
            let links = Set(["cid:\(cid)", "cid:" + (cid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? cid)])
            guard links.contains(where: { html.range(of: $0, options: .caseInsensitive) != nil }),
                  let data = try? await download(blobId: blobId, type: type) else { continue }
            let inline = "data:\(type);base64,\(data.base64EncodedString())"
            for link in links { html = html.replacingOccurrences(of: link, with: inline, options: .caseInsensitive) }
            used.insert(blobId)
        }
        // Files to open or save: everything attached, except pictures already shown inside the email.
        let attachments: [Attachment] = files.compactMap { f in
            guard let blobId = f["blobId"] as? String, !used.contains(blobId) else { return nil }
            let type = (f["type"] as? String) ?? "application/octet-stream"
            return Attachment(blobId: blobId, name: (f["name"] as? String) ?? "Attachment", type: type, size: (f["size"] as? Int) ?? 0)
        }
        return (html, attachments)
    }

    /// Fetches a file the server holds (an attachment or a picture) with the account's token.
    func download(blobId: String, type: String) async throws -> Data {
        guard let s = session, let acc = accountId else { throw JMAPError.missing("an account") }
        let enc: (String) -> String = { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? $0 }
        let address = s.downloadUrl
            .replacingOccurrences(of: "{accountId}", with: enc(acc))
            .replacingOccurrences(of: "{blobId}", with: enc(blobId))
            .replacingOccurrences(of: "{type}", with: enc(type))
            .replacingOccurrences(of: "{name}", with: "file")
        guard let url = URL(string: address) else { throw JMAPError.badServer }
        var (data, response) = try await http.data(for: request(url))
        if (response as? HTTPURLResponse)?.statusCode == 401 && usesOAuth { (data, response) = try await http.data(for: request(url, fresh: true)) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw JMAPError.http((response as? HTTPURLResponse)?.statusCode ?? 0) }
        return data
    }

    /// Sends a file to the server and returns its blob id, for attaching to an email.
    func upload(_ data: Data, type: String) async throws -> String {
        if session == nil { try await connect() }
        guard let s = session, let acc = accountId else { throw JMAPError.missing("an account") }
        if let most = maxSizeUpload, most > 0, data.count > most { throw JMAPError.method("tooLarge", nil) }
        let enc = acc.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? acc
        guard let url = URL(string: s.uploadUrl.replacingOccurrences(of: "{accountId}", with: enc)) else { throw JMAPError.badServer }
        var r = try await request(url, method: "POST", body: data, contentType: type)
        r.timeoutInterval = 300
        let (out, response) = try await http.data(for: r)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 413 { throw JMAPError.method("tooLarge", nil) }
        guard code == 200 || code == 201 else { throw Self.failure(code, out) }
        guard let root = try JSONSerialization.jsonObject(with: out) as? [String: Any], let blobId = root["blobId"] as? String else {
            throw JMAPError.missing("the uploaded file")
        }
        return blobId
    }

    /// Saves the plain text signature for one of your addresses on the server, so every app shows the same one.
    func setSignature(identityId: String, text: String) async throws {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        let r = try await call([["Identity/set", ["accountId": acc, "update": [identityId: ["textSignature": text]]], "s"]],
                               using: [Self.core, Self.mail, Self.submission])
        if let failed = r["s"]?["notUpdated"] as? [String: Any], let first = failed.values.first as? [String: Any] {
            throw JMAPError.method(first["type"] as? String ?? "notUpdated", first["description"] as? String)
        }
    }

    /// Saves where replies to one of your addresses should go (empty for the address itself).
    func setReplyTo(identityId: String, to addresses: [EmailAddress]) async throws {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        let value: Any = addresses.isEmpty ? NSNull() : addresses.map { ["name": $0.name.map { $0 as Any } ?? NSNull(), "email": $0.email] as [String: Any] }
        let r = try await call([["Identity/set", ["accountId": acc, "update": [identityId: ["replyTo": value]]], "s"]],
                               using: [Self.core, Self.mail, Self.submission])
        if let failed = r["s"]?["notUpdated"] as? [String: Any], let first = failed.values.first as? [String: Any] {
            throw JMAPError.method(first["type"] as? String ?? "notUpdated", first["description"] as? String)
        }
    }

    /// Adds an address you can send from. The server only allows addresses that belong to the account.
    func createIdentity(name: String, email: String) async throws {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        let r = try await call([["Identity/set", ["accountId": acc, "create": ["new": ["name": name, "email": email]]], "s"]],
                               using: [Self.core, Self.mail, Self.submission])
        if let failed = r["s"]?["notCreated"] as? [String: Any], let first = failed.values.first as? [String: Any] {
            throw JMAPError.method(first["type"] as? String ?? "notCreated", first["description"] as? String)
        }
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    /// Changes keywords or mailboxes on several emails at once, as JMAP patches ("keywords/$seen": true).
    /// Big selections (moving 2,000 emails) go in parts the server accepts (maxObjectsInSet).
    func update(_ patches: [String: [String: Any]]) async throws {
        guard let acc = accountId, !patches.isEmpty else { return }
        let ids = Array(patches.keys)
        for start in stride(from: 0, to: ids.count, by: maxObjectsInSet) {
            var part: [String: [String: Any]] = [:]
            for id in ids[start..<min(start + maxObjectsInSet, ids.count)] { part[id] = patches[id] }
            let r = try await call([["Email/set", ["accountId": acc, "update": part], "u"]])
            if let failed = r["u"]?["notUpdated"] as? [String: Any], let first = failed.values.first as? [String: Any] {
                throw JMAPError.method(first["type"] as? String ?? "notUpdated", first["description"] as? String)
            }
        }
    }

    /// Removes emails for good (a draft kept while writing that was then thrown away).
    func destroy(_ ids: [String]) async throws {
        guard let acc = accountId, !ids.isEmpty else { return }
        for start in stride(from: 0, to: ids.count, by: maxObjectsInSet) {
            _ = try await call([["Email/set", ["accountId": acc, "destroy": Array(ids[start..<min(start + maxObjectsInSet, ids.count)])], "d"]])
        }
    }

    /// Deletes emails for good, the way Empty Bin does on the web (George, community, 25 Dec 2026). Unlike `destroy`
    /// it says when the server refused any of them, so the app can tell you instead of quietly leaving them.
    func destroyForGood(_ ids: [String]) async throws {
        guard let acc = accountId, !ids.isEmpty else { return }
        for start in stride(from: 0, to: ids.count, by: maxObjectsInSet) {
            let part = Array(ids[start..<min(start + maxObjectsInSet, ids.count)])
            let r = try await call([["Email/set", ["accountId": acc, "destroy": part], "d"]])
            if let failed = r["d"]?["notDestroyed"] as? [String: Any], let first = failed.values.first as? [String: Any] {
                throw JMAPError.method(first["type"] as? String ?? "notDestroyed", first["description"] as? String)
            }
        }
    }

    /// Every email in one folder, with the folders each is in, a page at a time (for emptying the Bin or Spam).
    func emailsIn(mailbox id: String) async throws -> [(id: String, mailboxIds: [String: Bool])] {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        let page = min(maxObjectsInGet, 500)
        var out: [(id: String, mailboxIds: [String: Bool])] = []
        var position = 0
        for _ in 0..<200 {
            let r = try await call([
                ["Email/query", ["accountId": acc, "filter": ["inMailbox": id], "collapseThreads": false,
                                 "position": position, "limit": page], "q"],
                ["Email/get", ["accountId": acc, "#ids": ["resultOf": "q", "name": "Email/query", "path": "/ids"],
                               "properties": ["id", "mailboxIds"]], "g"]
            ])
            let ids = (r["q"]?["ids"] as? [String]) ?? []
            let list = (r["g"]?["list"] as? [[String: Any]]) ?? []
            for e in list {
                guard let eid = e["id"] as? String else { continue }
                out.append((eid, (e["mailboxIds"] as? [String: Bool]) ?? [id: true]))
            }
            position += ids.count
            if ids.isEmpty || ids.count < page { break }
            if let total = (r["q"]?["total"] as? NSNumber)?.intValue, position >= total { break }
        }
        return out
    }

    /// The email as JMAP wants it, ready to save in Drafts (and, when sending, to submit).
    private func message(from identity: Identity, as address: String?, to: [EmailAddress], cc: [EmailAddress], bcc: [EmailAddress], subject: String, text: String,
                         inReplyTo: String?, references: [String], attachments: [Outgoing], drafts: String,
                         formatted: Bool = false) -> [String: Any] {
        // Apple Mail shows attachments straight after the last line of text, so end on a blank line
        // to give them a line of their own.
        var body = text
        if !attachments.isEmpty {
            while body.hasSuffix(" ") { body.removeLast() }
            if !body.hasSuffix("\n\n") { body += body.hasSuffix("\n") ? "\n" : "\n\n" }
        }
        var draft: [String: Any] = [
            "mailboxIds": [drafts: true],
            "keywords": ["$draft": true, "$seen": true],
            "from": [["name": identity.name, "email": address ?? identity.email]],
            "to": to.map { ["name": $0.name ?? "", "email": $0.email] },
            "subject": subject,
            "bodyValues": ["body": ["value": body]],
            "textBody": [["partId": "body", "type": "text/plain"]]
        ]
        // Bold, lists, links and large file link cards: sent as HTML with a plain text copy (drafts keep the marks so they can be edited).
        if formatted && (Formatting.used(in: body) || LinkCard.used(in: body)) {
            draft["bodyValues"] = ["body": ["value": Formatting.plain(body)], "html": ["value": Formatting.html(body)]]
            draft["htmlBody"] = [["partId": "html", "type": "text/html"]]
        }
        if !attachments.isEmpty {
            draft["attachments"] = attachments.map { ["blobId": $0.blobId, "type": $0.type, "name": $0.name, "disposition": "attachment"] }
        }
        if let replyTo = identity.replyTo, !replyTo.isEmpty {
            draft["replyTo"] = replyTo.map { ["name": $0.name ?? "", "email": $0.email] }
        }
        if !cc.isEmpty { draft["cc"] = cc.map { ["name": $0.name ?? "", "email": $0.email] } }
        // Bcc stays on your copy in Sent; the server sends to those addresses but leaves the header out of what others get.
        if !bcc.isEmpty { draft["bcc"] = bcc.map { ["name": $0.name ?? "", "email": $0.email] } }
        if let inReplyTo { draft["inReplyTo"] = [inReplyTo]; draft["references"] = references + [inReplyTo] }
        return draft
    }

    /// Saves an unfinished email in Drafts, replacing the earlier copy when it's a draft being picked up again.
    /// Returns the new draft's id.
    @discardableResult
    func saveDraft(from identity: Identity, as address: String? = nil, to: [EmailAddress], cc: [EmailAddress], bcc: [EmailAddress], subject: String, text: String,
                   inReplyTo: String?, references: [String] = [], attachments: [Outgoing] = [], drafts: String, replacing: String? = nil) async throws -> String {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        var args: [String: Any] = ["accountId": acc,
                                   "create": ["draft": message(from: identity, as: address, to: to, cc: cc, bcc: bcc, subject: subject, text: text,
                                                               inReplyTo: inReplyTo, references: references, attachments: attachments, drafts: drafts)]]
        if let replacing { args["destroy"] = [replacing] }
        let r = try await call([["Email/set", args, "c"]])
        if let failed = r["c"]?["notCreated"] as? [String: Any], let first = failed.values.first as? [String: Any] {
            throw JMAPError.method(first["type"] as? String ?? "notCreated", first["description"] as? String)
        }
        let created = r["c"]?["created"] as? [String: Any]
        return ((created?["draft"] as? [String: Any])?["id"] as? String) ?? ""
    }

    /// Sends a plain text email: saves it as a draft, submits it, then files it in Sent. When the email started
    /// life as a saved draft, that copy is removed.
    /// `holdFor` (seconds) is Undo send: the server holds the email that long, filed in Sent, so it can still be
    /// called back (cancelScheduled). Only used when the server can hold mail (maxDelayedSend).
    @discardableResult
    func send(from identity: Identity, as address: String? = nil, to: [EmailAddress], cc: [EmailAddress], bcc: [EmailAddress] = [], subject: String, text: String,
              inReplyTo: String?, references: [String] = [], attachments: [Outgoing] = [],
              drafts: String, sent: String, scheduled: String? = nil, replacing: String? = nil, sendAt: Date? = nil,
              holdFor: Int = 0) async throws -> SentEmail? {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        var submission: [String: Any] = ["identityId": identity.id, "emailId": "#draft"]
        // Sent mail is filed in Sent. Mail held to send later waits in Scheduled (when the account has one, as
        // Fastmail does), and moves on to Sent once it has gone (releaseScheduled).
        var filed = sent
        var hold: Date?
        if let sendAt, sendAt > Date().addingTimeInterval(30) {
            if let scheduled { filed = scheduled }
            hold = sendAt
        } else if sendAt == nil, holdFor > 0, maxDelayedSend >= holdFor {
            hold = Date().addingTimeInterval(TimeInterval(holdFor))
        }
        if let hold {
            // Send later (RFC 4865 FUTURERELEASE through JMAP): the server holds the email until then.
            let from = address ?? identity.email
            let all = (to + cc + bcc).map { ["email": $0.email] }
            submission["envelope"] = ["mailFrom": ["email": from, "parameters": ["HOLDUNTIL": Self.utc(hold)]], "rcptTo": all]
        }
        let draft = message(from: identity, as: address, to: to, cc: cc, bcc: bcc, subject: subject, text: text,
                            inReplyTo: inReplyTo, references: references, attachments: attachments, drafts: drafts, formatted: true)
        var create: [String: Any] = ["accountId": acc, "create": ["draft": draft]]
        if let replacing { create["destroy"] = [replacing] }
        let r = try await call([
            ["Email/set", create, "c"],
            ["EmailSubmission/set", ["accountId": acc,
                                      "create": ["send": submission],
                                      "onSuccessUpdateEmail": ["#send": ["mailboxIds/\(drafts)": NSNull(), "mailboxIds/\(filed)": true,
                                                                         "keywords/$draft": NSNull()]]], "s"]
        ], using: [Self.core, Self.mail, Self.submission])
        if let failed = r["c"]?["notCreated"] as? [String: Any], let first = failed.values.first as? [String: Any] {
            throw JMAPError.method(first["type"] as? String ?? "notCreated", first["description"] as? String)
        }
        let emailId = ((r["c"]?["created"] as? [String: Any])?["draft"] as? [String: Any])?["id"] as? String
        if let failed = r["s"]?["notCreated"] as? [String: Any], let first = failed.values.first as? [String: Any] {
            // Some servers (Faivelo, which is Stalwart based) refuse the HOLDUNTIL envelope parameter, yet may still
            // send the email. Remember that this account can't hold mail (Undo send and Send later are then off for
            // it), check whether the email went, and never submit it a second time.
            if first["type"] as? String == "invalidProperties", hold != nil, let emailId {
                markHoldsRefused()
                if let went = try? await alreadySent(emailId, drafts: drafts) {
                    if went.sent {
                        if went.inDrafts {
                            _ = try? await call([["Email/set", ["accountId": acc, "update": [emailId: [
                                "mailboxIds/\(drafts)": NSNull(), "mailboxIds/\(sent)": true, "keywords/$draft": NSNull()]]], "u"]],
                                using: [Self.core, Self.mail])
                        }
                        return SentEmail(emailId: emailId, submissionId: went.submissionId ?? "", heldUntil: nil, filedIn: sent,
                                         notice: "Sent. Your mail server doesn't support Undo send, so it's now off for this account.")
                    }
                    // No sign it went, but Faivelo can send while reporting the error, and its email stays a draft
                    // because the server skips onSuccessUpdateEmail. Never risk sending it twice: leave it in Drafts,
                    // close the compose window and say so calmly. The next send from this account goes with no hold.
                    return SentEmail(emailId: emailId, submissionId: "", heldUntil: nil, filedIn: drafts,
                                     notice: "Your mail server doesn't support Undo send, so it's now off for this account. "
                                        + "Check Sent: if the email isn't there, send it again from Drafts.")
                }
            }
            throw JMAPError.method(first["type"] as? String ?? "notSent", first["description"] as? String)
        }
        guard let emailId,
              let submissionId = ((r["s"]?["created"] as? [String: Any])?["send"] as? [String: Any])?["id"] as? String else { return nil }
        return SentEmail(emailId: emailId, submissionId: submissionId, heldUntil: hold, filedIn: filed)
    }

    /// Opens the server's push channel. Each time mail changes, `changed` runs; the stream ends when the task is cancelled.
    /// A server with no push channel, or one that refuses it, is checked every two minutes instead, so new mail still turns up.
    func listen(changed: @escaping @Sendable () async -> Void) async {
        let checkEvery: UInt64 = 120_000_000_000
        guard let template = session?.eventSourceUrl else {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: checkEvery)
                if !Task.isCancelled { await changed() }
            }
            return
        }
        let address = template.replacingOccurrences(of: "{types}", with: "Email,Mailbox")
            .replacingOccurrences(of: "{closeafter}", with: "no")
            .replacingOccurrences(of: "{ping}", with: "60")
        guard let url = URL(string: address) else { return }
        // Some servers accept the push channel and then never send a change (Jevid, 2 Jan 2027: Paul's test email
        // only showed after a manual refresh). Until the channel has sent a real change, check every two minutes anyway.
        let proven = PushProof()
        let watchdog = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: checkEvery)
                if Task.isCancelled { return }
                if !proven.value { await changed() }
            }
        }
        defer { watchdog.cancel() }
        while !Task.isCancelled {
            var heard = false
            var states = 0
            do {
                // Made afresh each time round, so a Fastmail sign in reconnects with a current access token.
                var r = try await request(url)
                r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                r.timeoutInterval = 600
                let (bytes, response) = try await http.bytes(for: r)
                if let code = (response as? HTTPURLResponse)?.statusCode, code == 200 {
                    for try await line in bytes.lines {
                        if Task.isCancelled { return }
                        // "event: state" or "event:state": the space is optional in an event stream.
                        let t = line.replacingOccurrences(of: " ", with: "")
                        if t.hasPrefix("event:") { heard = true }
                        if t == "event:state" {
                            // Many servers send one state as soon as you connect. Only a later one proves changes come through.
                            states += 1
                            if states > 1 { proven.value = true }
                            await changed()
                        }
                    }
                }
            } catch {
                // Dropped connections are normal (sleep, Wi-Fi changes): wait a little and listen again.
            }
            if Task.isCancelled { return }
            // The stream was refused or ended. Check for mail now, in case something arrived meanwhile,
            // then wait before listening again: briefly after a working stream, longer if it never said anything.
            await changed()
            proven.value = false   // a new connection has to show it works again
            try? await Task.sleep(nanoseconds: heard ? 15_000_000_000 : checkEvery)
        }
    }
}

/// Whether the push channel has sent a real change since it connected, shared with the two minute check.
final class PushProof: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
}

/// Trims quoted replies so a conversation shows only what each person actually wrote.
enum Quote {
    static func newText(_ text: String) -> String {
        var kept: [String] = []
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        for (i, line) in lines.enumerated() {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix(">") { continue }
            // "On Tue, 17 Nov 2026 at 09:42, Maya Chen <maya@...> wrote:" starts the quoted part.
            if t.hasPrefix("On ") && (t.hasSuffix("wrote:") || (i + 1 < lines.count && lines[i + 1].trimmingCharacters(in: .whitespaces).hasSuffix("wrote:"))) { break }
            if t == "-----Original Message-----" || t.hasPrefix("________________________________") { break }
            kept.append(line)
        }
        return kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Lets at most `limit` requests to one server run at the same time; the rest wait their turn.
actor RequestGate {
    private let limit: Int
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { self.limit = limit }

    func enter() async {
        if running < limit { running += 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func leave() {
        if waiting.isEmpty { running = max(0, running - 1) }
        else { waiting.removeFirst().resume() }   // the slot passes straight to the next in line
    }
}
