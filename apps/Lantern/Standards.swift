// The rest of RFC 8620 (JMAP core) and RFC 8621 (JMAP mail) that a mail app can use, added in 1.9 so JMAP Connect
// supports both standards in full: /changes for every type, /queryChanges, Mailbox/query, SearchSnippet/get,
// Email/parse, Email/import, Email/copy, Blob/copy, Core/echo and PushSubscription/get.
// Every call here is optional on the server's side: where a server lacks one, callers fall back to what the app
// did before (a full fetch), so nothing gets worse on servers that do less.

import Foundation

/// What changed for one type since a state (RFC 8620 5.2).
struct JMAPChanges {
    var created: [String] = []
    var updated: [String] = []
    var destroyed: [String] = []
    var newState: String
    var hasMoreChanges = false
    /// Mailbox/changes only: when set, only these properties changed (the counts), so names and places stand.
    var updatedProperties: [String]?

    var isEmpty: Bool { created.isEmpty && updated.isEmpty && destroyed.isEmpty }
    var changedIds: [String] { created + updated }
}

/// How a query's results moved since a query state (RFC 8620 5.6).
struct JMAPQueryChanges {
    var removed: [String] = []
    /// Ids now in the results, each at its new position.
    var added: [(id: String, index: Int)] = []
    var newQueryState: String
    var total: Int?
}

/// Highlighted words for one email in search results (RFC 8621 5): HTML with <mark> around the matches.
struct SearchSnippet: Hashable {
    let emailId: String
    let subject: String?
    let preview: String?
}

/// Thread safe store of the last state string the app saw for each type, per account (JMAPClient holds one).
final class SyncStates: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [String: String] = [:]
    subscript(_ key: String) -> String? {
        get { lock.lock(); defer { lock.unlock() }; return states[key] }
        set { lock.lock(); states[key] = newValue; lock.unlock() }
    }
    func clear() { lock.lock(); states = [:]; lock.unlock() }
}

extension JMAPClient {
    static let blob = "urn:ietf:params:jmap:blob"

    /// The capabilities the type's methods need in "using".
    private func using(for type: String) -> [String] {
        switch type {
        case "Identity", "EmailSubmission": return [Self.core, Self.mail, Self.submission]
        default: return [Self.core, Self.mail]
        }
    }

    // MARK: /changes (RFC 8620 5.2), for Email, Mailbox, Thread, Identity and EmailSubmission

    /// What changed for a type since `state`. Throws JMAPError.method("cannotCalculateChanges") when the server has
    /// forgotten that state; callers then fetch everything again.
    func changes(_ type: String, since state: String, maxChanges: Int = 500) async throws -> JMAPChanges {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        let r = try await call([["\(type)/changes", ["accountId": acc, "sinceState": state, "maxChanges": maxChanges], "c"]],
                               using: using(for: type))
        guard let c = r["c"], let newState = c["newState"] as? String else { throw JMAPError.missing("changes") }
        return JMAPChanges(created: (c["created"] as? [String]) ?? [], updated: (c["updated"] as? [String]) ?? [],
                           destroyed: (c["destroyed"] as? [String]) ?? [], newState: newState,
                           hasMoreChanges: (c["hasMoreChanges"] as? Bool) ?? false,
                           updatedProperties: c["updatedProperties"] as? [String])
    }

    /// Every change since `state`, following hasMoreChanges, up to `pages` rounds. Throws tooManyChanges if more.
    func allChanges(_ type: String, since state: String, pages: Int = 10) async throws -> JMAPChanges {
        var total = try await changes(type, since: state)
        var round = 1
        while total.hasMoreChanges {
            guard round < pages else { throw JMAPError.method("tooManyChanges", type) }
            let next = try await changes(type, since: total.newState)
            total.created += next.created
            total.updated += next.updated
            total.destroyed += next.destroyed
            total.newState = next.newState
            total.hasMoreChanges = next.hasMoreChanges
            if total.updatedProperties != nil { total.updatedProperties = next.updatedProperties.map { Array(Set($0 + (total.updatedProperties ?? []))) } }
            round += 1
        }
        // Something created then destroyed inside the window never needs fetching.
        let gone = Set(total.destroyed)
        total.created.removeAll { gone.contains($0) }
        total.updated.removeAll { gone.contains($0) }
        return total
    }

    /// The current state string for a type, without fetching any records (a /get with no ids).
    func state(of type: String) async throws -> String {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        let r = try await call([["\(type)/get", ["accountId": acc, "ids": [String](), "properties": ["id"]], "g"]],
                               using: using(for: type))
        guard let state = r["g"]?["state"] as? String else { throw JMAPError.missing("a state") }
        return state
    }

    // MARK: /queryChanges (RFC 8620 5.6), for Email and Mailbox

    /// How the results of a query moved since `queryState`. The filter, sort and collapseThreads must be the same
    /// as the query that gave that state. Throws cannotCalculateChanges when the server can't say; callers then run
    /// the query again.
    func queryChanges(_ type: String, filter: [String: Any]?, sort: [[String: Any]]?, collapseThreads: Bool? = nil,
                      since queryState: String, upToId: String? = nil, maxChanges: Int = 250) async throws -> JMAPQueryChanges {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        var args: [String: Any] = ["accountId": acc, "sinceQueryState": queryState, "maxChanges": maxChanges, "calculateTotal": true]
        if let filter, !filter.isEmpty { args["filter"] = filter }
        if let sort { args["sort"] = sort }
        if let collapseThreads { args["collapseThreads"] = collapseThreads }
        if let upToId { args["upToId"] = upToId }
        let r = try await call([["\(type)/queryChanges", args, "q"]], using: using(for: type))
        guard let q = r["q"], let newState = q["newQueryState"] as? String else { throw JMAPError.missing("query changes") }
        let added = ((q["added"] as? [[String: Any]]) ?? []).compactMap { a -> (id: String, index: Int)? in
            guard let id = a["id"] as? String, let index = (a["index"] as? NSNumber)?.intValue else { return nil }
            return (id, index)
        }
        return JMAPQueryChanges(removed: (q["removed"] as? [String]) ?? [], added: added, newQueryState: newState,
                                total: (q["total"] as? NSNumber)?.intValue)
    }

    /// The newest emails matching a filter plus the query state, so the list can later ask only what moved.
    func emailsWithState(filter: [String: Any], limit: Int = 100, collapseThreads: Bool = Conversations.grouped) async throws -> (emails: [Email], queryState: String?, emailState: String?) {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        var query: [String: Any] = ["accountId": acc, "sort": Self.newestFirst, "limit": limit, "position": 0,
                                    "collapseThreads": collapseThreads]
        if !filter.isEmpty { query["filter"] = filter }
        let r = try await call([
            ["Email/query", query, "q"],
            ["Email/get", ["accountId": acc, "#ids": ["resultOf": "q", "name": "Email/query", "path": "/ids"],
                           "properties": Email.listProperties], "g"]
        ])
        let list = try Self.decode([Email].self, from: r["g"]?["list"])
        // Email/get gives emails in the order asked, but a server may leave out any it can't find; keep the query order.
        let order = (r["q"]?["ids"] as? [String]) ?? []
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let sorted = list.sorted { (rank[$0.id] ?? .max) < (rank[$1.id] ?? .max) }
        let canChange = (r["q"]?["canCalculateChanges"] as? Bool) ?? false
        return (sorted, canChange ? r["q"]?["queryState"] as? String : nil, r["g"]?["state"] as? String)
    }

    static let newestFirst: [[String: Any]] = [["property": "receivedAt", "isAscending": false]]

    // MARK: Mailbox/query (RFC 8621 2.3)

    /// The server's own folder order: sortAsTree puts each folder straight after its parent, by sortOrder then name,
    /// as the server's webmail shows them. Returns each folder's place and the query state (for Mailbox/queryChanges),
    /// or nil if the server doesn't offer Mailbox/query.
    func mailboxOrderWithState() async -> (places: [String: Int], queryState: String?)? {
        guard let acc = accountId else { return nil }
        let sort: [[String: Any]] = [["property": "sortOrder", "isAscending": true], ["property": "name", "isAscending": true]]
        guard let r = try? await call([["Mailbox/query", ["accountId": acc, "sortAsTree": true, "sort": sort], "q"]]),
              let ids = r["q"]?["ids"] as? [String], !ids.isEmpty else { return nil }
        let canChange = (r["q"]?["canCalculateChanges"] as? Bool) ?? false
        return (Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a }),
                canChange ? r["q"]?["queryState"] as? String : nil)
    }

    /// Some folders by id (after Mailbox/changes), with only `properties` when only the counts changed.
    func mailboxes(ids: [String], properties: [String]? = nil) async throws -> [[String: Any]] {
        guard let acc = accountId, !ids.isEmpty else { return [] }
        var get: [String: Any] = ["accountId": acc, "ids": ids]
        if let properties { get["properties"] = ["id"] + properties }
        let r = try await call([["Mailbox/get", get, "m"]])
        return (r["m"]?["list"] as? [[String: Any]]) ?? []
    }

    /// Every folder plus the Mailbox state, for later Mailbox/changes.
    func mailboxesWithState() async throws -> (boxes: [Mailbox], state: String?) {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        let r = try await call([["Mailbox/get", ["accountId": acc], "m"]])
        return (try Self.decode([Mailbox].self, from: r["m"]?["list"]), r["m"]?["state"] as? String)
    }

    // MARK: SearchSnippet/get (RFC 8621 5)

    /// The matching words in each email's subject and preview, highlighted with <mark>, for search results.
    /// Asked with the same filter as the search. Servers that don't offer it (or find nothing to highlight) give none.
    func searchSnippets(filter: [String: Any], emailIds: [String]) async -> [String: SearchSnippet] {
        guard let acc = accountId, !emailIds.isEmpty, !filter.isEmpty else { return [:] }
        var out: [String: SearchSnippet] = [:]
        for start in stride(from: 0, to: emailIds.count, by: maxObjectsInGet) {
            let part = Array(emailIds[start..<min(start + maxObjectsInGet, emailIds.count)])
            guard let r = try? await call([["SearchSnippet/get", ["accountId": acc, "filter": filter, "emailIds": part], "s"]]) else { break }
            for item in (r["s"]?["list"] as? [[String: Any]]) ?? [] {
                guard let id = item["emailId"] as? String else { continue }
                let subject = item["subject"] as? String
                let preview = item["preview"] as? String
                if subject == nil && preview == nil { continue }
                out[id] = SearchSnippet(emailId: id, subject: subject, preview: preview)
            }
        }
        return out
    }

    // MARK: Email/parse and Email/import (RFC 8621 4.9 and 4.8)

    /// Reads an uploaded .eml (or an email attached to an email, by its blob id) into a readable email, without
    /// saving it anywhere. Returns nil when the server can't parse it.
    func parse(blobId: String) async throws -> ParsedEmail? {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        let props = ["messageId", "inReplyTo", "references", "from", "to", "cc", "bcc", "replyTo", "subject", "sentAt",
                     "preview", "hasAttachment", "htmlBody", "textBody", "bodyValues", "attachments"]
        let r = try await call([["Email/parse", ["accountId": acc, "blobIds": [blobId], "properties": props,
                                                 "bodyProperties": ["partId", "blobId", "type", "cid", "name", "size"],
                                                 "fetchHTMLBodyValues": true, "fetchTextBodyValues": true,
                                                 "maxBodyValueBytes": 2_000_000], "p"]])
        guard let item = (r["p"]?["parsed"] as? [String: Any])?[blobId] as? [String: Any] else {
            if ((r["p"]?["notParsable"] as? [String]) ?? []).contains(blobId) { throw JMAPError.method("invalidEmail", nil) }
            return nil
        }
        return ParsedEmail(blobId: blobId, raw: item)
    }

    /// Uploads an .eml file and reads it, for opening an email file from Files or Finder.
    func open(eml data: Data) async throws -> ParsedEmail? {
        let blobId = try await upload(data, type: "message/rfc822")
        return try await parse(blobId: blobId)
    }

    /// Saves an email file into a folder as it is (headers, date and all), returning the new email's id.
    @discardableResult
    func importEmail(blobId: String, into mailboxId: String, seen: Bool = true, receivedAt: Date? = nil) async throws -> String {
        guard let acc = accountId else { throw JMAPError.missing("an account") }
        var email: [String: Any] = ["blobId": blobId, "mailboxIds": [mailboxId: true]]
        if seen { email["keywords"] = ["$seen": true] }
        if let receivedAt { email["receivedAt"] = Self.utc(receivedAt) }
        let r = try await call([["Email/import", ["accountId": acc, "emails": ["e": email]], "i"]])
        if let failed = (r["i"]?["notCreated"] as? [String: Any])?["e"] as? [String: Any] {
            // alreadyExists means it's already there: that's fine, it hands back the existing id.
            if failed["type"] as? String == "alreadyExists", let existing = failed["existingId"] as? String { return existing }
            throw JMAPError.method(failed["type"] as? String ?? "notCreated", failed["description"] as? String)
        }
        guard let id = ((r["i"]?["created"] as? [String: Any])?["e"] as? [String: Any])?["id"] as? String else {
            throw JMAPError.missing("the imported email")
        }
        return id
    }

    // MARK: Email/copy and Blob/copy (RFC 8621 4.7, RFC 8620 6.3)

    /// The accounts this sign in can reach (your own and any shared with you), by id, with their names.
    var reachableAccounts: [(id: String, name: String, readOnly: Bool)] {
        guard let raw = rawAccounts else { return [] }
        return raw.compactMap { id, value in
            guard let a = value as? [String: Any], (a["accountCapabilities"] as? [String: Any])?[Self.mail] != nil else { return nil }
            return (id, a["name"] as? String ?? id, a["isReadOnly"] as? Bool ?? false)
        }.sorted { $0.name < $1.name }
    }

    /// Copies emails from another account on the same server into a folder of this sign in's mail account (or
    /// `to`), keeping their keywords and date. With `move`, the originals are deleted once the copy is made.
    /// Returns the new ids by the original ids.
    @discardableResult
    func copyEmails(_ ids: [String], from fromAccountId: String, to toAccountId: String? = nil, into mailboxId: String,
                    move: Bool = false) async throws -> [String: String] {
        guard let target = toAccountId ?? accountId, !ids.isEmpty else { return [:] }
        // The originals' keywords and dates go with them.
        let g = try await call([["Email/get", ["accountId": fromAccountId, "ids": ids, "properties": ["id", "keywords", "receivedAt"]], "g"]])
        var create: [String: Any] = [:]
        for item in (g["g"]?["list"] as? [[String: Any]]) ?? [] {
            guard let id = item["id"] as? String else { continue }
            var e: [String: Any] = ["id": id, "mailboxIds": [mailboxId: true]]
            if let k = item["keywords"] { e["keywords"] = k }
            if let at = item["receivedAt"] { e["receivedAt"] = at }
            create[id] = e
        }
        var args: [String: Any] = ["fromAccountId": fromAccountId, "accountId": target, "create": create]
        if move { args["onSuccessDestroyOriginal"] = true }
        let r = try await call([["Email/copy", args, "c"]])
        if let failed = r["c"]?["notCreated"] as? [String: Any], let first = failed.values.first as? [String: Any],
           first["type"] as? String != "alreadyExists" {
            throw JMAPError.method(first["type"] as? String ?? "notCreated", first["description"] as? String)
        }
        var out: [String: String] = [:]
        for (old, value) in (r["c"]?["created"] as? [String: Any]) ?? [:] {
            if let id = (value as? [String: Any])?["id"] as? String { out[old] = id }
        }
        return out
    }

    /// Copies files (attachments) from another account on the same server into this one, so an email written here
    /// can attach them without downloading and uploading again. Returns the new blob ids by the old ones.
    func copyBlobs(_ blobIds: [String], from fromAccountId: String) async throws -> [String: String] {
        guard let acc = accountId, !blobIds.isEmpty else { return [:] }
        let r = try await call([["Blob/copy", ["fromAccountId": fromAccountId, "accountId": acc, "blobIds": blobIds], "b"]])
        if let failed = r["b"]?["notCopied"] as? [String: Any], let first = failed.values.first as? [String: Any] {
            throw JMAPError.method(first["type"] as? String ?? "notCopied", first["description"] as? String)
        }
        return (r["b"]?["copied"] as? [String: String]) ?? [:]
    }

    // MARK: Core/echo (RFC 8620 4)

    /// Test connection: signs in afresh and bounces a message off the server, reporting how long it took.
    func testConnection() async -> ConnectionTest {
        let started = Date()
        do {
            try await connect()
            let token = UUID().uuidString
            let r = try await call([["Core/echo", ["hello": token], "e"]], using: [Self.core])
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            guard r["e"]?["hello"] as? String == token else { return .init(ok: false, milliseconds: ms, detail: String(localized: "Your mail server answered, but not as expected.")) }
            return .init(ok: true, milliseconds: ms, detail: nil, server: serverSummary)
        } catch {
            return .init(ok: false, milliseconds: Int(Date().timeIntervalSince(started) * 1000), detail: error.localizedDescription)
        }
    }

    /// What the server offers, in a line, for the Test connection result.
    var serverSummary: String {
        var parts: [String] = []
        if capabilities[Self.submission] != nil { parts.append(String(localized: "sending")) }
        if session?.eventSourceUrl != nil { parts.append(String(localized: "live updates")) }
        if capabilities["urn:ietf:params:jmap:vacationresponse"] != nil { parts.append(String(localized: "out of office")) }
        if capabilities["urn:ietf:params:jmap:contacts"] != nil { parts.append(String(localized: "contacts")) }
        if capabilities["https://www.fastmail.com/dev/maskedemail"] != nil || capabilities["urn:ietf:params:jmap:maskedemail"] != nil {
            parts.append(String(localized: "Masked Email"))
        }
        return parts.joined(separator: ", ")
    }

    // MARK: PushSubscription/get (RFC 8620 7.2)

    /// The push subscriptions this sign in has made, to tidy up old ones and check ours is still verified.
    func pushSubscriptions() async -> [PushSubscriptionInfo] {
        guard let r = try? await call([["PushSubscription/get", ["ids": NSNull()], "p"]], using: [Self.core]) else { return [] }
        return ((r["p"]?["list"] as? [[String: Any]]) ?? []).compactMap { p in
            guard let id = p["id"] as? String else { return nil }
            return PushSubscriptionInfo(id: id, deviceClientId: p["deviceClientId"] as? String ?? "",
                                        url: p["url"] as? String ?? "", expires: Self.date(p["expires"]),
                                        verified: p["verificationCode"] != nil && !(p["verificationCode"] is NSNull),
                                        types: p["types"] as? [String])
        }
    }

    /// Sends the verification code the server pushed to our relay back to the server (RFC 8620 7.2.2), which
    /// turns the subscription on.
    func verifyPush(subscriptionId: String, code: String) async throws {
        let r = try await call([["PushSubscription/set", ["update": [subscriptionId: ["verificationCode": code]]], "v"]], using: [Self.core])
        if let failed = r["v"]?["notUpdated"] as? [String: Any], let first = failed.values.first as? [String: Any] {
            throw JMAPError.method(first["type"] as? String ?? "notUpdated", first["description"] as? String)
        }
    }

    /// Moves a subscription's expiry on (servers cap it; Fastmail at 7 days), so alerts don't quietly stop.
    func renewPush(subscriptionId: String, until: Date) async throws {
        _ = try await call([["PushSubscription/set", ["update": [subscriptionId: ["expires": Self.utc(until)]]], "r"]], using: [Self.core])
    }
}

struct ConnectionTest {
    let ok: Bool
    let milliseconds: Int
    let detail: String?
    var server: String = ""
}

struct PushSubscriptionInfo {
    let id: String
    let deviceClientId: String
    let url: String
    let expires: Date?
    let verified: Bool
    let types: [String]?
}

/// An email read from a file (Email/parse) rather than from a folder: shown like any other email, with Save to
/// folder (Email/import) instead of Archive and Delete.
struct ParsedEmail {
    let blobId: String
    let raw: [String: Any]

    var subject: String { raw["subject"] as? String ?? "" }
    var from: [EmailAddress] { Self.addresses(raw["from"]) }
    var to: [EmailAddress] { Self.addresses(raw["to"]) }
    var cc: [EmailAddress] { Self.addresses(raw["cc"]) }
    var sentAt: Date? { JMAPClient.date(raw["sentAt"]) }

    /// The email's HTML (or its text as HTML), for the reading pane.
    var html: String {
        let values = (raw["bodyValues"] as? [String: [String: Any]]) ?? [:]
        let parts = (raw["htmlBody"] as? [[String: Any]]) ?? (raw["textBody"] as? [[String: Any]]) ?? []
        var out = ""
        for part in parts {
            guard let pid = part["partId"] as? String, let value = values[pid]?["value"] as? String else { continue }
            if (part["type"] as? String)?.lowercased() == "text/html" { out += value }
            else { out += "<div class=\"lantern-text\" dir=\"auto\">" + JMAPClient.escape(value) + "</div>" }
        }
        return out
    }

    var attachments: [Attachment] {
        ((raw["attachments"] as? [[String: Any]]) ?? []).compactMap { f in
            guard let blobId = f["blobId"] as? String else { return nil }
            return Attachment(blobId: blobId, name: (f["name"] as? String) ?? "Attachment",
                              type: (f["type"] as? String) ?? "application/octet-stream", size: (f["size"] as? Int) ?? 0)
        }
    }

    static func addresses(_ value: Any?) -> [EmailAddress] {
        ((value as? [[String: Any]]) ?? []).compactMap { a in
            guard let email = a["email"] as? String else { return nil }
            return EmailAddress(name: a["name"] as? String, email: email)
        }
    }
}
