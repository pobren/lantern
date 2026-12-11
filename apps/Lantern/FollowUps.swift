// Follow up reminders (Paul, 10 Dec 2026): "remind me if nobody replies in 3 days".
//
// Pick Remind me when sending. Once the email is in Sent it gets two keywords on the server: $jcwaiting (so the
// Waiting for reply list can find it from any device) and the time to remind ($jcfollowup202612131700, UTC). Each
// check looks at the conversation: a reply from anyone else ends the wait. If the time comes with no reply, you get
// an alert, the email is starred, and it stays in Waiting for reply until a reply comes or you stop waiting.
// Works with every JMAP server. On iPhone the check runs whenever iOS lets the app run, so a reminder can be a
// little late but never early.

import Foundation
import SwiftUI
import UserNotifications

@MainActor
enum FollowUps {
    static let waiting = "$jcwaiting"
    static let prefix = "$jcfollowup"
    static let search = "is:waiting"
    private static let pendingKey = "followUpsPending"
    static var lastLook: [String: Date] = [:]

    /// An email just sent (or scheduled) that should be watched, until we find it in Sent.
    struct Pending: Codable {
        let account: String
        let subject: String
        let to: String
        let sent: Date
        let due: Date
    }

    static var pending: [Pending] {
        get { (UserDefaults.standard.data(forKey: pendingKey)).flatMap { try? JSONDecoder().decode([Pending].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: pendingKey) }
    }

    /// The Remind me choices, in days.
    struct Choice: Identifiable { let days: Int; let title: String; var id: Int { days } }
    static let choices = [Choice(days: 1, title: String(localized: "Tomorrow")),
                          Choice(days: 3, title: String(localized: "In 3 days")),
                          Choice(days: 7, title: String(localized: "In a week"))]

    /// Called once the email has gone (or been scheduled). `sendAt` is when it goes, for Send later.
    static func track(account: Account, subject: String, to: [EmailAddress], days: Int, sendAt: Date?) {
        guard let first = to.first?.email else { return }
        let sent = sendAt ?? Date()
        let due = Calendar.current.date(byAdding: .day, value: days, to: sent) ?? sent.addingTimeInterval(Double(days) * 86400)
        pending.append(Pending(account: account.id, subject: subject, to: first.lowercased(), sent: sent, due: due))
        // The Waiting for reply list, pinned in the sidebar the first time.
        if !SmartFolders.shared.contains(search) { SmartFolders.shared.add(search) }
    }

    static func keyword(_ due: Date) -> String { prefix + Snooze.stamp(due) }

    static func due(_ e: Email) -> Date? {
        guard let k = e.keywords?.keys.first(where: { $0.hasPrefix(prefix) }) else { return nil }
        return Snooze.date(stamp: String(k.dropFirst(prefix.count)))
    }

    static func remind(_ e: Email, account: Account) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "No reply yet")
        let who = e.to?.first.map { $0.name?.isEmpty == false ? $0.name! : $0.email } ?? ""
        content.subtitle = who.isEmpty ? "" : String(localized: "To \(who)")
        content.body = e.title
        content.sound = .default
        content.userInfo = ["account": account.id, "email": e.id]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "followup-" + account.id + "-" + e.id, content: content, trigger: nil))
    }
}

extension Store {
    /// On each check (at most every five minutes per account): tags newly sent emails, ends waits that got a reply,
    /// and reminds about the ones whose time has come.
    func checkFollowUps(_ s: AccountState) async {
        guard !isSample(s) else { return }
        let mine = FollowUps.pending.filter { $0.account == s.id }
        let quietFor = mine.isEmpty ? 300.0 : 60.0
        if let last = FollowUps.lastLook[s.id], Date().timeIntervalSince(last) < quietFor { return }
        FollowUps.lastLook[s.id] = Date()

        // 1. Find what was just sent and mark it on the server.
        if !mine.isEmpty, let sent = s.box("sent") {
            var still: [FollowUps.Pending] = []
            for p in mine {
                if p.sent > Date() { still.append(p); continue }   // scheduled and not gone yet
                let after = JMAPClient.utc(p.sent.addingTimeInterval(-180))
                let found = (try? await s.client.emails(filter: ["operator": "AND", "conditions": [
                    ["inMailbox": sent.id], ["subject": p.subject], ["to": p.to], ["after": after]]], limit: 5, collapseThreads: false)) ?? []
                if let e = found.first {
                    await apply([e.id: ["keywords/\(FollowUps.waiting)": true, "keywords/\(FollowUps.keyword(p.due))": true]], in: s)
                } else if Date().timeIntervalSince(p.sent) < 3 * 86400 {
                    still.append(p)   // not in Sent yet (sending, or offline): look again next time
                }
            }
            FollowUps.pending = FollowUps.pending.filter { $0.account != s.id } + still
        }

        // 2. Everything waiting for a reply.
        guard let tracked = try? await s.client.emails(filter: ["hasKeyword": FollowUps.waiting], limit: 50, collapseThreads: false),
              !tracked.isEmpty else { return }
        let me = Set((s.identities.map(\.email) + [s.account.username]).map { $0.lowercased() })
        for e in tracked {
            let thread = (try? await s.client.thread(e.threadId)) ?? []
            let replied = thread.contains { other in
                other.id != e.id && other.date > e.date && !(other.from ?? []).contains { me.contains($0.email.lowercased()) }
                    && !other.isDraft
            }
            var patch: [String: Any] = [:]
            let timeKeys = (e.keywords ?? [:]).keys.filter { $0.hasPrefix(FollowUps.prefix) }
            if replied {
                patch["keywords/\(FollowUps.waiting)"] = NSNull()
                for k in timeKeys { patch["keywords/\(k)"] = NSNull() }
            } else if let due = FollowUps.due(e), due <= Date() {
                FollowUps.remind(e, account: s.account)
                patch["keywords/$flagged"] = true
                for k in timeKeys { patch["keywords/\(k)"] = NSNull() }   // remind once; it stays in Waiting for reply
            }
            if !patch.isEmpty { await apply([e.id: patch], in: s) }
        }
    }

    /// Stop waiting for a reply to this email.
    func stopWaiting(_ item: Item) async {
        guard let s = state(for: item.account) else { return }
        var thread = (try? await s.client.thread(item.email.threadId)) ?? []
        if thread.isEmpty { thread = [item.email] }
        var patches: [String: [String: Any]] = [:]
        for e in thread where e.keywords?[FollowUps.waiting] == true {
            var p: [String: Any] = ["keywords/\(FollowUps.waiting)": NSNull()]
            for k in (e.keywords ?? [:]).keys where k.hasPrefix(FollowUps.prefix) { p["keywords/\(k)"] = NSNull() }
            patches[e.id] = p
        }
        guard !patches.isEmpty else { return }
        replace(account: item.account, ids: Set(patches.keys)) { $0.with(keyword: FollowUps.waiting, on: false) }
        await apply(patches, in: s)
        if smartFolder?.search == FollowUps.search { takeOut(item) }
    }

    func isWaiting(_ item: Item) -> Bool { item.email.keywords?[FollowUps.waiting] == true }
}

/// Remind me if nobody replies: the menu beside Send.
struct RemindMenu: View {
    @Binding var days: Int?

    var body: some View {
        Menu {
            ForEach(FollowUps.choices) { c in
                Button { days = c.days } label: {
                    Label(c.title, systemImage: days == c.days ? "checkmark" : "bell")
                }
            }
            if days != nil {
                Divider()
                Button { days = nil } label: { Label("Don't remind me", systemImage: "bell.slash") }
            }
        } label: {
            Label(days == nil ? "Remind me" : "Remind me: \(title)", systemImage: days == nil ? "bell" : "bell.badge.fill")
        }
        .help("Remind me if nobody replies")
        #if os(macOS)
        .menuStyle(.borderlessButton).fixedSize()
        #endif
    }

    private var title: String { FollowUps.choices.first { $0.days == days }?.title.lowercased() ?? "" }
}
