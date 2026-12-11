// Snooze (Paul, 10 Dec 2026): put a conversation away until later. It leaves the inbox for a Snoozed folder and
// comes back to the top, unread, at the time you chose.
//
// Two ways, picked per account:
// - Servers with the JMAP snooze extension (urn:ietf:params:jmap:mail:snooze, written by Fastmail's engineers) bring
//   it back themselves, so it works with every device off and shows the same in webmail.
// - Everywhere else the wake up time rides on the email as a keyword ($jcsnooze202612110800, in UTC), so any device
//   with JMAP Connect can bring it back on its next check, and an alert on this device says it's back.

import Foundation
import SwiftUI
import UserNotifications

extension JMAPClient {
    static let snooze = "urn:ietf:params:jmap:mail:snooze"
    /// The server brings snoozed mail back itself.
    var serverSnooze: Bool { capabilities[Self.snooze] != nil && accountCapabilities[Self.snooze] != nil }
}

@MainActor
enum Snooze {
    static let keywordPrefix = "$jcsnooze"
    /// Our own folder for snoozed mail on servers that don't snooze for apps.
    static let folderName = "Snoozed mail"
    static var lastLook: [String: Date] = [:]

    private static let stamper: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMddHHmm"
        return f
    }()

    static func keyword(_ until: Date) -> String { keywordPrefix + stamper.string(from: until) }
    static func stamp(_ d: Date) -> String { stamper.string(from: d) }
    static func date(stamp text: String) -> Date? { stamper.date(from: text) }

    /// When a snoozed email is due back, from its keyword.
    static func until(_ e: Email) -> Date? {
        guard let k = e.keywords?.keys.first(where: { $0.hasPrefix(keywordPrefix) }) else { return nil }
        return stamper.date(from: String(k.dropFirst(keywordPrefix.count)))
    }

    /// A time ahead, short: "18:00", "Tomorrow 08:00", "Sat 09:00", "14 Dec 08:00".
    static func when(_ d: Date, calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("HHmm")
        let time = f.string(from: d)
        if calendar.isDateInToday(d) { return time }
        if calendar.isDateInTomorrow(d) { return String(localized: "Tomorrow \(time)") }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: Date()), to: calendar.startOfDay(for: d)).day ?? 0
        f.setLocalizedDateFormatFromTemplate(days < 7 ? "EEEHHmm" : "dMMMHHmm")
        return f.string(from: d)
    }

    /// In the menu the name already says the day ("Tomorrow morning"), so today and tomorrow show just the time.
    static func menuTime(_ d: Date, calendar: Calendar = .current) -> String {
        guard calendar.isDateInToday(d) || calendar.isDateInTomorrow(d) else { return when(d) }
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("HHmm")
        return f.string(from: d)
    }

    /// The choices in the Snooze menu, worked out from now.
    struct Choice: Identifiable {
        let title: String
        let icon: String
        let date: Date
        var id: String { title }
    }

    static func choices(now: Date = Date(), calendar: Calendar = .current) -> [Choice] {
        func at(_ hour: Int, daysAhead: Int) -> Date {
            let day = calendar.date(byAdding: .day, value: daysAhead, to: calendar.startOfDay(for: now)) ?? now
            return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
        }
        var out: [Choice] = []
        let hour = calendar.component(.hour, from: now)
        // Later today: three hours on, to the next half hour, while that's still in the day.
        let later = now.addingTimeInterval(3 * 3600)
        let mins = calendar.component(.minute, from: later)
        let rounded = calendar.date(byAdding: .minute, value: mins == 0 || mins == 30 ? 0 : (mins < 30 ? 30 - mins : 60 - mins), to: later) ?? later
        if calendar.isDate(rounded, inSameDayAs: now) && hour < 18 {
            out.append(Choice(title: String(localized: "Later today"), icon: "clock", date: rounded))
        }
        if hour < 17 { out.append(Choice(title: String(localized: "This evening"), icon: "moon", date: at(18, daysAhead: 0))) }
        out.append(Choice(title: String(localized: "Tomorrow morning"), icon: "sunrise", date: at(8, daysAhead: 1)))
        // Saturday 9am, unless it's already the weekend.
        let weekday = calendar.component(.weekday, from: now)   // 1 Sunday ... 7 Saturday
        if weekday != 7 && weekday != 1 {
            out.append(Choice(title: String(localized: "This weekend"), icon: "sun.max", date: at(9, daysAhead: 7 - weekday)))
        }
        // Monday 8am.
        let toMonday = (9 - weekday) % 7 == 0 ? 7 : (9 - weekday) % 7
        out.append(Choice(title: String(localized: "Next week"), icon: "calendar", date: at(8, daysAhead: toMonday)))
        return out
    }

    /// The alert that says a snoozed email is back (on the device that snoozed it).
    static func remind(_ e: Email, account: Account, at date: Date) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Back from snooze")
        content.subtitle = e.sender.name ?? e.sender.email
        content.body = e.title
        content.sound = .default
        content.userInfo = ["account": account.id, "email": e.id]
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let request = UNNotificationRequest(identifier: "snooze-" + account.id + "-" + e.threadId, content: content,
                                            trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
        UNUserNotificationCenter.current().add(request)
    }

    static func forget(_ e: Email, account: Account) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["snooze-" + account.id + "-" + e.threadId])
    }
}

extension AccountState {
    /// Where snoozed mail waits. A server that offers snooze to apps: its own Snoozed folder (role snoozed).
    /// Anywhere else our own folder, never the server's: Fastmail has a Snoozed folder for its website's snooze but
    /// refuses mail put there by other apps (invalidProperties, TestFlight 349, 11 Dec).
    var snoozedBox: Mailbox? {
        if client.serverSnooze, let own = box("snoozed") { return own }
        return mailboxes.first { $0.parentId == nil && $0.role == nil && $0.name == Snooze.folderName }
    }
}

extension Store {
    /// Whether this conversation is being looked at in the Snoozed folder, so the menu offers Unsnooze.
    func inSnoozed(_ item: Item) -> Bool {
        guard let s = state(for: item.account), let box = s.snoozedBox else { return false }
        return source(for: item, in: s)?.id == box.id
    }

    /// Finds or makes the Snoozed folder.
    private func snoozedFolder(_ s: AccountState) async -> Mailbox? {
        if let box = s.snoozedBox { return box }
        guard let acc = s.client.accountId else { return nil }
        do {
            if s.client.serverSnooze {
                _ = try await s.client.call([["Mailbox/set", ["accountId": acc, "create": ["new": ["name": "Snoozed", "parentId": NSNull(), "role": "snoozed"]]], "m"]])
                s.mailboxes = try await s.client.mailboxes()
            }
            if s.snoozedBox == nil {
                try await s.client.createMailbox(name: Snooze.folderName, parentId: nil)
            }
            s.mailboxes = try await s.client.mailboxes()
            objectWillChange.send()
        } catch {
            report(s, error)
        }
        return s.snoozedBox
    }

    /// Puts the conversation away until `date`.
    func snooze(_ item: Item, until date: Date) async {
        guard let s = state(for: item.account), let from = source(for: item, in: s) else { return }
        guard let box = await snoozedFolder(s) else { problem = String(localized: "Couldn't make a Snoozed folder in \(item.account.label)."); return }
        guard from.id != box.id || Snooze.until(item.email) != nil else { return }
        var thread = (try? await s.client.thread(item.email.threadId)) ?? []
        thread = thread.filter { $0.mailboxIds[from.id] == true }
        if thread.isEmpty { thread = [item.email] }
        let back = s.box("inbox")?.id ?? from.id
        let key = Snooze.keyword(date)
        var patches: [String: [String: Any]] = [:]
        var restore: [String: [String: Any]] = [:]
        for e in thread {
            var p: [String: Any] = ["keywords/\(key)": true]
            if from.id != box.id { p["mailboxIds/\(from.id)"] = NSNull(); p["mailboxIds/\(box.id)"] = true }
            // A new time replaces an earlier one.
            for old in (e.keywords ?? [:]).keys where old.hasPrefix(Snooze.keywordPrefix) && old != key { p["keywords/\(old)"] = NSNull() }
            patches[e.id] = p
            var r: [String: Any] = ["mailboxIds": e.mailboxIds.filter(\.value), "keywords/\(key)": NSNull()]
            for old in (e.keywords ?? [:]).keys where old.hasPrefix(Snooze.keywordPrefix) && old != key { r["keywords/\(old)"] = true }
            restore[e.id] = r
        }
        UndoMove.shared.offer(UndoMove.Done(title: String(localized: "Snoozed until \(Snooze.when(date))"), account: item.account, patches: restore))
        takeOut(item)
        if from.role == "inbox" { s.inbox.removeAll { $0.threadId == item.email.threadId } }
        if s.client.serverSnooze, box.role == "snoozed" {
            // The server's own Snoozed folder takes mail only with the wake up time in the same change, and then
            // brings it back itself, even with every device off.
            let wake: [String: Any] = ["until": JMAPClient.utc(date), "moveToMailboxId": back]
            await snoozeSet(patches.mapValues { $0.merging(["snoozed": wake]) { a, _ in a } }, in: s)
        } else {
            await apply(patches, in: s)
        }
        Snooze.forget(item.email, account: item.account)
        Snooze.remind(item.email, account: item.account, at: date)
        if let boxes = try? await s.client.mailboxes() { s.mailboxes = boxes; objectWillChange.send() }
    }

    /// Brings a snoozed conversation back to the inbox now.
    func unsnooze(_ item: Item) async {
        guard let s = state(for: item.account), let box = s.snoozedBox else { return }
        var thread = (try? await s.client.thread(item.email.threadId)) ?? []
        thread = thread.filter { $0.mailboxIds[box.id] == true }
        if thread.isEmpty { thread = [item.email] }
        Snooze.forget(item.email, account: item.account)
        takeOut(item)
        await wake(thread, in: s, from: box, markUnread: false)
    }

    /// On each check: brings back anything whose time has come. Only looks when the Snoozed folder has mail in it.
    func wakeSnoozed(_ s: AccountState) async {
        guard let box = s.snoozedBox, (box.totalEmails ?? 1) > 0, !isSample(s) else { return }
        // Mail changes can come thick and fast; once a minute is plenty for times set to the minute.
        if let last = Snooze.lastLook[s.id], Date().timeIntervalSince(last) < 60 { return }
        Snooze.lastLook[s.id] = Date()
        guard let waiting = try? await s.client.emails(filter: ["inMailbox": box.id], limit: 200, collapseThreads: false) else { return }
        let now = Date()
        // The server brings back what it snoozed itself; we only look after our own keyword.
        let due = waiting.filter { e in
            guard let until = Snooze.until(e) else { return false }
            return until <= now
        }
        guard !due.isEmpty else { return }
        await wake(due, in: s, from: box, markUnread: true)
        if let inbox = s.box("inbox") { s.inbox = (try? await s.client.emails(filter: ["inMailbox": inbox.id], limit: 100)) ?? s.inbox }
    }

    private func wake(_ emails: [Email], in s: AccountState, from box: Mailbox, markUnread: Bool) async {
        guard let inbox = s.box("inbox") else { return }
        var patches: [String: [String: Any]] = [:]
        for e in emails {
            var p: [String: Any] = ["mailboxIds/\(box.id)": NSNull(), "mailboxIds/\(inbox.id)": true]
            for k in (e.keywords ?? [:]).keys where k.hasPrefix(Snooze.keywordPrefix) { p["keywords/\(k)"] = NSNull() }
            if markUnread { p["keywords/$seen"] = NSNull() }
            patches[e.id] = p
        }
        if s.client.serverSnooze, box.role == "snoozed" {
            await snoozeSet(patches.mapValues { $0.merging(["snoozed": NSNull()]) { a, _ in a } }, in: s)
        } else {
            await apply(patches, in: s)
        }
        if let boxes = try? await s.client.mailboxes() { s.mailboxes = boxes; objectWillChange.send() }
    }
}

extension Store {
    /// A change that sets the server's snooze details, which needs the snooze capability named in the request.
    fileprivate func snoozeSet(_ patches: [String: [String: Any]], in s: AccountState) async {
        guard let acc = s.client.accountId, !patches.isEmpty else { return }
        do {
            let r = try await s.client.call([["Email/set", ["accountId": acc, "update": patches], "s"]],
                                            using: [JMAPClient.core, JMAPClient.mail, JMAPClient.snooze])
            if let failed = r["s"]?["notUpdated"] as? [String: Any], let first = failed.values.first as? [String: Any] {
                throw JMAPError.method(first["type"] as? String ?? "notUpdated", first["description"] as? String)
            }
        } catch {
            report(s, error)
            await reloadList(quietly: true)
        }
    }
}

/// The Snooze menu: the usual times, or pick one.
struct SnoozeMenu: View {
    @EnvironmentObject var store: Store
    let item: Item
    /// Off in right click and long press menus, which close before a date picker could open.
    var canPick = true
    @State private var picking = false
    @State private var picked = Date().addingTimeInterval(24 * 3600)

    var body: some View {
        Group {
            if store.inSnoozed(item) {
                Menu {
                    Button { Task { await store.unsnooze(item) } } label: { Label("Back to Inbox now", systemImage: "tray.and.arrow.down") }
                    Divider()
                    times
                } label: { Label("Snoozed", systemImage: "clock.badge.checkmark") }
            } else {
                Menu { times } label: { Label("Snooze", systemImage: "clock") }
            }
        }
        .sheet(isPresented: $picking) { pickSheet }
    }

    @ViewBuilder private var times: some View {
        ForEach(Snooze.choices()) { c in
            Button { Task { await store.snooze(item, until: c.date) } } label: {
                Label("\(c.title), \(Snooze.menuTime(c.date))", systemImage: c.icon)
            }
        }
        if canPick {
            Divider()
            Button { picking = true } label: { Label("Pick a date and time", systemImage: "calendar.badge.clock") }
        }
    }

    private var pickSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Snooze until").font(.headline)
            DatePicker("Snooze until", selection: $picked, in: Date().addingTimeInterval(60)..., displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.graphical)
                .labelsHidden()
            HStack {
                Button(role: .cancel) { picking = false } label: { Label("Cancel", systemImage: "xmark") }
                Spacer()
                Button {
                    picking = false
                    let when = picked
                    Task { await store.snooze(item, until: when) }
                } label: { Label("Snooze", systemImage: "clock") }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 320)
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
    }
}
