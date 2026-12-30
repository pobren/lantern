// Connect AI apps (1.8, community #59): on the Mac, JMAP Connect can let AI apps such as Claude, Cursor or Claude Code
// read and search your email and save drafts, through MCP (the Model Context Protocol). It's off until turned on in
// Settings, Reading. It only listens on this Mac (127.0.0.1), every request needs the secret key shown in Settings,
// and it can never send an email or delete anything: drafts wait in Drafts for you to check and send.
// While the app is open the AI app talks to it at http://127.0.0.1:<port>/mcp (Streamable HTTP, JSON replies).

#if os(macOS)
import SwiftUI
import Network
import AppKit

@MainActor
final class MCPServer: ObservableObject {
    static let shared = MCPServer()
    static let enabledKey = "mcpEnabled"
    static let port: UInt16 = 7468
    private static let tokenAccount = "mcp-token"

    @Published private(set) var running = false
    @Published private(set) var problem: String?
    @Published private(set) var lastUse: Date?
    private var listener: NWListener?
    private weak var store: Store?

    var url: String { "http://127.0.0.1:\(Self.port)/mcp" }

    /// The secret key AI apps send with every request. Made once, kept in the Keychain on this Mac.
    var token: String {
        if let t = Keychain.read(Self.tokenAccount), !t.isEmpty { return t }
        let t = (0..<32).map { _ in String("abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789".randomElement()!) }.joined()
        Keychain.save(Self.tokenAccount, t)
        return t
    }

    func newToken() {
        Keychain.delete(Self.tokenAccount)
        _ = token
        objectWillChange.send()
    }

    func startIfOn(_ store: Store) {
        self.store = store
        if UserDefaults.standard.bool(forKey: Self.enabledKey) { start() }
    }

    func start() {
        guard listener == nil else { return }
        if store == nil { store = Store.app }
        do {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
            params.allowLocalEndpointReuse = true
            let l = try NWListener(using: params)
            l.newConnectionHandler = { [weak self] c in Task { @MainActor in self?.accept(c) } }
            l.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    switch state {
                    case .ready: self?.running = true; self?.problem = nil
                    case .failed(let e): self?.running = false; self?.problem = e.localizedDescription; self?.listener = nil
                    case .cancelled: self?.running = false
                    default: break
                    }
                }
            }
            l.start(queue: .main)
            listener = l
        } catch {
            problem = error.localizedDescription
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        running = false
    }

    // MARK: HTTP

    private func accept(_ c: NWConnection) {
        c.start(queue: .main)
        receive(c, buffer: Data())
    }

    private func receive(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, error in
            Task { @MainActor in
                guard let self else { return }
                var buf = buffer
                if let data { buf.append(data) }
                if let request = HTTPRequest(buf) {
                    let reply = await self.handle(request)
                    c.send(content: reply, completion: .contentProcessed { _ in c.cancel() })
                } else if done || error != nil || buf.count > 4 << 20 {
                    c.cancel()
                } else {
                    self.receive(c, buffer: buf)
                }
            }
        }
    }

    private func handle(_ r: HTTPRequest) async -> Data {
        guard r.path.hasPrefix("/mcp") else { return HTTPRequest.reply(404, json: ["error": "Not found"]) }
        // Pages in a browser can't reach in: only requests with no Origin, or from this Mac, are answered.
        if let origin = r.headers["origin"], !origin.contains("127.0.0.1"), !origin.contains("localhost") {
            return HTTPRequest.reply(403, json: ["error": "Forbidden"])
        }
        guard r.headers["authorization"] == "Bearer " + token else {
            return HTTPRequest.reply(401, json: ["error": "Add the key from JMAP Connect, Settings, Reading as a Bearer token."])
        }
        guard r.method == "POST" else { return HTTPRequest.reply(405, json: ["error": "Use POST"]) }
        guard let msg = try? JSONSerialization.jsonObject(with: r.body) else {
            return HTTPRequest.reply(400, json: rpcError(nil, -32700, "Parse error"))
        }
        lastUse = Date()
        if let batch = msg as? [[String: Any]] {
            var out: [[String: Any]] = []
            for m in batch { if let a = await rpc(m) { out.append(a) } }
            return out.isEmpty ? HTTPRequest.reply(202, body: Data()) : HTTPRequest.reply(200, json: out)
        }
        guard let m = msg as? [String: Any] else { return HTTPRequest.reply(400, json: rpcError(nil, -32600, "Invalid request")) }
        if let answer = await rpc(m) { return HTTPRequest.reply(200, json: answer) }
        return HTTPRequest.reply(202, body: Data())
    }

    // MARK: MCP

    private func rpcError(_ id: Any?, _ code: Int, _ message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]]
    }

    private func rpc(_ m: [String: Any]) async -> [String: Any]? {
        let id = m["id"]
        let method = m["method"] as? String ?? ""
        guard id != nil else { return nil }   // a notification, such as notifications/initialized
        func ok(_ result: [String: Any]) -> [String: Any] { ["jsonrpc": "2.0", "id": id!, "result": result] }
        switch method {
        case "initialize":
            let asked = (m["params"] as? [String: Any])?["protocolVersion"] as? String
            return ok(["protocolVersion": asked ?? "2025-06-18",
                       "capabilities": ["tools": ["listChanged": false]],
                       "serverInfo": ["name": "JMAP Connect", "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.8"],
                       "instructions": "Read, search and draft email in the person's JMAP Connect accounts. This server can't send or delete email: save a draft and tell the person it's waiting in Drafts."])
        case "ping": return ok([:])
        case "tools/list": return ok(["tools": MCPTools.list])
        case "tools/call":
            let p = m["params"] as? [String: Any] ?? [:]
            let name = p["name"] as? String ?? ""
            let args = p["arguments"] as? [String: Any] ?? [:]
            guard let store else { return ok(MCPTools.text("JMAP Connect isn't ready yet.", error: true)) }
            do {
                let text = try await MCPTools.call(name, args, store: store)
                return ok(MCPTools.text(text))
            } catch {
                return ok(MCPTools.text("Couldn't do that: \(error.localizedDescription)", error: true))
            }
        default: return rpcError(id, -32601, "Unknown method \(method)")
        }
    }
}

/// The tools AI apps can use. Read, search and draft: nothing here sends, deletes or moves email.
@MainActor
enum MCPTools {
    static let list: [[String: Any]] = [
        ["name": "list_accounts",
         "description": "The email accounts in JMAP Connect, with their folders and unread counts.",
         "inputSchema": ["type": "object", "properties": [String: Any]()],
         "annotations": ["readOnlyHint": true]],
        ["name": "search_emails",
         "description": "Find emails, newest first. Leave query empty to list a folder. Returns id, account, date, sender, subject and a short preview of each.",
         "inputSchema": ["type": "object", "properties": [
            "query": ["type": "string", "description": "Words to look for, in the sender, subject or body"],
            "from": ["type": "string", "description": "Only emails from this address or name"],
            "folder": ["type": "string", "description": "A folder name such as Inbox, Sent or Archive. Default: every folder"],
            "unread_only": ["type": "boolean"],
            "account": ["type": "string", "description": "An account name from list_accounts. Default: every account"],
            "limit": ["type": "integer", "description": "How many, up to 50. Default 20"]]],
         "annotations": ["readOnlyHint": true]],
        ["name": "read_email",
         "description": "The full text of one email, by the id search_emails gave.",
         "inputSchema": ["type": "object", "properties": ["id": ["type": "string"]], "required": ["id"]],
         "annotations": ["readOnlyHint": true]],
        ["name": "read_conversation",
         "description": "Every email in the conversation an email belongs to, oldest first, with their text.",
         "inputSchema": ["type": "object", "properties": ["id": ["type": "string"]], "required": ["id"]],
         "annotations": ["readOnlyHint": true]],
        ["name": "create_draft",
         "description": "Save a new email or a reply in Drafts for the person to check and send. Never sends anything.",
         "inputSchema": ["type": "object", "properties": [
            "to": ["type": "array", "items": ["type": "string"], "description": "Email addresses"],
            "cc": ["type": "array", "items": ["type": "string"]],
            "subject": ["type": "string"],
            "body": ["type": "string", "description": "Plain text"],
            "reply_to_id": ["type": "string", "description": "The id of an email to reply to (fills in To, the subject and threading if left out)"],
            "account": ["type": "string"]], "required": ["body"]],
         "annotations": ["readOnlyHint": false, "destructiveHint": false]]
    ]

    static func text(_ s: String, error: Bool = false) -> [String: Any] {
        ["content": [["type": "text", "text": s]], "isError": error]
    }

    private static func account(_ name: Any?, store: Store) -> [AccountState] {
        guard let n = (name as? String)?.lowercased(), !n.isEmpty else { return store.accounts }
        return store.accounts.filter { $0.account.label.lowercased().contains(n) || $0.id.lowercased() == n }
    }

    /// The ids we hand out: "<account id>/<email id>".
    private static func email(_ id: Any?, store: Store) async throws -> (AccountState, Email) {
        guard let full = id as? String, let slash = full.lastIndex(of: "/") else { throw JMAPError.missing("an email id from search_emails") }
        let acc = String(full[..<slash]), eid = String(full[full.index(after: slash)...])
        guard let s = store.accounts.first(where: { $0.id == acc }) else { throw JMAPError.missing("that account") }
        guard let e = try await s.client.emails(ids: [eid]).first else { throw JMAPError.missing("that email") }
        return (s, e)
    }

    private static func line(_ s: AccountState, _ e: Email) -> String {
        let flags = (e.isUnread ? " [unread]" : "") + (e.isFlagged ? " [starred]" : "") + (e.hasAttachment == true ? " [attachment]" : "")
        return "id: \(s.id)/\(e.id)\naccount: \(s.account.label)\ndate: \(Email.iso.string(from: e.date))\nfrom: \(e.sender.full)\nsubject: \(e.title)\(flags)\npreview: \(e.preview ?? "")"
    }

    static func call(_ name: String, _ a: [String: Any], store: Store) async throws -> String {
        switch name {
        case "list_accounts":
            return store.accounts.map { s in
                "\(s.account.label) (\(s.identities.first?.email ?? s.id))\n" + s.tree.map { e in
                    String(repeating: "  ", count: e.depth + 1) + e.box.name + ((e.box.unreadEmails ?? 0) > 0 ? " (\(e.box.unreadEmails!) unread)" : "")
                }.joined(separator: "\n")
            }.joined(separator: "\n\n")

        case "search_emails":
            let limit = min(max((a["limit"] as? Int) ?? 20, 1), 50)
            var out: [(AccountState, Email)] = []
            for s in account(a["account"], store: store) {
                var filter: [String: Any] = [:]
                if let q = a["query"] as? String, !q.isEmpty { filter["text"] = q }
                if let f = a["from"] as? String, !f.isEmpty { filter["from"] = f }
                if a["unread_only"] as? Bool == true { filter["notKeyword"] = "$seen" }
                if let folder = (a["folder"] as? String)?.lowercased(), !folder.isEmpty {
                    guard let box = s.mailboxes.first(where: { $0.name.lowercased() == folder || $0.role == folder })
                            ?? s.mailboxes.first(where: { $0.name.lowercased().contains(folder) }) else { continue }
                    filter["inMailbox"] = box.id
                }
                let found = try await s.client.emails(filter: filter, limit: limit, collapseThreads: false)
                out += found.map { (s, $0) }
            }
            let newest = out.sorted { $0.1.date > $1.1.date }.prefix(limit)
            return newest.isEmpty ? "No emails found." : newest.map { line($0.0, $0.1) }.joined(separator: "\n\n")

        case "read_email":
            let (s, e) = try await email(a["id"], store: store)
            let body = await store.text(e, account: s.account)
            let to = (e.to ?? []).map(\.full).joined(separator: ", ")
            return line(s, e) + "\nto: \(to)\n\n" + String(body.prefix(40_000))

        case "read_conversation":
            let (s, e) = try await email(a["id"], store: store)
            let all = (try await s.client.threads([e.threadId]))[e.threadId] ?? [e]
            var parts: [String] = []
            for m in all.sorted(by: { $0.date < $1.date }).suffix(20) {
                let full = (try? await s.client.emails(ids: [m.id]).first) ?? m
                let body = await store.text(full, account: s.account)
                parts.append(line(s, full) + "\n\n" + String(PrivateAI.withoutQuotes(body).prefix(8000)))
            }
            return parts.joined(separator: "\n\n-----\n\n")

        case "create_draft":
            let body = a["body"] as? String ?? ""
            var to = ((a["to"] as? [String]) ?? []).flatMap { EmailAddress.parse($0) }
            let cc = ((a["cc"] as? [String]) ?? []).flatMap { EmailAddress.parse($0) }
            var subject = a["subject"] as? String ?? ""
            var threading: (inReplyTo: String?, references: [String]) = (nil, [])
            var s = account(a["account"], store: store).first
            if let rid = a["reply_to_id"] as? String {
                let (rs, re) = try await email(rid, store: store)
                s = rs
                if to.isEmpty { to = re.replyTo?.isEmpty == false ? re.replyTo! : (re.from ?? []) }
                if subject.isEmpty { subject = re.title.lowercased().hasPrefix("re:") ? re.title : "Re: " + re.title }
                threading = (re.messageId?.first, (re.references ?? []) + (re.messageId ?? []))
            }
            guard let s, let identity = store.defaultIdentity(s) else { throw JMAPError.missing("an account to write from") }
            let saved = try await store.saveDraft(account: s.account, identity: identity, to: to, cc: cc, bcc: [], subject: subject,
                                                  text: body, threading: threading, attachments: [], replacing: nil)
            return "Saved in Drafts in \(s.account.label) (id \(s.id)/\(saved)). It hasn't been sent: the person checks and sends it from JMAP Connect."

        default:
            throw JMAPError.missing("a tool called \(name)")
        }
    }
}

/// Just enough HTTP for one request per connection.
struct HTTPRequest {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data

    init?(_ data: Data) {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let head = String(data: data[..<end.lowerBound], encoding: .utf8) else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        let first = lines.first?.split(separator: " ") ?? []
        guard first.count >= 2 else { return nil }
        var h: [String: String] = [:]
        for l in lines.dropFirst() {
            guard let c = l.firstIndex(of: ":") else { continue }
            h[l[..<c].lowercased()] = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(h["content-length"] ?? "0") ?? 0
        let bodyStart = end.upperBound
        guard data.count - bodyStart >= length else { return nil }
        method = String(first[0]); path = String(first[1]); headers = h
        body = data.subdata(in: bodyStart..<(bodyStart + length))
    }

    static func reply(_ status: Int, json: Any) -> Data {
        reply(status, body: (try? JSONSerialization.data(withJSONObject: json)) ?? Data(), type: "application/json")
    }

    static func reply(_ status: Int, body: Data, type: String = "application/json") -> Data {
        let words = [200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed"][status] ?? "OK"
        var head = "HTTP/1.1 \(status) \(words)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        if !body.isEmpty { head += "Content-Type: \(type)\r\n" }
        head += "\r\n"
        return Data(head.utf8) + body
    }
}

#endif
