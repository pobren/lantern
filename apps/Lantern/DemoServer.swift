// Sample mail: a pretend JMAP server that lives inside the app, full of made up emails. "Try it with sample mail"
// on the welcome screen adds it as an account, so anyone (Apple's reviewers included) can try every feature
// without a Fastmail account. The App Store screenshots are taken from it too, so they never show real mail.
// Nothing here touches the network: requests to demo.jmapconnect.app are answered by DemoProtocol below.

import Foundation

enum Demo {
    static let host = "demo.jmapconnect.app"
    static let sessionURL = "https://demo.jmapconnect.app/jmap/session"
    static let kind = "demo"
    static let me = EmailAddress(name: "Sam Taylor", email: "sam@example.com")

    /// Launch arguments used by the screenshot workflow: -JCDemo adds sample mail, -JCScreen picks the screen.
    static var launchedForScreens: Bool { ProcessInfo.processInfo.arguments.contains("-JCDemo") }
    /// Grabs of the first run screens (welcome, and the other provider form) start with no accounts at all.
    static var welcomeShot: Bool { ["welcome", "other"].contains(screen ?? "") }
    /// Website feature shots (-JCSite): sample contacts, Masked Email, newsletters and the rest, for jmapconnect.app only.
    /// The App Store screenshots and "Try it with sample mail" never pass it, so they stay as they are.
    static var siteShots: Bool { ProcessInfo.processInfo.arguments.contains("-JCSite") }
    /// Website shots: the Settings page to open (-JCPane appearance or reading).
    static var pane: String? {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-JCPane"), i + 1 < a.count else { return nil }
        return a[i + 1]
    }
    static var settingsStart: SettingsStart? { pane.flatMap(SettingsStart.init(rawValue:)) }
    static var screen: String? {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-JCScreen"), i + 1 < a.count else { return nil }
        return a[i + 1]
    }
}

/// Answers the app's requests to the sample server, as if it were a real JMAP server across the internet.
final class DemoProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == Demo.host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let body = Self.body(of: request)
        let (status, data, type) = DemoServer.shared.respond(path: url.path, method: request.httpMethod ?? "GET",
                                                             body: body, contentType: request.value(forHTTPHeaderField: "Content-Type"))
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": type])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func body(of request: URLRequest) -> Data {
        if let b = request.httpBody { return b }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }
}

final class DemoServer: @unchecked Sendable {
    static let shared = DemoServer()

    private struct Box { var id: String; var name: String; var role: String?; var parentId: String?; var sort: Int }
    private struct Mail {
        var id: String
        var threadId: String
        var mailboxIds: [String: Bool]
        var keywords: [String: Bool]
        var from: [EmailAddress]
        var to: [EmailAddress]
        var cc: [EmailAddress] = []
        var bcc: [EmailAddress] = []
        var replyTo: [EmailAddress]? = nil
        var subject: String
        var text: String
        var html: String? = nil
        var received: Date
        var files: [(blobId: String, name: String, type: String, size: Int)] = []
        var messageId: String
        var inReplyTo: String? = nil
        var references: [String] = []
        var list = false
    }
    private struct Who { var id: String; var name: String; var email: String; var signature: String; var replyTo: [EmailAddress]? }

    private let lock = NSLock()
    private var boxes: [Box] = []
    private var mails: [String: Mail] = [:]
    private var identities: [Who] = []
    private var blobs: [String: (Data, String)] = [:]
    private var counter = 0

    private init() { seed() }

    private func next(_ prefix: String) -> String { counter += 1; return "\(prefix)\(counter)" }

    // MARK: HTTP

    func respond(path: String, method: String, body: Data, contentType: String?) -> (Int, Data, String) {
        lock.lock(); defer { lock.unlock() }
        if path.hasSuffix("/session") { return (200, json(session()), "application/json") }
        if path.hasSuffix("/api") {
            guard let root = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let calls = root["methodCalls"] as? [[Any]] else { return (400, Data(), "text/plain") }
            return (200, json(["methodResponses": run(calls), "sessionState": "1"]), "application/json")
        }
        if path.contains("/upload/") {
            let id = next("up")
            let type = contentType ?? "application/octet-stream"
            blobs[id] = (body, type)
            return (200, json(["accountId": "demo", "blobId": id, "type": type, "size": body.count]), "application/json")
        }
        if path.contains("/download/") {
            // /jmap/download/{accountId}/{blobId}/{name}
            let parts = path.split(separator: "/").map(String.init)
            guard let i = parts.firstIndex(of: "download"), i + 2 < parts.count else { return (404, Data(), "text/plain") }
            let blobId = parts[i + 2].removingPercentEncoding ?? parts[i + 2]
            if let blob = blobs[blobId] { return (200, blob.0, blob.1) }
            if let m = mails.values.first(where: { "eml-" + $0.id == blobId }) { return (200, Data(eml(m).utf8), "message/rfc822") }
            return (404, Data(), "text/plain")
        }
        return (404, Data(), "text/plain")
    }

    private func orNull(_ value: Any?) -> Any { value ?? NSNull() }

    private func json(_ value: Any) -> Data { (try? JSONSerialization.data(withJSONObject: value)) ?? Data() }

    private func session() -> [String: Any] {
        var primary: [String: Any] = [JMAPClient.mail: "demo", JMAPClient.submission: "demo"]
        var caps: [String: Any] = [:]
        var accounts: [String: Any] = [:]
        if Demo.siteShots {
            for c in [JMAPClient.vacation, JMAPClient.contacts, JMAPClient.masked] {
                primary[c] = "demo"
                caps[c] = [String: Any]()
            }
            let submission: [String: Any] = ["maxDelayedSend": 2_592_000]
            let accountCaps: [String: Any] = [JMAPClient.submission: submission]
            let demo: [String: Any] = ["name": Demo.me.email, "accountCapabilities": accountCaps]
            accounts["demo"] = demo
        }
        var out: [String: Any] = [:]
        out["apiUrl"] = "https://\(Demo.host)/jmap/api"
        out["downloadUrl"] = "https://\(Demo.host)/jmap/download/{accountId}/{blobId}/{name}?type={type}"
        out["uploadUrl"] = "https://\(Demo.host)/jmap/upload/{accountId}"
        out["username"] = Demo.me.email
        out["primaryAccounts"] = primary
        out["state"] = "1"
        out["capabilities"] = caps
        out["accounts"] = accounts
        return out
    }

    // MARK: Methods

    private func run(_ calls: [[Any]]) -> [[Any]] {
        var out: [[Any]] = []
        var results: [String: [String: Any]] = [:]
        var created: [String: String] = [:]   // "#draft" style references made earlier in this request
        for call in calls where call.count == 3 {
            guard let name = call[0] as? String, var args = call[1] as? [String: Any], let id = call[2] as? String else { continue }
            for (key, value) in args where key.hasPrefix("#") {
                if let ref = value as? [String: Any] { args[String(key.dropFirst())] = resolve(ref, results) }
                args.removeValue(forKey: key)
            }
            let answer: [String: Any]
            switch name {
            case "Mailbox/get": answer = mailboxGet()
            case "Mailbox/set": answer = mailboxSet(args)
            case "Email/query": answer = emailQuery(args)
            case "Email/get": answer = emailGet(args)
            case "Thread/get": answer = threadGet(args)
            case "Identity/get": answer = ["accountId": "demo", "state": "1", "list": identities.map(identityJSON)]
            case "Identity/set": answer = identitySet(args)
            case "Email/set": answer = emailSet(args, &created)
            case "EmailSubmission/set": answer = submissionSet(args, &created)
            case "AddressBook/get": answer = ["accountId": "demo", "state": "1", "notFound": [String](),
                                              "list": [["id": "book", "name": "Personal", "isDefault": true]]]
            case "ContactCard/get": answer = ["accountId": "demo", "state": "1", "notFound": [String](), "list": Self.people]
            case "ContactCard/set": answer = ["accountId": "demo", "created": [:] as [String: Any], "updated": [:] as [String: Any]]
            case "MaskedEmail/get": answer = ["accountId": "demo", "state": "1", "notFound": [String](), "list": Self.masks]
            case "VacationResponse/get": answer = vacation()
            case "EmailSubmission/query": answer = ["accountId": "demo", "queryState": "1", "ids": [String](), "position": 0]
            case "EmailSubmission/get": answer = ["accountId": "demo", "state": "1", "list": [[String: Any]](), "notFound": [String]()]
            default:
                out.append(["error", ["type": "unknownMethod"], id])
                continue
            }
            results[id] = answer
            out.append([name, answer, id])
        }
        return out
    }

    private func resolve(_ ref: [String: Any], _ results: [String: [String: Any]]) -> Any {
        guard let of = ref["resultOf"] as? String, let path = ref["path"] as? String, let r = results[of] else { return [String]() }
        if path == "/ids" { return r["ids"] ?? [String]() }
        if path == "/list/*/emailIds" {
            return ((r["list"] as? [[String: Any]]) ?? []).flatMap { ($0["emailIds"] as? [String]) ?? [] }
        }
        return [String]()
    }

    private func mailboxGet() -> [String: Any] {
        let list: [[String: Any]] = boxes.map { b in
            let inside = mails.values.filter { $0.mailboxIds[b.id] == true }
            let unread = inside.filter { $0.keywords["$seen"] != true }
            return ["id": b.id, "name": b.name, "role": orNull(b.role), "parentId": orNull(b.parentId),
                    "sortOrder": b.sort, "totalEmails": inside.count, "unreadEmails": unread.count]
        }
        return ["accountId": "demo", "state": "1", "list": list, "notFound": [String]()]
    }

    private func mailboxSet(_ args: [String: Any]) -> [String: Any] {
        var created: [String: Any] = [:]
        var updated: [String: Any] = [:]
        for (key, value) in (args["create"] as? [String: [String: Any]]) ?? [:] {
            let id = next("box")
            boxes.append(Box(id: id, name: (value["name"] as? String) ?? "New folder", role: nil, parentId: value["parentId"] as? String, sort: 50))
            created[key] = ["id": id]
        }
        for (id, patch) in (args["update"] as? [String: [String: Any]]) ?? [:] {
            if let i = boxes.firstIndex(where: { $0.id == id }), let name = patch["name"] as? String { boxes[i].name = name }
            updated[id] = NSNull()
        }
        return ["accountId": "demo", "created": created, "updated": updated]
    }

    private func emailQuery(_ args: [String: Any]) -> [String: Any] {
        let filter = (args["filter"] as? [String: Any]) ?? [:]
        var found = Array(mails.values).filter { matches($0, filter) }
        found.sort { $0.received > $1.received }
        if (args["collapseThreads"] as? Bool) == true {
            var seen = Set<String>()
            found = found.filter { seen.insert($0.threadId).inserted }
        }
        let position = (args["position"] as? Int) ?? 0
        let limit = (args["limit"] as? Int) ?? 100
        let ids = found.dropFirst(position).prefix(limit).map(\.id)
        return ["accountId": "demo", "queryState": "1", "position": position, "ids": Array(ids), "total": found.count]
    }

    private func vacation() -> [String: Any] {
        var v: [String: Any] = ["id": "singleton", "isEnabled": true, "subject": "Out of office"]
        v["fromDate"] = Self.iso.string(from: Date().addingTimeInterval(86_400 * 3))
        v["toDate"] = Self.iso.string(from: Date().addingTimeInterval(86_400 * 10))
        v["textBody"] = "Thanks for your email. I'm away until Monday 21 December and will reply when I'm back.\n\nSam"
        let list: [[String: Any]] = [v]
        return ["accountId": "demo", "state": "1", "notFound": [String](), "list": list]
    }

    /// The parts of a JMAP Email/query filter the app uses: folders, words, people, headers, dates and AND / OR / NOT.
    private func matches(_ m: Mail, _ f: [String: Any]) -> Bool {
        if let op = f["operator"] as? String {
            let parts = ((f["conditions"] as? [[String: Any]]) ?? []).map { matches(m, $0) }
            switch op {
            case "OR": return parts.contains(true)
            case "NOT": return !parts.contains(true)
            default: return !parts.contains(false)
            }
        }
        if let box = f["inMailbox"] as? String, m.mailboxIds[box] != true { return false }
        if let skip = f["inMailboxOtherThan"] as? [String], m.mailboxIds.keys.contains(where: { skip.contains($0) }) { return false }
        if let words = (f["text"] as? String)?.lowercased(), !words.isEmpty,
           !([m.subject, m.text] + m.from.map(\.full) + m.to.map(\.full)).contains(where: { $0.lowercased().contains(words) }) { return false }
        for (key, list) in [("from", m.from), ("to", m.to), ("cc", m.cc)] {
            if let who = (f[key] as? String)?.lowercased(), !who.isEmpty,
               !list.contains(where: { $0.full.lowercased().contains(who) }) { return false }
        }
        if let header = f["header"] as? [String], header.first?.lowercased() == "list-unsubscribe", !m.list { return false }
        if let after = (f["after"] as? String).flatMap({ Self.iso.date(from: $0) ?? Email.isoPlain.date(from: $0) }), m.received < after { return false }
        if let word = f["hasKeyword"] as? String, m.keywords[word] != true { return false }
        return true
    }

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private func addresses(_ list: [EmailAddress]) -> [[String: Any]] {
        list.map { ["name": orNull($0.name), "email": $0.email] as [String: Any] }
    }

    private func emailJSON(_ m: Mail) -> [String: Any] {
        var e: [String: Any] = [
            "id": m.id, "threadId": m.threadId, "mailboxIds": m.mailboxIds, "keywords": m.keywords,
            "from": addresses(m.from), "to": addresses(m.to), "cc": addresses(m.cc), "bcc": addresses(m.bcc),
            "subject": m.subject, "preview": String(m.text.replacingOccurrences(of: "\n", with: " ").prefix(160)),
            "receivedAt": Self.iso.string(from: m.received), "hasAttachment": !m.files.isEmpty,
            "messageId": [m.messageId], "references": m.references, "blobId": "eml-" + m.id,
            "textBody": [["partId": "t", "type": "text/plain"]],
            "htmlBody": [["partId": m.html == nil ? "t" : "h", "type": m.html == nil ? "text/plain" : "text/html"]],
            "attachments": m.files.map { ["partId": $0.blobId, "blobId": $0.blobId, "type": $0.type, "name": $0.name, "size": $0.size] }
        ]
        e["replyTo"] = orNull(m.replyTo.map(addresses))
        e["inReplyTo"] = orNull(m.inReplyTo.map { [$0] })
        var values: [String: Any] = ["t": ["value": m.text, "isTruncated": false]]
        if let html = m.html { values["h"] = ["value": html, "isTruncated": false] }
        e["bodyValues"] = values
        return e
    }

    private func emailGet(_ args: [String: Any]) -> [String: Any] {
        let ids = (args["ids"] as? [String]) ?? []
        let list = ids.compactMap { mails[$0] }.map(emailJSON)
        return ["accountId": "demo", "state": "1", "list": list, "notFound": ids.filter { mails[$0] == nil }]
    }

    private func threadGet(_ args: [String: Any]) -> [String: Any] {
        let ids = (args["ids"] as? [String]) ?? []
        let list: [[String: Any]] = ids.map { t in
            ["id": t, "emailIds": mails.values.filter { $0.threadId == t }.sorted { $0.received < $1.received }.map(\.id)]
        }
        return ["accountId": "demo", "state": "1", "list": list, "notFound": [String]()]
    }

    private func identityJSON(_ w: Who) -> [String: Any] {
        ["id": w.id, "name": w.name, "email": w.email, "textSignature": w.signature,
         "replyTo": orNull(w.replyTo.map(addresses)), "mayDelete": true]
    }

    private func identitySet(_ args: [String: Any]) -> [String: Any] {
        var created: [String: Any] = [:]
        var updated: [String: Any] = [:]
        for (key, value) in (args["create"] as? [String: [String: Any]]) ?? [:] {
            let id = next("id")
            identities.append(Who(id: id, name: (value["name"] as? String) ?? Demo.me.name ?? "", email: (value["email"] as? String) ?? "", signature: "", replyTo: nil))
            created[key] = ["id": id]
        }
        for (id, patch) in (args["update"] as? [String: [String: Any]]) ?? [:] {
            guard let i = identities.firstIndex(where: { $0.id == id }) else { continue }
            if let s = patch["textSignature"] as? String { identities[i].signature = s }
            if patch.keys.contains("replyTo") { identities[i].replyTo = Self.parse(patch["replyTo"]) }
            updated[id] = NSNull()
        }
        return ["accountId": "demo", "created": created, "updated": updated]
    }

    private static func parse(_ value: Any?) -> [EmailAddress]? {
        guard let list = value as? [[String: Any]] else { return nil }
        return list.compactMap { a in (a["email"] as? String).map { EmailAddress(name: a["name"] as? String, email: $0) } }
    }

    /// Applies a JMAP patch ("keywords/$seen": true, "mailboxIds/x": null, or whole "mailboxIds").
    private func apply(_ patch: [String: Any], to id: String) {
        guard var m = mails[id] else { return }
        for (key, value) in patch {
            if key == "mailboxIds", let v = value as? [String: Bool] { m.mailboxIds = v; continue }
            if key == "keywords", let v = value as? [String: Bool] { m.keywords = v; continue }
            let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let on = (value as? Bool) == true
            if parts[0] == "mailboxIds" { if on { m.mailboxIds[parts[1]] = true } else { m.mailboxIds.removeValue(forKey: parts[1]) } }
            if parts[0] == "keywords" { if on { m.keywords[parts[1]] = true } else { m.keywords.removeValue(forKey: parts[1]) } }
        }
        mails[id] = m
    }

    private func emailSet(_ args: [String: Any], _ made: inout [String: String]) -> [String: Any] {
        var created: [String: Any] = [:]
        var updated: [String: Any] = [:]
        for (key, v) in (args["create"] as? [String: [String: Any]]) ?? [:] {
            let id = next("m")
            let values = (v["bodyValues"] as? [String: [String: Any]]) ?? [:]
            let text = values.values.compactMap { $0["value"] as? String }.first ?? ""
            let inReplyTo = (v["inReplyTo"] as? [String])?.first
            let thread = inReplyTo.flatMap { r in mails.values.first { $0.messageId == r }?.threadId } ?? next("t")
            let files: [(blobId: String, name: String, type: String, size: Int)] = ((v["attachments"] as? [[String: Any]]) ?? []).map { a in
                let blob = (a["blobId"] as? String) ?? ""
                return (blob, (a["name"] as? String) ?? "File", (a["type"] as? String) ?? "application/octet-stream", blobs[blob]?.0.count ?? 0)
            }
            mails[id] = Mail(id: id, threadId: thread, mailboxIds: (v["mailboxIds"] as? [String: Bool]) ?? [:],
                             keywords: (v["keywords"] as? [String: Bool]) ?? [:], from: Self.parse(v["from"]) ?? [Demo.me],
                             to: Self.parse(v["to"]) ?? [], cc: Self.parse(v["cc"]) ?? [], bcc: Self.parse(v["bcc"]) ?? [],
                             replyTo: Self.parse(v["replyTo"]), subject: (v["subject"] as? String) ?? "", text: text,
                             received: Date(), files: files, messageId: "\(id)@demo.jmapconnect.app",
                             inReplyTo: inReplyTo, references: (v["references"] as? [String]) ?? [])
            made["#" + key] = id
            created[key] = ["id": id, "threadId": thread, "blobId": "eml-" + id, "size": text.utf8.count]
        }
        for (id, patch) in (args["update"] as? [String: [String: Any]]) ?? [:] {
            apply(patch, to: made[id] ?? id)
            updated[id] = NSNull()
        }
        let destroyed = ((args["destroy"] as? [String]) ?? []).filter { mails.removeValue(forKey: $0) != nil }
        return ["accountId": "demo", "created": created, "updated": updated, "destroyed": destroyed]
    }

    /// "Sends" an email: it never leaves the app, it just files itself in Sent, the way a real server would.
    private func submissionSet(_ args: [String: Any], _ made: inout [String: String]) -> [String: Any] {
        var created: [String: Any] = [:]
        for (key, v) in (args["create"] as? [String: [String: Any]]) ?? [:] {
            let ref = (v["emailId"] as? String) ?? ""
            let emailId = made[ref] ?? ref
            created[key] = ["id": next("sub")]
            if let patch = (args["onSuccessUpdateEmail"] as? [String: [String: Any]])?["#" + key] { apply(patch, to: emailId) }
        }
        return ["accountId": "demo", "created": created]
    }

    private func eml(_ m: Mail) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
        return """
        From: \(m.from.map(\.full).joined(separator: ", "))\r
        To: \(m.to.map(\.full).joined(separator: ", "))\r
        Subject: \(m.subject)\r
        Date: \(f.string(from: m.received))\r
        Message-ID: <\(m.messageId)>\r
        Content-Type: text/plain; charset=utf-8\r
        \r
        \(m.text.replacingOccurrences(of: "\n", with: "\r\n"))
        """
    }

    // MARK: Sample mail

    private func seed() {
        boxes = [
            Box(id: "inbox", name: "Inbox", role: "inbox", parentId: nil, sort: 1),
            Box(id: "drafts", name: "Drafts", role: "drafts", parentId: nil, sort: 2),
            Box(id: "sent", name: "Sent", role: "sent", parentId: nil, sort: 3),
            Box(id: "archive", name: "Archive", role: "archive", parentId: nil, sort: 4),
            Box(id: "junk", name: "Spam", role: "junk", parentId: nil, sort: 5),
            Box(id: "trash", name: "Trash", role: "trash", parentId: nil, sort: 6),
            Box(id: "clients", name: "Clients", role: nil, parentId: nil, sort: 10),
            Box(id: "receipts", name: "Receipts", role: nil, parentId: nil, sort: 11),
            Box(id: "travel", name: "Travel", role: nil, parentId: nil, sort: 12),
            Box(id: "japan", name: "Japan 2027", role: nil, parentId: "travel", sort: 13)
        ]
        identities = [
            Who(id: "sam", name: "Sam Taylor", email: Demo.me.email, signature: "Sam Taylor\nNorthwind Studio", replyTo: nil),
            Who(id: "studio", name: "Northwind Studio", email: "*@northwind.example", signature: "Northwind Studio\nnorthwind.example", replyTo: nil)
        ]
        blobs["pdf1"] = (Self.pdf, "application/pdf")
        blobs["png1"] = (Self.png, "image/png")
        blobs["pdf2"] = (Self.pdf, "application/pdf")

        let maya = EmailAddress(name: "Maya Chen", email: "maya@studio-north.example")
        let tom = EmailAddress(name: "Tom Okafor", email: "tom@okafor.example")
        let leo = EmailAddress(name: "Leo Park", email: "leo@parkfamily.example")
        let ana = EmailAddress(name: "Ana Rodrigues", email: "ana@rodrigues-law.example")
        let studio = EmailAddress(name: "Sam Taylor", email: "hello@northwind.example")
        let now = Date()
        let cal = Calendar.current
        func at(_ daysAgo: Int, _ hour: Int, _ minute: Int) -> Date {
            let day = cal.date(byAdding: .day, value: -daysAgo, to: now) ?? now
            let d = cal.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
            // Today's sample mail is never in the future, whatever time the app is opened.
            return d > now ? now.addingTimeInterval(-Double(60 * (12 - min(hour, 11)))) : d
        }
        var n = 0
        func add(_ box: String, _ from: EmailAddress, to: [EmailAddress] = [Demo.me], cc: [EmailAddress] = [], _ subject: String,
                 _ text: String, html: String? = nil, _ when: Date, read: Bool = true, starred: Bool = false,
                 files: [(String, String, String, Int)] = [], thread: String? = nil, replyTo: String? = nil, list: Bool = false) -> Mail {
            n += 1
            let id = "s\(n)"
            var k: [String: Bool] = [:]
            if read { k["$seen"] = true }
            if starred { k["$flagged"] = true }
            if box == "drafts" { k["$draft"] = true }
            let m = Mail(id: id, threadId: thread ?? "t-\(id)", mailboxIds: [box: true], keywords: k, from: [from], to: to, cc: cc,
                         subject: subject, text: text, html: html, received: when,
                         files: files.map { (blobId: $0.0, name: $0.1, type: $0.2, size: $0.3) },
                         messageId: "\(id)@sample.example", inReplyTo: replyTo, references: replyTo.map { [$0] } ?? [])
            var made = m
            made.list = list
            mails[id] = made
            return made
        }

        _ = add("inbox", maya, "Sketches for the spring launch", """
        Hi Sam,

        Here are the three directions we talked about on Monday. I think the second one has the most energy, but the first is the safest for print.

        The moodboard shows the colours side by side. If you can pick one by Friday, we'll have finished artwork the week after.

        Thanks,
        Maya
        """, at(0, 9, 42), read: false, files: [("pdf1", "spring-directions.pdf", "application/pdf", 2_400_000), ("png1", "moodboard.png", "image/png", 860_000)])
        _ = add("inbox", tom, "Saturday plans", """
        Still on for the climb? I've booked the 10am slot and the café after, if the weather holds.

        Tom
        """, at(0, 9, 15), read: false, starred: true)
        _ = add("inbox", EmailAddress(name: "Kestrel Bank", email: "statements@kestrel-bank.example"), "Your November statement is ready", """
        Hello Sam,

        Your statement for November is ready to view in the app. Nothing needs doing right now.

        Kestrel Bank
        """, at(0, 8, 3))
        _ = add("inbox", ana, "Contract, signed copy attached", """
        Hi Sam,

        All signed on our side. A copy is attached for your records, and the invoice will follow.

        Best wishes,
        Ana
        """, at(1, 16, 20), files: [("pdf2", "Northwind contract (signed).pdf", "application/pdf", 312_000)])
        _ = add("inbox", EmailAddress(name: "Hillside Books", email: "orders@hillside-books.example"), "Your order is on its way", """
        Good news: your books left us this morning and should be with you by Friday.
        """, html: """
        <div style="font-family:-apple-system,Helvetica,Arial,sans-serif;max-width:560px;margin:0 auto;color:#2b2b2b">
        <div style="background:#2f5d50;color:#fff;padding:22px 26px;border-radius:12px 12px 0 0;font-size:20px;font-weight:600">Hillside Books</div>
        <div style="border:1px solid #e3e3e3;border-top:0;padding:24px 26px;border-radius:0 0 12px 12px">
        <p style="font-size:17px;margin:0 0 12px">Good news: your books left us this morning.</p>
        <p style="margin:0 0 18px;color:#555">They should be with you by Friday.</p>
        <table style="width:100%;border-collapse:collapse;font-size:15px">
        <tr><td style="padding:8px 0;border-bottom:1px solid #eee">The Overstory</td><td style="text-align:right;border-bottom:1px solid #eee">£10.99</td></tr>
        <tr><td style="padding:8px 0;border-bottom:1px solid #eee">A Field Guide to Getting Lost</td><td style="text-align:right;border-bottom:1px solid #eee">£9.99</td></tr>
        <tr><td style="padding:8px 0;font-weight:600">Total</td><td style="text-align:right;font-weight:600">£20.98</td></tr>
        </table>
        </div></div>
        """, at(1, 11, 5))
        let lisbon = add("sent", studio, to: [leo], "Lisbon in April", """
        Hi Leo,

        Are we still thinking Lisbon for the April trip? I'm free from the 14th.

        Sam
        """, at(3, 18, 30))
        _ = add("inbox", leo, "Re: Lisbon in April", """
        Flights look good for the 14th. Shall I hold the apartment near the river for four nights?

        Leo
        """, at(2, 10, 12), thread: lisbon.threadId, replyTo: lisbon.messageId)
        // An invitation sent the way iCloud sends them (time zone block, quoted EMAIL parameters, .ics attachment),
        // so sample mail shows the invite card and the tap test can check it loads.
        let inviteDay = cal.date(byAdding: .day, value: 3, to: now) ?? now
        let inviteStart = cal.date(bySettingHour: 10, minute: 30, second: 0, of: inviteDay) ?? inviteDay
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.dateFormat = "yyyyMMdd'T'HHmmss"
        let invite = """
        BEGIN:VCALENDAR\r
        VERSION:2.0\r
        PRODID:-//Apple Inc.//iPhone OS 26.1//EN\r
        METHOD:REQUEST\r
        CALSCALE:GREGORIAN\r
        BEGIN:VTIMEZONE\r
        TZID:\(TimeZone.current.identifier)\r
        END:VTIMEZONE\r
        BEGIN:VEVENT\r
        UID:launch-planning-sample@brightwell.example\r
        DTSTAMP:\(ICal.stamp(now))\r
        DTSTART;TZID=\(TimeZone.current.identifier):\(local.string(from: inviteStart))\r
        DTEND;TZID=\(TimeZone.current.identifier):\(local.string(from: inviteStart.addingTimeInterval(3_600)))\r
        SUMMARY:Launch planning\r
        LOCATION:Brightwell office\\, 2nd floor\r
        ORGANIZER;CN="Priya Shah";EMAIL="priya@brightwell.example":mailto:priya@brightwell.example\r
        ATTENDEE;CN="Priya Shah";CUTYPE=INDIVIDUAL;EMAIL="priya@brightwell.example";PARTSTAT=ACCEPTED;ROLE=CHAIR:mailto:priya@brightwell.example\r
        ATTENDEE;CN="Sam Taylor";CUTYPE=INDIVIDUAL;EMAIL="\(Demo.me.email)";PARTSTAT=NEEDS-ACTION;ROLE=REQ-PARTICIPANT;RSVP=TRUE:mailto:\(Demo.me.email)\r
        SEQUENCE:0\r
        END:VEVENT\r
        END:VCALENDAR\r

        """
        blobs["ics1"] = (Data(invite.utf8), "text/calendar")
        _ = add("inbox", EmailAddress(name: "Priya Shah", email: "priya@brightwell.example"), "Invitation: Launch planning", """
        Priya Shah has invited you to Launch planning.
        """, at(2, 15, 30), read: false, files: [("ics1", "invite.ics", "text/calendar", invite.utf8.count)])
        _ = add("inbox", EmailAddress(name: "Priya Shah", email: "priya@brightwell.example"), "Notes from Tuesday's review", """
        Hi Sam,

        Thanks for a great session. I've written up the three actions we agreed, with owners and dates, so nothing slips before the launch.

        Speak soon,
        Priya
        """, at(3, 14, 48))
        _ = add("inbox", EmailAddress(name: "Northwind Coffee", email: "hello@northwind-coffee.example"), "Your loyalty card is full", """
        Your next coffee is on us. Show this email at the counter any time this month.
        """, at(4, 7, 55))
        _ = add("clients", EmailAddress(name: "Jonas Weber", email: "jonas@weber-design.example"), "Website copy, second round", """
        Hi Sam, the second round of copy is in the shared folder. Only the About page has big changes.
        """, at(5, 15, 2))
        _ = add("clients", maya, "Invoice 2026-114", "Attached as usual. Thanks again for the quick turnaround.", at(9, 12, 0))
        _ = add("receipts", EmailAddress(name: "Rail Booking", email: "tickets@railbooking.example"), "Your tickets for 21 November", "London to Bristol, 08:30, coach C seat 42.", at(6, 20, 10))
        _ = add("travel", leo, "Packing list", "Sun cream, walking shoes and the good camera. Anything I've missed?", at(12, 19, 0))
        _ = add("japan", EmailAddress(name: "Sakura Ryokan", email: "stay@sakura-ryokan.example"), "Your stay in Kyoto is confirmed", "We look forward to welcoming you on 3 April 2027 for three nights.", at(14, 6, 30))
        _ = add("archive", tom, "Climbing photos", "A few of the better ones from last weekend. You look far braver than you were.", at(16, 21, 4))
        _ = add("junk", EmailAddress(name: "Prize Desk", email: "winner@prize-desk.example"), "You've won a luxury cruise!!!", "Claim your prize today by confirming your bank details.", at(1, 3, 12), read: false)
        _ = add("drafts", Demo.me, to: [EmailAddress(name: "Priya Shah", email: "priya@brightwell.example")], "Launch timings", """
        Hi Priya,

        Quick thought on the launch timings: could we move the press preview to the Wednesday?
        """, at(0, 7, 40))

        // Website feature shots only: newsletters for the newsletter manager, one with a tracking pixel.
        guard Demo.siteShots else { return }
        // 1.8 features: a sign in code, an email in German to translate and a longer conversation.
        _ = add("inbox", EmailAddress(name: "Brightwell Accounts", email: "no-reply@brightwell.example"), "Your sign in code", """
        Hi Sam,

        Your sign in code is 482913. It works for the next 10 minutes.

        If you didn't ask for it, you can ignore this email.
        """, at(0, 8, 41), read: false)
        _ = add("inbox", EmailAddress(name: "Jonas Weber", email: "jonas@weber-design.example"), "Neue Entwürfe für die Startseite", """
        Hallo Sam,

        die neuen Entwürfe für die Startseite liegen im gemeinsamen Ordner. Ich habe die Farben etwas wärmer gemacht und die Überschriften gekürzt.

        Kannst du bis Donnerstag einen Blick darauf werfen? Dann schicke ich die finalen Dateien am Freitag.

        Viele Grüße
        Jonas
        """, at(0, 7, 58), read: false)
        let held = add("sent", studio, to: [leo], "Re: Lisbon in April", """
        Yes please, hold it. I'll book the flights tonight.

        Sam
        """, at(2, 12, 40), thread: lisbon.threadId, replyTo: lisbon.messageId)
        _ = add("inbox", leo, "Re: Lisbon in April", """
        Done: the apartment is ours for four nights from the 14th. I've sent you the address.

        Leo
        """, at(1, 9, 5), read: false, thread: lisbon.threadId, replyTo: held.messageId)
        let weekly = EmailAddress(name: "The Weekly Brief", email: "brief@weeklybrief.example")
        let garden = EmailAddress(name: "Garden Notes", email: "hello@gardennotes.example")
        let deals = EmailAddress(name: "Outdoor Deals", email: "offers@outdoordeals.example")
        let design = EmailAddress(name: "Type & Grid", email: "letters@typeandgrid.example")
        let pixel = #"<img src="https://news.weeklybrief.example/open.gif?u=8812" width="1" height="1" alt="">"#
        _ = add("inbox", weekly, "Five things worth reading this week", """
        Good morning. This week: a small town that runs on solar, why paper maps are back and the best winter walks.
        """, html: """
        <div style="font-family:Georgia,serif;max-width:560px;margin:0 auto;color:#222">
        <div style="font-size:26px;font-weight:700;padding:18px 0;border-bottom:3px solid #222">The Weekly Brief</div>
        <p style="font-size:17px;line-height:1.5">Good morning. This week: a small town that runs on solar, why paper maps are back and the best winter walks.</p>
        <p style="font-size:17px;line-height:1.5"><strong>1.</strong> The town that runs on sunshine</p>
        <p style="font-size:17px;line-height:1.5"><strong>2.</strong> Paper maps are back</p>
        <p style="font-size:17px;line-height:1.5"><strong>3.</strong> Ten winter walks</p>
        \(pixel)</div>
        """, at(0, 6, 30), read: false, list: true)
        for d in [7, 14, 21, 28, 35, 42, 49, 56, 63, 70, 77, 84] {
            _ = add("archive", weekly, "This week's brief", "Five things worth reading this week.", at(d, 6, 30), read: d % 21 != 0, list: true)
        }
        for d in [2, 9, 16, 23, 30, 37, 44, 51, 58, 65, 72, 79, 86] {
            _ = add(d < 10 ? "inbox" : "archive", deals, "Up to 40% off winter jackets", "This weekend only.", at(d, 8, 0), read: false, list: true)
            _ = add("archive", deals, "New in: walking boots", "Fresh stock for the new season.", at(d + 3, 8, 0), read: false, list: true)
        }
        for d in [5, 19, 33, 47, 61, 75, 89] {
            _ = add("archive", garden, "What to sow this month", "Garden jobs for the weeks ahead.", at(d, 7, 0), read: true, list: true)
        }
        for d in [4, 34, 64] {
            _ = add("archive", design, "Letters on type, issue \(d)", "This month: grids that breathe.", at(d, 18, 0), read: d != 64, list: true)
        }
    }

    /// Sample address book for the website shots (JSContact, as Fastmail sends it).
    private static let people: [[String: Any]] = [
        card("c1", "Maya", "Chen", "Studio North", "Creative director", ["maya@studio-north.example"], ["+44 20 7946 0123"], "12 Canal Street, Manchester", "Prefers calls before 10am."),
        card("c2", "Tom", "Okafor", "", "", ["tom@okafor.example"], ["+44 7700 900456"], nil, nil),
        card("c3", "Leo", "Park", "", "", ["leo@parkfamily.example"], ["+44 7700 900789"], nil, nil),
        card("c4", "Ana", "Rodrigues", "Rodrigues Law", "Partner", ["ana@rodrigues-law.example"], ["+44 20 7946 0456"], nil, nil),
        card("c5", "Priya", "Shah", "Brightwell", "Product lead", ["priya@brightwell.example"], [], nil, nil),
        card("c6", "Jonas", "Weber", "Weber Design", "", ["jonas@weber-design.example"], ["+49 30 901820"], nil, nil),
        card("c7", "Hannah", "Lewis", "", "", ["hannah@lewis.example"], ["+44 7700 900111"], nil, nil),
        card("c8", "Owen", "Bryant", "Bryant & Co", "Accountant", ["owen@bryant.example"], ["+44 20 7946 0999"], nil, nil),
        card("c9", "Elena", "Rossi", "", "", ["elena@rossi.example"], [], nil, nil)
    ]

    private static func card(_ id: String, _ given: String, _ surname: String, _ company: String, _ title: String, _ emails: [String],
                             _ phones: [String], _ address: String?, _ note: String?) -> [String: Any] {
        var c: [String: Any] = ["id": id, "kind": "individual"]
        c["addressBookIds"] = ["book": true]
        let parts: [[String: Any]] = [["kind": "given", "value": given], ["kind": "surname", "value": surname]]
        let name: [String: Any] = ["full": given + " " + surname, "components": parts]
        c["name"] = name
        var mails: [String: Any] = [:]
        for (n, a) in emails.enumerated() {
            let e: [String: Any] = ["address": a, "contexts": ["work": true]]
            mails["e\(n)"] = e
        }
        c["emails"] = mails
        var tels: [String: Any] = [:]
        for (n, t) in phones.enumerated() {
            let e: [String: Any] = ["number": t, "features": ["mobile": true]]
            tels["p\(n)"] = e
        }
        c["phones"] = tels
        if !company.isEmpty { c["organizations"] = ["o": ["name": company]] }
        if !title.isEmpty { c["titles"] = ["t": ["name": title]] }
        if let address { c["addresses"] = ["a": ["full": address]] }
        if let note { c["notes"] = ["n": ["note": note]] }
        return c
    }

    /// Sample Masked Email addresses for the website shots.
    private static let masks: [[String: Any]] = [
        ["id": "m1", "email": "quiet.river4821@fastmail.example", "state": "enabled", "forDomain": "https://hillside-books.example", "description": "Hillside Books", "createdAt": "2026-10-02T09:00:00Z"],
        ["id": "m2", "email": "amber.fox2290@fastmail.example", "state": "enabled", "forDomain": "https://railbooking.example", "description": "Train tickets", "createdAt": "2026-09-14T09:00:00Z"],
        ["id": "m3", "email": "calm.otter7310@fastmail.example", "state": "enabled", "forDomain": "https://northwind-coffee.example", "description": "Coffee loyalty card", "createdAt": "2026-08-20T09:00:00Z"],
        ["id": "m4", "email": "brisk.pine0617@fastmail.example", "state": "enabled", "forDomain": "https://weeklybrief.example", "description": "The Weekly Brief", "createdAt": "2026-07-01T09:00:00Z"],
        ["id": "m5", "email": "loud.parrot5502@fastmail.example", "state": "disabled", "forDomain": "https://prize-desk.example", "description": "Competition entry", "createdAt": "2026-05-11T09:00:00Z"]
    ]

    /// A one page PDF, so sample attachments open in Quick Look.
    private static let pdf: Data = {
        let content = "BT /F1 24 Tf 72 720 Td (Sample attachment) Tj ET"
        var s = "%PDF-1.4\n"
        var offsets: [Int] = []
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
        ]
        for (i, o) in objects.enumerated() {
            offsets.append(s.utf8.count)
            s += "\(i + 1) 0 obj\n\(o)\nendobj\n"
        }
        let xref = s.utf8.count
        s += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for o in offsets { s += String(format: "%010d 00000 n \n", o) }
        s += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(s.utf8)
    }()

    /// A small plum square, for the sample picture attachment.
    private static let png: Data = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==") ?? Data()
}
